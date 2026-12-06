#if os(macOS)
import Foundation
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

@MainActor
final class WorkspaceNavigationTests: XCTestCase {
    func testNavigatingAndReopeningWorkspaceKeepTheDesignerDocument() async throws {
        let model = AppModel(persist: false)
        let designer = model.designer
        let original = Template(name: "Inventory", lengthMM: 44, elements: [
            .text(.init(x: 8, y: 8, w: 160, h: 32, text: "{{part}}", size: 24))
        ])
        designer.load(original)
        designer.values["part"] = "Power supply"
        designer.editor.select(0)
        designer.editor.nudge(dx: 2, dy: 0)
        let id = designer.documentID
        model.showWorkspace(.history)
        let firstRequest = try XCTUnwrap(model.windowRequest)
        model.showWorkspace(.history)
        XCTAssertNotEqual(model.windowRequest, firstRequest)
        XCTAssertEqual(model.windowRequest?.scene, .workspace)
        model.showWorkspace(.queue)
        model.showWorkspace(.designer)
        XCTAssertTrue(model.designer === designer)
        XCTAssertEqual(model.designer.documentID, id)
        XCTAssertEqual(designer.values["part"], "Power supply")
        XCTAssertEqual(designer.editor.selection, 0)
        XCTAssertTrue(designer.hasUnsavedChanges)
        designer.editor.undo()
        XCTAssertEqual(designer.template, original)
        XCTAssertEqual(designer.values["part"], "Power supply")
    }

    func testDescribeOpensOnCurrentDraftAndWaitsForExplicitApplication() async throws {
        let model = AppModel(persist: false)
        model.designer.editor.setTemplate { $0.name = "Current work" }
        let original = model.designer.template
        let id = model.designer.documentID
        model.workspacePage = .history
        model.describeLabel()
        XCTAssertEqual(model.workspacePage, .designer)
        XCTAssertEqual(model.windowRequest?.scene, .workspace)
        let first = try XCTUnwrap(model.designer.draftRequest)
        XCTAssertEqual(first.original, original)
        XCTAssertEqual(first.id, id)
        model.describeLabel()
        XCTAssertEqual(model.designer.draftRequest?.id, first.id)
        model.designer.draftRequest = nil
        XCTAssertEqual(model.designer.template, original)
        XCTAssertTrue(model.designer.hasUnsavedChanges)
        XCTAssertTrue(model.queue.isEmpty)
    }

    func testTemplateLinksAndFinderOpenInTheSharedDesigner() async throws {
        let model = AppModel(persist: false)
        model.handle(.designer(template: "wifi-qr"))
        XCTAssertEqual(model.workspacePage, .designer)
        model.openPendingTemplate()
        XCTAssertEqual(model.designer.template, try XCTUnwrap(StarterTemplates.named("wifi-qr")))
        XCTAssertNil(model.pendingTemplate)

        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let template = Template(name: "Parts bin", lengthMM: 44, elements: [])
        try template.encoded().write(to: file)
        model.workspacePage = .queue
        model.open([file])
        XCTAssertEqual(model.windowRequest?.scene, .workspace)
        XCTAssertEqual(model.workspacePage, .designer)
        model.openPendingTemplate()
        XCTAssertEqual(model.designer.template, template)
        XCTAssertEqual(model.designer.fileURL, file)
        model.handle(.setup)
        XCTAssertEqual(model.windowRequest?.scene, .setup)
        XCTAssertEqual(model.designer.template, template)
    }

    func testReenteringHistoryKeepsRepeatTargetAndCopiesUntilSelectionChanges() throws {
        let labels = ["Wrap A", "Wrap B", "Tag"].map { SavedLabel(path: "/\($0)", name: $0) }
        let batch = PrintBatch(labels: labels)
        var browser = HistoryBrowserState()
        browser.query = "Wrap"
        let matches = HistoryGroup.matching([batch], query: browser.query).flatMap(\.labels).map(\.id)
        XCTAssertEqual(matches.count, 2)
        browser.reconcileSelection(with: matches)
        browser.selection = matches[1]
        browser.copies = 3

        // The history List reappears after a trip through Queue or Designer.
        browser.reconcileSelection(with: matches)
        XCTAssertEqual(browser.selection, matches[1])
        XCTAssertEqual(browser.copies, 3)
        browser.selection = matches[1]
        XCTAssertEqual(browser.copies, 3)

        browser.selection = matches[0]
        XCTAssertEqual(browser.copies, 1)
        browser.copies = 5
        browser.query = "Wrap B"
        let newer = HistoryGroup.matching([batch], query: browser.query).flatMap(\.labels).map(\.id)
        browser.reconcileSelection(with: newer)
        XCTAssertEqual(browser.selection, matches[1])
        XCTAssertEqual(browser.copies, 1)
        browser.reconcileSelection(with: [])
        XCTAssertNil(browser.selection)
    }

    func testAddToQueueReturnsToReviewWithoutResettingDraft() async throws {
        let model = AppModel(persist: false)
        model.workspacePage = .designer
        let designer = model.designer
        let id = designer.documentID
        designer.addToQueue(model)
        XCTAssertEqual(model.workspacePage, .queue)
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertEqual(model.selection, model.queue.first?.id)
        XCTAssertEqual(designer.documentID, id)
        XCTAssertFalse(model.busy)
    }
}
#endif
