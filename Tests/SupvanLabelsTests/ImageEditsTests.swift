import SupvanCore
import XCTest
@testable import SupvanLabels

final class ImageEditsTests: XCTestCase {
    func bmp(_ rows: [String]) -> Bitmap {
        Bitmap(width: rows[0].count, height: rows.count) { x, y in Array(rows[y])[x] == "#" }
    }

    func rows(_ b: Bitmap) -> [String] {
        (0..<b.height).map { y in String((0..<b.width).map { b[$0, y] ? "#" : "." }) }
    }

    func testIdentityIsUntouched() {
        let b = bmp(["..#.", ".##.", "...."])
        XCTAssertTrue(ImageEdits().isIdentity)
        XCTAssertEqual(ImageEdits().apply(b), b)
    }

    func testCropKeepsDots() {
        let b = bmp(["......", "..#...", "..##..", "......"])
        XCTAssertEqual(rows(ImageTools.cropToInk(b)), ["#.", "##"])
        let blank = bmp(["...", "..."])
        XCTAssertEqual(ImageTools.cropToInk(blank), blank)
    }

    func testInvertAndDilate() {
        XCTAssertEqual(rows(ImageTools.invert(bmp(["#.", ".#"]))), [".#", "#."])
        XCTAssertEqual(rows(ImageTools.dilate(bmp([".....", ".....", "..#..", ".....", "....."]))),
                       [".....", "..#..", ".###.", "..#..", "....."])
        XCTAssertEqual(rows(ImageTools.dilate(bmp(["#.."]))), ["##."])     // edges do not wrap
    }

    func testRepeatIsWholeDots() {
        XCTAssertEqual(rows(ImageTools.repeatDots(bmp(["#.", ".#"]), by: 2)), ["##..", "##..", "..##", "..##"])
        XCTAssertEqual(ImageTools.fitScale(height: 44), 2)
        XCTAssertEqual(ImageTools.fitScale(height: 29), 3)
        XCTAssertEqual(ImageTools.fitScale(height: 50), 1)
        XCTAssertEqual(ImageTools.fitScale(height: 10), 4)                // capped at 4
        XCTAssertEqual(ImageTools.fitScale(height: 96, limit: 96), 1)
    }

    func testOrderCropScaleDilateInvert() {
        let b = bmp(["....", ".#..", "...."])
        let e = ImageEdits(crop: true, invert: true, dilate: false, scale: 2)
        XCTAssertEqual(rows(e.apply(b)), ["..", ".."])                     // 1 dot -> 2x2 ink -> inverted, no margin
        let d = ImageEdits(crop: true, dilate: true, scale: 3)
        XCTAssertEqual(d.apply(b).width, 3)                                // dilate stays inside the cropped frame
    }
}
