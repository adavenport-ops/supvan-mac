import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class RotationTests: XCTestCase {
    private let artwork = PackedBitmap(Bitmap(width: 3, height: 2, data: [1, 1, 0, 0, 0, 1]))
    private let fields = ["text": "F7", "code": "A", "link": "https://x.test", "icon": "arrow-up-right"]

    private func template(_ elements: [Template.Element]) -> Template {
        Template(name: "Quarter turns", lengthMM: 30, elements: elements)
    }

    private var elements: [Template.Element] {
        [
            .text(.init(x: 5, y: 7, w: 57, h: 18, text: "{{text}}", size: 12, valign: .top)),
            .box(.init(x: 5, y: 7, w: 17, h: 9, thickness: 2)),
            .line(.init(x1: 5, y1: 7, x2: 16, y2: 12, thickness: 4)),
            .barcode(.init(x: 5, y: 7, h: 16, data: "{{code}}", moduleDots: 1)),
            .qr(.init(x: 5, y: 7, size: 43, data: "{{link}}")),
            .icon(.init(x: 5, y: 7, size: 25, name: "{{icon}}", invert: true)),
            .image(.init(x: 5, y: 7, bitmap: artwork)),
        ]
    }

    func testAllElementsTurnInBothDirectionsAndRemainEditableAfterReopening() throws {
        for element in elements {
            let original = template([element])
            let source = try Renderer.render(original, record: fields).bitmap
            let frame = element.bounds(record: fields)
            var editor = TemplateEditor(original)
            editor.selection = 0

            for direction in [true, false] {
                editor.rotateSelection(clockwise: direction)
                let reopened = try Template.decode(editor.template.encoded())
                XCTAssertEqual(reopened, editor.template)
                XCTAssertEqual(reopened.fields, original.fields)
                XCTAssertEqual(reopened.elements[0].withRotation(.upright), element)
                XCTAssertEqual(editor.bounds(at: 0, record: fields), DotRect(x: frame.x, y: frame.y, w: frame.h, h: frame.w))
                XCTAssertEqual(try Renderer.render(reopened, record: fields).bitmap,
                               rotate(source, frame: frame, clockwise: direction), element.kindName)
                editor.rotateSelection(clockwise: !direction)
                XCTAssertEqual(editor.template, original)
            }
            for _ in 0..<4 { editor.rotateSelection(clockwise: true) }
            XCTAssertEqual(editor.template, original)
            XCTAssertEqual(try Renderer.render(editor.template, record: fields).bitmap, source)
        }
    }

    func testAsymmetricImageUsesExactDotsAndPaperIsTransparent() throws {
        let image = Template.Element.image(.init(x: 10, y: 9, bitmap: artwork, rotation: .clockwise))
        let below = Template.Element.box(.init(x: 10, y: 10, w: 1, h: 1, fill: true))
        let label = try Renderer.render(template([below, image])).bitmap
        let expected = Bitmap(width: label.width, height: label.height) { x, y in
            (x == 11 && (y == 9 || y == 10)) || (x == 10 && (y == 10 || y == 11))
        }
        XCTAssertEqual(label, expected)
    }

    func testRotatedInvertedInkClearsLayerBelowAndLaterInkCanCoverIt() throws {
        let originals: [Template.Element] = [
            .text(.init(x: 5, y: 7, w: 57, h: 19, text: "{{text}}", size: 12, invert: true)),
            .icon(.init(x: 5, y: 7, size: 27, name: "{{icon}}", invert: true)),
        ]
        for element in originals {
            let source = try Renderer.render(template([element]), record: fields).bitmap
            let frame = element.bounds(record: fields)
            let rotatedFrame = DotRect(x: frame.x, y: frame.y, w: frame.h, h: frame.w)
            let turned = element.withRotation(.clockwise)
            let expected = rotate(source, frame: frame, clockwise: true)
            let plain = Template.Element.box(.init(x: 0, y: 0, w: 240, h: 96, fill: true))
            let composite = try Renderer.render(template([plain, turned]), record: fields).bitmap
            let compositedExpected = Bitmap(width: expected.width, height: expected.height) {
                !rotatedFrame.contains($0, $1) || expected[$0, $1]
            }
            XCTAssertEqual(composite, compositedExpected)
            let glyphDot = try XCTUnwrap(expected.data.indices.first {
                rotatedFrame.contains($0 % expected.width, $0 / expected.width) && expected.data[$0] == 0
            })
            let over = Template.Element.box(.init(x: glyphDot % expected.width, y: glyphDot / expected.width, w: 1, h: 1, fill: true))
            let withTop = try Renderer.render(template([plain, turned, over]), record: fields).bitmap
            XCTAssertTrue(withTop.data[glyphDot] != 0)
            XCTAssertEqual(withTop.data.indices.filter { withTop.data[$0] != composite.data[$0] }, [glyphDot])
        }
    }

    func testEventualClippingUsesTurnedGeometryAndKeepsHiddenArtworkDots() throws {
        let image = Template.Element.image(.init(x: 5, y: 94, bitmap: artwork))
        let original = template([image])
        XCTAssertEqual(try Renderer.render(original).warnings, [])
        let rotated = template([image.withRotation(.clockwise)])
        let rendered = try Renderer.render(rotated)
        XCTAssertEqual(rendered.warnings, ["Image 1 has ink outside the label that will be clipped"])
        XCTAssertTrue(rendered.bitmap[6, 94])
        XCTAssertTrue(rendered.bitmap[6, 95])
        // Moving a clipped object back onto the label reveals the original third ink dot.
        let moved = rotated.elements[0].offset(dx: 0, dy: -1)
        XCTAssertTrue(try Renderer.render(template([moved])).bitmap[5, 95])
    }

    func testBoundsFollowResolvedBarcodeAndItsOverflowAndWarnings() throws {
        let barcode = Template.Element.barcode(.init(x: 10, y: 4, h: 12, data: "{{code}}", moduleDots: 1))
        var editor = TemplateEditor(template([barcode]))
        editor.selection = 0
        let short = ["code": "A"], long = ["code": "ABCDEF"]
        XCTAssertEqual(editor.bounds(at: 0, record: short), DotRect(x: 10, y: 4, w: 66, h: 12))
        editor.rotateSelection(clockwise: true)
        XCTAssertEqual(editor.bounds(at: 0, record: short), DotRect(x: 10, y: 4, w: 12, h: 66))
        XCTAssertEqual(editor.bounds(at: 0, record: long), DotRect(x: 10, y: 4, w: 12, h: 121))
        XCTAssertNil(editor.hit(x: 11, y: 71, record: short))
        XCTAssertEqual(editor.hit(x: 11, y: 71, record: long), 0)
        XCTAssertEqual(editor.outOfBounds(record: short), [])
        XCTAssertEqual(editor.outOfBounds(record: long), [0])
        XCTAssertTrue(try Renderer.render(editor.template, record: long).warnings.contains { $0.contains("will not scan") })

        let centred = Template.Element.barcode(.init(x: 40, y: 4, h: 12, data: "{{code}}", moduleDots: 1, w: 60, rotation: .clockwise))
        XCTAssertEqual(centred.bounds(record: short), DotRect(x: 37, y: 4, w: 12, h: 66))
    }

    func testSelectionUndoRedoDragAndInspectorEditKeepRotation() throws {
        let element = elements[0]
        var editor = TemplateEditor(template([element]))
        editor.selection = 0
        editor.rotateSelection(clockwise: true)
        let turned = editor.template
        XCTAssertEqual(editor.hit(x: 12, y: 40, record: fields), 0)
        XCTAssertNil(editor.hit(x: 40, y: 12, record: fields))
        editor.undo()
        XCTAssertEqual(editor.selected, element)
        editor.redo()
        XCTAssertEqual(editor.template, turned)
        XCTAssertEqual(editor.selection, 0)

        guard case .text(var text) = editor.selected else { return XCTFail("Expected editable text") }
        text.text = "G2"
        text.w = 64
        editor.update(.text(text))
        XCTAssertEqual(editor.selected?.rotation, .clockwise)
        XCTAssertEqual(editor.selected?.bounds, DotRect(x: 5, y: 7, w: 18, h: 64))
        XCTAssertNotEqual(try Renderer.render(editor.template).bitmap, try Renderer.render(turned, record: fields).bitmap)

        editor.snap = 8
        editor.beginDrag(record: fields)
        editor.drag(dx: 11, dy: 9)
        editor.endDrag()
        editor.nudge(dx: 1, dy: 2)
        XCTAssertEqual(editor.selected?.bounds, DotRect(x: 17, y: 18, w: 18, h: 64))
        editor.undo()
        editor.undo()
        editor.undo()
        XCTAssertEqual(editor.template, turned)
    }

    func testMultiSelectionTurnsRigidlyAndUndoRestoresTheGroup() throws {
        let image = Template.Element.image(.init(x: 10, y: 18, bitmap: artwork, rotation: .counterclockwise))
        let text = Template.Element.text(.init(x: 11, y: 12, w: 31, h: 25, text: "{{text}}", size: 12, invert: true))
        let aside = Template.Element.box(.init(x: 80, y: 10, w: 6, h: 6, fill: true))
        let original = template([text, aside, image])
        let group = template([text, image])
        let groupDots = try Renderer.render(group, record: fields).bitmap
        let groupFrame = DotRect(x: 10, y: 12, w: 32, h: 25)
        var editor = TemplateEditor(original)
        editor.select(0)
        editor.select(2, toggling: true)
        let selection = editor.selectedIndices

        editor.rotateSelection(clockwise: true, record: fields)
        let turned = editor.template
        XCTAssertEqual(editor.bounds(at: 0, record: fields), DotRect(x: 10, y: 13, w: 25, h: 31))
        XCTAssertEqual(editor.bounds(at: 2, record: fields), DotRect(x: 26, y: 12, w: 3, h: 2))
        XCTAssertEqual(editor.selectedIndices, selection)
        XCTAssertEqual(turned.elements[1], aside)
        let rotated = rotate(groupDots, frame: groupFrame, clockwise: true)
        let expected = Bitmap(width: rotated.width, height: rotated.height) { rotated[$0, $1] || aside.bounds.contains($0, $1) }
        XCTAssertEqual(try Renderer.render(Template.decode(turned.encoded()), record: fields).bitmap, expected)
        editor.undo()
        XCTAssertEqual(editor.template, original)
        XCTAssertEqual(editor.selectedIndices, selection)
        XCTAssertFalse(editor.canUndo)
        editor.redo()
        XCTAssertEqual(editor.template, turned)
        editor.rotateSelection(clockwise: false, record: fields)
        XCTAssertEqual(editor.template, original)
        for _ in 0..<4 { editor.rotateSelection(clockwise: true, record: fields) }
        XCTAssertEqual(editor.template, original)
    }

    func testGroupRotationAndDragUseResolvedCentredBarcodeBounds() {
        let barcode = Template.Element.barcode(.init(x: 15, y: 8, h: 12, data: "{{code}}", moduleDots: 1, w: 60))
        let image = Template.Element.image(.init(x: 10, y: 22, bitmap: artwork))
        let record = ["code": "AB"]
        var editor = TemplateEditor(template([barcode, image]))
        editor.selectAll()
        editor.rotateSelection(clockwise: true, record: record)
        XCTAssertEqual(editor.bounds(at: 0, record: record), DotRect(x: 11, y: 8, w: 12, h: 77))
        XCTAssertEqual(editor.bounds(at: 1, record: record), DotRect(x: 7, y: 11, w: 2, h: 3))

        editor.snap = 8
        editor.beginDrag(record: record)
        editor.drag(dx: 4, dy: 5)
        editor.endDrag()
        XCTAssertEqual(editor.bounds(at: 0, record: record), DotRect(x: 12, y: 16, w: 12, h: 77))
        XCTAssertEqual(editor.bounds(at: 1, record: record), DotRect(x: 8, y: 19, w: 2, h: 3))
    }

    func testLegacyAndInvalidRotationFiles() throws {
        let original = template(elements)
        let json = String(decoding: try original.encoded(), as: UTF8.self)
        XCTAssertFalse(json.contains("\"rotation\""))
        XCTAssertEqual(try Template.decode(Data(json.utf8)), original)
        for degrees in [45, -90, 360] {
            let invalid = json.replacingOccurrences(of: "\"type\" : \"text\"", with: "\"type\" : \"text\", \"rotation\" : \(degrees)")
            XCTAssertNotEqual(invalid, json)
            XCTAssertThrowsError(try Template.decode(Data(invalid.utf8)))
        }
    }

    func testHugeRotatedTextAndBarcodeRasteriseIntoOnlyTheLabel() throws {
        let hugeText = Template.Element.text(.init(x: 8, y: 8, w: 1_000_000_000, h: 1_000_000_000,
                                                   text: "F", size: 12, invert: true, rotation: .clockwise))
        let text = try Renderer.render(template([hugeText])).bitmap
        XCTAssertEqual(text.data.filter { $0 != 0 }.count, (text.width - 8) * (text.height - 8))

        let hugeBarcode = Template.Element.barcode(.init(x: 8, y: 8 - 100_000_000, h: 12, data: "A",
                                                         moduleDots: 10_000_000, rotation: .clockwise))
        let barcode = try Renderer.render(template([hugeBarcode])).bitmap
        XCTAssertTrue(barcode[8, 8])
        XCTAssertTrue(barcode[19, 95])
        XCTAssertFalse(barcode[20, 8])
    }

    private func rotate(_ source: Bitmap, frame: DotRect, clockwise: Bool) -> Bitmap {
        Bitmap(width: source.width, height: source.height) { x, y in
            let dx = x - frame.x, dy = y - frame.y
            guard (0..<frame.h).contains(dx), (0..<frame.w).contains(dy) else { return false }
            if clockwise { return source[frame.x + dy, frame.y + frame.h - 1 - dx] }
            return source[frame.x + frame.w - 1 - dy, frame.y + dx]
        }
    }
}
