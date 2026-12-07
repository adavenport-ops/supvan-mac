import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class PrinterDoctorTests: XCTestCase {
    private let baseTime = Date(timeIntervalSince1970: 1_796_500_000)

    private func makeStatus(
        coverOpen: Bool = false,
        noTape: Bool = false,
        tapeReadError: Bool = false,
        tapeUsedUp: Bool = false,
        lowBatteryFlag: Bool = false,
        tapeNotRecognised: Bool = false,
        headTooHot: Bool = false,
        busy: Bool = false,
        printing: Bool = false,
        bufferFull: Bool = false,
        batteryMv: Int = 4050
    ) -> PrinterStatus {
        var frame = [UInt8](repeating: 0, count: 26)
        frame[0] = 0x7E
        frame[1] = 0x5A
        frame[7] = Cmd.inquiryStatus
        var b0: UInt8 = 0
        if bufferFull { b0 |= 0x01 }
        if tapeReadError { b0 |= 0x02 }
        if tapeUsedUp { b0 |= 0x04 }
        if tapeNotRecognised { b0 |= 0x08 }
        if lowBatteryFlag { b0 |= 0x40 }
        var b1: UInt8 = 0
        if busy { b1 |= 0x04 }
        if headTooHot { b1 |= 0x08 }
        var b2: UInt8 = 0
        if coverOpen { b2 |= 0x08 }
        if printing { b2 |= 0x40 }
        let b3: UInt8 = noTape ? 0x01 : 0
        frame[14] = b0
        frame[15] = b1
        frame[16] = b2
        frame[17] = b3
        frame[24] = UInt8(batteryMv & 0xFF)
        frame[25] = UInt8((batteryMv >> 8) & 0xFF)
        return PrinterStatus.parse(frame)!
    }

    private func makeTape(
        kind: TapeKind = .continuous,
        widthMM: Int = 15,
        lengthMM: Int = 0,
        uuid: String = "DEADBEEF010203",
        materialCode: String = "AABBCCDDEEFF0011"
    ) -> TapeInfo {
        var frame = [UInt8](repeating: 0, count: 47)
        frame[0] = 0x7E
        frame[1] = 0x5A
        frame[7] = Cmd.returnMaterial
        for i in 0..<7 {
            frame[22 + i] = UInt8(uuid.dropFirst(i * 2).prefix(2), radix: 16)!
        }
        for i in 0..<8 {
            frame[29 + i] = UInt8(materialCode.dropFirst(i * 2).prefix(2), radix: 16)!
        }
        // labelId = 21930 (0x55AA)
        frame[37] = UInt8(21930 & 0xFF)
        frame[38] = UInt8((21930 >> 8) & 0xFF)
        frame[39] = kind == .dieCut ? 1 : 0
        frame[40] = UInt8(widthMM)
        frame[41] = UInt8(lengthMM)
        frame[42] = kind == .dieCut ? 3 : 0
        // remaining = 5191
        let rem = 5191
        frame[43] = UInt8(rem & 0xFF)
        frame[44] = UInt8((rem >> 8) & 0xFF)
        frame[45] = UInt8((rem >> 16) & 0xFF)
        frame[46] = UInt8((rem >> 24) & 0xFF)
        return TapeInfo.parse(frame)!
    }

    func testPermissionConditions() {
        let denied = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .denied,
            bluetoothPower: .unauthorized,
            now: baseTime
        ))
        XCTAssertEqual(denied.condition, .permission)
        XCTAssertEqual(denied.severity, .actionRequired)
        XCTAssertEqual(denied.nextAction, .openBluetoothPrivacySettings)
        XCTAssertEqual(denied.effectiveErrorCategory, .bluetoothPermission)

        let restricted = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .restricted,
            bluetoothPower: .unknown,
            now: baseTime
        ))
        XCTAssertEqual(restricted.condition, .permission)
        XCTAssertEqual(restricted.nextAction, .openBluetoothPrivacySettings)

        let notDetermined = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .notDetermined,
            bluetoothPower: .unknown,
            now: baseTime
        ))
        XCTAssertEqual(notDetermined.condition, .permission)
        XCTAssertEqual(notDetermined.nextAction, .scanForPrinters)
    }

    func testBluetoothPowerConditions() {
        let poweredOff = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOff,
            now: baseTime
        ))
        XCTAssertEqual(poweredOff.condition, .bluetoothPower)
        XCTAssertEqual(poweredOff.severity, .actionRequired)
        XCTAssertEqual(poweredOff.nextAction, .openBluetoothSettings)
        XCTAssertEqual(poweredOff.effectiveErrorCategory, .bluetoothPoweredOff)

        let resetting = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .resetting,
            now: baseTime
        ))
        XCTAssertEqual(resetting.condition, .bluetoothPower)
        XCTAssertEqual(resetting.nextAction, .scanForPrinters)

        let unsupported = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .unsupported,
            now: baseTime
        ))
        XCTAssertEqual(unsupported.condition, .bluetoothPower)
        XCTAssertEqual(unsupported.nextAction, .enableSimulator)
    }

    func testMissingSupportedDeviceConditions() {
        let freshStart = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            hasScanned: false,
            hasRememberedPrinter: false,
            now: baseTime
        ))
        XCTAssertEqual(freshStart.condition, .missingSupportedDevice)
        XCTAssertEqual(freshStart.nextAction, .scanForPrinters)

        let emptyScan = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            hasScanned: true,
            hasRememberedPrinter: false,
            now: baseTime
        ))
        XCTAssertEqual(emptyScan.condition, .missingSupportedDevice)
        XCTAssertEqual(emptyScan.severity, .warning)
        XCTAssertEqual(emptyScan.nextAction, .scanForPrinters)
        XCTAssertEqual(emptyScan.effectiveErrorCategory, .deviceNotFound)

        let remembered = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            hasRememberedPrinter: true,
            now: baseTime
        ))
        XCTAssertEqual(remembered.condition, .missingSupportedDevice)
        XCTAssertEqual(remembered.nextAction, .reconnect)

        let simDisconnected = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .denied,
            bluetoothPower: .poweredOff,
            useSimulator: true,
            connected: false,
            now: baseTime
        ))
        XCTAssertEqual(simDisconnected.condition, .missingSupportedDevice)
        XCTAssertEqual(simDisconnected.nextAction, .connectSimulator)
    }

    func testBusyLinkConditions() {
        let heldByOtherClient = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            hasRememberedPrinter: true,
            now: baseTime,
            recentError: .connectionFailed
        ))
        XCTAssertEqual(heldByOtherClient.condition, .busyLink)
        XCTAssertEqual(heldByOtherClient.nextAction, .reconnect)
        XCTAssertTrue(heldByOtherClient.actionEnabled)
        XCTAssertTrue(heldByOtherClient.explanation.contains("Katasymbol"))

        let connecting = PrinterDoctor.diagnose(PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            connecting: true,
            now: baseTime
        ))
        XCTAssertEqual(connecting.condition, .busyLink)
        XCTAssertFalse(connecting.actionEnabled)

        let printerBusy = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(busy: true),
            statusReadAt: baseTime,
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(printerBusy.condition, .busyLink)
        XCTAssertEqual(printerBusy.nextAction, .refreshStatus)
        XCTAssertTrue(printerBusy.actionEnabled)

        let appPrinting = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            appBusy: true,
            status: makeStatus(),
            statusReadAt: baseTime,
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(appPrinting.condition, .busyLink)
        XCTAssertFalse(appPrinting.actionEnabled)
    }

    func testCoverAndStockConditions() {
        let cover = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(coverOpen: true),
            statusReadAt: baseTime,
            now: baseTime
        ))
        XCTAssertEqual(cover.condition, .cover)
        XCTAssertEqual(cover.severity, .actionRequired)
        XCTAssertEqual(cover.nextAction, .recheckTape)
        XCTAssertEqual(cover.effectiveErrorCategory, .coverOpen)

        let noTape = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(noTape: true),
            statusReadAt: baseTime,
            now: baseTime
        ))
        XCTAssertEqual(noTape.condition, .stock)
        XCTAssertEqual(noTape.nextAction, .recheckTape)
        XCTAssertEqual(noTape.effectiveErrorCategory, .noTape)

        let usedUp = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(tapeUsedUp: true),
            statusReadAt: baseTime,
            now: baseTime
        ))
        XCTAssertEqual(usedUp.condition, .stock)
        XCTAssertEqual(usedUp.effectiveErrorCategory, .tapeExhausted)

        let recheck = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime,
            now: baseTime,
            tape: nil,
            tapeNeedsRecheck: true
        ))
        XCTAssertEqual(recheck.condition, .stock)
        XCTAssertEqual(recheck.nextAction, .recheckTape)
        XCTAssertEqual(recheck.effectiveErrorCategory, .tapeRecheckNeeded)

        let detectedMismatch = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime,
            now: baseTime,
            tape: makeTape(kind: .continuous),
            selectedTape: .continuous,
            queueRequiredTape: .dieCut
        ))
        XCTAssertEqual(detectedMismatch.condition, .stock)
        XCTAssertEqual(detectedMismatch.nextAction, .recheckTape)
        XCTAssertEqual(detectedMismatch.effectiveErrorCategory, .tapeMismatch)

        let selectedMismatch = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime,
            now: baseTime,
            tape: nil,
            selectedTape: .continuous,
            queueRequiredTape: .dieCut
        ))
        XCTAssertEqual(selectedMismatch.condition, .stock)
        XCTAssertEqual(selectedMismatch.nextAction, .switchSelectedTape(.dieCut))
        XCTAssertEqual(selectedMismatch.effectiveErrorCategory, .tapeMismatch)

        let unrecognised = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(tapeNotRecognised: true),
            statusReadAt: baseTime,
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(unrecognised.condition, .stock)
        XCTAssertEqual(unrecognised.effectiveErrorCategory, .tapeUnrecognised)

        let lowBattery = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(lowBatteryFlag: true, batteryMv: 3650),
            statusReadAt: baseTime,
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(lowBattery.condition, .lowBattery)
        XCTAssertEqual(lowBattery.severity, .actionRequired)
        XCTAssertEqual(lowBattery.nextAction, .refreshStatus)
        XCTAssertEqual(lowBattery.effectiveErrorCategory, .lowBattery)
    }

    func testStaleAndUnknownTelemetryAndReadyConditions() {
        let unknownStatus = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: nil,
            statusReadAt: nil,
            now: baseTime
        ))
        XCTAssertEqual(unknownStatus.condition, .staleOrUnknownTelemetry)
        XCTAssertEqual(unknownStatus.telemetryFreshness, .unknown)
        XCTAssertNil(unknownStatus.telemetryAgeSeconds)
        XCTAssertEqual(unknownStatus.nextAction, .refreshStatus)

        let staleStatus = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime.addingTimeInterval(-125),
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(staleStatus.condition, .staleOrUnknownTelemetry)
        XCTAssertEqual(staleStatus.telemetryFreshness, .stale)
        XCTAssertEqual(staleStatus.telemetryAgeSeconds, 125)
        XCTAssertEqual(staleStatus.nextAction, .refreshStatus)

        let unknownRoll = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime.addingTimeInterval(-5),
            now: baseTime,
            tape: nil
        ))
        XCTAssertEqual(unknownRoll.condition, .staleOrUnknownTelemetry)
        XCTAssertEqual(unknownRoll.telemetryFreshness, .fresh)
        XCTAssertEqual(unknownRoll.nextAction, .recheckTape)

        let ready = PrinterDoctor.diagnose(PrinterDoctorInput(
            connected: true,
            status: makeStatus(),
            statusReadAt: baseTime.addingTimeInterval(-10),
            now: baseTime,
            tape: makeTape()
        ))
        XCTAssertEqual(ready.condition, .ready)
        XCTAssertEqual(ready.severity, .ready)
        XCTAssertEqual(ready.telemetryFreshness, .fresh)
        XCTAssertEqual(ready.telemetryAgeSeconds, 10)
        XCTAssertEqual(ready.nextAction, .refreshStatus)
    }

    func testUnsupportedHardwareHasExplicitReadOnlyQualificationAndStripsSerials() throws {
        let e12 = try XCTUnwrap(ObservedHardware.fromBluetoothName("T0187E2507019999"))
        XCTAssertEqual(e12.family, .e12)
        XCTAssertEqual(e12.modelName, "E12")
        XCTAssertEqual(e12.qualification, .readOnlyUnsupported)
        XCTAssertFalse(e12.modelName.contains("9999"))

        let e16 = try XCTUnwrap(ObservedHardware.fromBluetoothName("E16-ALICE-SECRET-9876"))
        XCTAssertEqual(e16.family, .e16)
        XCTAssertEqual(e16.modelName, "E16 / T16 / A16")
        XCTAssertFalse(e16.modelName.contains("ALICE"))
        XCTAssertFalse(e16.modelName.contains("9876"))

        let input = PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            hasScanned: true,
            discoveredHardware: [e12],
            now: baseTime
        )
        let diagnosis = PrinterDoctor.diagnose(input)
        XCTAssertEqual(diagnosis.condition, .unsupportedHardware)
        XCTAssertEqual(diagnosis.nextAction, .viewSupportedPrinters)
        let note = try XCTUnwrap(diagnosis.readOnlyQualificationNote)
        XCTAssertTrue(note.contains("Read-only qualification"))
        XCTAssertTrue(note.contains("No print or feed commands are sent"))

        let bundle = SupportBundle(
            app: SupportBundle.AppBuild(version: "0.2.0", build: "42", commit: "abc1234"),
            platform: SupportBundle.Platform(os: "macOS", osVersion: "15.4.0", architecture: "arm64"),
            input: input,
            diagnosis: diagnosis,
            profile: .eSeries,
            firmwareVersion: nil
        )
        XCTAssertEqual(bundle.printer.qualification, .readOnlyUnsupported)
        XCTAssertEqual(bundle.printer.model, "E12")
        XCTAssertEqual(bundle.printer.readOnlyQualification, note)
    }

    func testSupportBundleIncludesRequiredFieldsAndEnforcesStrictPrivacyDefaults() throws {
        let tape = makeTape(kind: .dieCut, widthMM: 12, lengthMM: 40, uuid: "DEADBEEF010203", materialCode: "CAFEBABE99887766")
        let input = PrinterDoctorInput(
            permission: .allowed,
            bluetoothPower: .poweredOn,
            connected: true,
            connectedHardware: ObservedHardware.fromBluetoothName("T0138E2507019999"),
            status: makeStatus(coverOpen: true),
            statusReadAt: baseTime.addingTimeInterval(-12),
            now: baseTime,
            tape: tape,
            selectedTape: .dieCut,
            recentError: .coverOpen
        )
        // Attempt to inject paths, usernames and credentials into metadata tokens.
        let appBuild = SupportBundle.AppBuild(
            version: "/Users/alice/secret",
            build: "token=sk_live_12345",
            commit: "0ddd02c"
        )
        let bundle = SupportBundle(
            app: appBuild,
            platform: SupportBundle.Platform(os: "macOS", osVersion: "15.4.0", architecture: "arm64"),
            input: input,
            profile: .g15,
            firmwareVersion: 1,
            recentErrorHistory: [.disconnected, .coverOpen]
        )

        XCTAssertEqual(bundle.app.version, "0.1.0")
        XCTAssertEqual(bundle.app.build, "0")
        XCTAssertEqual(bundle.app.commit, "0ddd02c")
        XCTAssertEqual(bundle.platform.os, "macOS")
        XCTAssertEqual(bundle.platform.osVersion, "15.4.0")
        XCTAssertEqual(bundle.printer.model, "E11")
        XCTAssertEqual(bundle.printer.protocolProfile, "g15")
        XCTAssertEqual(bundle.telemetry.freshness, .fresh)
        XCTAssertEqual(bundle.telemetry.ageSeconds, 12)
        XCTAssertEqual(bundle.diagnostics.recentErrorCategory, .coverOpen)
        XCTAssertEqual(bundle.diagnostics.recentErrorHistory, [.disconnected, .coverOpen])

        let json = try bundle.prettyJSON()
        for forbidden in ["DEADBEEF010203", "CAFEBABE99887766", "T0138E2507019999", "21930", "alice", "/Users/", "sk_live_12345", "5191"] {
            XCTAssertFalse(json.contains(forbidden), "Bundle leaked forbidden token: \(forbidden)")
        }

        let decoded = try JSONDecoder().decode(SupportBundle.self, from: Data(json.utf8))
        XCTAssertEqual(decoded, bundle)
    }
}
