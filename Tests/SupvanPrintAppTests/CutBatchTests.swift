#if os(macOS)
import Combine
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

final class CutBatchTests: XCTestCase {
    @MainActor
    private func simulator(_ printer: SimulatedPrinter? = nil) async throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let model = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")))
        model.forceSimulator = true
        await model.connect(simulator: printer)
        XCTAssertTrue(model.connected)
        return model
    }

    @MainActor
    private func wait(for predicate: () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !predicate() {
            guard clock.now < deadline else { throw WaitFailure.timeout }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private enum WaitFailure: Error { case timeout }

    @MainActor
    private func starts(_ model: AppModel) throws -> Int {
        try String(contentsOf: model.log.url, encoding: .utf8).components(separatedBy: " TX START_PRINT(").count - 1
    }

    @MainActor
    func testIsolatedImportWaitsForEachCutAndIgnoresDuplicateAcknowledgement() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        m.addTestPattern()
        let directory = m.log.url.deletingLastPathComponent()
        let files = ["a.png", "b.png", "c.png"].map { directory.appendingPathComponent($0) }
        let dots = Bitmap(width: 80, height: 12) { x, y in x == 24 + y }
        for file in files { try PNG.encode(dots).write(to: file) }
        m.printImageBatch(files + [files[0]], cutMode: .manual)
        try await wait { m.cutPrompt != nil }
        let first = try XCTUnwrap(m.cutPrompt)
        XCTAssertEqual(first.nextName, "b.png")
        XCTAssertEqual(m.progress.done, 1)
        XCTAssertEqual(m.progress.total, 3)
        XCTAssertEqual(try starts(m), 1)
        XCTAssertEqual(m.queue[0].state, .ready)
        m.printNextLabel(after: first.id)
        m.printNextLabel(after: first.id)
        try await wait { m.cutPrompt != nil }
        let second = try XCTUnwrap(m.cutPrompt)
        XCTAssertEqual(second.nextName, "c.png")
        m.printNextLabel(after: first.id)
        XCTAssertEqual(m.cutPrompt?.id, second.id)
        XCTAssertEqual(try starts(m), 2)
        m.printNextLabel(after: second.id)
        try await wait { !m.busy }
        XCTAssertEqual(try starts(m), 3)
        XCTAssertEqual(m.pending.map(\.id), [m.queue[0].id])
        XCTAssertTrue(m.queue.dropFirst().allSatisfy { $0.image == dots && $0.state == .done })
        XCTAssertTrue(m.history.isEmpty)
    }

    @MainActor
    private func pair(in model: AppModel) throws -> [URL] {
        let directory = model.log.url.deletingLastPathComponent()
        let files = ["first.png", "second.png"].map { directory.appendingPathComponent($0) }
        let bitmap = Bitmap(width: 80, height: 12) { x, y in x == 24 + y }
        for file in files { try PNG.encode(bitmap).write(to: file) }
        return files
    }

    @MainActor
    func testScopedBatchDefaultsToTimedCutsAndStartsExactlyOnceAfterTwoSeconds() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        m.addTestPattern()
        let files = try pair(in: m)
        let clock = SuspendingClock()
        var startedAt: SuspendingClock.Instant?
        var prompts: Set<UUID> = []
        var observedSeconds: Set<Int> = []
        let observation = m.$cutPrompt.sink { prompt in
            if let prompt, let seconds = prompt.secondsRemaining {
                if startedAt == nil { startedAt = clock.now }
                prompts.insert(prompt.id)
                observedSeconds.insert(seconds)
            }
        }
        defer { observation.cancel() }

        m.printImageBatch(files, cutIntervalSeconds: 2)
        try await wait { m.cutPrompt != nil || !m.busy }
        let prompt = try XCTUnwrap(m.cutPrompt)
        XCTAssertEqual(prompt.nextName, "second.png")
        XCTAssertEqual(prompt.secondsRemaining, 2)
        XCTAssertEqual(m.progress.done, 1)
        XCTAssertEqual(try starts(m), 1)
        XCTAssertEqual(m.queue[1].state, .done)

        m.printNextLabel(after: prompt.id)
        XCTAssertEqual(m.cutPrompt?.id, prompt.id)
        try await wait { !m.busy }
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(startedAt).duration(to: clock.now), .seconds(2))
        XCTAssertEqual(prompts, [prompt.id])
        XCTAssertEqual(observedSeconds, [1, 2])
        XCTAssertEqual(try starts(m), 2)
        XCTAssertNil(m.cutPrompt)
        XCTAssertEqual(m.pending.map(\.id), [m.queue[0].id])
        let jobs = try String(contentsOf: m.log.url, encoding: .utf8).components(separatedBy: " TX START_PRINT(")
        XCTAssertTrue(jobs.dropLast().allSatisfy { $0.contains(" TX RETURN_MAT(") && $0.contains(" RX INQUIRY_STA ") })
    }

    @MainActor
    func testQueueUsesTimedPreferencesAndIncludesWaitInMeasuredEstimate() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        m.addTestPattern()
        m.queue[0].copies = 2
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        let printSpeed = 10.0
        defaults.setVolatileDomain(original.merging([
            "cutMode": CutMode.timed.rawValue, "cutIntervalSeconds": 2, "mmPerSecond": printSpeed
        ]) { _, new in new }, forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }

        let estimate = m.estimate
        XCTAssertEqual(estimate.seconds, Int((Double(estimate.tapeMM) / printSpeed).rounded(.up)) + 2)
        m.printAll()
        try await wait { m.cutPrompt != nil || !m.busy }
        XCTAssertEqual(m.cutPrompt?.secondsRemaining, 2)
        XCTAssertEqual(try starts(m), 1)
        m.pause()
        try await wait { !m.busy }
        XCTAssertEqual(m.queue[0].copies, 1)
    }

    @MainActor
    func testPausedCountdownRetainsNextLabelAndResumesOnlyOnce() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        let files = try pair(in: m)
        m.printImageBatch(files, cutIntervalSeconds: 2)
        try await wait { m.cutPrompt != nil || !m.busy }
        let prompt = try XCTUnwrap(m.cutPrompt)
        m.pauseCutCountdown(after: prompt.id)
        XCTAssertEqual(m.cutPrompt?.isCountdownPaused, true)
        XCTAssertEqual(m.cutPrompt?.nextName, "second.png")

        let clock = SuspendingClock()
        try await clock.sleep(for: .milliseconds(2200))
        XCTAssertEqual(try starts(m), 1)
        XCTAssertEqual(m.cutPrompt?.id, prompt.id)
        XCTAssertTrue(m.busy)

        let resumedAt = clock.now
        m.resumeCutCountdown(after: prompt.id)
        m.resumeCutCountdown(after: prompt.id)
        XCTAssertEqual(m.cutPrompt?.secondsRemaining, 2)
        try await wait { !m.busy }
        XCTAssertGreaterThanOrEqual(resumedAt.duration(to: clock.now), .seconds(2))
        XCTAssertEqual(try starts(m), 2)
        XCTAssertTrue(m.pending.isEmpty)
    }

    @MainActor
    func testStoppingAndDisconnectingCancelTimedAdvancement() async throws {
        for disconnect in [false, true] {
            let m = try await simulator()
            defer { m.disconnect() }
            let files = try pair(in: m)
            m.printImageBatch(files, cutIntervalSeconds: 60)
            try await wait { m.cutPrompt != nil || !m.busy }
            let prompt = try XCTUnwrap(m.cutPrompt)
            if disconnect { m.disconnect() } else { m.pause() }
            m.printNextLabel(after: prompt.id)
            try await wait { !m.busy }
            XCTAssertNil(m.cutPrompt)
            XCTAssertEqual(try starts(m), 1)
            XCTAssertEqual(m.pending.map(\.displayName), ["second.png"])
        }
    }

    @MainActor
    func testTimedCutChecksForPrinterErrorsAgainBeforeAdvancing() async throws {
        let printer = SimulatedPrinter()
        let m = try await simulator(printer)
        defer { m.disconnect() }
        let files = try pair(in: m)
        m.printImageBatch(files, cutIntervalSeconds: 2)
        try await wait { m.cutPrompt != nil || !m.busy }
        XCTAssertNotNil(m.cutPrompt)
        XCTAssertEqual(try starts(m), 1)

        printer.extra[2] = 0x08 // Cover-open status from the simulated printer.
        try await wait { !m.busy }
        XCTAssertNil(m.cutPrompt)
        XCTAssertEqual(try starts(m), 1)
        XCTAssertEqual(m.progress.done, 1)
        XCTAssertTrue(m.message?.contains("Cover is open") == true)
        XCTAssertEqual(m.pending.map(\.displayName), ["second.png"])
    }

    @MainActor
    func testPrinterReadyImportRejectsClippedInkBeforeAnySend() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        m.addTestPattern()
        let file = m.log.url.deletingLastPathComponent().appendingPathComponent("ink-at-edge.png")
        try PNG.encode(Bitmap(width: 80, height: 96) { x, y in x == 0 && y == 0 }).write(to: file)
        m.printImageBatch([file], cutMode: .manual)
        XCTAssertEqual(m.queue.count, 1)
        XCTAssertEqual(try starts(m), 0)
        XCTAssertTrue(m.message?.contains(file.lastPathComponent) == true)
    }

    @MainActor
    func testRestoredQueueKeepsCompletedRowsAndHistoryReprintIsExplicit() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        let directory = m.log.url.deletingLastPathComponent()
        let store = QueueStore(directory: directory)
        let image = Bitmap(width: 40, height: 12) { x, y in x == 12 + y }
        let finished = SavedLabel(path: "/done", name: "done", dots: image, copies: 2, done: true)
        let pending = SavedLabel(path: "/remaining", name: "remaining", dots: image, copies: 1)
        try store.saveQueue([finished, pending])
        let batch = PrintBatch(labels: [finished])
        try store.record(batch)
        let restored = AppModel(persist: true, log: m.log, store: store)
        XCTAssertEqual(restored.pending.map(\.displayName), ["remaining"])
        XCTAssertEqual(restored.queue.first?.state, .done)
        restored.reprint(batch)
        XCTAssertEqual(restored.pending.map(\.displayName), ["remaining", "done"])
        XCTAssertEqual(restored.history.map(\.id), [batch.id])
    }

    @MainActor
    func testStopBetweenCopiesLeavesOnlyUnprintedCopiesOnResume() async throws {
        let m = try await simulator()
        defer { m.disconnect() }
        m.addTestPattern()
        m.queue[0].copies = 3
        // The print preference is injected via a volatile argument domain for this test.
        let defaults = UserDefaults.standard
        let original = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(original.merging(["cutMode": "", "cutBetweenLabels": true]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(original, forName: UserDefaults.argumentDomain) }
        m.printAll()
        try await wait { m.cutPrompt != nil }
        let stale = try XCTUnwrap(m.cutPrompt)
        m.cancel()
        m.printNextLabel(after: stale.id)
        try await wait { !m.busy }
        XCTAssertEqual(m.queue[0].copies, 2)
        XCTAssertEqual(try starts(m), 1)
        let remaining = m.saved(m.queue[0])
        XCTAssertFalse(remaining.done)
        XCTAssertEqual(remaining.copies, 2)
        m.printAll()
        try await wait { m.cutPrompt != nil }
        XCTAssertEqual(m.progress.total, 2)
        XCTAssertEqual(try starts(m), 2)
        let next = try XCTUnwrap(m.cutPrompt)
        m.printNextLabel(after: next.id)
        try await wait { !m.busy }
        XCTAssertEqual(try starts(m), 3)
        XCTAssertTrue(m.saved(m.queue[0]).done)
    }

    @MainActor
    func testDisconnectReleasesCutWaitAndFailedImportDoesNotPartiallyPrint() async throws {
        let m = try await simulator()
        let directory = m.log.url.deletingLastPathComponent()
        let file = directory.appendingPathComponent("a.png")
        try PNG.encode(Bitmap(width: 80, height: 12) { x, y in x == 24 + y }).write(to: file)
        let other = directory.appendingPathComponent("b.png")
        m.printImageBatch([file, other], cutMode: .manual)
        XCTAssertTrue(m.queue.isEmpty)
        XCTAssertEqual(try starts(m), 0)
        try FileManager.default.copyItem(at: file, to: other)
        m.printImageBatch([file, other], cutMode: .manual)
        try await wait { m.cutPrompt != nil }
        let prompt = try XCTUnwrap(m.cutPrompt)
        m.disconnect()
        m.printNextLabel(after: prompt.id)
        try await wait { !m.busy }
        XCTAssertEqual(m.pending.count, 1)
        XCTAssertEqual(try starts(m), 1)
    }
}
#endif
