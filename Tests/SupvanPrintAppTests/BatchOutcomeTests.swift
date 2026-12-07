#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class BatchOutcomeTests: XCTestCase {
    private func setupBatch() async throws -> (AppModel, SimulatedPrinter, [URL]) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let printer = SimulatedPrinter()
        let model = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: directory))
        model.forceSimulator = true
        await model.connect(simulator: printer)
        let files = ["First.png", "Second.png"].map { directory.appendingPathComponent($0) }
        let dots = Bitmap(width: 80, height: 12) { x, y in x == y + 24 }
        for file in files { try PNG.encode(dots).write(to: file) }
        return (model, printer, files)
    }

    private func wait(until predicate: () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !predicate() {
            guard clock.now < deadline else { throw WaitFailure.timeout }
            try await clock.sleep(for: .milliseconds(20))
        }
    }
    private enum WaitFailure: Error { case timeout }

    private func starts(_ printer: SimulatedPrinter) -> Int {
        printer.writes.filter { $0 == Frames.command(Cmd.startPrint) }.count
    }

    func testSampleConsumesOneCopyAndWaitsForExplicitRemainder() async throws {
        let defaults = UserDefaults.standard
        let prior = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(prior, forName: UserDefaults.argumentDomain) }
        for profile in [ProtocolProfile.eSeries, .g15] {
            defaults.setVolatileDomain(prior.merging(["profile": profile.rawValue, "copies": 3,
                                                      "cutMode": "continuous"]) { _, new in new },
                                       forName: UserDefaults.argumentDomain)
            let (model, printer, files) = try await setupBatch()
            defer { model.disconnect() }
            model.addTestPattern()
            model.queue[0].skip = true
            model.add(urls: files)
            model.queue[2].copies = 1
            let first = model.queue[1]
            model.printSample(model.queue[2].id)
            XCTAssertFalse(model.busy)
            model.printSample(first.id)
            model.printSample(first.id)
            try await wait { !model.busy }
            XCTAssertEqual(starts(printer), 1)
            XCTAssertEqual(model.progress.total, 1)
            XCTAssertEqual(model.pending.map(\.displayName), ["First.png", "Second.png"])
            XCTAssertEqual(model.saved(model.queue[1]).copies, 2)
            XCTAssertEqual(model.queue[1].state, .ready)
            XCTAssertEqual(model.estimate.labels, 3)
            XCTAssertEqual(model.batchOutcome?.sampleName, first.displayName)
            XCTAssertEqual(model.lastPrinted?.name, first.displayName)
            XCTAssertNil(model.cutPrompt)
            model.printAll()
            try await wait { !model.busy }
            XCTAssertTrue(model.pending.isEmpty)
            XCTAssertEqual(model.progress.done, 3)
            XCTAssertEqual(starts(printer), profile == .eSeries ? 4 : 3)
        }
    }

    func testSampleMarksSingleCopyRowDoneAndIgnoresLaterStockMismatch() async throws {
        let (model, printer, files) = try await setupBatch()
        defer { model.disconnect() }
        model.add(urls: files)
        model.queue[0].copies = 1
        model.queue[1].requiredTape = .dieCut
        let id = model.queue[0].id
        model.printSample(id)
        try await wait { !model.busy }
        XCTAssertEqual(starts(printer), 1)
        XCTAssertEqual(model.queue[0].state, .done)
        XCTAssertNotNil(model.saved(model.queue[0]).printedPage)
        XCTAssertEqual(model.pending.map(\.displayName), ["Second.png"])
        model.printSample(id)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(starts(printer), 1)
    }

    func testUnconfirmedSampleKeepsAllRequestedCopies() async throws {
        let (model, printer, _) = try await setupBatch()
        defer { model.disconnect() }
        model.addTestPattern()
        model.queue[0].copies = 6
        let receive = printer.onReceive
        printer.onReceive = { [weak printer] reply in
            if reply.count > 7, reply[7] == Cmd.startPrint { printer?.extra[2] = 0x08 }
            receive?(reply)
        }
        model.printSample(model.queue[0].id)
        try await wait { !model.busy }
        guard case .unconfirmed = model.batchOutcome?.result else { return XCTFail("Expected unconfirmed sample") }
        XCTAssertEqual(starts(printer), 1)
        XCTAssertEqual(model.saved(model.queue[0]).copies, 6)
        XCTAssertNil(model.lastPrinted)
    }

    func testBlockedBeforeSecondStartNamesLabelAndKeepsConfirmedCount() async throws {
        let (model, printer, files) = try await setupBatch()
        defer { model.disconnect() }
        model.printImageBatch(files, cutMode: .manual)
        try await wait { model.cutPrompt != nil }
        printer.extra[2] = 0x08 // Cover open before the second job's stock check.
        model.printNextLabel(after: try XCTUnwrap(model.cutPrompt).id)
        try await wait { !model.busy }
        let outcome = try XCTUnwrap(model.batchOutcome)
        guard case .blocked(let label, let reason) = outcome.result else { return XCTFail("Expected preflight stop") }
        XCTAssertEqual(label, "Second.png")
        XCTAssertTrue(reason.contains("Cover is open"))
        XCTAssertEqual(outcome.finished, 1)
        XCTAssertEqual(outcome.total, 2)
        XCTAssertTrue(outcome.checkedEachCopy)
        XCTAssertTrue(outcome.detail?.contains("1 of 2 confirmed") == true)
        XCTAssertEqual(model.pending.map(\.displayName), ["Second.png"])
        XCTAssertEqual(starts(printer), 1)
    }

    func testErrorAfterSecondStartLeavesUnconfirmedLabelQueuedWithoutResending() async throws {
        let (model, printer, files) = try await setupBatch()
        defer { model.disconnect() }
        model.printImageBatch(files, cutMode: .timed, cutIntervalSeconds: 2)
        try await wait { model.cutPrompt != nil }
        let receive = printer.onReceive
        printer.onReceive = { [weak printer] reply in
            if reply.count > 7, reply[7] == Cmd.startPrint {
                // The printer has received START, then detects a fault.
                printer?.extra[2] = 0x08
            }
            receive?(reply)
        }
        try await wait { !model.busy }
        let outcome = try XCTUnwrap(model.batchOutcome)
        guard case .unconfirmed(let label, _) = outcome.result else { return XCTFail("Expected uncertain output") }
        XCTAssertEqual(label, "Second.png")
        XCTAssertEqual(outcome.finished, 1)
        XCTAssertEqual(outcome.total, 2)
        let interrupted = try XCTUnwrap(model.pending.first)
        XCTAssertEqual(interrupted.copyReview, CopyReview(requested: 1, confirmed: 0))
        let printsBeforeReview = starts(printer)
        model.retry(interrupted.id)
        model.printAll()
        XCTAssertEqual(starts(printer), printsBeforeReview)
        XCTAssertFalse(model.busy)
        XCTAssertTrue(outcome.detail?.contains("Check the last label and tape before retrying.") == true)
        XCTAssertEqual(model.pending.map(\.displayName), ["Second.png"])
        XCTAssertEqual(model.pending.first?.copies, 1)
        XCTAssertEqual(starts(printer), 2)
        XCTAssertNil(model.cutPrompt)
        XCTAssertTrue(model.history.isEmpty)
    }

    func testUsableCountSurvivesRelaunchAndResumesOnlyTheRemainder() async throws {
        let (model, printer, files) = try await setupBatch()
        defer { model.disconnect() }
        var saved = SavedLabel(path: files[0].path, name: "Pantry", dots: TestPattern.borderAndGrid(lengthMM: 45),
                               lengthMM: 45, copies: 5)
        saved.copyReview = CopyReview(requested: 10, confirmed: 5)
        let store = QueueStore(directory: files[0].deletingLastPathComponent())
        try store.saveQueue([saved])
        let row = try XCTUnwrap(model.restore(store.loadQueue(), asDone: true).first)
        model.reconcileCopies(row.id, usable: 11)
        XCTAssertEqual(model.queue[0].copyReview, saved.copyReview)
        model.reconcileCopies(row.id, usable: 6)
        XCTAssertEqual(model.estimate.labels, 4)
        XCTAssertEqual(starts(printer), 0)
        try store.saveQueue(model.queue.map(model.saved))
        let restored = try XCTUnwrap(store.loadQueue().first)
        XCTAssertEqual(restored.copies, 4)
        XCTAssertNil(restored.copyReview)
        XCTAssertTrue(model.history.isEmpty)
    }

    func testThreeCopyRowKeepsTwoRemainingWhenSecondCopyFailsInsideDriverChecks() async throws {
        let (model, printer, _) = try await setupBatch()
        defer { model.disconnect() }
        let defaults = UserDefaults.standard
        let prior = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(prior.merging(["cutMode": "manual"]) { _, new in new }, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(prior, forName: UserDefaults.argumentDomain) }
        model.addTestPattern()
        model.queue[0].copies = 3
        model.printAll()
        try await wait { model.cutPrompt != nil }
        let receive = printer.onReceive
        printer.onReceive = { [weak printer] reply in
            if reply.count > 7, reply[7] == Cmd.checkDevice {
                // Driver-level ready check, after app preflight but before START.
                printer?.extra[2] = 0x08
            }
            receive?(reply)
        }
        model.printNextLabel(after: try XCTUnwrap(model.cutPrompt).id)
        try await wait { !model.busy }
        let outcome = try XCTUnwrap(model.batchOutcome)
        guard case .blocked(let label, _) = outcome.result else { return XCTFail("Expected stop before START") }
        XCTAssertEqual(label, model.queue[0].displayName)
        XCTAssertEqual(outcome.finished, 1)
        XCTAssertEqual(outcome.total, 3)
        XCTAssertEqual(model.pending.first?.copies, 2)
        XCTAssertEqual(starts(printer), 1)
    }

    func testOperatorStopThenFreshBatchReplacesOutcomeAndResetsProgress() async throws {
        let (model, printer, files) = try await setupBatch()
        defer { model.disconnect() }
        model.printImageBatch(files, cutMode: .manual)
        try await wait { model.cutPrompt != nil }
        model.pause()
        try await wait { !model.busy }
        let stopped = try XCTUnwrap(model.batchOutcome)
        XCTAssertEqual(stopped.result, .stopped(before: "Second.png"))
        XCTAssertEqual(stopped.finished, 1)
        XCTAssertEqual(starts(printer), 1)

        model.printImageBatch([files[0]], cutMode: .manual)
        XCTAssertNil(model.batchOutcome)
        XCTAssertEqual(model.progress.done, 0)
        XCTAssertEqual(model.progress.total, 1)
        try await wait { !model.busy }
        let complete = try XCTUnwrap(model.batchOutcome)
        XCTAssertEqual(complete.result, .completed)
        XCTAssertEqual(complete.title, "Simulated 1 label")
        XCTAssertEqual(starts(printer), 2)
        XCTAssertEqual(model.pending.map(\.displayName), ["Second.png"])
        model.printImageBatch([], cutMode: .timed)
        XCTAssertNil(model.batchOutcome)
        XCTAssertEqual(model.progress.total, 0)
        XCTAssertEqual(starts(printer), 2)
    }
}
#endif
