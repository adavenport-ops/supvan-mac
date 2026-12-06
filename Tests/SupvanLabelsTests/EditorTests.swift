import XCTest
@testable import SupvanLabels
import SupvanCore

final class EditorTests: XCTestCase {
    func editor() -> TemplateEditor {
        TemplateEditor(Template(name: "t", lengthMM: 40, elements: [
            .box(.init(x: 0, y: 0, w: 320, h: 96)),
            .text(.init(x: 10, y: 10, w: 100, h: 30, text: "Hi", size: 24)),
            .line(.init(x1: 10, y1: 60, x2: 200, y2: 60, thickness: 2)),
        ]))
    }

    func testHitTestPicksTopmostAndHasSlopForLines() {
        let e = editor()
        XCTAssertEqual(e.hit(x: 20, y: 20), 1, "text sits above the box")
        XCTAssertEqual(e.hit(x: 300, y: 90), 0)
        XCTAssertEqual(e.hit(x: 100, y: 58), 2, "2-dot line is hittable from 2 dots away")
        XCTAssertNil(e.hit(x: 400, y: 10))
    }

    func testDragIsOneUndoStepAndSnaps() {
        var e = editor()
        e.selection = 1
        e.snap = 8
        e.beginDrag()
        e.drag(dx: 3, dy: 1)
        e.drag(dx: 13, dy: 4)
        e.endDrag()
        XCTAssertEqual(e.template.elements[1].bounds, DotRect(x: 24, y: 16, w: 100, h: 30), "10+13=23 snaps to 24, 10+4=14 snaps to 16")
        XCTAssertTrue(e.canUndo)
        e.undo()
        XCTAssertEqual(e.template.elements[1].bounds.x, 10)
        XCTAssertFalse(e.canUndo, "the whole drag was a single step")
        e.redo()
        XCTAssertEqual(e.template.elements[1].bounds.x, 24)
    }

    func testNudgeLineMovesBothEnds() {
        var e = editor()
        e.selection = 2
        e.nudge(dx: -1, dy: 2)
        guard case .line(let l) = e.template.elements[2] else { return XCTFail() }
        XCTAssertEqual([l.x1, l.y1, l.x2, l.y2], [9, 62, 199, 62])
    }

    func testAddDuplicateDeleteReorder() {
        var e = editor()
        e.add(Template.Element.new("icon", x: 200, y: 20)!)
        XCTAssertEqual(e.selection, 3)
        e.duplicateSelection()
        XCTAssertEqual(e.template.elements.count, 5)
        XCTAssertEqual(e.template.elements[4].bounds.x, 208)
        e.reorder(up: false)
        XCTAssertEqual(e.selection, 3)
        e.deleteSelection()
        XCTAssertEqual(e.template.elements.count, 4)
        XCTAssertNil(e.selection)
        for _ in 0..<4 { e.undo() }
        XCTAssertEqual(e.template, editor().template)
    }

    func testRedoClearedByNewEditAndNoOpEditsAreFree() {
        var e = editor()
        e.selection = 1
        e.nudge(dx: 1, dy: 0)
        e.undo()
        e.nudge(dx: 0, dy: 1)
        XCTAssertFalse(e.canRedo)
        e.update(e.selected!)   // no change, no undo entry
        e.undo()
        XCTAssertFalse(e.canUndo)
    }

    func testOutOfBoundsAndDefaultsRender() throws {
        var e = editor()
        e.selection = 1
        e.nudge(dx: 300, dy: 0)
        XCTAssertEqual(e.outOfBounds, [1])
        for k in ["text", "box", "line", "barcode", "qr", "icon"] {
            let el = try XCTUnwrap(Template.Element.new(k))
            let r = try Renderer.render(Template(name: k, lengthMM: 40, elements: [el]))
            XCTAssertEqual(r.warnings, [], k)
        }
    }
}

final class QuickLabelTests: XCTestCase {
    func testShortTextGetsBigTypeAndMinimumLength() throws {
        let t = QuickLabel.template("Spices")
        let biggest = BitmapFont.bold.faces.last { $0.lineHeight <= headDots - 2 * QuickLabel.margin }!
        guard case .text(let tx) = t.elements[0] else { return XCTFail() }
        XCTAssertEqual(tx.size, biggest.pixelSize, "the largest face whose line fits 88 dots")
        let need = biggest.width(of: "Spices") + 4 * QuickLabel.margin
        XCTAssertEqual(t.lengthMM, max(20, (need + 7) / 8), "just long enough, in whole mm")
        let r = try Renderer.render(t)
        XCTAssertEqual(r.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: t.lengthMM, profile: .eSeries).warnings(for: r.bitmap), [])
    }

    func testLongTextShrinksWithinMaximum() throws {
        let t = QuickLabel.template("Cable: rack A, switch 1, port 7 to NAS-01 eth0", maxMM: 80)
        XCTAssertLessThanOrEqual(t.lengthMM, 80)
        XCTAssertEqual(try Renderer.render(t).warnings, [])
    }

    func testFixedLengthAndLinesAndIcon() throws {
        let t = QuickLabel.template("Amp\nStage left", lengthMM: 50, icon: "plug")
        XCTAssertEqual(t.lengthMM, 50)
        XCTAssertEqual(t.elements.count, 2)
        XCTAssertEqual(try Renderer.render(t).warnings, [])
        XCTAssertEqual(QuickLabel.template("x").lengthMM, 20, "minimum length")
    }
}
