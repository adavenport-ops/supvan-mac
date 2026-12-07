// Pure local diagnostics model for the Printer workspace ("Printer Doctor").
// Translates locally observed Bluetooth, transport, status, stock and telemetry
// states into one clear condition, a concise explanation and one next action.
// Foundation + SupvanCore only so it builds and tests on both macOS and Linux.

import Foundation
import SupvanCore

public enum BluetoothPermissionState: String, Codable, Sendable, CaseIterable {
    case allowed
    case notDetermined = "not-determined"
    case denied
    case restricted
    case unknown
}

public enum BluetoothPowerState: String, Codable, Sendable, CaseIterable {
    case poweredOn = "powered-on"
    case poweredOff = "powered-off"
    case resetting
    case unsupported
    case unauthorized
    case unknown
}

/// Qualification level for hardware observed by this app.
/// Only E11 (and the built-in simulator) are qualified for printing here.
public enum HardwareQualification: String, Codable, Sendable, Equatable {
    case supported
    case simulated
    case readOnlyUnsupported = "read-only-unsupported"
    case readOnlyUnclassified = "read-only-unclassified"
    case none

    public var isReadOnlyOnly: Bool {
        self == .readOnlyUnsupported || self == .readOnlyUnclassified
    }

    public var displayName: String {
        switch self {
        case .supported: return "Supported for printing"
        case .simulated: return "Simulated (no physical output)"
        case .readOnlyUnsupported: return "Read-only (unsupported for printing)"
        case .readOnlyUnclassified: return "Read-only (unclassified hardware)"
        case .none: return "No hardware observed"
        }
    }
}

/// Sanitised hardware identity derived exclusively from static catalogue tables.
/// Never stores raw Bluetooth serial suffixes, peripheral UUIDs or user-defined names.
public struct ObservedHardware: Equatable, Sendable {
    public let family: Family?
    public let modelName: String
    public let support: Family.Support?
    public let qualification: HardwareQualification

    public init(family: Family?, modelName: String, support: Family.Support?, qualification: HardwareQualification) {
        self.family = family
        self.modelName = modelName
        self.support = support
        self.qualification = qualification
    }

    public static let simulatedE11 = ObservedHardware(
        family: .e11,
        modelName: "Simulated E11",
        support: .supported,
        qualification: .simulated
    )

    public static let supportedE11 = ObservedHardware(
        family: .e11,
        modelName: "E11",
        support: .supported,
        qualification: .supported
    )

    public static let unclassified = ObservedHardware(
        family: nil,
        modelName: "Unclassified Bluetooth device",
        support: nil,
        qualification: .readOnlyUnclassified
    )

    private static let catalogueModels: Set<String> = {
        var names = Set<String>(["E11", "E12"])
        for entry in Lineup.bluetoothPrefixes { names.insert(entry.model) }
        for entry in Lineup.usbModels { names.insert(entry.name) }
        return names
    }()

    /// Maps any advertised Bluetooth name or RD_DEV_NAME value onto a static catalogue model.
    /// Raw serials or arbitrary peripheral names are never retained.
    public static func fromBluetoothName(_ rawName: String?) -> ObservedHardware? {
        guard let identified = Lineup.identify(bluetoothName: rawName) else { return nil }
        return fromIdentification(identified)
    }

    public static func fromIdentification(_ identified: Identification) -> ObservedHardware {
        let safeModel = sanitisedModel(identified.model, family: identified.family)
        let qualification: HardwareQualification = identified.family == .e11 ? .supported : .readOnlyUnsupported
        return ObservedHardware(
            family: identified.family,
            modelName: safeModel,
            support: identified.family.support,
            qualification: qualification
        )
    }

    /// Resolves a generic model name for an unsupported family/model rejection.
    public static func unsupported(model rawModel: String, family: Family) -> ObservedHardware {
        ObservedHardware(
            family: family,
            modelName: sanitisedModel(rawModel, family: family),
            support: family.support,
            qualification: .readOnlyUnsupported
        )
    }

    private static func sanitisedModel(_ candidate: String, family: Family) -> String {
        if catalogueModels.contains(candidate) { return candidate }
        switch family {
        case .e11: return "E11"
        case .e12: return "E12"
        case .t15: return "E10 / T10"
        case .t5080: return "T50 / T80"
        case .g: return "G series"
        case .sp: return "SP series"
        case .tp: return "TP series"
        case .tp86a: return "TP86A / TP80A"
        case .e16: return "E16 / T16 / A16"
        }
    }

    public var readOnlyQualificationSummary: String? {
        switch qualification {
        case .supported, .simulated, .none:
            return nil
        case .readOnlyUnsupported:
            let detail: String
            switch support {
            case .experimental:
                detail = "experimental reference driver only; Mac app printing needs hardware validation"
            case .referenceAvailable:
                detail = "reference protocol documented; Mac app driver not yet implemented"
            case .unknown, .none:
                detail = "protocol not yet documented"
            case .supported:
                detail = "not enabled in this workspace"
            }
            return "Read-only qualification: \(modelName) is not qualified for printing in Supvan Print (\(detail)). No print or feed commands are sent."
        case .readOnlyUnclassified:
            return "Read-only qualification: this Bluetooth device does not match a qualified Supvan E11 printer. No print or feed commands are sent."
        }
    }
}

/// Closed set of sanitised diagnostic error categories.
/// Never carries raw error strings, paths, label names or device identifiers.
public enum PrinterErrorCategory: String, Codable, Sendable, CaseIterable {
    case none
    case bluetoothPermission = "bluetooth-permission"
    case bluetoothPoweredOff = "bluetooth-powered-off"
    case bluetoothUnavailable = "bluetooth-unavailable"
    case deviceNotFound = "device-not-found"
    case unsupportedHardware = "unsupported-hardware"
    case linkBusy = "link-busy"
    case connectionFailed = "connection-failed"
    case disconnected
    case noResponse = "no-response"
    case timeout
    case coverOpen = "cover-open"
    case noTape = "no-tape"
    case tapeReadError = "tape-read-error"
    case tapeExhausted = "tape-exhausted"
    case tapeUnrecognised = "tape-unrecognised"
    case tapeMismatch = "tape-mismatch"
    case tapeRecheckNeeded = "tape-recheck-needed"
    case lowBattery = "low-battery"
    case headTooHot = "head-too-hot"
    case printStopped = "print-stopped"
    case protocolError = "protocol-error"

    public var displayName: String {
        switch self {
        case .none: return "None"
        case .bluetoothPermission: return "Bluetooth permission denied"
        case .bluetoothPoweredOff: return "Bluetooth powered off"
        case .bluetoothUnavailable: return "Bluetooth unavailable"
        case .deviceNotFound: return "Supported printer not found"
        case .unsupportedHardware: return "Unsupported hardware (read-only)"
        case .linkBusy: return "Printer link busy"
        case .connectionFailed: return "Connection failed"
        case .disconnected: return "Printer disconnected"
        case .noResponse: return "Printer did not respond"
        case .timeout: return "Printer command timed out"
        case .coverOpen: return "Cover open"
        case .noTape: return "No tape installed"
        case .tapeReadError: return "Tape read error"
        case .tapeExhausted: return "Tape used up"
        case .tapeUnrecognised: return "Tape not recognised"
        case .tapeMismatch: return "Stock mismatch"
        case .tapeRecheckNeeded: return "Tape recheck needed"
        case .lowBattery: return "Low battery"
        case .headTooHot: return "Head temperature warning"
        case .printStopped: return "Print stopped on device"
        case .protocolError: return "Protocol error"
        }
    }

    public static func classify(_ error: E11Error) -> PrinterErrorCategory {
        switch error {
        case .busy: return .linkBusy
        case .noResponse: return .noResponse
        case .timeout: return .timeout
        case .notAcknowledged: return .noResponse
        case .stopped: return .printStopped
        case .cancelled: return .none
        case .transport: return .connectionFailed
        case .emptyLabel: return .protocolError
        case .device(let detail):
            let lower = detail.lowercased()
            if lower.contains("cover") { return .coverOpen }
            if lower.contains("no label tape") || lower.contains("no tape") { return .noTape }
            if lower.contains("could not be read") { return .tapeReadError }
            if lower.contains("used up") || lower.contains("run out") { return .tapeExhausted }
            if lower.contains("battery") { return .lowBattery }
            if lower.contains("hot") { return .headTooHot }
            if lower.contains("recheck") { return .tapeRecheckNeeded }
            if lower.contains("requires ") { return .tapeMismatch }
            if lower.contains("in progress") || lower.contains("busy") { return .linkBusy }
            return .protocolError
        }
    }

    public static func classify(status: PrinterStatus) -> PrinterErrorCategory? {
        if status.coverOpen { return .coverOpen }
        if status.noTape { return .noTape }
        if status.tapeReadError { return .tapeReadError }
        if status.tapeUsedUp { return .tapeExhausted }
        if status.lowBatteryFlag { return .lowBattery }
        if status.busy || status.printing || status.bufferFull { return .linkBusy }
        if status.tapeNotRecognised { return .tapeUnrecognised }
        if status.headTooHot { return .headTooHot }
        return nil
    }
}

public enum TelemetryFreshness: String, Codable, Sendable, Equatable {
    case disconnected
    case unknown
    case fresh
    case stale

    /// Polling runs every 15 s; telemetry older than 60 s has missed multiple intervals.
    public static let defaultStaleThresholdSeconds = 60

    public static func evaluate(
        connected: Bool,
        status: PrinterStatus?,
        statusReadAt: Date?,
        now: Date,
        staleThresholdSeconds: Int = defaultStaleThresholdSeconds
    ) -> (state: TelemetryFreshness, ageSeconds: Int?) {
        guard connected else { return (.disconnected, nil) }
        guard status != nil, let statusReadAt else { return (.unknown, nil) }
        let age = max(0, Int(now.timeIntervalSince(statusReadAt).rounded(.towardZero)))
        if age > max(1, staleThresholdSeconds) {
            return (.stale, age)
        }
        return (.fresh, age)
    }

    public var displayName: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .unknown: return "Unknown"
        case .fresh: return "Fresh"
        case .stale: return "Stale"
        }
    }

    public static func formatAge(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds) s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        return "\(hours) h"
    }
}

public enum PrinterDoctorCondition: String, Codable, Sendable, CaseIterable {
    case permission
    case bluetoothPower = "bluetooth-power"
    case unsupportedHardware = "unsupported-hardware"
    case missingSupportedDevice = "missing-supported-device"
    case busyLink = "busy-link"
    case cover
    case stock
    case lowBattery = "low-battery"
    case staleOrUnknownTelemetry = "stale-or-unknown-telemetry"
    case ready
}

public enum PrinterDoctorSeverity: String, Codable, Sendable, Equatable {
    case ready
    case info
    case warning
    case actionRequired = "action-required"
}

public enum PrinterDoctorAction: Equatable, Sendable {
    case openBluetoothPrivacySettings
    case openBluetoothSettings
    case enableSimulator
    case scanForPrinters
    case reconnect
    case connectSimulator
    case refreshStatus
    case recheckTape
    case switchSelectedTape(TapeKind)
    case viewSupportedPrinters

    public var title: String {
        switch self {
        case .openBluetoothPrivacySettings: return "Open Bluetooth Privacy Settings"
        case .openBluetoothSettings: return "Open Bluetooth Settings"
        case .enableSimulator: return "Use Simulator"
        case .scanForPrinters: return "Scan for Printers"
        case .reconnect: return "Reconnect"
        case .connectSimulator: return "Connect Simulator"
        case .refreshStatus: return "Refresh Status"
        case .recheckTape: return "Recheck Tape"
        case .switchSelectedTape(let kind):
            return kind == .dieCut ? "Select Die-Cut Tape" : "Select Continuous Tape"
        case .viewSupportedPrinters: return "View Supported Printers"
        }
    }

    public var identifier: String {
        switch self {
        case .openBluetoothPrivacySettings: return "open-bluetooth-privacy-settings"
        case .openBluetoothSettings: return "open-bluetooth-settings"
        case .enableSimulator: return "enable-simulator"
        case .scanForPrinters: return "scan-for-printers"
        case .reconnect: return "reconnect"
        case .connectSimulator: return "connect-simulator"
        case .refreshStatus: return "refresh-status"
        case .recheckTape: return "recheck-tape"
        case .switchSelectedTape(.continuous): return "select-continuous-tape"
        case .switchSelectedTape(.dieCut): return "select-die-cut-tape"
        case .viewSupportedPrinters: return "view-supported-printers"
        }
    }

    public var systemImage: String {
        switch self {
        case .openBluetoothPrivacySettings: return "lock.shield"
        case .openBluetoothSettings: return "bolt.horizontal"
        case .enableSimulator: return "desktopcomputer"
        case .scanForPrinters: return "dot.radiowaves.left.and.right"
        case .reconnect: return "arrow.triangle.2.circlepath"
        case .connectSimulator: return "play.circle"
        case .refreshStatus: return "arrow.clockwise"
        case .recheckTape: return "arrow.clockwise"
        case .switchSelectedTape: return "tag"
        case .viewSupportedPrinters: return "list.bullet.rectangle"
        }
    }
}

public struct PrinterDoctorInput: Sendable {
    public var permission: BluetoothPermissionState
    public var bluetoothPower: BluetoothPowerState
    public var useSimulator: Bool
    public var simulatedConnection: Bool
    public var connected: Bool
    public var connecting: Bool
    public var appBusy: Bool
    public var servicingPrinter: Bool
    public var hasScanned: Bool
    public var hasRememberedPrinter: Bool
    public var connectedHardware: ObservedHardware?
    public var discoveredHardware: [ObservedHardware]
    public var rejectedHardware: ObservedHardware?
    public var status: PrinterStatus?
    public var statusReadAt: Date?
    public var now: Date
    public var staleThresholdSeconds: Int
    public var tape: TapeInfo?
    public var selectedTape: TapeKind
    public var tapeNeedsRecheck: Bool
    public var queueRequiredTape: TapeKind?
    public var recentError: PrinterErrorCategory

    public init(
        permission: BluetoothPermissionState = .allowed,
        bluetoothPower: BluetoothPowerState = .poweredOn,
        useSimulator: Bool = false,
        simulatedConnection: Bool = false,
        connected: Bool = false,
        connecting: Bool = false,
        appBusy: Bool = false,
        servicingPrinter: Bool = false,
        hasScanned: Bool = false,
        hasRememberedPrinter: Bool = false,
        connectedHardware: ObservedHardware? = nil,
        discoveredHardware: [ObservedHardware] = [],
        rejectedHardware: ObservedHardware? = nil,
        status: PrinterStatus? = nil,
        statusReadAt: Date? = nil,
        now: Date = Date(),
        staleThresholdSeconds: Int = TelemetryFreshness.defaultStaleThresholdSeconds,
        tape: TapeInfo? = nil,
        selectedTape: TapeKind = .continuous,
        tapeNeedsRecheck: Bool = false,
        queueRequiredTape: TapeKind? = nil,
        recentError: PrinterErrorCategory = .none
    ) {
        self.permission = permission
        self.bluetoothPower = bluetoothPower
        self.useSimulator = useSimulator
        self.simulatedConnection = simulatedConnection
        self.connected = connected
        self.connecting = connecting
        self.appBusy = appBusy
        self.servicingPrinter = servicingPrinter
        self.hasScanned = hasScanned
        self.hasRememberedPrinter = hasRememberedPrinter
        self.connectedHardware = connectedHardware
        self.discoveredHardware = discoveredHardware
        self.rejectedHardware = rejectedHardware
        self.status = status
        self.statusReadAt = statusReadAt
        self.now = now
        self.staleThresholdSeconds = staleThresholdSeconds
        self.tape = tape
        self.selectedTape = selectedTape
        self.tapeNeedsRecheck = tapeNeedsRecheck
        self.queueRequiredTape = queueRequiredTape
        self.recentError = recentError
    }
}

public struct PrinterDoctorDiagnosis: Equatable, Sendable {
    public let condition: PrinterDoctorCondition
    public let severity: PrinterDoctorSeverity
    public let headline: String
    public let explanation: String
    public let nextAction: PrinterDoctorAction
    public let actionEnabled: Bool
    public let readOnlyQualificationNote: String?
    public let telemetryFreshness: TelemetryFreshness
    public let telemetryAgeSeconds: Int?
    public let effectiveHardware: ObservedHardware?
    public let effectiveErrorCategory: PrinterErrorCategory
}

public enum PrinterDoctor {
    public static func diagnose(_ input: PrinterDoctorInput) -> PrinterDoctorDiagnosis {
        let telemetry = TelemetryFreshness.evaluate(
            connected: input.connected,
            status: input.status,
            statusReadAt: input.statusReadAt,
            now: input.now,
            staleThresholdSeconds: input.staleThresholdSeconds
        )

        let unsupportedObserved = input.rejectedHardware
            ?? (input.connectedHardware?.qualification.isReadOnlyOnly == true ? input.connectedHardware : nil)
            ?? input.discoveredHardware.first(where: { $0.qualification.isReadOnlyOnly })

        let hasSupportedCandidate = input.discoveredHardware.contains { $0.qualification == .supported }

        let effectiveHardware: ObservedHardware?
        if input.connected {
            effectiveHardware = input.simulatedConnection
                ? .simulatedE11
                : (input.connectedHardware ?? .supportedE11)
        } else if input.useSimulator {
            effectiveHardware = .simulatedE11
        } else if let unsupportedObserved {
            effectiveHardware = unsupportedObserved
        } else if let supported = input.discoveredHardware.first(where: { $0.qualification == .supported }) {
            effectiveHardware = supported
        } else {
            effectiveHardware = nil
        }

        let readOnlyNote = unsupportedObserved?.readOnlyQualificationSummary

        func make(
            condition: PrinterDoctorCondition,
            severity: PrinterDoctorSeverity,
            headline: String,
            explanation: String,
            nextAction: PrinterDoctorAction,
            actionEnabled: Bool = true,
            errorCategory: PrinterErrorCategory? = nil
        ) -> PrinterDoctorDiagnosis {
            PrinterDoctorDiagnosis(
                condition: condition,
                severity: severity,
                headline: headline,
                explanation: explanation,
                nextAction: nextAction,
                actionEnabled: actionEnabled,
                readOnlyQualificationNote: readOnlyNote,
                telemetryFreshness: telemetry.state,
                telemetryAgeSeconds: telemetry.ageSeconds,
                effectiveHardware: effectiveHardware,
                effectiveErrorCategory: errorCategory ?? input.recentError
            )
        }

        if !input.connected {
            if input.useSimulator {
                if input.connecting {
                    return make(
                        condition: .busyLink,
                        severity: .info,
                        headline: "Connecting to simulator",
                        explanation: "Wait for the simulated E11 handshake to finish.",
                        nextAction: .connectSimulator,
                        actionEnabled: false
                    )
                }
                return make(
                    condition: .missingSupportedDevice,
                    severity: .info,
                    headline: "Simulator disconnected",
                    explanation: "Connect the built-in simulated E11 to test status, stock checks and printing without using tape.",
                    nextAction: .connectSimulator,
                    actionEnabled: !input.connecting
                )
            }

            // 1. Bluetooth permission blocked.
            if input.permission == .denied || input.permission == .restricted || input.bluetoothPower == .unauthorized
                || input.recentError == .bluetoothPermission {
                return make(
                    condition: .permission,
                    severity: .actionRequired,
                    headline: "Bluetooth permission required",
                    explanation: "Supvan Print is not allowed to use Bluetooth. Enable it in System Settings → Privacy & Security → Bluetooth, then return here.",
                    nextAction: .openBluetoothPrivacySettings,
                    errorCategory: .bluetoothPermission
                )
            }

            // 2. Bluetooth radio off / resetting / unsupported.
            if input.bluetoothPower == .poweredOff || input.recentError == .bluetoothPoweredOff {
                return make(
                    condition: .bluetoothPower,
                    severity: .actionRequired,
                    headline: "Bluetooth is turned off",
                    explanation: "Turn Bluetooth on in macOS Settings before scanning for or reconnecting to the printer.",
                    nextAction: .openBluetoothSettings,
                    errorCategory: .bluetoothPoweredOff
                )
            }
            if input.bluetoothPower == .resetting {
                return make(
                    condition: .bluetoothPower,
                    severity: .warning,
                    headline: "Bluetooth is resetting",
                    explanation: "macOS is restarting its Bluetooth service. Wait a few seconds, then scan once.",
                    nextAction: .scanForPrinters,
                    actionEnabled: !input.connecting,
                    errorCategory: .bluetoothUnavailable
                )
            }
            if input.bluetoothPower == .unsupported || input.recentError == .bluetoothUnavailable {
                return make(
                    condition: .bluetoothPower,
                    severity: .actionRequired,
                    headline: "Bluetooth LE is unavailable",
                    explanation: "This Mac does not report Bluetooth Low Energy support for the E11. Switch to the built-in simulator to test workflows offline.",
                    nextAction: .enableSimulator,
                    errorCategory: .bluetoothUnavailable
                )
            }

            // 3. Permission not yet requested.
            if input.permission == .notDetermined && !input.connecting {
                return make(
                    condition: .permission,
                    severity: .info,
                    headline: "Bluetooth permission not yet requested",
                    explanation: "Scan once to trigger the macOS Bluetooth prompt and choose Allow so Supvan Print can find your E11.",
                    nextAction: .scanForPrinters
                )
            }

            // 4. Unsupported hardware observed (explicit read-only qualification).
            if input.recentError == .unsupportedHardware || (unsupportedObserved != nil && !hasSupportedCandidate) {
                let modelLabel = unsupportedObserved?.modelName ?? "The detected printer"
                return make(
                    condition: .unsupportedHardware,
                    severity: .warning,
                    headline: "Unsupported printer detected (read-only)",
                    explanation: "\(modelLabel) is not qualified for printing in this app. Keep this device read-only and review the supported lineup before attempting a print.",
                    nextAction: .viewSupportedPrinters,
                    errorCategory: .unsupportedHardware
                )
            }

            // 5. Busy link (connecting or single-client BLE contention / link drop).
            if input.connecting {
                return make(
                    condition: .busyLink,
                    severity: .info,
                    headline: "Connecting to printer",
                    explanation: "Wait for the Bluetooth handshake to finish. Do not retry in a loop while the link is opening.",
                    nextAction: .reconnect,
                    actionEnabled: false
                )
            }
            let busyLinkErrors: Set<PrinterErrorCategory> = [
                .linkBusy, .connectionFailed, .disconnected, .noResponse, .timeout
            ]
            if busyLinkErrors.contains(input.recentError)
                || (input.recentError == .deviceNotFound && input.hasRememberedPrinter) {
                return make(
                    condition: .busyLink,
                    severity: .warning,
                    headline: "Printer link busy or unavailable",
                    explanation: "The E11 accepts one Bluetooth connection at a time. Close the Katasymbol phone app and any other Mac tool (such as e11print or supvan-mcp), then reconnect once.",
                    nextAction: .reconnect
                )
            }

            // 6. Missing supported device.
            if hasSupportedCandidate {
                return make(
                    condition: .missingSupportedDevice,
                    severity: .info,
                    headline: "Supported E11 ready to connect",
                    explanation: "A supported E11 printer was found nearby. Reconnect once to read its status and loaded roll.",
                    nextAction: .reconnect
                )
            }
            if input.recentError == .deviceNotFound || input.hasScanned {
                return make(
                    condition: .missingSupportedDevice,
                    severity: .warning,
                    headline: "No supported E11 found",
                    explanation: "No E11 answered the last scan. Check that the printer is powered on and not held by the Katasymbol phone app, then scan again.",
                    nextAction: .scanForPrinters,
                    errorCategory: input.recentError == .none ? .deviceNotFound : input.recentError
                )
            }
            if input.hasRememberedPrinter {
                return make(
                    condition: .missingSupportedDevice,
                    severity: .info,
                    headline: "Printer disconnected",
                    explanation: "Turn on your E11 and ensure no phone app holds its single Bluetooth link, then reconnect.",
                    nextAction: .reconnect
                )
            }
            return make(
                condition: .missingSupportedDevice,
                severity: .info,
                headline: "No printer connected",
                explanation: "Turn on your E11 label maker and scan to find it over Bluetooth.",
                nextAction: .scanForPrinters
            )
        }

        // Connected path below.
        let canRefresh = !input.appBusy && !input.servicingPrinter

        // Defensive check: connected hardware is not qualified for printing.
        if !input.simulatedConnection, let hw = input.connectedHardware, hw.qualification.isReadOnlyOnly {
            return make(
                condition: .unsupportedHardware,
                severity: .warning,
                headline: "Unsupported hardware (read-only)",
                explanation: "\(hw.modelName) is not qualified for printing in Supvan Print. Leave this session read-only and review the supported printers list.",
                nextAction: .viewSupportedPrinters,
                errorCategory: .unsupportedHardware
            )
        }

        // Busy link while connected (active print, servicing, or device reports busy/printing/buffer full).
        if input.appBusy {
            return make(
                condition: .busyLink,
                severity: .info,
                headline: "Printer link busy with active print",
                explanation: "A print job owns the single printer channel. Wait for it to finish before refreshing diagnostics or starting another job.",
                nextAction: .refreshStatus,
                actionEnabled: false,
                errorCategory: .linkBusy
            )
        }
        if input.servicingPrinter {
            return make(
                condition: .busyLink,
                severity: .info,
                headline: "Printer link busy servicing tape",
                explanation: "A tape recheck or feed command is in flight on the single printer channel.",
                nextAction: .refreshStatus,
                actionEnabled: false,
                errorCategory: .linkBusy
            )
        }
        if let status = input.status, status.printing || status.busy || status.bufferFull {
            return make(
                condition: .busyLink,
                severity: .warning,
                headline: "Printer reports busy",
                explanation: "The printer is still finishing work or its buffer is full. Wait until it returns to idle, then refresh status.",
                nextAction: .refreshStatus,
                actionEnabled: canRefresh,
                errorCategory: .linkBusy
            )
        }

        // Cover open.
        if input.status?.coverOpen == true {
            return make(
                condition: .cover,
                severity: .actionRequired,
                headline: "Printer cover is open",
                explanation: "Close the tape compartment cover firmly until it clicks, then recheck the loaded roll.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .coverOpen
            )
        }

        // Stock faults and preflight mismatches.
        if input.status?.noTape == true {
            return make(
                condition: .stock,
                severity: .actionRequired,
                headline: "No label tape installed",
                explanation: "Load a 15 mm tape roll with the leading edge seated, close the cover and recheck tape.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .noTape
            )
        }
        if input.status?.tapeReadError == true {
            return make(
                condition: .stock,
                severity: .actionRequired,
                headline: "Tape roll could not be read",
                explanation: "Remove and reseat the tape roll, close the cover firmly and recheck tape.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .tapeReadError
            )
        }
        if input.status?.tapeUsedUp == true {
            return make(
                condition: .stock,
                severity: .actionRequired,
                headline: "Loaded tape is used up",
                explanation: "Replace the empty roll with fresh tape, close the cover and recheck tape.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .tapeExhausted
            )
        }
        if input.tapeNeedsRecheck {
            return make(
                condition: .stock,
                severity: .warning,
                headline: "Tape recheck needed",
                explanation: "The cover opened or stock status changed since the last read. Confirm the roll is loaded and recheck tape.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .tapeRecheckNeeded
            )
        }
        if let required = input.queueRequiredTape {
            let preflight = TapePreflight(selected: input.selectedTape, detected: input.tape?.kind, needsRecheck: input.tapeNeedsRecheck)
            if preflight.problem(for: required) != nil {
                let wanted = TapePreflight.name(of: required)
                if let detected = input.tape?.kind {
                    return make(
                        condition: .stock,
                        severity: .warning,
                        headline: "Loaded stock does not match queue",
                        explanation: "Pending labels require \(wanted) tape, while the printer detected \(TapePreflight.name(of: detected)) tape. Swap the roll and recheck tape.",
                        nextAction: .recheckTape,
                        actionEnabled: canRefresh,
                        errorCategory: .tapeMismatch
                    )
                }
                return make(
                    condition: .stock,
                    severity: .warning,
                    headline: "Selected tape does not match queue",
                    explanation: "Pending labels require \(wanted) tape, while Selected tape is \(TapePreflight.name(of: input.selectedTape)). Confirm the loaded roll and switch Selected tape.",
                    nextAction: .switchSelectedTape(required),
                    actionEnabled: canRefresh,
                    errorCategory: .tapeMismatch
                )
            }
        }
        if input.status?.tapeNotRecognised == true {
            return make(
                condition: .stock,
                severity: .warning,
                headline: "Loaded tape not recognised",
                explanation: "The printer flagged the roll chip as unrecognised. Confirm the loaded stock size matches your settings and recheck tape.",
                nextAction: .recheckTape,
                actionEnabled: canRefresh,
                errorCategory: .tapeUnrecognised
            )
        }

        // Fatal low battery flag.
        if input.status?.lowBatteryFlag == true {
            return make(
                condition: .lowBattery,
                severity: .actionRequired,
                headline: "Battery too low to print",
                explanation: "The printer raised its low-battery error flag. Connect USB power to charge it, then refresh status.",
                nextAction: .refreshStatus,
                actionEnabled: canRefresh,
                errorCategory: .lowBattery
            )
        }

        // Stale or unknown telemetry.
        if telemetry.state == .unknown {
            return make(
                condition: .staleOrUnknownTelemetry,
                severity: .warning,
                headline: "Printer telemetry not yet reported",
                explanation: "The link is open, but no status frame has been recorded. Refresh status before printing.",
                nextAction: .refreshStatus,
                actionEnabled: canRefresh
            )
        }
        if telemetry.state == .stale {
            let ageText = telemetry.ageSeconds.map(TelemetryFreshness.formatAge) ?? "over 1 min"
            return make(
                condition: .staleOrUnknownTelemetry,
                severity: .warning,
                headline: "Printer telemetry is stale",
                explanation: "The last status reading is \(ageText) old. Refresh status to confirm the printer is still awake and ready.",
                nextAction: .refreshStatus,
                actionEnabled: canRefresh
            )
        }
        if input.tape == nil {
            let explanation = input.simulatedConnection
                ? "Simulated E11 status is current, with no virtual roll chip loaded. Confirm Selected tape matches your test stock or recheck tape."
                : "Printer status is current, but the roll chip was not reported. Confirm Selected tape matches the loaded roll or recheck tape."
            return make(
                condition: .staleOrUnknownTelemetry,
                severity: .info,
                headline: "Roll telemetry not reported",
                explanation: explanation,
                nextAction: .recheckTape,
                actionEnabled: canRefresh
            )
        }

        // Ready.
        var notes: [String] = []
        if input.simulatedConnection {
            notes.append("Simulated E11 is connected with fresh telemetry. Nothing prints on physical tape.")
        } else {
            notes.append("E11 is connected with fresh telemetry and verified stock.")
        }
        if let status = input.status {
            if let level = status.batteryLevel, level <= 1, !status.charging {
                notes.append("Battery is low (\(level)/4); charge soon to avoid pale prints.")
            }
            if status.headTooHot {
                notes.append("Unverified head-temperature status bit is raised; let the head cool if prints look dark.")
            }
        }
        return make(
            condition: .ready,
            severity: .ready,
            headline: input.simulatedConnection ? "Simulator ready" : "Printer ready",
            explanation: notes.joined(separator: " "),
            nextAction: .refreshStatus,
            actionEnabled: canRefresh,
            errorCategory: input.status?.headTooHot == true ? .headTooHot : input.recentError
        )
    }
}
