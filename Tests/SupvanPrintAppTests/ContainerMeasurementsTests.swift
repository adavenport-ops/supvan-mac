#if os(macOS)
import XCTest
import SupvanLabels
@testable import SupvanPrintApp

final class ContainerMeasurementsTests: XCTestCase {
    func testReferenceAllowsHorizontalSizingWithoutAssumingWallHeight() {
        var values = ContainerMeasurements()
        values.kind = .circumference
        values.circumference = "46"
        values.straightWall = "40"
        values.useThreeMillilitreVial()
        XCTAssertEqual(values.kind, .diameter)
        XCTAssertEqual(values.fit?.maximumLabelLengthMM, 50)
        XCTAssertNil(values.wallClearance)
        XCTAssertEqual(values.applicableLength(currentLength: 55), 50)
        values.straightWall = "abc"
        XCTAssertNil(values.applicableLength(currentLength: 55))
        values.straightWall = "11"
        XCTAssertNil(values.applicableLength(currentLength: 55))
        values.straightWall = "15"
        XCTAssertEqual(values.applicableLength(currentLength: 55), 50)
        values.straightWall = ""
        values.tapeWidth = "nan"
        XCTAssertNil(values.applicableLength(currentLength: 55))
    }

    func testApplyPreservesClippedLayersAndUndoRestoresTheOriginal() {
        let original = Template(name: "Example", lengthMM: 55, elements: [
            .box(.init(x: 400, y: 20, w: 20, h: 20))
        ])
        var editor = TemplateEditor(original)
        var measurements = ContainerMeasurements()
        measurements.useThreeMillilitreVial()
        measurements.straightWall = "10"
        XCTAssertFalse(measurements.apply(to: &editor))
        XCTAssertFalse(editor.canUndo)
        measurements.straightWall = ""
        XCTAssertTrue(measurements.apply(to: &editor))
        XCTAssertEqual(editor.template.lengthMM, 50)
        XCTAssertEqual(editor.template.elements, original.elements)
        XCTAssertEqual(editor.outOfBounds(record: [:]), [0])
        XCTAssertFalse(measurements.apply(to: &editor))
        editor.undo()
        XCTAssertEqual(editor.template, original)
        XCTAssertFalse(editor.canUndo)
    }

    func testProofRequiresAtLeastTheFullHeadWidth() {
        var values = ContainerMeasurements()
        XCTAssertEqual(values.proofTapeWidth, 15)
        for input in ["", "abc", "nan", "inf", "-3", "11.99"] {
            values.tapeWidth = input
            XCTAssertNil(values.proofTapeWidth)
        }
        values.tapeWidth = "12"
        XCTAssertEqual(values.proofTapeWidth, 12)
    }
}
#endif
