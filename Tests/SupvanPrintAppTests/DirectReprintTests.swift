#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class DirectReprintTests: XCTestCase {
    private func workspace() throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: directory))
        model.forceSimulator = true
        return model
    }

    private func wait(until predicate: () -> Bool) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while !predicate() {
            guard clock.now < deadline else { throw WaitError.timedOut }
            try await clock.sleep(for: .milliseconds(20))
        }
    }
    private enum WaitError: Error { case timedOut }

    private func starts(_ model: AppModel) throws -> Int {
        try String(contentsOf: model.log.url, encoding: .utf8).components(separatedBy: " TX START_PRINT(").count - 1
    }

    func testLastFromDiskThenQuickPrintEachSendOnlyOneExplicitCopy() async throws {
        let app = try workspace()
        let dots = Bitmap(width: 160, height: 96) { x, y in x == y + 24 }
        let old = SavedLabel(path: "/old", name: "Shelf marker", dots: dots, lengthMM: 20,
                             requiredTape: .continuous, copies: 9, done: true)
        try app.store.record(PrintBatch(labels: [SavedLabel(path: "/first", name: "First"), old]))
        let relaunched = AppModel(log: app.log, store: app.store)
        relaunched.forceSimulator = true
        defer { relaunched.disconnect() }
        relaunched.addTestPattern()
        let pendingID = try XCTUnwrap(relaunched.pending.first?.id)
        XCTAssertEqual(relaunched.lastPrinted?.name, old.name)
        XCTAssertFalse(relaunched.busy)
        relaunched.reprintLast() // Explicitly connects to the simulator, as the menu bar does.
        relaunched.reprintLast() // A second click while connecting must not schedule another copy.
        try await wait { !relaunched.busy && relaunched.queue.count == 2 }
        XCTAssertEqual(try starts(relaunched), 1)
        XCTAssertEqual(relaunched.pending.map(\.id), [pendingID])
        XCTAssertEqual(relaunched.queue.last?.image, dots)
        XCTAssertEqual(relaunched.queue.last?.copies, 1)

        let quick = Bitmap(width: 30, height: 12) { x, y in x == y }
        let result = await relaunched.printNow(quick, lengthMM: 12, name: "Spare cable")
        XCTAssertNil(result)
        XCTAssertEqual(relaunched.lastPrinted?.name, "Spare cable")
        XCTAssertEqual(relaunched.history.first?.labels.last?.name, old.name)
        relaunched.reprintLast()
        try await wait { !relaunched.busy }
        XCTAssertEqual(relaunched.pending.map(\.id), [pendingID])
        XCTAssertEqual(relaunched.queue.last?.image, LabelLayout(labelLengthMM: 12, profile: .eSeries).page(for: quick))
        XCTAssertEqual(relaunched.queue.last?.displayName, "Spare cable")
        XCTAssertEqual(try starts(relaunched), 3)
    }

    func testExternalBatchSupersedesSessionAndReprintsOnlyOneSavedPage() async throws {
        let app = try workspace()
        defer { app.disconnect() }
        let dots = TestPattern.borderAndGrid(lengthMM: 45)
        let error = await app.printNow(dots, lengthMM: 45, name: "Previous")
        XCTAssertNil(error)
        app.addTestPattern()
        let waiting = app.pending.map(\.id)
        let label = SavedLabel(path: "/mcp/example/1", name: "Pantry", dots: dots, lengthMM: 45,
                               requiredTape: .continuous, copies: 6, done: true)
        var batch = PrintBatch(labels: [label])
        batch.source = "MCP"
        try QueueStore(directory: app.store.directory).record(batch)
        app.refreshHistory()
        XCTAssertEqual(app.lastPrinted, label)
        XCTAssertEqual(HistoryGroup.matching(app.history, query: "mcp").first?.labels.first?.saved, label)
        app.reprintLast()
        try await wait { !app.busy }
        XCTAssertEqual(try starts(app), 2)
        XCTAssertEqual(app.queue.last?.copies, 1)
        XCTAssertEqual(app.queue.last?.image, dots)
        XCTAssertEqual(app.pending.map(\.id), waiting)
    }

    func testPrintedRowRetainsSentPageAfterSourceRemovalAndRelaunch() async throws {
        let app = try workspace()
        let file = app.log.url.deletingLastPathComponent().appendingPathComponent("marker.png")
        let dots = Bitmap(width: 120, height: 16) { x, y in x == 40 + y }
        try PNG.encode(dots).write(to: file)
        await app.connect()
        defer { app.disconnect() }
        app.add(urls: [file])
        let id = try XCTUnwrap(app.queue.first?.id)
        app.update(id) { $0.lengthMM = 24; $0.copies = 1 }
        app.printAll()
        try await wait { !app.busy }
        XCTAssertEqual(try starts(app), 1)
        try FileManager.default.removeItem(at: file)

        let restored = AppModel(log: app.log, store: app.store)
        restored.forceSimulator = true
        await restored.connect()
        defer { restored.disconnect() }
        let original = try XCTUnwrap(restored.queue.first)
        XCTAssertEqual(original.state, .done)
        restored.addTestPattern()
        let other = try XCTUnwrap(restored.pending.first?.id)
        restored.selection = original.id
        restored.reprintPrintedItem(original)
        try await wait { !restored.busy }
        XCTAssertEqual(try starts(restored), 2)
        XCTAssertEqual(restored.pending.map(\.id), [other])
        XCTAssertTrue(restored.showingPrinted)
        XCTAssertEqual(restored.selection, original.id)
        XCTAssertEqual(restored.queue.last?.lengthMM, 24)
        XCTAssertEqual(restored.queue.last?.image, LabelLayout(labelLengthMM: 24, profile: .eSeries).page(for: dots))
    }

    func testLegacyCroppedReprintWaitsForApprovalThenSendsOnlyTheSelectedLabel() async throws {
        let app = try workspace()
        await app.connect()
        defer { app.disconnect() }
        app.addTestPattern()
        let pending = try XCTUnwrap(app.queue.first)
        let file = app.log.url.deletingLastPathComponent().appendingPathComponent("wide.png")
        let wide = Bitmap(width: 300, height: 16) { x, y in x == y + 30 }
        try PNG.encode(wide).write(to: file)
        let old = SavedLabel(path: file.path, name: "Wide source", lengthMM: 20)
        XCTAssertTrue(app.reprintLabel(old))
        let review = try XCTUnwrap(app.croppedReprint)
        XCTAssertFalse(app.busy)
        XCTAssertEqual(app.selection, review.id)
        XCTAssertEqual(try starts(app), 0)
        app.confirmCroppedReprint(review.id)
        try await wait { !app.busy }
        XCTAssertEqual(try starts(app), 1)
        XCTAssertEqual(app.pending.map(\.id), [pending.id])
    }

    func testHistoryCopiesObeyCutsAndRefuseWrongTapeOrMissingLegacySource() async throws {
        let app = try workspace()
        await app.connect()
        let mode = app.cutMode
        let interval = app.cutIntervalSeconds
        defer { app.cutMode = mode; app.cutIntervalSeconds = interval; app.disconnect() }
        app.cutMode = .timed
        app.cutIntervalSeconds = 2
        app.addTestPattern()
        let other = try XCTUnwrap(app.queue.first)
        var label = SavedLabel(path: "/missing", name: "Selected label", dots: other.image, lengthMM: 50,
                               requiredTape: .dieCut)
        XCTAssertFalse(app.reprintLabel(label))
        XCTAssertEqual(app.queue.count, 1)
        let missing = SavedLabel(path: "/missing/\(UUID()).png", name: "Old file")
        XCTAssertFalse(app.reprintLabel(missing))
        XCTAssertTrue(app.message?.contains("could not be opened") == true)
        XCTAssertEqual(try starts(app), 0)

        label.requiredTape = .continuous
        XCTAssertTrue(app.reprintLabel(label, copies: 2))
        try await wait { app.cutPrompt != nil || !app.busy }
        XCTAssertEqual(try starts(app), 1)
        XCTAssertEqual(app.cutPrompt?.timedInterval, 2)
        try await wait { !app.busy }
        XCTAssertEqual(try starts(app), 2)
        XCTAssertEqual(app.pending.map(\.id), [other.id])
        XCTAssertEqual(app.queue.last?.state, .done)
    }
}
#endif
