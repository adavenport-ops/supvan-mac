import XCTest
@testable import SupvanLabels

final class ContainerFitTests: XCTestCase {
    func testOutsideDiameterWithSpaceForSeam() throws {
        let fit = try XCTUnwrap(CylinderFit(measurement: .diameter, millimetres: 17, seamGapMM: 3))
        XCTAssertEqual(fit.maximumLabelLengthMM, 50)
        XCTAssertEqual(fit.seamClearanceMM(labelLengthMM: 44), 9.40708, accuracy: 0.00001)
        XCTAssertEqual(fit.seamClearanceMM(labelLengthMM: 50), 3.40708, accuracy: 0.00001)
        XCTAssertEqual(fit.seamClearanceMM(labelLengthMM: 55), -1.59292, accuracy: 0.00001)
    }

    func testMeasuredWrapAndWholeMillimetreLimits() throws {
        func maximum(_ circumference: Double, _ gap: Double) -> Int? {
            CylinderFit(measurement: .circumference, millimetres: circumference, seamGapMM: gap)?.maximumLabelLengthMM
        }
        XCTAssertEqual(maximum(45.5, 3), 42)
        XCTAssertEqual(maximum(8, 3), 5)
        XCTAssertNil(maximum(7.99, 3))
        XCTAssertNil(maximum(5, 6))
        XCTAssertEqual(maximum(.greatestFiniteMagnitude, 0), Template.maximumLengthMM)
        let fit = try XCTUnwrap(CylinderFit(measurement: .circumference, millimetres: 45, seamGapMM: 0))
        XCTAssertEqual(fit.seamClearanceMM(labelLengthMM: 45), 0)
    }

    func testInvalidInputsAndFullStockWidth() {
        for body in [0, -1, Double.nan, .infinity, .greatestFiniteMagnitude] {
            XCTAssertNil(CylinderFit(measurement: .diameter, millimetres: body, seamGapMM: 0))
        }
        for gap in [-1, Double.nan, .infinity] {
            XCTAssertNil(CylinderFit(measurement: .diameter, millimetres: 16, seamGapMM: gap))
        }
        for invalid in [0, -1, Double.nan, .infinity] {
            XCTAssertNil(CylinderFit.wallClearanceMM(straightWallMM: invalid, tapeWidthMM: 15))
            XCTAssertNil(CylinderFit.wallClearanceMM(straightWallMM: 16, tapeWidthMM: invalid))
        }
        XCTAssertEqual(CylinderFit.wallClearanceMM(straightWallMM: 12, tapeWidthMM: 15), -3)
        XCTAssertEqual(CylinderFit.wallClearanceMM(straightWallMM: 15, tapeWidthMM: 15), 0)
        XCTAssertEqual(CylinderFit.wallClearanceMM(straightWallMM: 16, tapeWidthMM: 15), 1)
    }
}
