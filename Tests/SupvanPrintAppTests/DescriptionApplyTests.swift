#if os(macOS)
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class DescriptionApplyTests: XCTestCase {
    @MainActor
    func testApplyAndUndoKeepOriginalDocumentAndEditableLayers() async throws {
        let model = DesignerModel()
        let original = Template(name: "Personal template", lengthMM: 48, elements: [
            .text(.init(x: 16, y: 8, w: 180, h: 36, text: "{{item}}", size: 20))
        ], tape: "continuous", sample: ["item": "Cable"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("example.json")
        model.load(original, url: url)
        model.values["item"] = "Tape"
        model.editor.select(0)
        let id = model.documentID
        let draft = try DescriptionDraft.interpreting("Framed label reading “Spare keys”")
            .template(on: original, profile: model.profile)
        XCTAssertEqual(model.template, original)
        try model.applyDescription(draft, replacing: original, document: id)
        XCTAssertEqual(model.template, draft)
        XCTAssertEqual(model.fileURL, url)
        XCTAssertEqual(model.values, ["item": "Tape"])
        model.editor.undo()
        XCTAssertEqual(model.template, original)
        XCTAssertEqual(model.editor.selection, 0)
        XCTAssertFalse(model.editor.canUndo)
        model.editor.redo()
        XCTAssertEqual(model.template, draft)
        model.load(original)
        XCTAssertThrowsError(try model.applyDescription(draft, replacing: original, document: id))
        XCTAssertEqual(model.template, original)
    }
}
#endif
