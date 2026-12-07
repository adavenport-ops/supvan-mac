import SupvanLabels
import XCTest

final class LayerSizingTests: XCTestCase {
    func testResizeActsAlongVisibleAxisAndUndoesInOneStep() {
        let original = Template(name: "Drawer", lengthMM: 45, elements: [
            .text(.init(x: 8, y: 6, w: 40, h: 24, text: "Keys", size: 16, rotation: .clockwise))
        ])
        var editor = TemplateEditor(original)
        editor.select(0)
        let before = editor.bounds(at: 0)
        XCTAssertTrue(editor.resizeSelectedLayer(horizontal: true, step: 8))
        XCTAssertEqual(editor.bounds(at: 0).w, before.w + 8)
        XCTAssertEqual(editor.bounds(at: 0).h, before.h)
        editor.undo()
        XCTAssertEqual(editor.template, original)
    }

    func testBarcodeKeepsModuleWidthAndGroupIsUntouched() {
        let original = Template(name: "Keys", lengthMM: 45, elements: [
            .barcode(.init(x: 4, y: 4, h: 40, data: "12")),
            .icon(.init(x: 8, y: 8, size: 24, name: "key"))
        ])
        var editor = TemplateEditor(original)
        editor.select(0)
        XCTAssertFalse(editor.resizeSelectedLayer(horizontal: true, step: 1))
        XCTAssertEqual(editor.template, original)
        editor.select(1, toggling: true)
        XCTAssertFalse(editor.resizeSelectedLayer(horizontal: false, step: 1))
        XCTAssertEqual(editor.template, original)
    }
}
