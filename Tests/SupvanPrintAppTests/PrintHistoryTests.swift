#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

final class PrintHistoryTests: XCTestCase {
    @MainActor
    func testNewFileHistoryRepeatsTheExactPageWithoutItsSource() async throws {
        let model = AppModel(persist: false)
        let image = Bitmap(width: 17, height: 12, data: Array(repeating: 1, count: 17 * 12))
        let item = QueueItem(url: URL(fileURLWithPath: "/missing/example.png"), image: image, warnings: [])
        let page = LabelLayout(labelLengthMM: 44, profile: .eSeries).page(for: image)
        let saved = item.historyLabel(page: page, lengthMM: 44, tape: .continuous)
        XCTAssertTrue(model.queueHistoryLabel(saved, copies: 3))
        let repeatRow = try XCTUnwrap(model.queue.first)
        XCTAssertEqual(repeatRow.requiredTape, .continuous)
        XCTAssertEqual(model.layout(for: repeatRow).labelLengthMM, 44)
        XCTAssertEqual(model.layout(for: repeatRow).page(for: repeatRow.image), page)
        XCTAssertEqual(model.copies(for: repeatRow), 3)
    }

    func testSearchFindsOlderBatchesAndKeepsDuplicateFileNamesDistinct() throws {
        let label = SavedLabel(path: "/test", name: "Sample wrap")
        let other = SavedLabel(path: "/other", name: "Drawer")
        let newest = PrintBatch(labels: [other, label, label])
        let older = (0..<29).map { _ in PrintBatch(labels: [label]) }
        let groups = HistoryGroup.matching([newest] + older, query: "  SAMPLE  ")
        XCTAssertEqual(groups.map(\.id), [newest.id] + older.map(\.id))
        XCTAssertEqual(groups[0].labels.map(\.id.position), [1, 2])
        XCTAssertEqual(Set(groups.flatMap(\.labels).map(\.id)).count, 31)
        XCTAssertTrue(HistoryGroup.matching([newest], query: "missing").isEmpty)
        XCTAssertEqual(HistoryGroup.matching([newest], query: " ").first?.labels.count, 3)
    }

    @MainActor
    func testStagingChosenQuantityPreservesOriginalAndOnlyAddsOneReadyRow() async throws {
        let app = AppModel(persist: false)
        app.addTestPattern()
        let oldRow = try XCTUnwrap(app.queue.first)
        let label = SavedLabel(path: "/missing/master.png", name: "Shelf wrap", dots: oldRow.image,
                               lengthMM: 44, requiredTape: .continuous, copies: 17, skip: true, done: true)
        let batch = PrintBatch(labels: [label, label])
        app.history = [batch]

        XCTAssertTrue(app.queueHistoryLabel(label, copies: 3))
        XCTAssertEqual(app.queue.count, 2)
        let added = try XCTUnwrap(app.queue.last)
        XCTAssertNotEqual(added.id, oldRow.id)
        XCTAssertEqual(added.image, oldRow.image)
        XCTAssertEqual(added.lengthMM, 44)
        XCTAssertEqual(added.requiredTape, .continuous)
        XCTAssertEqual(added.copies, 3)
        XCTAssertEqual(added.displayName, "Shelf wrap")
        XCTAssertEqual(added.state, .ready)
        XCTAssertFalse(added.skip)
        XCTAssertEqual(app.selection, added.id)
        XCTAssertEqual(app.history, [batch])
        XCTAssertFalse(app.busy)
        XCTAssertEqual(app.progress.total, 0)
    }

    @MainActor
    func testMissingSourcesAndUnavailableQuantitiesLeaveQueueAndSelectionAlone() async throws {
        let app = AppModel(persist: false)
        app.addTestPattern()
        let first = try XCTUnwrap(app.queue.first)
        let absent = SavedLabel(path: "/missing/\(UUID()).png", name: "Missing")
        XCTAssertFalse(app.queueHistoryLabel(absent, copies: 1))
        app.reprint(PrintBatch(labels: [absent]))
        let valid = SavedLabel(path: "/stored", name: "Stored", dots: first.image)
        XCTAssertFalse(app.queueHistoryLabel(valid, copies: 100))
        XCTAssertFalse(app.queueHistoryLabel(valid, copies: 0))
        app.busy = true
        XCTAssertFalse(app.queueHistoryLabel(valid, copies: 2))
        app.reprint(PrintBatch(labels: [valid]))
        XCTAssertEqual(app.queue.map(\.id), [first.id])
        XCTAssertEqual(app.selection, first.id)
    }

    @MainActor
    func testLegacyRepeatReloadsFileAndKeepsSavedEdits() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
        let dots = Bitmap(width: 32, height: 12) { x, y in x == y }
        try PNG.encode(dots).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let app = AppModel(persist: false)
        let edits = ImageEdits(invert: true)
        let label = SavedLabel(path: url.path, name: "Archived title", lengthMM: 20, edits: edits)
        XCTAssertTrue(app.queueHistoryLabel(label, copies: 2))
        let item = try XCTUnwrap(app.queue.first)
        XCTAssertEqual(item.displayName, label.name)
        XCTAssertEqual(item.edits, edits)
        XCTAssertEqual(item.original, dots)
        XCTAssertEqual(item.image, edits.apply(dots))
    }

    @MainActor
    func testInitialQueueSelectionFavoursPendingThenSkippedAndNeverPrinted() async throws {
        let dots = Bitmap(width: 4, height: 4) { x, y in x == y }
        let printed = SavedLabel(path: "/printed", name: "Printed", dots: dots, done: true)
        let skipped = SavedLabel(path: "/skipped", name: "Skipped", dots: dots, skip: true)
        let pending = SavedLabel(path: "/pending", name: "Pending", dots: dots)
        for (rows, expected): ([SavedLabel], String?) in [
            ([printed, skipped, pending], "Pending"), ([printed, skipped], "Skipped"), ([printed], nil)
        ] {
            let app = AppModel(persist: false)
            app.restore(rows, asDone: true)
            XCTAssertEqual(app.queue.first { $0.id == app.selection }?.displayName, expected)
        }
    }
}
#endif
