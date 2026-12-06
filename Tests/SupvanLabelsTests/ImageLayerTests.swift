import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class ImageLayerTests: XCTestCase {
    private let artwork = PackedBitmap(Bitmap(width: 3, height: 2, data: [1, 0, 0, 0, 0, 1]))

    func testImageRoundTripsWithTextAndQRAtNativeSize() throws {
        let elements: [Template.Element] = [
            .text(.init(x: 24, y: 8, w: 70, h: 32, text: "{{name}}", size: 16)),
            .qr(.init(x: 120, y: 8, size: 60, data: "{{id}}")),
            .image(.init(x: 8, y: 8, bitmap: artwork)),
        ]
        let template = Template(name: "Asset", lengthMM: 40, elements: elements)
        let reopened = try Template.decode(template.encoded())
        XCTAssertEqual(reopened, template)
        XCTAssertEqual(reopened.fields, ["name", "id"])

        let record = ["name": "Example", "id": "A-1"]
        var withoutImage = reopened
        withoutImage.elements.removeLast()
        let plain = try Renderer.render(withoutImage, record: record).bitmap
        let rendered = try Renderer.render(reopened, record: record).bitmap
        let added = rendered.data.indices.filter { rendered.data[$0] != plain.data[$0] }
        XCTAssertEqual(added, [8 * rendered.width + 8, 9 * rendered.width + 10])
        XCTAssertTrue(rendered[8, 8])
        XCTAssertTrue(rendered[10, 9])
    }

    func testPaperKeepsUnderlyingInkAndArtworkClipsAtLabelEdge() throws {
        let template = Template(name: "Overlap", lengthMM: 5, elements: [
            .box(.init(x: 0, y: 2, w: 1, h: 1, fill: true)),
            .image(.init(x: -1, y: 2, bitmap: artwork)),
        ])
        let rendered = try Renderer.render(template)
        let bitmap = rendered.bitmap
        XCTAssertEqual(bitmap.data.indices.filter { bitmap.data[$0] != 0 }, [2 * bitmap.width, 3 * bitmap.width + 1])
        XCTAssertEqual(rendered.warnings, ["Image 2 has ink outside the label that will be clipped"])
    }

    func testImageWithOnlyPaperOutsideLabelDoesNotWarn() throws {
        let padded = PackedBitmap(Bitmap(width: 8, height: 1) { x, _ in x == 7 })
        let template = Template(name: "Paper overhang", lengthMM: 5, elements: [
            .image(.init(x: -1, y: 8, bitmap: padded)),
        ])
        let rendered = try Renderer.render(template)
        XCTAssertTrue(rendered.bitmap[6, 8])
        XCTAssertEqual(rendered.warnings, [])
    }

    func testImageCanBePositionedMovedDuplicatedAndDeleted() throws {
        var editor = TemplateEditor(Template(name: "Position", lengthMM: 40, elements: []))
        editor.add(.image(.init(x: 16, y: 24, bitmap: artwork)))
        XCTAssertEqual(editor.hit(x: 17, y: 24), 0)
        editor.snap = 8
        editor.beginDrag()
        editor.drag(dx: 11, dy: 6)
        editor.endDrag()
        editor.nudge(dx: 1, dy: -1)
        XCTAssertEqual(editor.selected?.bounds, DotRect(x: 25, y: 31, w: 3, h: 2))

        guard case .image(var moved) = editor.selected else { return XCTFail("Expected selected image") }
        moved.x = 33
        editor.update(.image(moved))
        editor.duplicateSelection()
        XCTAssertEqual(editor.selected, .image(.init(x: 41, y: 39, bitmap: artwork)))
        editor.deleteSelection()
        XCTAssertEqual(editor.template.elements, [.image(moved)])
        editor.undo()
        XCTAssertEqual(editor.template.elements.count, 2)
    }

    func testMalformedAndOversizedImagesFailOnOpenAndRender() throws {
        let width = Template.Element.Image.maximumWidth
        let height = Template.Element.Image.maximumHeight
        let invalid = [
            PackedBitmap(width: 0, height: 1, bits: ""),
            PackedBitmap(width: 1, height: -1, bits: "AA=="),
            PackedBitmap(width: Int.max, height: Int.max, bits: "AA=="),
            PackedBitmap(Bitmap(width: width + 1, height: 1) { _, _ in false }),
            PackedBitmap(Bitmap(width: 1, height: height + 1) { _, _ in false }),
            PackedBitmap(width: 3, height: 2, bits: "!!!!"),
            PackedBitmap(width: 3, height: 2, bits: "AAAA"),
        ]
        for packed in invalid {
            let template = Template(name: "Invalid", lengthMM: 5, elements: [.image(.init(x: 0, y: 0, bitmap: packed))])
            XCTAssertThrowsError(try Template.decode(template.encoded()), "\(packed.width) × \(packed.height)")
            XCTAssertThrowsError(try Renderer.render(template), "\(packed.width) × \(packed.height)")
        }
    }

    func testMaximumImageDimensionsRender() throws {
        let width = Template.Element.Image.maximumWidth
        let height = Template.Element.Image.maximumHeight
        let original = Bitmap(width: width, height: height) { x, y in x == width - 1 && y == height - 1 }
        let template = Template(name: "Maximum", lengthMM: Template.maximumLengthMM, elements: [
            .image(.init(x: 0, y: 0, bitmap: PackedBitmap(original))),
        ])
        XCTAssertEqual(try Renderer.render(Template.decode(template.encoded())).bitmap, original)
    }
}
