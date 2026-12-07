#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import SwiftUI
import XCTest

@MainActor
final class PrinterDoctorAppTests: XCTestCase {
    private func makeIsolatedModel() throws -> (model: AppModel, dir: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-doctor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let suiteName = "supvan-doctor-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: dir)
        }
        let model = AppModel(
            persist: false,
            log: FrameLogFile(url: dir.appendingPathComponent("frames.log")),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            cueOutput: SilentCueOutput(),
            reminderClient: DisabledReminderClient()
        )
        return (model, dir)
    }

    private func taggedMaterial(chip: String = "DEADBEEF010203", dieCut: Bool = false, width: Int = 15, length: Int = 0) -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: 37)
        for index in 0..<7 {
            payload[12 + index] = UInt8(chip.dropFirst(index * 2).prefix(2), radix: 16)!
        }
        payload[19] = 0xCA
        payload[20] = 0xFE
        payload[29] = dieCut ? 1 : 0
        payload[30] = UInt8(width)
        payload[31] = UInt8(length)
        payload[32] = 3
        payload[33] = 90
        return payload
    }

    func testSimulatorCoverStockStalenessAndReadOnlyRefresh() async throws {
        let (model, _) = try makeIsolatedModel()
        model.forceSimulator = true
        let sim = SimulatedPrinter(deviceName: "G15")
        sim.material = taggedMaterial()
        // Cover open flag: status byte 2 bit 0x08 -> extra[2] = 0x08.
        sim.extra = [0, 0, 0x08, 0]

        await model.connect(simulator: sim)
        defer { model.disconnect() }

        let coverDiag = model.printerDoctorDiagnosis()
        XCTAssertEqual(coverDiag.condition, .cover)
        XCTAssertEqual(coverDiag.nextAction, .recheckTape)
        XCTAssertEqual(coverDiag.effectiveErrorCategory, .coverOpen)

        // Close cover and trigger stock-empty flag (extra[3] = 0x01 -> noTape).
        sim.extra = [0, 0, 0, 0x01]
        await model.recheckTape(bluetooth: .standardInformation)
        let noTapeDiag = model.printerDoctorDiagnosis()
        XCTAssertEqual(noTapeDiag.condition, .stock)
        XCTAssertEqual(noTapeDiag.nextAction, .recheckTape)
        XCTAssertEqual(noTapeDiag.effectiveErrorCategory, .noTape)

        // Clear fault and verify ready state.
        sim.extra = [0, 0, 0, 0]
        await model.recheckTape(bluetooth: .standardInformation)
        let readyDiag = model.printerDoctorDiagnosis()
        XCTAssertEqual(readyDiag.condition, .ready)
        XCTAssertEqual(readyDiag.telemetryFreshness, .fresh)

        // Verify stale telemetry detection when clock advances past threshold.
        let future = (model.statusReadAt ?? Date()).addingTimeInterval(125)
        let staleDiag = model.printerDoctorDiagnosis(now: future)
        XCTAssertEqual(staleDiag.condition, .staleOrUnknownTelemetry)
        XCTAssertEqual(staleDiag.telemetryFreshness, .stale)
        XCTAssertEqual(staleDiag.nextAction, .refreshStatus)

        // Queue stock mismatch with untagged roll offers one-click selected tape switch.
        sim.material = nil
        await model.recheckTape(bluetooth: .standardInformation)
        model.tapeKind = .continuous
        model.add(
            designed: [(name: "Secret Vial Label", bitmap: Bitmap(width: 80, height: 96, data: [UInt8](repeating: 0, count: 80 * 96)), warnings: [], copies: 1)],
            requiredTape: .dieCut
        )
        let mismatchDiag = model.printerDoctorDiagnosis()
        XCTAssertEqual(mismatchDiag.condition, .stock)
        XCTAssertEqual(mismatchDiag.nextAction, .switchSelectedTape(.dieCut))
        XCTAssertFalse(mismatchDiag.explanation.contains("Secret Vial Label"))

        // Confirm zero print or feed commands were sent during all Doctor diagnostics.
        let commands = sim.writes.compactMap { $0.count > 7 ? $0[7] : nil }
        XCTAssertFalse(commands.contains(Cmd.startPrint))
        XCTAssertFalse(commands.contains(Cmd.paperSkip))
        XCTAssertTrue(sim.buffers.isEmpty)
    }

    func testDisconnectedPermissionPowerBusyLinkAndUnsupportedHardware() throws {
        let (model, _) = try makeIsolatedModel()

        model.bluetoothPermissionOverride = .denied
        model.bluetoothPowerOverride = .unauthorized
        XCTAssertEqual(model.printerDoctorDiagnosis().condition, .permission)
        XCTAssertEqual(model.printerDoctorDiagnosis().nextAction, .openBluetoothPrivacySettings)

        model.bluetoothPermissionOverride = .allowed
        model.bluetoothPowerOverride = .poweredOff
        XCTAssertEqual(model.printerDoctorDiagnosis().condition, .bluetoothPower)
        XCTAssertEqual(model.printerDoctorDiagnosis().nextAction, .openBluetoothSettings)

        model.bluetoothPowerOverride = .poweredOn
        model.recordDiagnosticError(BLEError.incompatibleModel("E12", .e12))
        let unsupported = model.printerDoctorDiagnosis()
        XCTAssertEqual(unsupported.condition, .unsupportedHardware)
        XCTAssertEqual(unsupported.nextAction, .viewSupportedPrinters)
        XCTAssertNotNil(unsupported.readOnlyQualificationNote)
        XCTAssertTrue(unsupported.readOnlyQualificationNote?.contains("Read-only qualification") == true)

        // Busy link recovery after BLE failure.
        model.rejectedHardware = nil
        model.recordDiagnosticError(BLEError.connectFailed("Peer removed pairing"))
        let busyLink = model.printerDoctorDiagnosis()
        XCTAssertEqual(busyLink.condition, .busyLink)
        XCTAssertEqual(busyLink.nextAction, .reconnect)
    }

    func testExportedSupportBundleExcludesSensitiveUserDeviceAndLogData() async throws {
        let (model, dir) = try makeIsolatedModel()
        model.forceSimulator = true
        let sim = SimulatedPrinter(deviceName: "T0138E2507019999")
        sim.material = taggedMaterial(chip: "DEADBEEF010203", dieCut: false, width: 15, length: 0)
        await model.connect(simulator: sim)
        defer { model.disconnect() }

        // Populate sensitive queue items, designer field values, file paths, printer IDs, raw messages and log lines.
        model.designer.values["ssid"] = "SECRET_CORP_WIFI"
        model.designer.values["password"] = "SUPER_SECRET_PASS_98765"
        let secretImageURL = URL(fileURLWithPath: "/Users/alice.confidential/Documents/private-artwork.png")
        model.queue.append(QueueItem(
            url: secretImageURL,
            image: Bitmap(width: 64, height: 96, data: [UInt8](repeating: 1, count: 64 * 96)),
            warnings: [],
            designed: true,
            batchName: "TOP_SECRET_LABEL_TITLE"
        ))
        model.lastPrinterID = "12345678-AAAA-BBBB-CCCC-1234567890AB"
        model.message = "Bearer sk_live_secret_token /Users/alice.confidential/file.png"
        model.logLines.append("TX RAW_SECRET_FRAME_7E5A")
        model.recordDiagnosticError(BLEError.connectFailed("secret_credential_leak /Users/alice.confidential"))

        let exportURL = dir.appendingPathComponent(SupportBundle.defaultFilename)
        try model.exportSupportBundle(to: exportURL)

        let rawText = try String(contentsOf: exportURL, encoding: .utf8)
        let decoded = try JSONDecoder().decode(SupportBundle.self, from: Data(rawText.utf8))
        XCTAssertEqual(decoded.schemaVersion, SupportBundle.currentSchemaVersion)
        XCTAssertEqual(decoded.printer.model, "Simulated E11")
        XCTAssertEqual(decoded.printer.protocolProfile, "e-series")
        XCTAssertEqual(decoded.telemetry.freshness, .fresh)
        XCTAssertEqual(decoded.diagnostics.recentErrorCategory, .connectionFailed)

        let forbidden = [
            "SECRET_CORP_WIFI",
            "SUPER_SECRET_PASS_98765",
            "TOP_SECRET_LABEL_TITLE",
            "alice.confidential",
            "private-artwork.png",
            "DEADBEEF010203",
            "CAFE",
            "T0138E2507019999",
            "12345678-AAAA-BBBB-CCCC-1234567890AB",
            "sk_live_secret_token",
            "RAW_SECRET_FRAME_7E5A",
            "secret_credential_leak",
            NSUserName(),
            NSHomeDirectory(),
        ]
        for token in forbidden where !token.isEmpty {
            XCTAssertFalse(rawText.contains(token), "Exported support bundle leaked forbidden string: \(token)")
        }
    }

    func testVisualSnapshotsRenderPrinterDoctorInLightAndDarkAppearances() async throws {
        let (model, dir) = try makeIsolatedModel()
        model.bluetoothPermissionOverride = .allowed
        model.bluetoothPowerOverride = .poweredOn
        model.hasScannedForPrinters = true
        model.rejectedHardware = ObservedHardware.unsupported(model: "E12", family: .e12)
        model.recordDiagnosticErrorCategory(.unsupportedHardware)

        let lightURL = dir.appendingPathComponent("printer-doctor-light.png")
        let darkURL = dir.appendingPathComponent("printer-doctor-dark.png")
        let view = PrinterDoctorView(showSupportedPrinters: .constant(false), initiallyExpandSupportBundle: true)
            .padding(20)
            .environmentObject(model)

        let lightOK = await Snapshots.render(view, size: CGSize(width: 720, height: 590), dark: false, to: lightURL)
        let darkOK = await Snapshots.render(view, size: CGSize(width: 720, height: 590), dark: true, to: darkURL)
        XCTAssertTrue(lightOK)
        XCTAssertTrue(darkOK)

        let lightData = try Data(contentsOf: lightURL)
        let darkData = try Data(contentsOf: darkURL)
        let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(lightData.prefix(8), pngSignature)
        XCTAssertEqual(darkData.prefix(8), pngSignature)
        XCTAssertGreaterThan(lightData.count, 5_000)
        XCTAssertGreaterThan(darkData.count, 5_000)
        XCTAssertNotEqual(lightData, darkData)
    }
}
#endif
