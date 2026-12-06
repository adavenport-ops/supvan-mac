#if os(macOS)
import CoreGraphics
import PDFKit
import SupvanCore
@testable import SupvanPrintApp
import XCTest

final class ContainerFitProofTests: XCTestCase {
    func testCutoutSizeOrientationAndRuler() throws {
        // An asymmetric mark in the top left catches flipping and a centred mark checks dot pitch.
        let grid = Bitmap(width: 44 * dotsPerMM, height: headDots) { x, y in
            (x < 16 && y < 16) || (x >= 160 && x < 176 && y >= 40 && y < 56)
        }
        let data = try ContainerFitProof.document(bitmap: grid, lengthMm: 44, tapeWidthMm: 15)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 1)
        let page = try XCTUnwrap(document.page(at: 0))
        XCTAssertTrue(page.string?.contains("44 × 15 mm") == true)
        XCTAssertEqual(page.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
        let mm = 72.0 / 25.4
        let ctx = try XCTUnwrap(CGContext(data: nil, width: 1224, height: 1584, bitsPerComponent: 8,
                                          bytesPerRow: 1224, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 1224, height: 1584))
        ctx.scaleBy(x: 2, y: 2)
        ctx.drawPDFPage(try XCTUnwrap(page.pageRef))
        let pixels = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
        func darkest(x: Double, y: Double) -> UInt8 {
            let col = Int((48 + x * mm) * 2), row = Int((792 - 620 + y * mm) * 2)
            return (-1...1).flatMap { dx in (-1...1).map { dy in pixels[(row + dy) * 1224 + col + dx] } }.min()!
        }
        XCTAssertLessThan(darkest(x: 1, y: 2.5), 40)
        XCTAssertLessThan(darkest(x: 21, y: 7.5), 40)
        XCTAssertGreaterThan(darkest(x: 1, y: 12.5), 230)
        XCTAssertLessThan(darkest(x: 44, y: 6), 230)
        XCTAssertLessThan(darkest(x: 40, y: 15), 230)
        XCTAssertGreaterThan(darkest(x: 45, y: 6), 240)
        let ruler = 15 + 32 / mm
        XCTAssertLessThan(darkest(x: 20, y: ruler - 0.8), 220)
        XCTAssertGreaterThan(darkest(x: 21, y: ruler), 240)
    }

    func testLongCutTilesAtActualSizeAndInvalidTapeIsRejected() throws {
        let grid = Bitmap(width: 300 * dotsPerMM, height: headDots) { _, _ in false }
        let data = try ContainerFitProof.document(bitmap: grid, lengthMm: 300, tapeWidthMm: 12)
        let document = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(document.pageCount, 2)
        XCTAssertTrue(document.page(at: 1)?.string?.contains("182–300 mm") == true)
        XCTAssertThrowsError(try ContainerFitProof.document(bitmap: grid, lengthMm: 300, tapeWidthMm: .nan))
        XCTAssertThrowsError(try ContainerFitProof.document(bitmap: grid, lengthMm: 300, tapeWidthMm: 11))
    }
}
#endif
