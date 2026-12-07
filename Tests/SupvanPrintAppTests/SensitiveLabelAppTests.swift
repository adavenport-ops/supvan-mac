#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

final class SensitiveLabelAppTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-app-sensitive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "supvan-sensitive-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    @MainActor
    private func wait(for predicate: () -> Bool, timeout: Duration = .seconds(8)) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: timeout)
        while !predicate() {
            guard clock.now < deadline else { XCTFail("Timed out waiting for condition"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor
    func testQuickLabelPrivatePrintProtectsRecentsQueueHistoryLogsAndDiagnostics() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let defaults = makeIsolatedDefaults()
        let printer = SimulatedPrinter()

        let model = AppModel(
            persist: true,
            log: FrameLogFile(url: logURL),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir)
        )
        model.forceSimulator = true
        await model.connect(simulator: printer)
        defer { model.disconnect() }

        let savedRecentsBefore = model.recentQuick
        let fakeSSID = "FAKE_QUICK_SSID_8kL2"
        let fakePass = "FAKE_QUICK_PASS_4mN9"
        let fakeQR = "WIFI:T:WPA;S:\(fakeSSID);P:\(fakePass);;"

        model.quickText = "Guest Wi-Fi \(fakeSSID)"
        model.quickQR = fakeQR
        model.quickSensitive = true

        let error = await model.quickPrint(model.quickText)
        XCTAssertNil(error, "Private quick print should succeed: \(error ?? "")")
        XCTAssertFalse(model.quickSensitive, "Private toggle resets after successful private print")
        XCTAssertEqual(model.recentQuick, savedRecentsBefore, "Private quick print must not enter recentQuick")
        XCTAssertNil(model.lastPrinted, "Private quick print must not set Reprint Last")
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)
        XCTAssertTrue(QueueStore(directory: dir).loadQueue().isEmpty)
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)

        // Frame log file & in-memory debug log lines must have zero payload hex and zero canaries.
        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        let dataLines = frameLog.split(separator: "\n").filter { $0.contains("TX DATA ") }
        XCTAssertFalse(dataLines.isEmpty)
        for line in dataLines {
            XCTAssertTrue(line.hasSuffix("[redacted]"), "unredacted DATA line in frame log: \(line)")
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        for line in model.logLines where line.contains("TX DATA ") {
            XCTAssertTrue(line.hasSuffix("[redacted]"), "unredacted DATA line in DebugPanel: \(line)")
        }

        // Diagnostics & SupportBundle must carry zero private text/QR.
        let bundleJSON = try model.supportBundle().prettyJSON()
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(frameLog.contains(canary))
            XCTAssertFalse(bundleJSON.contains(canary))
        }
    }

    @MainActor
    func testDesignerPrivateModeProtectsSavedTemplateValuesQueueCrashAndHistory() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let defaults = makeIsolatedDefaults()
        let printer = SimulatedPrinter()

        let model = AppModel(
            persist: true,
            log: FrameLogFile(url: logURL),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir)
        )
        model.forceSimulator = true
        await model.connect(simulator: printer)
        defer { model.disconnect() }

        let fakeSSID = "FAKE_DESIGNER_SSID_2wQ5"
        let fakePass = "FAKE_DESIGNER_PASS_7rT3"

        let templateURL = dir.appendingPathComponent("wifi-custom.json")
        let designer = DesignerModel(
            templateLibrary: PersonalTemplateLibrary(directory: dir.appendingPathComponent("Templates", isDirectory: true)),
            chooseSaveURL: { _ in templateURL }
        )
        designer.openTemplate("wifi-qr")
        designer.values["ssid"] = fakeSSID
        designer.values["password"] = fakePass
        XCTAssertNotNil(designer.sensitiveDetection)

        // Opt into Private mode.
        designer.sensitiveMode = true
        XCTAssertFalse(designer.hasUnsavedChanges, "Typing private field values must not mark template dirty")

        // Saving the template on disk must NEVER write private field values into savedValues.
        XCTAssertTrue(designer.save(asNew: true))
        let savedTemplateText = try String(contentsOf: templateURL, encoding: .utf8)
        XCTAssertFalse(savedTemplateText.contains(fakeSSID))
        XCTAssertFalse(savedTemplateText.contains(fakePass))

        // Stage into queue: in-memory row exists, redacted displayName, ZERO trace in queue.json!
        designer.addToQueue(model)
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertTrue(model.queue[0].sensitive)
        XCTAssertEqual(model.queue[0].displayName, SensitiveLabel.redactedDisplayName)
        XCTAssertTrue(QueueStore(directory: dir).loadQueue().isEmpty, "Private row must never be persisted to queue.json")

        // Simulated crash recovery: a brand-new AppModel launched on the same directory loads ZERO private rows.
        let relaunched = AppModel(
            persist: true,
            log: FrameLogFile(url: dir.appendingPathComponent("frames-relaunch.log")),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir)
        )
        XCTAssertTrue(relaunched.queue.isEmpty, "Relaunch after crash must not resurrect private queue rows")

        // Print the in-memory private queue item: completes, removes itself from queue, skips history, redacts logs.
        model.printAll()
        try await wait { !model.busy }
        XCTAssertEqual(model.batchOutcome?.result, .completed)
        XCTAssertTrue(model.queue.isEmpty, "Completed private row must not linger in Printed tab")
        XCTAssertNil(model.lastPrinted)
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)
        XCTAssertTrue(try ReminderLedgerStore(directory: dir).load().entries.isEmpty)

        // Also verify direct printPrivately(using:) from Designer.
        let directErr = await designer.printPrivately(using: model)
        XCTAssertNil(directErr)
        XCTAssertNil(model.lastPrinted)
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)

        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        for canary in [fakeSSID, fakePass] {
            XCTAssertFalse(frameLog.contains(canary))
        }
        for line in frameLog.split(separator: "\n") where line.contains("TX DATA ") {
            XCTAssertTrue(line.hasSuffix("[redacted]"))
        }
    }

    @MainActor
    func testPrivateBatchWithholdingCancellationAndReconnect() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let defaults = makeIsolatedDefaults()
        let printer = SimulatedPrinter()

        let model = AppModel(
            persist: true,
            log: FrameLogFile(url: logURL),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir)
        )
        model.forceSimulator = true

        // 1. If shared logging path cannot redact at source, private printing is withheld with zero frames sent.
        model.canRedactFramePayloads = false
        await model.connect(simulator: printer)
        let withheldErr = await model.printNow(TestPattern.borderAndGrid(lengthMM: 25), lengthMM: 25, name: "FAKE_WITHHELD_11", sensitive: true)
        XCTAssertNotNil(withheldErr)
        XCTAssertTrue((withheldErr ?? "").lowercased().contains("withheld"))
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 0)
        model.disconnect()

        // 2. Reconnect with source redaction enabled; test cancellation in manual cut mode after copy 1 of 3.
        model.canRedactFramePayloads = true
        let sim2 = SimulatedPrinter()
        await model.connect(simulator: sim2)
        defer { model.disconnect() }

        model.cutMode = .manual
        let errStage = model.stageQuickLabel("FAKE_CANCEL_SECRET_3kV9", qr: "FAKE_CANCEL_QR_5mP1", sensitive: true)
        XCTAssertNil(errStage)
        XCTAssertEqual(model.queue.count, 1)
        model.queue[0].copies = 3
        XCTAssertTrue(QueueStore(directory: dir).loadQueue().isEmpty)

        model.printAll()
        try await wait { model.cutPrompt != nil }
        XCTAssertEqual(model.progress.done, 1)
        // Cancel mid-batch after copy 1.
        model.cancel()
        try await wait { !model.busy }
        XCTAssertTrue(QueueStore(directory: dir).loadQueue().isEmpty, "Cancelled private row must not enter queue.json")
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty, "Cancelled private row must not enter history.json")
        XCTAssertNil(model.lastPrinted)

        // Verify aggregate usage recording still works cleanly for a real printer UUID without storing private text.
        let fakePrinterUUID = UUID()
        let roll = UsageRoll(kind: .continuous, tag: "01020304050607")
        model.recordUsage(printer: fakePrinterUUID, roll: roll, run: UUID(), completed: 1, lengthMM: 30)
        let usage = try PrintUsageStore(directory: dir).load()
        XCTAssertEqual(usage.confirmed(for: fakePrinterUUID), 1)
        let usageJSON = try String(contentsOf: dir.appendingPathComponent("print-usage.json"), encoding: .utf8)
        XCTAssertFalse(usageJSON.contains("FAKE_CANCEL_SECRET_3kV9"))
        XCTAssertFalse(usageJSON.contains("FAKE_CANCEL_QR_5mP1"))

        // Disconnect and reconnect again, then print a private label followed by a normal label.
        model.disconnect()
        let sim3 = SimulatedPrinter()
        await model.connect(simulator: sim3)
        model.cutMode = .continuous
        let privAfterReconnect = await model.printNow(TestPattern.borderAndGrid(lengthMM: 25), lengthMM: 25, name: "FAKE_RECONNECT_6xH4", sensitive: true)
        XCTAssertNil(privAfterReconnect)

        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        for canary in ["FAKE_WITHHELD_11", "FAKE_CANCEL_SECRET_3kV9", "FAKE_CANCEL_QR_5mP1", "FAKE_RECONNECT_6xH4"] {
            XCTAssertFalse(frameLog.contains(canary))
        }
        for line in frameLog.split(separator: "\n") where line.contains("TX DATA ") {
            XCTAssertTrue(line.hasSuffix("[redacted]"))
        }
    }

    @MainActor
    func testBridgeSensitiveTicketReusesImmutableApprovalAndExcludesHistoryAndFramePayloads() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let defaults = makeIsolatedDefaults()
        let now = Date()

        let canary = "FAKE_BRIDGE_APP_PASS_9cW7"
        let bitmap = TestPattern.borderAndGrid(lengthMM: 35)
        let ticket = try BridgeTicket.make(
            name: canary,
            lengthMM: 35,
            copies: 1,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: bitmap,
            sensitive: true
        )

        final class MockBridgeTransport: BridgeTransport, @unchecked Sendable {
            let ticket: BridgeTicket
            var claimedDigest: String?
            var receipts: [BridgeReceiptRequest] = []
            init(ticket: BridgeTicket) { self.ticket = ticket }
            func fetchJobs(now: Date) async throws -> BridgePollBatch {
                BridgePollBatch(valid: claimedDigest == nil ? [ticket] : [], rejected: [])
            }
            func claimJob(id: UUID, digest: String) async throws -> BridgeClaimOutcome {
                guard id == ticket.id, digest == ticket.digest else { return .unavailable(statusCode: 422) }
                claimedDigest = digest
                return .claimed
            }
            func postReceipt(id: UUID, receipt: BridgeReceiptRequest) async throws {
                receipts.append(receipt)
            }
            func redeemHandoff(token: String, digest: String, now: Date) async throws -> BridgeTicket {
                ticket
            }
        }

        let transport = MockBridgeTransport(ticket: ticket)
        let printer = SimulatedPrinter()
        let model = AppModel(
            persist: true,
            log: FrameLogFile(url: logURL),
            store: QueueStore(directory: dir),
            printDefaults: defaults,
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir),
            bridgeNow: { now }
        )
        model.forceSimulator = true
        await model.connect(simulator: printer)
        defer { model.disconnect() }

        model.configureBridge(transport: transport)
        await model.pollBridgeNow()
        XCTAssertEqual(model.bridgeTickets.count, 1)
        XCTAssertTrue(model.bridgeTickets[0].sensitive)
        XCTAssertEqual(model.bridgeTickets[0].name, SensitiveLabel.redactedDisplayName)

        let outcome = await model.approveAndPrintBridgeTicket(model.bridgeTickets[0])
        XCTAssertEqual(outcome, .printed(ticket: ticket, completedCopies: 1, receiptDelivered: true))
        XCTAssertEqual(transport.claimedDigest, ticket.digest)
        XCTAssertEqual(transport.receipts, [BridgeReceiptRequest(status: .simulated, completedCopies: 1)])
        XCTAssertNil(model.lastPrinted)
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)

        let journalRaw = try String(contentsOf: dir.appendingPathComponent("bridge-journal.json"), encoding: .utf8)
        XCTAssertFalse(journalRaw.contains(canary))
        XCTAssertFalse(journalRaw.contains(ticket.dots.bits))

        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(frameLog.contains(canary))
        for line in frameLog.split(separator: "\n") where line.contains("TX DATA ") {
            XCTAssertTrue(line.hasSuffix("[redacted]"))
        }
    }
}
#endif
