#if os(macOS)
import AppKit
@preconcurrency import CoreBluetooth
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac

// Printer Doctor state, Bluetooth read-only observation and sanitised support
// bundle assembly. Never opens a print/feed command or retries in a loop.

/// Passive read-only observer of CoreBluetooth radio state.
/// Only instantiated when Bluetooth permission is already granted and outside tests,
/// so it never triggers an unsolicited macOS permission or power alert.
final class BluetoothPowerObserver: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "supvan-mac.ble-doctor")
    private var central: CBCentralManager!
    private let onUpdate: @Sendable (CBManagerState) -> Void

    init(onUpdate: @escaping @Sendable (CBManagerState) -> Void) {
        self.onUpdate = onUpdate
        super.init()
        central = CBCentralManager(
            delegate: self,
            queue: queue,
            options: [CBCentralManagerOptionShowPowerAlertKey: false]
        )
    }

    var currentState: CBManagerState { queue.sync { central.state } }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        onUpdate(central.state)
    }
}

extension AppModel {
    static func mapPermission(_ auth: CBManagerAuthorization) -> BluetoothPermissionState {
        switch auth {
        case .allowedAlways: return .allowed
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unknown
        }
    }

    static func mapPower(_ state: CBManagerState) -> BluetoothPowerState {
        switch state {
        case .poweredOn: return .poweredOn
        case .poweredOff: return .poweredOff
        case .resetting: return .resetting
        case .unsupported: return .unsupported
        case .unauthorized: return .unauthorized
        case .unknown: return .unknown
        @unknown default: return .unknown
        }
    }

    func refreshBluetoothState() {
        let permission = bluetoothPermissionOverride ?? Self.mapPermission(CBCentralManager.authorization)
        if bluetoothPermission != permission { bluetoothPermission = permission }

        if let overridePower = bluetoothPowerOverride {
            if bluetoothPower != overridePower { bluetoothPower = overridePower }
            return
        }
        if permission == .denied || permission == .restricted {
            if bluetoothPower != .unauthorized { bluetoothPower = .unauthorized }
            return
        }
        if let ble {
            let mapped = Self.mapPower(ble.managerState)
            if bluetoothPower != mapped { bluetoothPower = mapped }
            return
        }
        if let observer = bluetoothPowerObserver {
            let mapped = Self.mapPower(observer.currentState)
            if bluetoothPower != mapped { bluetoothPower = mapped }
            return
        }
        if persist && !RuntimeEnvironment.isTesting && permission == .allowed {
            let observer = BluetoothPowerObserver { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.bluetoothPowerOverride == nil else { return }
                    self.bluetoothPower = Self.mapPower(state)
                }
            }
            bluetoothPowerObserver = observer
            bluetoothPower = Self.mapPower(observer.currentState)
        }
    }

    func attachBluetoothStateObserver(to transport: BLETransport) {
        transport.onStateChange = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.bluetoothPowerOverride == nil else { return }
                self.bluetoothPower = Self.mapPower(state)
            }
        }
        if bluetoothPowerOverride == nil {
            bluetoothPower = Self.mapPower(transport.managerState)
        }
    }

    func recordDiagnosticError(_ error: Error) {
        if let bleError = error as? BLEError {
            switch bleError {
            case .poweredOff(let reason):
                let lower = reason.lowercased()
                if lower.contains("authoris") || lower.contains("authoriz") {
                    if bluetoothPermissionOverride == nil { bluetoothPermission = .denied }
                    if bluetoothPowerOverride == nil { bluetoothPower = .unauthorized }
                    recordDiagnosticErrorCategory(.bluetoothPermission)
                } else if lower.contains("unsupported") {
                    if bluetoothPowerOverride == nil { bluetoothPower = .unsupported }
                    recordDiagnosticErrorCategory(.bluetoothUnavailable)
                } else {
                    if bluetoothPowerOverride == nil { bluetoothPower = .poweredOff }
                    recordDiagnosticErrorCategory(.bluetoothPoweredOff)
                }
            case .notFound:
                recordDiagnosticErrorCategory(.deviceNotFound)
            case .connectFailed:
                recordDiagnosticErrorCategory(.connectionFailed)
            case .noSupvanService:
                rejectedHardware = .unclassified
                recordDiagnosticErrorCategory(.unsupportedHardware)
            case .incompatibleModel(let model, let family):
                rejectedHardware = ObservedHardware.unsupported(model: model, family: family)
                recordDiagnosticErrorCategory(.unsupportedHardware)
            case .disconnected:
                recordDiagnosticErrorCategory(.disconnected)
            }
            return
        }
        if let e11Error = error as? E11Error {
            recordDiagnosticErrorCategory(PrinterErrorCategory.classify(e11Error))
            return
        }
        recordDiagnosticErrorCategory(.protocolError)
    }

    func recordDiagnosticErrorCategory(_ category: PrinterErrorCategory) {
        recentErrorCategory = category
        guard category != .none else { return }
        if recentErrorHistory.last != category {
            recentErrorHistory.append(category)
            if recentErrorHistory.count > 5 {
                recentErrorHistory.removeFirst(recentErrorHistory.count - 5)
            }
        }
    }

    func clearDiagnosticErrorIfHealthy() {
        guard status?.errors.isEmpty ?? true, !tapeNeedsRecheck, queueConflictingTape == nil else { return }
        recentErrorCategory = .none
    }

    /// The first conflicting required tape kind in the pending queue, without exposing label names.
    var queueConflictingTape: TapeKind? {
        let preflight = stock
        for item in pending {
            if let required = item.requiredTape, preflight.problem(for: required) != nil {
                return required
            }
        }
        return nil
    }

    var observedConnectedHardware: ObservedHardware? {
        guard connected else { return nil }
        if simulatedConnection { return .simulatedE11 }
        if let identified = ObservedHardware.fromBluetoothName(printerName) {
            return identified
        }
        // E11 units answer RD_DEV_NAME with "G15", so a generic advertised name
        // that passed the E11 connection gate stays qualified as E11.
        return .supportedE11
    }

    var observedDiscoveredHardware: [ObservedHardware] {
        found.compactMap { ObservedHardware.fromBluetoothName($0.name) }
    }

    func printerDoctorInput(now: Date? = nil) -> PrinterDoctorInput {
        let effectivePermission = bluetoothPermissionOverride ?? bluetoothPermission
        let effectivePower = bluetoothPowerOverride ?? bluetoothPower
        return PrinterDoctorInput(
            permission: effectivePermission,
            bluetoothPower: effectivePower,
            useSimulator: simulate || forceSimulator,
            simulatedConnection: simulatedConnection,
            connected: connected,
            connecting: connecting,
            appBusy: busy,
            servicingPrinter: servicingPrinter,
            hasScanned: hasScannedForPrinters,
            hasRememberedPrinter: !lastPrinterID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            connectedHardware: observedConnectedHardware,
            discoveredHardware: observedDiscoveredHardware,
            rejectedHardware: rejectedHardware,
            status: status,
            statusReadAt: statusReadAt,
            now: now ?? doctorNowOverride ?? Date(),
            tape: tape,
            selectedTape: tapeKind,
            tapeNeedsRecheck: tapeNeedsRecheck,
            queueRequiredTape: queueConflictingTape,
            recentError: recentErrorCategory
        )
    }

    func printerDoctorDiagnosis(now: Date? = nil) -> PrinterDoctorDiagnosis {
        PrinterDoctor.diagnose(printerDoctorInput(now: now))
    }

    func supportBundle(
        now: Date? = nil,
        appBuild: SupportBundle.AppBuild? = nil,
        platform: SupportBundle.Platform = .current
    ) -> SupportBundle {
        let info = Bundle.main.infoDictionary ?? [:]
        let resolvedApp = appBuild ?? SupportBundle.AppBuild(
            version: info["CFBundleShortVersionString"] as? String,
            build: info["CFBundleVersion"] as? String,
            commit: info["SupvanGitCommit"] as? String
        )
        let input = printerDoctorInput(now: now)
        let diagnosis = PrinterDoctor.diagnose(input)
        return SupportBundle(
            app: resolvedApp,
            platform: platform,
            input: input,
            diagnosis: diagnosis,
            profile: profile,
            firmwareVersion: firmware,
            recentErrorHistory: recentErrorHistory
        )
    }

    func exportSupportBundle(to url: URL, now: Date? = nil) throws {
        let json = try supportBundle(now: now).prettyJSON() + "\n"
        try Data(json.utf8).write(to: url, options: .atomic)
    }

    @discardableResult
    func copySupportBundle(now: Date? = nil) -> Bool {
        guard let json = try? supportBundle(now: now).prettyJSON() else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(json, forType: .string)
    }
}
#endif
