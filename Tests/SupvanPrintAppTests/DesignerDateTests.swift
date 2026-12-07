#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

final class DesignerDateTests: XCTestCase {
    @MainActor
    func testApprovedDateSurvivesMidnightQueueReloadAndHistoryReprint() async throws {
        let day = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T07:59:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        var now = day
        let designer = DesignerModel(dateContext: { .init(instant: now, timeZone: zone) })
        designer.load(Template(name: "Expiry", lengthMM: 50, elements: []))
        designer.add("date")
        XCTAssertEqual(designer.editor.selected?.kindName, "Date")
        let approved = designer.bitmap
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = QueueStore(directory: directory)
        let log = FrameLogFile(url: directory.appendingPathComponent("frames.log"))
        let defaultsName = ThrowawayDefaults.suite("designer-date")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsName))
        defer { ThrowawayDefaults.remove(defaultsName) }
        let staging = AppModel(log: log, store: store, printDefaults: defaults)

        now = day.addingTimeInterval(120)
        designer.editor.select(nil)
        XCTAssertEqual(designer.bitmap, approved)
        designer.addToQueue(staging)
        XCTAssertEqual(staging.queue.first?.image, approved)
        let queuedID = try XCTUnwrap(staging.queue.first?.id)
        staging.update(queuedID) { $0.copies = 1 }
        designer.rerender()
        XCTAssertNotEqual(designer.bitmap, approved)

        let app = AppModel(log: log, store: store, printDefaults: defaults)
        app.forceSimulator = true
        XCTAssertEqual(app.pending.first?.image, approved)
        await app.connect()
        defer { app.disconnect() }
        app.printAll()
        try await waitForPrint(app)
        XCTAssertEqual(app.queue.first?.state, .done)
        // The simulator keeps its most recent print in memory without writing history.
        let sent = try XCTUnwrap(app.lastPrinted)
        try store.record(PrintBatch(labels: [sent]))

        let relaunched = AppModel(log: log, store: store, printDefaults: defaults)
        relaunched.forceSimulator = true
        defer { relaunched.disconnect() }
        let printed = try XCTUnwrap(relaunched.queue.first?.printedPage?.dots.bitmap)
        let expected = LabelLayout(labelLengthMM: 50, profile: app.profile).page(for: approved)
        XCTAssertEqual(printed, expected)
        let batch = try XCTUnwrap(relaunched.history.first)
        let saved = try XCTUnwrap(batch.labels.first)
        XCTAssertEqual(saved.dots?.bitmap, expected)
        XCTAssertTrue(relaunched.queueHistoryLabel(saved, copies: 1))
        XCTAssertEqual(relaunched.pending.first?.image, expected)
        await relaunched.connect()
        XCTAssertTrue(relaunched.reprintLabel(saved))
        try await waitForPrint(relaunched)
        XCTAssertEqual(relaunched.queue.last?.printedPage?.dots.bitmap, expected)
        XCTAssertEqual(relaunched.pending.count, 1)
    }

    @MainActor
    func testQueueDoesNotUsePreviewPlaceholderForAMissingField() async {
        let designer = DesignerModel()
        designer.load(Template(name: "Mixed", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 320, h: 32, text: "{{description}}", size: 24)),
        ]))
        designer.add("date")
        let app = AppModel(persist: false)
        designer.addToQueue(app)
        XCTAssertTrue(app.queue.isEmpty)
        XCTAssertEqual(designer.problems, ["Missing field: description"])
        designer.values["description"] = "Chilli"
        designer.addToQueue(app)
        XCTAssertEqual(app.queue.first?.image, designer.bitmap)
    }

    @MainActor
    private func waitForPrint(_ app: AppModel) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while app.busy {
            guard clock.now < deadline else { throw WaitError.timedOut }
            try await clock.sleep(for: .milliseconds(10))
        }
    }

    private enum WaitError: Error { case timedOut }
}
#endif
