import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

final class TemplatePatchingTests: XCTestCase {
    func testInspectReportsBoundsUnusedRegionsAndWarnings() throws {
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let outcome = try TemplatePatch.inspect(template)

        XCTAssertEqual(outcome.inspection.lengthMM, template.lengthMM)
        XCTAssertEqual(outcome.inspection.elements.count, template.elements.count)
        XCTAssertEqual(outcome.inspection.elements.map(\.id), template.elements.indices.map { "el-\($0)" })
        let edge = ProtocolProfile.eSeries.edgeLoss
        XCTAssertEqual(outcome.inspection.printableBounds, DotRect(
            x: edge.left,
            y: edge.top,
            w: template.widthDots - edge.left - edge.right,
            h: template.heightDots - edge.top - edge.bottom
        ))
        XCTAssertFalse(outcome.inspection.unusedRegions.isEmpty, "framed template should still report unused interior regions")
    }

    func testPatchSequenceMatchesTemplateEditorByteForByte() throws {
        let base = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let qrIndex = try XCTUnwrap(base.elements.firstIndex { if case .qr = $0 { return true }; return false })
        let textIndex = try XCTUnwrap(base.elements.firstIndex { if case .text = $0 { return true }; return false })

        let operations: [TemplatePatch.Operation] = [
            .resizeLength(lengthMM: 60),
            .resizeText(index: textIndex, size: 32, fit: true),
            .nudge(indices: [textIndex], dx: 8, dy: 0),
            .placeAtEdge(indices: [qrIndex], edge: .right, margin: 4),
        ]
        let patched = try TemplatePatch.apply(operations, to: base)

        // Reproduce the exact edits manually via TemplateEditor.
        var editor = TemplateEditor(base)
        editor.setTemplate { $0.lengthMM = 60 }
        if case .text(var tx) = editor.template.elements[textIndex] {
            tx.size = 32
            tx.fit = true
            editor.select(textIndex)
            editor.update(.text(tx))
        }
        editor.select(textIndex)
        editor.nudge(dx: 8, dy: 0)
        let area = TemplatePatch.printableBounds(for: editor.template, profile: .eSeries)
        let qrBounds = editor.bounds(at: qrIndex, record: base.sample ?? [:])
        let dx = (area.x + area.w - 4 - qrBounds.w) - qrBounds.x
        editor.select(qrIndex)
        editor.nudge(dx: dx, dy: 0)

        let manualRender = try Renderer.render(editor.template, record: base.sample ?? [:])
        let manualPrinted = try LabelLayout(labelLengthMM: editor.template.lengthMM, profile: .eSeries).printedDots(for: manualRender.bitmap)

        XCTAssertEqual(patched.template, editor.template)
        XCTAssertEqual(patched.bitmap.data, manualRender.bitmap.data)
        XCTAssertEqual(patched.printed.data, manualPrinted.data)
        XCTAssertEqual(patched.changedIndices, [textIndex, qrIndex].sorted())
    }

    func testScopedDraftCommandsPreserveUnrelatedLayersAndDetectOutOfBounds() throws {
        let dotImage = Bitmap(width: 8, height: 8) { x, y in (x + y) % 2 == 0 }
        let base = Template(
            name: "Mixed label",
            lengthMM: 50,
            elements: [
                .text(.init(x: 8, y: 8, w: 180, h: 36, text: "Pantry", size: 24, fit: false)),
                .qr(.init(x: 200, y: 8, size: 72, data: "bin:01")),
                .icon(.init(x: 280, y: 20, size: 48, name: "star")),
                .text(.init(x: 8, y: 52, w: 180, h: 28, text: "", size: 16, dateField: .init(format: .isoDate, daysOffset: 7))),
                .image(.init(x: 340, y: 12, bitmap: PackedBitmap(dotImage))),
            ]
        )

        let ops = try ScopedDraftCommand.parse("resize text to 32 and move right 8 dots", template: base, selectedIndices: IndexSet(integer: 0))
        let result = try TemplatePatch.apply(ops, to: base)
        guard case .text(let updatedText) = result.template.elements[0] else { return XCTFail("expected text layer") }
        XCTAssertEqual(updatedText.size, 32)
        XCTAssertEqual(updatedText.x, 16)
        // Unrelated layers (QR, Icon, Date, Image) must be untouched.
        for idx in 1..<base.elements.count {
            XCTAssertEqual(result.template.elements[idx], base.elements[idx], "Layer \(idx) must stay intact")
        }

        // Swap icon layer without touching others.
        let iconOps = try ScopedDraftCommand.parse("swap icon to wifi", template: result.template, selectedIndices: IndexSet(integer: 2))
        let iconRes = try TemplatePatch.apply(iconOps, to: result.template)
        guard case .icon(let swapped) = iconRes.template.elements[2] else { return XCTFail("expected icon") }
        XCTAssertEqual(swapped.name, "wifi")
        XCTAssertEqual(iconRes.template.elements[0], result.template.elements[0])
        XCTAssertEqual(iconRes.template.elements[4], base.elements[4])

        // Moving a layer out of bounds must report warnings.
        let oob = try TemplatePatch.apply([.nudge(indices: [1], dx: 500, dy: 0)], to: base)
        XCTAssertTrue(oob.inspection.elements[1].outOfBounds)
        XCTAssertFalse(oob.warnings.isEmpty)
    }

    func testBorderPatchAddsUpdatesAndRemovesWithoutDisturbingLayers() throws {
        let base = Template(name: "Simple", lengthMM: 40, elements: [
            .text(.init(x: 16, y: 20, w: 200, h: 40, text: "Hello", size: 24))
        ])
        let added = try TemplatePatch.apply([.setBorder(enabled: true, thickness: 2, inset: 2)], to: base)
        XCTAssertEqual(added.template.elements.count, 2)
        XCTAssertEqual(added.template.elements[1], base.elements[0])

        let removed = try TemplatePatch.apply([.setBorder(enabled: false)], to: added.template)
        XCTAssertEqual(removed.template.elements, base.elements)
    }
}
