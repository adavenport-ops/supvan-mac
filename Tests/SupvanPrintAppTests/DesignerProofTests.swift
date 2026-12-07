#if os(macOS)
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class DesignerProofTests: XCTestCase {
    func testDifferencesIncludeRemovedInkBeyondNewLength() {
        let old = Bitmap(width: 9, height: 3) { x, y in (x == 8 || x == 0) && y == 1 }
        let new = Bitmap(width: 5, height: 4) { x, y in x == 0 && y == 1 || x == 3 && y == 3 }
        let diff = DesignerDotDifference(original: old, current: new)
        XCTAssertEqual(diff.addedCount, 1)
        XCTAssertTrue(diff.added[3, 3])
        XCTAssertEqual(diff.removedCount, 1)
        XCTAssertTrue(diff.removed[8, 1])
        XCTAssertEqual(DesignerDotDifference(original: new, current: new).addedCount, 0)
    }

    @MainActor
    func testBaselineUpdatesOnlyAfterSuccessfulSaveOrLoad() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let model = DesignerModel(chooseSaveURL: { _ in url })
        model.load(try Template.load("numbered-storage"))
        let original = try XCTUnwrap(model.originalProof)
        model.values["number"] = "BIN-123"
        XCTAssertEqual(model.originalProof, original)
        XCTAssertNotEqual(original, model.bitmap)
        XCTAssertTrue(model.save(asNew: true))
        XCTAssertEqual(model.originalProof, model.bitmap)
        model.load(try Template.load("food-date"))
        XCTAssertEqual(model.originalProof, model.bitmap)
        XCTAssertNotEqual(model.originalProof, original)
    }

    func testLastPrintComparisonUsesFrozenPageAndCentresShortArtwork() throws {
        let layout = LabelLayout(labelLengthMM: 45, profile: .eSeries)
        let image = Bitmap(width: 360, height: 40) { x, y in x == 5 && y == 0 }
        let page = layout.page(for: image)
        var record = SavedLabel(path: "/missing", name: "Spice drawer", dots: page,
                                lengthMM: 45, requiredTape: .continuous)
        let proof = try XCTUnwrap(HistoryProof(record))
        XCTAssertEqual(proof.name, record.name)
        XCTAssertEqual(proof.bitmap, page)
        XCTAssertTrue(proof.bitmap[5, 28])
        record.dots = PackedBitmap(image)
        XCTAssertNil(HistoryProof(record))
        record.dots = nil
        XCTAssertNil(HistoryProof(record))
        record.dots = PackedBitmap(width: 360, height: 96, bits: "")
        XCTAssertNil(HistoryProof(record))
        XCTAssertNil(HistoryProof(nil))
    }

    func testLayerKeysFollowVisibleOrderAndWrap() throws {
        var editor = TemplateEditor(try Template.load("asset-tag-qr"))
        let last = editor.template.elements.count - 1
        editor.selectAdjacentLayer(forward: true)
        XCTAssertEqual(editor.selection, last)
        editor.selectAdjacentLayer(forward: true)
        XCTAssertEqual(editor.selection, last - 1)
        editor.selectAdjacentLayer(forward: false)
        editor.selectAdjacentLayer(forward: false)
        XCTAssertEqual(editor.selection, 0)
        XCTAssertFalse(editor.canUndo)
    }
}
#endif
