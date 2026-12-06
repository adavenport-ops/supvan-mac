#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import SupvanCore
import SupvanMac
import UniformTypeIdentifiers
import XCTest

final class ArtworkPreparerTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testHighResolutionLabelDimensions() throws {
        let pack = try image("pack", width: 2599, height: 520) { x, y in
            let corner = (x < 24 && y < 24) || (x >= 2575 && y >= 496)
            return (corner ? 0 : 255, 255)
        }
        let pen = try image("pen", width: 2363, height: 520) { _, _ in (255, 255) }
        let preparedPack = try ArtworkPreparer.prepare(pack)
        let preparedPen = try ArtworkPreparer.prepare(pen)
        XCTAssertEqual(preparedPack.width, 440)
        XCTAssertEqual(preparedPack.height, 88)
        XCTAssertEqual(preparedPen.width, 400)
        XCTAssertEqual(preparedPen.height, 88)
        XCTAssertEqual(LabelLayout.lengthMM(forWidth: preparedPack.width), 55)
        XCTAssertEqual(LabelLayout.lengthMM(forWidth: preparedPen.width), 50)
        XCTAssertTrue(preparedPack[0, 0])
        XCTAssertTrue(preparedPack[439, 87])
        XCTAssertFalse(preparedPack[439, 0])

        let native = try ImageLoader.load(pack).bitmap
        XCTAssertEqual(native.width, 2599)
        XCTAssertEqual(native.height, 520)
    }

    func testOrientationAppliedBeforeSizingAndPlacement() throws {
        let source = try image("rotated", width: 2, height: 3, format: .tiff, orientation: 6) { x, y in
            (x == 0 && y == 0 ? 0 : 255, 255)
        }
        let prepared = try ArtworkPreparer.prepare(source, heightDots: 2)
        XCTAssertEqual(prepared.width, 3)
        XCTAssertEqual(prepared.height, 2)
        XCTAssertEqual(prepared.data, [0, 0, 1, 0, 0, 0])
    }

    func testTransparencyCompositesOnWhite() throws {
        let source = try image("alpha", width: 4, height: 1) { x, _ in
            (0, [0, 32, 240, 255][x])
        }
        let prepared = try ArtworkPreparer.prepare(source, heightDots: 1)
        XCTAssertEqual(prepared.data, [0, 0, 1, 1])
    }

    func testIllustrationAveragesLuminanceBeforeThreshold() throws {
        let source = try image("average", width: 4, height: 2) { x, y in
            (x < 2 ? (y == 0 ? 0 : 255) : 143, 255)
        }
        XCTAssertEqual(try ArtworkPreparer.prepare(source, heightDots: 1, threshold: 127).data, [0, 0])
        XCTAssertEqual(try ArtworkPreparer.prepare(source, heightDots: 1, threshold: 128).data, [1, 0])
        XCTAssertEqual(try ArtworkPreparer.prepare(source, heightDots: 1, threshold: 143).data, [1, 0])
        XCTAssertEqual(try ArtworkPreparer.prepare(source, heightDots: 1, threshold: 144).data, [1, 1])
    }

    func testPhotoPreservesOrderedTonesAndIsDeterministic() throws {
        let source = try image("tones", width: 48, height: 32) { x, _ in
            ([64, 128, 192][x / 16], 255)
        }
        let prepared = try ArtworkPreparer.prepare(source, heightDots: 32, mode: .photo)
        XCTAssertEqual(prepared, try ArtworkPreparer.prepare(source, heightDots: 32, mode: .photo))
        for (band, expected) in [0.75, 0.50, 0.25].enumerated() {
            let cols = (band * 16)..<((band + 1) * 16)
            let ink = (0..<32).reduce(0) { count, y in count + cols.filter { prepared[$0, y] }.count }
            XCTAssertEqual(Double(ink) / 512, expected, accuracy: 0.04)
        }
    }

    func testPhotoKeepsSolidTonesAtThresholdEndpoints() throws {
        let black = try image("black", width: 16, height: 8) { _, _ in (0, 255) }
        let white = try image("white", width: 16, height: 8) { _, _ in (255, 255) }
        for threshold: UInt8 in [0, 255] {
            XCTAssertTrue(try ArtworkPreparer.prepare(black, heightDots: 8, mode: .photo, threshold: threshold).data.allSatisfy { $0 == 1 })
            XCTAssertTrue(try ArtworkPreparer.prepare(white, heightDots: 8, mode: .photo, threshold: threshold).data.allSatisfy { $0 == 0 })
        }
    }

    func testRejectsInvalidHeightWideOutputAndUnreadableSource() throws {
        let wide = try image("wide", width: 30, height: 1) { _, _ in (0, 255) }
        for height in [0, 97] {
            XCTAssertThrowsError(try ArtworkPreparer.prepare(wide, heightDots: height)) { error in
                guard case ArtworkPreparationError.invalidHeight(height) = error else {
                    return XCTFail("Expected invalid height, got \(error)")
                }
            }
        }
        XCTAssertThrowsError(try ArtworkPreparer.prepare(wide)) { error in
            guard case ArtworkPreparationError.tooWide = error else { return XCTFail("Expected wide output, got \(error)") }
        }
        let boundary = try image("boundary", width: 25, height: 1) { _, _ in (0, 255) }
        XCTAssertEqual(try ArtworkPreparer.prepare(boundary, heightDots: 96).width, 2400)
        let invalid = directory.appendingPathComponent("invalid.png")
        try Data("Not image data".utf8).write(to: invalid)
        XCTAssertThrowsError(try ArtworkPreparer.prepare(invalid)) { error in
            guard case ArtworkPreparationError.unreadable(invalid) = error else {
                return XCTFail("Expected unreadable artwork, got \(error)")
            }
        }
    }

    func testRejectsOversizedSourceBeforeDecoding() throws {
        let source = try image("oversized", width: 1, height: 32_769) { _, _ in (0, 255) }
        XCTAssertThrowsError(try ArtworkPreparer.prepare(source)) { error in
            guard case ArtworkPreparationError.oversizedSource(source) = error else {
                return XCTFail("Expected oversized source, got \(error)")
            }
        }
    }

    /// Write a straight-alpha grayscale test source using its named ImageIO format.
    private func image(_ name: String, width: Int, height: Int, format: UTType = .png, orientation: Int = 1,
                       sample: (Int, Int) -> (UInt8, UInt8)) throws -> URL {
        var pixels = [UInt8]()
        pixels.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let (value, alpha) = sample(x, y)
                pixels.append(contentsOf: [value, value, value, alpha])
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let source = try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = directory.appendingPathComponent(name).appendingPathExtension(format.preferredFilenameExtension ?? "png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, format.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, source, [kCGImagePropertyOrientation: orientation] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }
}
#endif
