#if os(macOS)
import Foundation
@testable import SupvanPrintApp
import XCTest

final class QueueWorkspaceTests: XCTestCase {
    @MainActor
    func testMoveRespectsHiddenRowsAndAdvancingSelection() async throws {
        let model = AppModel(persist: false)
        for _ in 0..<5 { model.addTestPattern() }
        let ids = model.queue.map(\.id)
        model.update(ids[1]) { $0.state = .done }
        model.update(ids[3]) { $0.state = .done }
        model.update(ids[2]) { $0.skip = true }
        model.moveVisibleItems(from: [2], to: 0)
        XCTAssertEqual(model.queue.map(\.id), [ids[4], ids[1], ids[0], ids[3], ids[2]])
        XCTAssertEqual(model.visibleQueue.map(\.id), [ids[4], ids[0], ids[2]])
        model.update(ids[4]) { $0.state = .done }
        XCTAssertEqual(model.selection, ids[0])
        model.queue.removeAll { $0.id == ids[0] }
        XCTAssertEqual(model.selection, ids[2])
        model.showPrinted(true)
        XCTAssertEqual(model.visibleQueue.map(\.id), [ids[4], ids[1], ids[3]])
        XCTAssertEqual(model.selection, ids[4])
        model.queue.removeAll { $0.state == .done }
        XCTAssertNil(model.selection)
        XCTAssertEqual(model.queue.map(\.id), [ids[2]])
    }

    @MainActor
    func testReturningPreviouslySkippedPrintedRowStagesIt() async throws {
        let model = AppModel(persist: false)
        model.addTestPattern()
        let id = try XCTUnwrap(model.selection)
        model.update(id) { $0.state = .done; $0.skip = true }
        model.showPrinted(true)
        model.retry(id)
        XCTAssertFalse(model.showingPrinted)
        XCTAssertEqual(model.selection, id)
        XCTAssertEqual(model.pending.map(\.id), [id])
    }

    @MainActor
    func testImportSelectsFirstNewImageEvenWhenBrowsingPrinted() async throws {
        let model = AppModel(persist: false)
        let defaults = UserDefaults.standard
        let previousFolder = defaults.object(forKey: "lastFolder")
        defer { defaults.set(previousFolder, forKey: "lastFolder") }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/assets/test-pattern-50mm.png")
        model.addTestPattern()
        let old = try XCTUnwrap(model.selection)
        model.update(old) { $0.state = .done }
        model.showPrinted(true)
        model.add(urls: [source, source])
        XCTAssertEqual(model.queue.count, 3)
        XCTAssertFalse(model.showingPrinted)
        XCTAssertEqual(model.selection, model.queue[1].id)
        XCTAssertEqual(model.visibleQueue.count, 2)
    }
}
#endif
