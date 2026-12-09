#if os(macOS)
import CoreGraphics
import ImageIO
import SupvanLabels
import UniformTypeIdentifiers
import XCTest
@testable import SupvanMac

final class FlatbedScanPageTests: XCTestCase {
    func test600DPITIFFPreservesMarksInSeparateCropsAndSelectsPage() throws {
        let width = 5100, height = 6600
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // A single source column in the top crop and a solid patch in the bottom one.
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 510, y: 4400, width: 1, height: 550))
        context.fill(CGRect(x: 510, y: 1100, width: 1020, height: 550))
        let original = try XCTUnwrap(context.makeImage())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".tiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let writer = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 2, nil))
        let metadata = [kCGImagePropertyDPIWidth: 600, kCGImagePropertyDPIHeight: 600] as CFDictionary
        CGImageDestinationAddImage(writer, original, metadata)
        let secondImage = try XCTUnwrap(original.cropping(to: CGRect(x: 0, y: 0, width: 200, height: 100)))
        CGImageDestinationAddImage(writer, secondImage, metadata)
        XCTAssertTrue(CGImageDestinationFinalize(writer))

        let page = try FlatbedScanPage(url: file)
        XCTAssertEqual(page.count, 2)
        XCTAssertEqual(page.dpi, 600)
        XCTAssertEqual(page.width, width)
        XCTAssertEqual(page.height, height)
        XCTAssertLessThanOrEqual(page.overview.height, 1100)
        func samples(_ y: Double) throws -> [UInt8] {
            let crop = try page.strip(in: .init(x: 0.1, y: y, width: 0.2, height: 1.0 / 12))
            XCTAssertEqual(crop.width, 1020)
            XCTAssertEqual(crop.height, 550)
            let pixels = try XCTUnwrap(CGContext(data: nil, width: 1020, height: 550, bitsPerComponent: 8, bytesPerRow: 1020,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            pixels.draw(crop, in: CGRect(x: 0, y: 0, width: 1020, height: 550))
            let row = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self).advanced(by: 1020 * 275)
            return Array(UnsafeBufferPointer(start: row, count: 3))
        }
        XCTAssertEqual(try samples(0.25), [0, 255, 255])
        XCTAssertEqual(try samples(0.75), [0, 0, 0])
        XCTAssertThrowsError(try page.strip(in: .full))
        XCTAssertEqual(try FlatbedScanPage(url: file, index: 1).width, 200)
        XCTAssertThrowsError(try FlatbedScanPage(url: file, index: 2))
    }
}
#endif
