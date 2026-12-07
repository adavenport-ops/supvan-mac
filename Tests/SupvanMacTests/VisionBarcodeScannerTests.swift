#if os(macOS)
import Foundation
import SupvanCore
import XCTest
@testable import SupvanMac

final class VisionBarcodeScannerTests: XCTestCase {
    func testBlankBitmapDecodesNoBarcodes() throws {
        let blank = Bitmap(width: 400, height: headDots, data: [UInt8](repeating: 0, count: 400 * headDots))
        let found = try VisionBarcodeScanner.decode(blank)
        XCTAssertTrue(found.isEmpty)
    }

    func testEmptyDimensionsReturnEmptyWithoutError() throws {
        let empty = Bitmap(width: 0, height: 0, data: [])
        let found = try VisionBarcodeScanner.decode(empty)
        XCTAssertTrue(found.isEmpty)
    }
}
#endif
