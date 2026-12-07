#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import UserNotifications
import XCTest

/// Records what would have been played. Nothing here makes a sound.
@MainActor
final class RecordingCueOutput: PrintCueOutput {
    private(set) var played: [PrintCue] = []
    private(set) var stops = 0
    func play(_ cue: PrintCue) { played.append(cue) }
    func stop() { stops += 1 }
}

/// In-memory stand-in for the notification centre, keyed by identifier like the real one.
final class MockReminderClient: ReminderNotificationClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _pending: [String: ExpiryReminder] = [:]
    private var _scheduleCalls = 0
    private var _cancelled: [String] = []

    var pending: [String: ExpiryReminder] { lock.withLock { _pending } }
    var scheduleCalls: Int { lock.withLock { _scheduleCalls } }
    var cancelled: [String] { lock.withLock { _cancelled } }

    func requestAuthorization() async -> Bool { true }
    func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws {
        lock.withLock { _scheduleCalls += 1; _pending[reminder.id] = reminder }
    }
    func cancel(ids: [String]) async { lock.withLock { _cancelled += ids; for id in ids { _pending[id] = nil } } }
}

/// Every test in this file uses a temporary store, isolated defaults, a mock notification client
/// and the simulated printer. None reaches the notification centre, speech, Bluetooth or real defaults.
@MainActor
final class StockCuesReminderTests: XCTestCase {
    private let chipA = "AABBCCDDEEFF12"
    private let chipB = "11223344556677"

    private struct Rig {
        let directory: URL
        let defaults: UserDefaults
        let store: QueueStore
        let cues: RecordingCueOutput
        let client: MockReminderClient
    }

    private func rig() throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = ThrowawayDefaults.suite("stock-cues")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            ThrowawayDefaults.remove(name)
            try? FileManager.default.removeItem(at: directory)
        }
        return Rig(directory: directory, defaults: defaults, store: QueueStore(directory: directory),
                   cues: RecordingCueOutput(), client: MockReminderClient())
    }

    private func model(_ rig: Rig, persist: Bool = false) -> AppModel {
        let model = AppModel(persist: persist, log: FrameLogFile(url: rig.directory.appendingPathComponent("frames.log")),
                             store: rig.store, printDefaults: rig.defaults, cueOutput: rig.cues, reminderClient: rig.client)
        model.forceSimulator = true
        return model
    }

    /// A READ_MATERIAL payload: chip ID, kind, width and label length.
    private func material(chip: String, dieCut: Bool = false, width: Int = 12, length: Int = 0) -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: 37)
        for index in 0..<7 { payload[12 + index] = UInt8(chip.dropFirst(index * 2).prefix(2), radix: 16)! }
        payload[19] = 0xAA
        payload[27] = 0x2C; payload[28] = 0x61
        payload[29] = dieCut ? 1 : 0
        payload[30] = UInt8(width)
        payload[31] = UInt8(length)
        payload[32] = 3
        return payload
    }

    private func connect(_ model: AppModel, chip: String?, dieCut: Bool = false, width: Int = 12, length: Int = 0) async -> SimulatedPrinter {
        let printer = SimulatedPrinter()
        if let chip { printer.material = material(chip: chip, dieCut: dieCut, width: width, length: length) }
        await model.connect(simulator: printer)
        return printer
    }

    private func wait(_ predicate: @MainActor () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !predicate() {
            guard clock.now < deadline else { throw WaitFailure.timeout }
            try await clock.sleep(for: .milliseconds(20))
        }
    }

    private enum WaitFailure: Error { case timeout }

    // MARK: Stock presets

    func testPresetFollowsItsRollAndEverythingElseStaysManual() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        _ = await connect(app, chip: chipA)
        XCTAssertEqual(app.detectedStock?.tag, chipA)
        XCTAssertNil(app.stockPresetNotice, "No presets yet, nothing to announce")

        app.proofSubstrate = .clearOnLight
        app.density = 8
        XCTAssertTrue(app.saveStockPreset(named: " 12 mm Clear Cable ", thisRoll: true))
        let preset = try XCTUnwrap(app.stockPresets.presets.first)
        XCTAssertEqual(preset.name, "12 mm Clear Cable")
        XCTAssertEqual(preset.rollTag, chipA)
        XCTAssertEqual(preset.substrate, .clearOnLight)
        app.proofSubstrate = .yellowTape
        XCTAssertNil(app.activeStockPreset)
        XCTAssertTrue(app.applyStockPreset(preset.id))
        XCTAssertEqual(app.proofSubstrate, .clearOnLight)
        XCTAssertEqual(app.activeStockPreset, preset)

        // A manual change leaves the preset behind instead of silently overriding the operator.
        app.density = 6
        XCTAssertNil(app.activeStockPreset)
        await app.recheckTape()
        XCTAssertEqual(app.density, 6, "Rechecking the same roll does not undo a manual choice")

        // Same roll back in: exact match, applied.
        app.disconnect()
        _ = await connect(app, chip: chipA)
        XCTAssertEqual(app.density, 8)
        XCTAssertEqual(app.activeStockPreset?.id, preset.id)
        XCTAssertEqual(app.stockPresetNotice, "Matched “12 mm Clear Cable” for this roll. Density 8.")

        // A different roll of the same size is not this preset: manual fallback.
        app.disconnect()
        app.density = 4
        _ = await connect(app, chip: chipB)
        XCTAssertEqual(app.density, 4)
        XCTAssertNil(app.activeStockPreset)
        XCTAssertEqual(app.stockPresetNotice, "No saved preset matches this roll. Settings are manual.")
        XCTAssertEqual(app.stockPresetMatch, .none)

        // An untagged roll is never guessed at either.
        app.disconnect()
        _ = await connect(app, chip: nil)
        XCTAssertNil(app.detectedStock)
        XCTAssertEqual(app.density, 4)
    }

    func testSizePresetMatchesAnyRollOfThatSizeAndTheChoiceCanBeMadeByHand() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        _ = await connect(app, chip: chipA, dieCut: true, width: 12, length: 40)
        app.density = 6
        XCTAssertTrue(app.saveStockPreset(named: "40x12 die-cut", thisRoll: false))
        XCTAssertNil(app.stockPresets.presets[0].rollTag)
        app.density = 9
        XCTAssertTrue(app.saveStockPreset(named: "Manual dark", thisRoll: false), "Saved from a connected roll, so also matches its size")
        // The second preset claims the same size, so the roll is now ambiguous and stays manual.
        app.disconnect()
        app.density = 3
        _ = await connect(app, chip: chipB, dieCut: true, width: 12, length: 40)
        XCTAssertEqual(app.density, 3)
        XCTAssertEqual(app.stockPresetNotice, "More than one preset matches this roll. Choose one, or keep the manual settings.")
        // One click from the menu or settings resolves it.
        XCTAssertTrue(app.applyStockPreset(app.stockPresets.presets[0].id))
        XCTAssertEqual(app.density, 6)
        XCTAssertEqual(app.activeStockPreset?.name, "40x12 die-cut")
        app.deleteStockPreset(app.stockPresets.presets[1].id)
        XCTAssertEqual(app.stockPresets.presets.count, 1)
        XCTAssertEqual(app.stockPresetMatch, .exact(app.stockPresets.presets[0]))
    }

    func testPresetNeverHidesATapeMismatchAndPrintsWithItsDensity() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        let printer = await connect(app, chip: chipA)
        app.density = 8
        XCTAssertTrue(app.saveStockPreset(named: "Clear", thisRoll: true))
        app.density = 3
        XCTAssertTrue(app.applyStockPreset(app.stockPresets.presets[0].id))
        XCTAssertEqual(app.density, 8)
        XCTAssertEqual(app.detectedStock?.kind, .continuous)

        // The usual requirement check still blocks a die-cut row on this continuous roll.
        app.add(designed: [(name: "Needs die-cut", bitmap: Bitmap(width: 80, height: 12) { x, y in x == y }, warnings: [], copies: 1)],
                requiredTape: .dieCut)
        XCTAssertNotNil(app.queueStockProblem)
        app.printAll()
        XCTAssertEqual(app.batchOutcome?.title, "Stopped before “Needs die-cut”")
        XCTAssertTrue(printer.buffers.isEmpty)

        // A matching row prints at the preset's density (E-series: byte 12 of the first buffer).
        app.dismissBatchOutcome()
        app.queue.removeAll()
        app.addTestPattern()
        app.printAll()
        try await wait { !app.busy }
        XCTAssertEqual(app.batchOutcome?.result, .completed)
        XCTAssertEqual(printer.buffers.first?[12], 8)
    }

    func testAppliedPresetCannotCrossStockKindsWhileTheRollIsKnown() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        _ = await connect(app, chip: chipA)
        XCTAssertTrue(app.saveStockPreset(named: "Continuous", thisRoll: false))
        // Hand-built die-cut preset in the saved book, as a previous session could have written.
        let dir = StockPreset(name: "Die-cut", kind: .dieCut, density: 11, widthMM: 12, lengthMM: 40)
        try app.stockPresets.save(dir)
        app.density = 5
        XCTAssertFalse(app.applyStockPreset(dir.id))
        XCTAssertEqual(app.density, 5)
        XCTAssertEqual(app.stockPresetNotice, "“Die-cut” is for die-cut tape, but the printer detected continuous tape.")
    }

    func testPresetsPersistWithTheStoreAndUseTheCurrentProfileRange() async throws {
        let rig = try rig()
        let app = model(rig, persist: true)
        _ = await connect(app, chip: chipA)
        app.density = 15
        XCTAssertTrue(app.saveStockPreset(named: "Dark", thisRoll: true))
        app.disconnect()

        let relaunched = model(rig, persist: true)
        defer { relaunched.disconnect() }
        XCTAssertEqual(relaunched.stockPresets.presets.map(\.name), ["Dark"])
        relaunched.profile = .g15 // 1...7
        _ = await connect(relaunched, chip: chipA)
        XCTAssertEqual(relaunched.density, 7, "Clamped, not rejected")
        XCTAssertEqual(try StockPresetStore(directory: rig.directory).load().presets.first?.density, 15, "The saved value is unchanged")
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.directory.appendingPathComponent("print-usage.json").path),
                       "Presets do not create or touch the usage ledger")
    }

    // MARK: Sound cues

    private func files(in app: AppModel, count: Int) throws -> [URL] {
        let bitmap = Bitmap(width: 80, height: 12) { x, y in x == 24 + y }
        return try (0..<count).map { index in
            let url = app.log.url.deletingLastPathComponent().appendingPathComponent("label-\(index).png")
            try PNG.encode(bitmap).write(to: url)
            return url
        }
    }

    func testCuesAreOffByDefaultAndSilentWhenOff() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        XCTAssertEqual(app.cueMode, .off)
        _ = await connect(app, chip: nil)
        app.printImageBatch(try files(in: app, count: 2), cutMode: .manual)
        try await wait { app.cutPrompt != nil }
        app.printNextLabel(after: try XCTUnwrap(app.cutPrompt?.id))
        try await wait { !app.busy }
        XCTAssertTrue(rig.cues.played.isEmpty)
    }

    func testChimeAfterEachConfirmedLabelAndSpokenCutPromptsAndCompletion() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        app.cueMode = .spoken
        _ = await connect(app, chip: nil)
        app.printImageBatch(try files(in: app, count: 3), cutMode: .manual)
        try await wait { app.cutPrompt != nil }
        XCTAssertEqual(rig.cues.played, [PrintCue(sound: .chime, speech: "Printed 1 of 3. Cut now.")])
        app.printNextLabel(after: try XCTUnwrap(app.cutPrompt?.id))
        try await wait { rig.cues.played.count == 2 && app.cutPrompt != nil }
        XCTAssertEqual(rig.cues.played[1].speech, "Printed 2 of 3. Cut now.")
        app.printNextLabel(after: try XCTUnwrap(app.cutPrompt?.id))
        try await wait { !app.busy }
        XCTAssertEqual(rig.cues.played.last, PrintCue(sound: .chime, speech: "Batch complete. 3 labels. Cut the last label."))
        XCTAssertEqual(rig.cues.played.count, 3)
    }

    func testChimeModeSpeaksNothingAndTimedCutsAnnounceTheWait() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        app.cueMode = .chime
        _ = await connect(app, chip: nil)
        app.printImageBatch(try files(in: app, count: 2), cutMode: .timed, cutIntervalSeconds: 1)
        try await wait { !app.busy }
        XCTAssertEqual(rig.cues.played.map(\.sound), [.chime, .chime])
        XCTAssertTrue(rig.cues.played.allSatisfy { $0.speech == nil })
    }

    func testPausingOrEndingTheBatchStopsSpeechAndSilencesEverythingAfter() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        app.cueMode = .spoken
        _ = await connect(app, chip: nil)
        app.printImageBatch(try files(in: app, count: 4), cutMode: .timed, cutIntervalSeconds: 30)
        try await wait { app.cutPrompt != nil }
        XCTAssertEqual(rig.cues.played.count, 1)
        let stopsBefore = rig.cues.stops
        app.pause()
        XCTAssertGreaterThan(rig.cues.stops, stopsBefore, "Speech in progress is cut off at once")
        try await wait { !app.busy }
        XCTAssertEqual(rig.cues.played.count, 1, "No stopped-batch, completion or fault cue follows a cancellation")
        guard case .stopped = app.batchOutcome?.result else { return XCTFail("\(String(describing: app.batchOutcome))") }

        // Switching cues off mid-batch also silences it.
        app.dismissBatchOutcome()
        app.printImageBatch(try files(in: app, count: 3), cutMode: .manual)
        try await wait { app.cutPrompt != nil }
        XCTAssertEqual(rig.cues.played.count, 2)
        app.cueMode = .off
        app.printNextLabel(after: try XCTUnwrap(app.cutPrompt?.id))
        try await wait { app.cutPrompt != nil }
        app.pause()
        try await wait { !app.busy }
        XCTAssertEqual(rig.cues.played.count, 2)
    }

    func testFaultsAreSpokenButACancelledPrintIsNot() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        app.cueMode = .spoken
        let printer = await connect(app, chip: nil)
        let receive = printer.onReceive
        printer.onReceive = { [weak printer] reply in
            if reply.count > 7, reply[7] == Cmd.startPrint,
               printer?.writes.filter({ $0 == Frames.command(Cmd.startPrint) }).count == 2 {
                printer?.extra[2] = 0x08 // Cover opened after the second START.
            }
            receive?(reply)
        }
        app.printImageBatch(try files(in: app, count: 3), cutMode: .continuous)
        try await wait { !app.busy }
        guard case .unconfirmed = app.batchOutcome?.result else { return XCTFail("\(String(describing: app.batchOutcome))") }
        let fault = try XCTUnwrap(rig.cues.played.last)
        XCTAssertEqual(fault.sound, .alert)
        XCTAssertTrue(fault.speech?.hasPrefix("Printer fault. ") == true, fault.speech ?? "none")
        let count = rig.cues.played.count

        // Cancel during a batch: no fault is announced for the operator's own stop.
        app.cueMode = .spoken
        app.dismissBatchOutcome()
        printer.extra[2] = 0 // Cover closed again.
        printer.printing = false
        app.printImageBatch(try files(in: app, count: 3), cutMode: .manual)
        try await wait { app.cutPrompt != nil }
        app.cancel()
        try await wait { !app.busy }
        XCTAssertEqual(rig.cues.played.count, count + 1, "Only the chime for the label printed before the cancel")
    }

    func testTapeMismatchBeforeAnythingPrintsIsAFaultCue() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        app.cueMode = .chime
        _ = await connect(app, chip: chipA)
        app.add(designed: [(name: "Die-cut only", bitmap: Bitmap(width: 80, height: 12) { x, y in x == y }, warnings: [], copies: 1)],
                requiredTape: .dieCut)
        app.printAll()
        XCTAssertEqual(rig.cues.played.map(\.sound), [.alert])
    }

    // MARK: Expiry reminders

    private func futureDay(_ days: Int) throws -> String {
        let calendar = Calendar(identifier: .gregorian)
        let date = try XCTUnwrap(calendar.date(byAdding: .day, value: days, to: Date()))
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    private func queueSoup(_ app: AppModel, expiry: String, lead: Int = 2) {
        app.add(designed: [(name: "Tomato soup", bitmap: Bitmap(width: 80, height: 12) { x, y in x == 24 + y }, warnings: [], copies: 1)],
                reminders: [ExpiryReminderRequest(title: "Tomato soup", expiry: expiry, daysBefore: lead)])
    }

    func testReminderIsScheduledOnceAfterTheConfirmedPrintAndReprintsAddNoSecond() async throws {
        let rig = try rig()
        let app = model(rig, persist: true)
        app.remindersIncludeSimulator = true
        defer { app.disconnect() }
        _ = await connect(app, chip: nil)
        let expiry = try futureDay(10)
        queueSoup(app, expiry: expiry)
        XCTAssertEqual(rig.client.scheduleCalls, 0, "Queueing a label schedules nothing")
        app.printAll()
        try await wait { !app.busy }
        await app.reminderWork?.value
        let id = ExpiryReminder.identifier(title: "Tomato soup", expiry: expiry)
        XCTAssertEqual(rig.client.pending.keys.sorted(), [id])
        XCTAssertEqual(rig.client.pending[id]?.body, "Tomato soup expires in 2 days")
        XCTAssertEqual(app.reminderLedger.scheduled.map(\.id), [id])
        XCTAssertTrue(app.reminderNotice?.hasPrefix("Reminder set for ") == true, app.reminderNotice ?? "none")

        // Reprint twice from the printed row: same date, no new reminder.
        for _ in 0..<2 {
            let printed = try XCTUnwrap(app.queue.first { $0.state == .done })
            app.reprintPrintedItem(printed)
            try await wait { !app.busy }
            await app.reminderWork?.value
        }
        XCTAssertEqual(rig.client.scheduleCalls, 1)
        XCTAssertEqual(rig.client.pending.count, 1)
        XCTAssertEqual(app.queue.filter { $0.reminder != nil }.count, 3, "The reprinted rows keep the same request")

        // Cancelling sticks across a further reprint.
        app.cancelReminder(id: id)
        await app.reminderWork?.value
        XCTAssertTrue(rig.client.pending.isEmpty)
        XCTAssertTrue(app.reminderLedger.scheduled.isEmpty)
        app.reprintPrintedItem(try XCTUnwrap(app.queue.first { $0.state == .done }))
        try await wait { !app.busy }
        await app.reminderWork?.value
        XCTAssertEqual(rig.client.scheduleCalls, 1)
        XCTAssertTrue(rig.client.pending.isEmpty)

        // Restoring it is an explicit action and changes the one notification, not a second one.
        app.setReminderLead(id: id, daysBefore: 4)
        await app.reminderWork?.value
        XCTAssertEqual(rig.client.pending.count, 1)
        XCTAssertEqual(rig.client.pending[id]?.daysBefore, 4)
        XCTAssertEqual(app.reminderLedger.scheduled.first?.daysBefore, 4)

        // A relaunch reads the same record and the saved queue keeps the request.
        let relaunched = model(rig, persist: true)
        XCTAssertEqual(relaunched.reminderLedger.scheduled.map(\.id), [id])
        XCTAssertEqual(relaunched.queue.compactMap(\.reminder).first?.expiry, expiry)
    }

    func testSimulatorPrintsAndQuickLabelsScheduleNothingByDefault() async throws {
        let rig = try rig()
        let app = model(rig, persist: true)
        defer { app.disconnect() }
        _ = await connect(app, chip: nil)
        queueSoup(app, expiry: try futureDay(10))
        app.printAll()
        try await wait { !app.busy }
        await app.reminderWork?.value
        XCTAssertEqual(rig.client.scheduleCalls, 0)
        XCTAssertTrue(app.reminderLedger.entries.isEmpty)
        let error = await app.printNow(Bitmap(width: 30, height: 12) { x, y in x == y }, lengthMM: 12)
        XCTAssertNil(error)
        XCTAssertEqual(rig.client.scheduleCalls, 0)
    }

    func testRemindersAreNeverUsedWithoutPersistenceAndNeverReachTheSystemUnderTest() async throws {
        let rig = try rig()
        let app = model(rig, persist: false)
        app.remindersIncludeSimulator = true
        defer { app.disconnect() }
        _ = await connect(app, chip: nil)
        queueSoup(app, expiry: try futureDay(10))
        app.printAll()
        try await wait { !app.busy }
        await app.reminderWork?.value
        XCTAssertEqual(rig.client.scheduleCalls, 0)
        // A model built the default way in a test host gets inert services, not the real ones.
        let defaulted = AppModel(persist: true, log: FrameLogFile(url: rig.directory.appendingPathComponent("default.log")),
                                 store: rig.store, printDefaults: rig.defaults)
        XCTAssertTrue(defaulted.reminderClient is DisabledReminderClient)
        XCTAssertTrue(defaulted.cueOutput is SilentCueOutput)
        XCTAssertTrue(RuntimeEnvironment.isTesting)
    }

    func testPastDueReminderReportsAndSchedulesNothing() async throws {
        let rig = try rig()
        let app = model(rig, persist: true)
        app.remindersIncludeSimulator = true
        defer { app.disconnect() }
        _ = await connect(app, chip: nil)
        queueSoup(app, expiry: try futureDay(1), lead: 5)
        app.printAll()
        try await wait { !app.busy }
        await app.reminderWork?.value
        XCTAssertEqual(rig.client.scheduleCalls, 0)
        XCTAssertTrue(app.reminderNotice?.hasPrefix("No reminder set: ") == true, app.reminderNotice ?? "none")
    }

    func testDesignerDateLayerOptsInAndQueuesTheReminderWithTheApprovedDate() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T18:00:00Z"))
        let designer = DesignerModel(dateContext: { .init(instant: instant, timeZone: zone) })
        designer.load(Template(name: "Freezer", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 4, w: 320, h: 28, text: "Tomato soup", size: 24)),
            .text(.init(x: 8, y: 36, w: 320, h: 28, text: "", size: 24,
                        dateField: LabelDateField(daysOffset: 14, remindDaysBefore: 2))),
        ]))
        let app = AppModel(persist: false)
        designer.addToQueue(app)
        XCTAssertEqual(app.queue.first?.reminder, ExpiryReminderRequest(title: "Tomato soup", expiry: "2026-12-20", daysBefore: 2))
        // Opt-out is the default for a plain Date layer.
        designer.load(Template(name: "Plain", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 4, w: 320, h: 28, text: "", size: 24, dateField: LabelDateField(daysOffset: 14))),
        ]))
        designer.addToQueue(app)
        XCTAssertNil(app.queue.last?.reminder)
    }

    func testNotificationRequestCarriesTheDeterministicIdentifierCalendarTriggerAndHistoryTarget() throws {
        let plan = try ExpiryReminder.plan(.init(title: "Tomato soup", expiry: "2026-12-20", daysBefore: 2),
                                           now: try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T18:00:00Z")),
                                           timeZone: try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
        let target = ReminderHistoryTarget(batch: UUID(), position: 3)
        let request = SystemReminderClient.request(for: plan.reminder, history: target)
        XCTAssertEqual(request.identifier, plan.reminder.id)
        XCTAssertEqual(request.content.body, "Tomato soup expires in 2 days")
        let trigger = try XCTUnwrap(request.trigger as? UNCalendarNotificationTrigger)
        XCTAssertFalse(trigger.repeats)
        XCTAssertEqual(trigger.dateComponents, DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 0))
        XCTAssertEqual(SystemReminderClient.target(from: request.content.userInfo), target)
        XCTAssertNil(SystemReminderClient.request(for: plan.reminder, history: nil).content.userInfo[SystemReminderClient.historyBatchKey])
        XCTAssertNil(SystemReminderClient.target(from: ["historyBatch": "nope", "historyPosition": 1]))
    }

    func testOpeningAReminderSelectsItsHistoryRowOrJustShowsHistory() throws {
        let rig = try rig()
        let app = model(rig, persist: true)
        let label = SavedLabel(path: "/x", name: "Soup", dots: Bitmap(width: 8, height: 8) { x, y in x == y }, done: true)
        let batch = PrintBatch(labels: [label, label])
        try rig.store.record(batch)
        app.openHistory(ReminderHistoryTarget(batch: batch.id, position: 1))
        XCTAssertEqual(app.workspacePage, .history)
        XCTAssertEqual(app.historyFocus, HistoryLabel.ID(batch: batch.id, position: 1))
        app.historyFocus = nil
        app.openHistory(ReminderHistoryTarget(batch: UUID(), position: 0))
        XCTAssertNil(app.historyFocus, "A batch trimmed from history still opens the History page")
        var browser = HistoryBrowserState()
        browser.query = "filter"
        browser.focus(HistoryLabel.ID(batch: batch.id, position: 1))
        XCTAssertEqual(browser.query, "")
        XCTAssertEqual(browser.selection, HistoryLabel.ID(batch: batch.id, position: 1))
    }
}
#endif
