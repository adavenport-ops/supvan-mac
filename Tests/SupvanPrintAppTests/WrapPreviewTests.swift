#if os(macOS)
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class WrapPreviewTests: XCTestCase {
    @MainActor
    func testUsesActiveFieldValuesAndPrintHeadMask() async throws {
        let model = DesignerModel()
        let template = Template(name: "Specimen", lengthMM: 44, elements: [
            .box(.init(x: 0, y: 0, w: 352, h: 4, fill: true)),
            .text(.init(x: 5, y: 8, w: 320, h: 64, text: "{{id}}", size: 32))
        ], sample: ["id": "Sample"])
        model.load(template)
        let sample = try model.containerPrintedDots()
        model.values["id"] = "Front"
        let rendered = try Renderer.render(template, record: ["id": "Front"]).bitmap
        let expected = try LabelLayout(labelLengthMM: 44, profile: model.profile).printedDots(for: rendered)
        XCTAssertNotEqual(expected, rendered)
        let preview = try model.containerPrintedDots()
        XCTAssertNotEqual(preview, sample)
        XCTAssertEqual(preview, expected)
        model.editor.setTemplate { $0.heightDots = 0 }
        XCTAssertThrowsError(try model.containerPrintedDots())
    }

    func testWrapPreviewTracksTheCurrentCutIndependentlyOfTheTargetGap() throws {
        var values = ContainerMeasurements()
        values.useThreeMillilitreVial()
        values.seamGap = ""
        let wrap = try XCTUnwrap(values.wrap(for: 44))
        XCTAssertEqual(wrap.diameterMM, 17, accuracy: 0.000001)
        XCTAssertEqual(wrap.tapeWidthMM, 15)
        XCTAssertNil(wrap.wallHeightMM)
        values.straightWall = "11"
        XCTAssertEqual(values.wrap(for: 55)?.shownHeightMM, 11)
        values.straightWall = "unknown"
        XCTAssertNil(values.wrap(for: 55))
    }
}
#endif
