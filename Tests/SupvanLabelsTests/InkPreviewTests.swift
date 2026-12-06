import SupvanCore
@testable import SupvanLabels
import XCTest

final class InkPreviewTests: XCTestCase {
    func testScaleOneIsIdentity() {
        let b = Bitmap(width: 5, height: 4) { x, y in (x + y) % 2 == 0 }
        XCTAssertEqual(InkPreview.smooth(b, scale: 1), b)
    }

    func testSolidAreasAndBlankStayAsTheyAre() {
        let b = Bitmap(width: 10, height: 10) { x, _ in x >= 3 && x < 7 }
        let s = InkPreview.smooth(b, scale: 4)
        XCTAssertEqual(s.width, 40); XCTAssertEqual(s.height, 40)
        for y in 0..<40 {
            XCTAssertFalse(s[0, y]); XCTAssertFalse(s[39, y])
        }
        // A vertical bar keeps its width exactly.
        let row = (0..<40).filter { s[$0, 20] }
        XCTAssertEqual(row.first, 12); XCTAssertEqual(row.last, 27)
    }

    func testOneDotLineKeepsItsWidth() {
        let b = Bitmap(width: 20, height: 9) { _, y in y == 4 }
        let s = InkPreview.smooth(b, scale: 6)
        let col = (0..<s.height).filter { s[60, $0] }
        XCTAssertEqual(col.count, 6, "a 1-dot line is 1 dot wide at any scale")
    }

    func testEveryDotCentreKeepsItsColour() {
        let b = Bitmap(width: 17, height: 11) { x, y in (x * 7 + y * 3) % 5 < 2 }
        let s = 5
        let out = InkPreview.smooth(b, scale: s)
        for y in 0..<b.height { for x in 0..<b.width {
            let solidNeighbourhood = (max(0, x - 1)...min(b.width - 1, x + 1)).allSatisfy { xx in
                (max(0, y - 1)...min(b.height - 1, y + 1)).allSatisfy { b[xx, $0] == b[x, y] } }
            if solidNeighbourhood { XCTAssertEqual(out[x * s + s / 2, y * s + s / 2], b[x, y]) }
        }}
    }

    func testDiagonalIsSmootherThanSquares() {
        // A staircase: the smoothed version has more distinct edge positions per row.
        let b = Bitmap(width: 12, height: 12) { x, y in x <= y }
        let out = InkPreview.smooth(b, scale: 4)
        let edges = Set((0..<out.height).map { y in (0..<out.width).last { out[$0, y] } ?? -1 })
        XCTAssertGreaterThan(edges.count, 12)
    }

    func testScaleFitsTheBudget() {
        let b = Bitmap(width: 960, height: 96, data: [UInt8](repeating: 0, count: 960 * 96))
        let s = InkPreview.scale(for: b, wanted: 16)
        XCTAssertLessThanOrEqual(960 * s * 96 * s, InkPreview.pixelBudget)
        XCTAssertEqual(InkPreview.scale(for: Bitmap(width: 10, height: 10, data: [UInt8](repeating: 0, count: 100)), wanted: 6), 6)
    }
}
