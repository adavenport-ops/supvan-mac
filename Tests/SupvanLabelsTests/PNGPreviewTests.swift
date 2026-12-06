import SupvanCore
@testable import SupvanLabels
import XCTest

final class PNGPreviewTests: XCTestCase {
    func testPackedPixelsMatchAcrossRowBoundariesAndIntegerScales() throws {
        for width in [1, 7, 8, 9, 17] {
            let bitmap = Bitmap(width: width, height: 3) { x, y in (x + 2 * y) % 3 == 0 }
            for scale in [1, 2, 3] {
                let png = [UInt8](PNG.encode(bitmap, scale: scale))
                XCTAssertEqual(Array(png[24...25]), [1, 0], "one-bit greyscale")
                XCTAssertEqual(String(decoding: png[37..<41], as: UTF8.self), "IDAT")
                let idatLength = png[33..<37].reduce(0) { $0 * 256 + Int($1) }
                let raw = try Inflate.inflate(Array(png[43..<(41 + idatLength - 4)]))
                let stride = 1 + (width * scale + 7) / 8
                XCTAssertEqual(raw.count, stride * bitmap.height * scale)
                for y in 0..<(bitmap.height * scale) {
                    XCTAssertEqual(raw[y * stride], 0)
                    for x in 0..<(width * scale) {
                        let isInk = raw[y * stride + 1 + x / 8] & (0x80 >> (x % 8)) == 0
                        XCTAssertEqual(isInk, bitmap[x / scale, y / scale])
                    }
                }
            }
        }
    }
}
