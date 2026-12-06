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

    func testSelectionTogglesReplacesAndClearsWithoutHistory() {
        var e = editor()
        e.select(0)
        e.select(2, toggling: true)
        XCTAssertEqual(Array(e.selectedIndices), [0, 2])
        XCTAssertNil(e.selected)
        XCTAssertNil(e.selection)

        e.select(0, toggling: true)
        XCTAssertEqual(e.selection, 2)
        XCTAssertEqual(e.selected, e.template.elements[2])
        e.select(1)
        XCTAssertEqual(Array(e.selectedIndices), [1])
        e.selectAll()
        XCTAssertEqual(Array(e.selectedIndices), [0, 1, 2])
        e.select(nil)
        XCTAssertTrue(e.selectedIndices.isEmpty)
        XCTAssertFalse(e.canUndo)
    }

    func testGroupDragAndNudgePreservePlacementAndHistory() {
        var template = editor().template
        template.elements[2] = template.elements[2].offset(dx: -3, dy: 0)
        var e = TemplateEditor(template)
        e.select(1)
        e.select(2, toggling: true)
        e.snap = 8

        e.beginDrag()
        e.drag(dx: 3, dy: 1)
        e.drag(dx: 13, dy: 4)
        e.endDrag()
        let moved = [
            template.elements[0],
            template.elements[1].offset(dx: 17, dy: 6),
            template.elements[2].offset(dx: 17, dy: 6),
        ]
        XCTAssertEqual(e.template.elements, moved)

        e.select(0)
        e.undo()
        XCTAssertEqual(e.template, template)
        XCTAssertEqual(Array(e.selectedIndices), [1, 2])
        XCTAssertFalse(e.canUndo)
        e.redo()
        XCTAssertEqual(e.template.elements, moved)
        XCTAssertEqual(Array(e.selectedIndices), [1, 2])

        e.nudge(dx: 1, dy: -8)
        XCTAssertEqual(e.template.elements, [moved[0], moved[1].offset(dx: 1, dy: -8), moved[2].offset(dx: 1, dy: -8)])
        e.undo()
        XCTAssertEqual(e.template.elements, moved)
        XCTAssertEqual(Array(e.selectedIndices), [1, 2])
    }

    func testGroupDuplicateAndDeleteKeepDrawingOrder() {
        var e = editor()
        let original = e.template.elements
        e.select(2)
        e.select(0, toggling: true)
        e.duplicateSelection()
        let copies = [original[0], original[2]].map { $0.offset(dx: 8, dy: 8) }
        XCTAssertEqual(e.template.elements, original + copies)
        XCTAssertEqual(Array(e.selectedIndices), [3, 4])
        e.undo()
        XCTAssertEqual(e.template.elements, original)
        XCTAssertEqual(Array(e.selectedIndices), [0, 2])
        e.redo()
        XCTAssertEqual(e.template.elements, original + copies)
        XCTAssertEqual(Array(e.selectedIndices), [3, 4])
        e.undo()

        e.deleteSelection()
        XCTAssertEqual(e.template.elements, [original[1]])
        XCTAssertTrue(e.selectedIndices.isEmpty)
        e.undo()
        XCTAssertEqual(e.template.elements, original)
        XCTAssertEqual(Array(e.selectedIndices), [0, 2])
        e.redo()
        XCTAssertEqual(e.template.elements, [original[1]])
        XCTAssertTrue(e.selectedIndices.isEmpty)
    }

    func testGroupReorderMovesSelectedLayersPastNeighbours() throws {
        var template = editor().template
        template.elements.append(try XCTUnwrap(Template.Element.new("icon")))
        template.elements.append(try XCTUnwrap(Template.Element.new("qr")))
        let original = template.elements
        var e = TemplateEditor(template)
        e.select(0)
        e.select(1, toggling: true)
        e.select(3, toggling: true)

        e.reorder(up: true)
        XCTAssertEqual(e.template.elements, [2, 0, 1, 4, 3].map { original[$0] })
        XCTAssertEqual(Array(e.selectedIndices), [1, 2, 4])
        e.reorder(up: true)
        XCTAssertEqual(e.template.elements, [2, 4, 0, 1, 3].map { original[$0] })
        XCTAssertEqual(Array(e.selectedIndices), [2, 3, 4])
        e.reorder(up: true)
        e.undo()
        XCTAssertEqual(e.template.elements, [2, 0, 1, 4, 3].map { original[$0] })
        XCTAssertEqual(Array(e.selectedIndices), [1, 2, 4])
        e.redo()
        XCTAssertEqual(Array(e.selectedIndices), [2, 3, 4])
        e.reorder(up: false)
        XCTAssertEqual(e.template.elements, [2, 0, 1, 3, 4].map { original[$0] })
        XCTAssertEqual(Array(e.selectedIndices), [1, 2, 3])
    }

    func testBulkAddUpdatesMetadataInOneStepAndSelectsNewLayers() {
        var e = editor()
        let original = e.template
        let layers = [original.elements[2], original.elements[0]]
        e.select(1)
        e.add(layers) { $0.sample = ["place": "Garage"] }
        XCTAssertEqual(e.template.elements, original.elements + layers)
        XCTAssertEqual(e.template.sample, ["place": "Garage"])
        XCTAssertEqual(Array(e.selectedIndices), [3, 4])
        e.undo()
        XCTAssertEqual(e.template, original)
        XCTAssertEqual(e.selection, 1)
        XCTAssertFalse(e.canUndo)
        e.add([]) { $0.sample = ["place": "Kitchen"] }
        XCTAssertEqual(e.template, original)
        XCTAssertTrue(e.canRedo)
        e.redo()
        XCTAssertEqual(e.template.elements, original.elements + layers)
        XCTAssertEqual(e.template.sample, ["place": "Garage"])
        XCTAssertEqual(Array(e.selectedIndices), [3, 4])
    }

    func testAlignmentUsesRotatedFramesAndKeepsUndoAndLayerOrder() throws {
        let box = Template.Element.box(.init(x: 5, y: 8, w: 11, h: 4, fill: true, rotation: .clockwise))
        let untouched = Template.Element.line(.init(x1: 0, y1: 0, x2: 2, y2: 2))
        let text = Template.Element.text(.init(x: 21, y: 32, w: 9, h: 16, text: "A", size: 12))
        let original = Template(name: "Alignment", lengthMM: 50, elements: [box, untouched, text])
        // Visible selection bounds are x: 5..<30, y: 8..<48.
        let positions: [(TemplateEditor.LayerAlignment, [Int], [Int])] = [
            (.left, [5, 8], [5, 32]), (.right, [26, 8], [21, 32]),
            (.horizontalCentre, [15, 8], [13, 32]), (.top, [5, 8], [21, 8]),
            (.bottom, [5, 37], [21, 32]), (.verticalCentre, [5, 22], [21, 20]),
        ]
        for (alignment, first, last) in positions {
            var editor = TemplateEditor(original)
            editor.select(0)
            editor.select(2, toggling: true)
            editor.alignSelection(alignment)
            let a = editor.bounds(at: 0), b = editor.bounds(at: 2)
            XCTAssertEqual([a.x, a.y], first, alignment.rawValue)
            XCTAssertEqual([b.x, b.y], last, alignment.rawValue)
            XCTAssertEqual(editor.template.elements[1], untouched)
            XCTAssertEqual(editor.template.elements[0].rotation, .clockwise)
            XCTAssertEqual(Array(editor.selectedIndices), [0, 2])
            let aligned = editor.template
            editor.undo()
            XCTAssertEqual(editor.template, original)
            XCTAssertFalse(editor.canUndo)
            editor.redo()
            XCTAssertEqual(editor.template, aligned)
        }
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
