import XCTest
@testable import SupvanLabels

final class CylinderWrapTests: XCTestCase {
    func testCentreFrontAndGlassAtTheBackOfThe44mmCut() throws {
        let circumference = 17.0 * .pi
        let wrap = try XCTUnwrap(CylinderWrap(circumferenceMM: circumference, lengthMM: 44, tapeWidthMM: 15, wallHeightMM: nil))
        XCTAssertEqual(wrap.diameterMM, 17, accuracy: 0.000001)
        XCTAssertEqual(wrap.shownHeightMM, 15)
        XCTAssertEqual(wrap.tapeColumn(at: 0, rotationDegrees: 0)?.distanceMM, 22)
        XCTAssertEqual(wrap.tapeColumn(at: 0, rotationDegrees: 360)?.distanceMM, 22)
        XCTAssertNil(wrap.tapeColumn(at: 0, rotationDegrees: 180))
        // At 180°, the gap spans an arc of 9.407 mm. Its projected width is a shorter chord.
        let gap = circumference - 44
        XCTAssertEqual(gap, 9.40708, accuracy: 0.00001)
        let boundary = sin(gap / 17)
        XCTAssertNil(wrap.tapeColumn(at: boundary - 0.001, rotationDegrees: 180))
        XCTAssertNotNil(wrap.tapeColumn(at: boundary + 0.001, rotationDegrees: 180))
        XCTAssertNotNil(wrap.tapeColumn(at: -boundary - 0.001, rotationDegrees: 180))
        XCTAssertNil(wrap.tapeColumn(at: -boundary + 0.001, rotationDegrees: 180))
        XCTAssertEqual(try XCTUnwrap(wrap.tapeColumn(at: -1, rotationDegrees: 0)).distanceMM, 22 - circumference/4, accuracy: 0.000001)
        XCTAssertEqual(try XCTUnwrap(wrap.tapeColumn(at: 1, rotationDegrees: 0)).distanceMM, 22 + circumference/4, accuracy: 0.000001)
        XCTAssertNil(wrap.tapeColumn(at: 1.001, rotationDegrees: 0))
    }

    func test55mmCutShowsTheTrailingLayerThroughTheOverlap() throws {
        let circumference = 17.0 * .pi
        let wrap = try XCTUnwrap(CylinderWrap(circumferenceMM: circumference, lengthMM: 55, tapeWidthMM: 15, wallHeightMM: 21))
        let overlap = 55 - circumference
        XCTAssertEqual(overlap, 1.59292, accuracy: 0.00001)
        XCTAssertEqual(wrap.shownHeightMM, 21)
        let back = try XCTUnwrap(wrap.tapeColumn(at: 0, rotationDegrees: 180))
        XCTAssertTrue(back.overlaps)
        XCTAssertEqual(back.distanceMM, 55 - overlap/2, accuracy: 0.000001)
        let overlapEdge = sin(overlap / 17)
        XCTAssertEqual(wrap.tapeColumn(at: overlapEdge + 0.001, rotationDegrees: 180)?.overlaps, false)
        XCTAssertEqual(wrap.tapeColumn(at: -overlapEdge - 0.001, rotationDegrees: 180)?.overlaps, false)
        XCTAssertEqual(wrap.tapeColumn(at: 0, rotationDegrees: 0)?.overlaps, false)
    }

    func testMultipleTurnsKeepOnlyTheOutermostLayerAndInvalidGeometryIsRejected() throws {
        let wrap = try XCTUnwrap(CylinderWrap(circumferenceMM: 10, lengthMM: 40, tapeWidthMM: 15, wallHeightMM: 9))
        for angle in stride(from: -360, through: 720, by: 15) {
            let column = try XCTUnwrap(wrap.tapeColumn(at: 0, rotationDegrees: Double(angle)))
            XCTAssertTrue((30..<40).contains(column.distanceMM))
            XCTAssertTrue(column.overlaps)
        }
        XCTAssertNil(wrap.tapeColumn(at: .nan, rotationDegrees: 0))
        XCTAssertNil(wrap.tapeColumn(at: 0, rotationDegrees: .infinity))
        for invalid in [0, -1, 0.001, Double.nan, .infinity] {
            XCTAssertNil(CylinderWrap(circumferenceMM: invalid, lengthMM: 44, tapeWidthMM: 15, wallHeightMM: nil))
            XCTAssertNil(CylinderWrap(circumferenceMM: 55, lengthMM: 44, tapeWidthMM: invalid, wallHeightMM: nil))
            XCTAssertNil(CylinderWrap(circumferenceMM: 55, lengthMM: 44, tapeWidthMM: 15, wallHeightMM: invalid))
        }
    }
}
