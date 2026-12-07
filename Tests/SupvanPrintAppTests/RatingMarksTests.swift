#if os(macOS)
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class RatingMarksTests: XCTestCase {
    @MainActor
    func testInsertRepeatedPeppersAndUndoRoundTripInDesigner() async throws {
        let model = DesignerModel()
        let blank = Template(name: "Hot sauce", lengthMM: 50, elements: [])
        model.load(blank)

        model.insertRatingMarks(icons: Array(repeating: "home:chili-pepper", count: 3), text: "Chili oil", size: 24, spacing: 4)
        XCTAssertEqual(model.template.elements.count, 4)
        XCTAssertEqual(model.editor.selectedIndices, IndexSet(integersIn: 0..<4))
        XCTAssertEqual(model.problems, [])

        // Save/reopen JSON roundtrip preserves exact dots.
        let beforeBitmap = model.bitmap
        let reloaded = try Template.decode(try model.template.encoded())
        XCTAssertEqual(reloaded, model.template)
        XCTAssertEqual(try Renderer.render(reloaded).bitmap, beforeBitmap)

        // One undo clears the entire inserted text + rating marks group.
        model.editor.undo()
        XCTAssertEqual(model.template, blank)
        XCTAssertTrue(model.editor.selectedIndices.isEmpty)
        model.editor.redo()
        XCTAssertEqual(model.template.elements.count, 4)
    }

    @MainActor
    func testMarksAndCaptionMustFitTogetherBeforeInsertion() {
        let model = DesignerModel()
        let small = Template(name: "Key", lengthMM: 10, elements: [])
        model.load(small)
        model.insertRatingMarks(icons: ["star", "star"], text: "Keys")
        XCTAssertEqual(model.template, small)
        XCTAssertTrue(model.problems.contains { $0.contains("more room") })
        model.insertRatingMarks(icons: ["star", "star"])
        XCTAssertEqual(model.template.elements.count, 2)
    }

    @MainActor
    func testUnsupportedGlyphWarnsInDesignerAndEmojiConversionClearsWarning() async throws {
        let model = DesignerModel()
        let template = Template(name: "Kitchen", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 20, w: 360, h: 48, text: "Chili oil 🌶️🌶️🌶️", size: 32, fit: true)),
        ])
        model.load(template)
        XCTAssertTrue(model.problems.contains { $0.contains("unsupported glyph") }, "\(model.problems)")

        model.editor.select(0)
        model.editor.convertEmojiInSelectedText()
        XCTAssertEqual(model.problems, [])
        XCTAssertEqual(model.template.elements.count, 4)

        let unsupported = Template(name: "Tools", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 20, w: 360, h: 48, text: "Parts 🧰", size: 32, fit: true)),
        ])
        model.load(unsupported)
        XCTAssertTrue(model.problems.contains { $0.contains("🧰") && $0.contains("?") }, "\(model.problems)")
    }
}
#endif
