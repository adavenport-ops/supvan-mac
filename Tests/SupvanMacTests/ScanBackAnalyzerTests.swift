#if os(macOS)
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers
import XCTest
@testable import SupvanMac

final class ScanBackAnalyzerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-scanback-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    func testAutoAlignmentMeasuresExactClippingContrastAndDecodesBothQRs() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        let (photo, _) = try renderDeskPhoto(
            of: target.bitmap,
            scale: 3,
            canvasWidth: 1680,
            canvasHeight: 620,
            clipTop: 2, clipBottom: 0, clipLeft: 2, clipRight: 1,
            paperLuma: 242, inkLuma: 28, backgroundLuma: 42
        )
        let photoURL = try writePNG(photo, name: "guided-clean.png")

        let result = try ScanBackAnalyzer.analyze(photoURL: photoURL, target: target)
        let m = result.analysis.measured

        XCTAssertTrue(m.referenceFound, result.analysis.summary)
        XCTAssertEqual(m.alignmentMode, .automaticRectangle)
        XCTAssertEqual(m.overallConfidence, .high)
        XCTAssertEqual(m.fiducialsDetected, 4)
        XCTAssertEqual(m.edgeClipping.measuredEdgeLoss, EdgeLoss(top: 2, bottom: 0, left: 2, right: 1))
        XCTAssertEqual(m.contrast?.classification, .strong)
        XCTAssertEqual(m.contrast?.blurDetected, false)

        let matchedPayloads = Set(m.codeComparisons.filter { $0.outcome == .matched }.compactMap(\.decodedPayload))
        XCTAssertEqual(matchedPayloads, [
            ScanBackReference.GuidedStrip.primaryQRPayload,
            ScanBackReference.GuidedStrip.secondaryQRPayload,
        ])
        XCTAssertFalse(result.analysis.hasCodeMismatch)
        XCTAssertTrue(result.analysis.suggestions.allSatisfy { !$0.appliedToHardware })
    }

    func testPerspectiveTiltedPhotoRecoversViaAutoAndManualCornerFallback() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        // Render strip tilted in perspective onto a contrasting desk with known corner coordinates.
        let quad = ScanBackQuad(
            topLeft: ScanBackPoint(x: 0.12, y: 0.24),
            topRight: ScanBackPoint(x: 0.89, y: 0.19),
            bottomRight: ScanBackPoint(x: 0.86, y: 0.56),
            bottomLeft: ScanBackPoint(x: 0.10, y: 0.58)
        )
        let tiltedPhoto = try renderPerspectivePhoto(
            of: target.bitmap,
            quad: quad,
            canvasWidth: 1600,
            canvasHeight: 720,
            clipTop: 1, clipBottom: 0, clipLeft: 0, clipRight: 2,
            paperLuma: 240, inkLuma: 30, backgroundLuma: 48
        )
        let photoURL = try writePNG(tiltedPhoto, name: "guided-tilted.png")

        // Manual 4-corner fallback must rectify the exact tilted quad and recover clipping + QRs.
        let manualResult = try ScanBackAnalyzer.analyze(photoURL: photoURL, target: target, manualQuad: quad)
        XCTAssertTrue(manualResult.analysis.measured.referenceFound, manualResult.analysis.summary)
        XCTAssertEqual(manualResult.analysis.measured.alignmentMode, .manualCorners)
        XCTAssertGreaterThanOrEqual(manualResult.analysis.measured.overallConfidence, .medium)
        XCTAssertEqual(manualResult.analysis.measured.edgeClipping.measuredEdgeLoss, EdgeLoss(top: 1, bottom: 0, left: 0, right: 2))
        XCTAssertEqual(manualResult.analysis.measured.codeComparisons.filter { $0.outcome == .matched }.count, 2)

        // Automatic Vision rectangle detection should also find the contrasting white strip.
        let autoResult = try ScanBackAnalyzer.analyze(photoURL: photoURL, target: target)
        XCTAssertTrue(autoResult.analysis.measured.referenceFound, autoResult.analysis.summary)
        XCTAssertEqual(autoResult.analysis.measured.alignmentMode, .automaticRectangle)
        XCTAssertEqual(autoResult.analysis.measured.codeComparisons.filter { $0.outcome == .matched }.count, 2)
    }

    func testUpsideDownStripAutoRecoversOrientation() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        let rotatedQuad = ScanBackQuad(
            topLeft: ScanBackPoint(x: 0.88, y: 0.66),
            topRight: ScanBackPoint(x: 0.12, y: 0.66),
            bottomRight: ScanBackPoint(x: 0.12, y: 0.30),
            bottomLeft: ScanBackPoint(x: 0.88, y: 0.30)
        )
        let upsideDown = try renderPerspectivePhoto(
            of: target.bitmap,
            quad: rotatedQuad,
            canvasWidth: 1600,
            canvasHeight: 720,
            paperLuma: 242, inkLuma: 26, backgroundLuma: 36
        )
        let result = try ScanBackAnalyzer.analyze(photo: upsideDown, target: target)
        XCTAssertTrue(result.analysis.measured.referenceFound, result.analysis.summary)
        XCTAssertEqual(result.analysis.measured.fiducialsDetected, 4)
        XCTAssertEqual(result.analysis.measured.codeComparisons.filter { $0.outcome == .matched }.count, 2)
    }

    func testBlurredPhotoLowersConfidenceAndFlagsBlur() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        let (crisp, quad) = try renderDeskPhoto(
            of: target.bitmap,
            scale: 3,
            canvasWidth: 1680,
            canvasHeight: 620,
            paperLuma: 242, inkLuma: 26, backgroundLuma: 40
        )
        let blurred = try applyGaussianBlur(to: crisp, radius: 5.5)
        let photoURL = try writePNG(blurred, name: "guided-blurred.png")

        let result = try ScanBackAnalyzer.analyze(photoURL: photoURL, target: target, manualQuad: quad)
        XCTAssertLessThanOrEqual(result.analysis.measured.overallConfidence, .low)
        if let contrast = result.analysis.measured.contrast {
            XCTAssertTrue(contrast.blurDetected, "Gaussian blur fixture must trigger blur detection (sharpness=\(contrast.sharpnessScore))")
            XCTAssertEqual(contrast.classification, .blurry)
        }
        XCTAssertTrue(result.analysis.limits.contains { $0.localizedCaseInsensitiveContains("blur") || $0.localizedCaseInsensitiveContains("focus") })
    }

    func testMissingReferencePhotoReportsUnavailableWithoutFabricatingMeasurements() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        // Flat grey desk with no label strip at all.
        let w = 1200, h = 600
        var pixels = [UInt8](repeating: 120, count: w * h)
        // Add subtle desk texture gradient so it's not a trivial constant.
        for y in 0..<h {
            for x in 0..<w {
                pixels[y * w + x] = UInt8(110 + ((x + y) % 15))
            }
        }
        let blankPhoto = try makeGrayCGImage(width: w, height: h, pixels: pixels)
        let photoURL = try writePNG(blankPhoto, name: "missing-reference.png")

        let result = try ScanBackAnalyzer.analyze(photoURL: photoURL, target: target)
        XCTAssertFalse(result.analysis.measured.referenceFound)
        XCTAssertEqual(result.analysis.measured.overallConfidence, .unavailable)
        XCTAssertNil(result.analysis.measured.edgeClipping.measuredEdgeLoss)
        XCTAssertNil(result.analysis.measured.contrast)
        XCTAssertTrue(result.analysis.suggestions.contains { $0.category == .alignment })
    }

    func testTemplateImportUsesNormalVersionValidation() throws {
        let url = tempDir.appendingPathComponent("template.json")
        var template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        try template.encoded().write(to: url)
        XCTAssertEqual(try ScanBackAnalyzer.loadReferenceTarget(from: url).kind, .designerLabel)
        template.version += 1
        try template.encoded().write(to: url)
        XCTAssertThrowsError(try ScanBackAnalyzer.loadReferenceTarget(from: url))
    }

    func testExportedReferenceTargetImportAndDecodedQRMismatch() throws {
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let expectedRecord = ["name": "Studio Mic", "asset": "A-0042", "owner": "Bench"]
        let expectedTarget = try ScanBackTarget.fromTemplate(template, record: expectedRecord, profile: .eSeries)

        // Export and re-import as both Scan Back Target JSON and 1-bit reference PNG.
        let jsonURL = tempDir.appendingPathComponent("asset-tag-target.json")
        try expectedTarget.encodeJSON().write(to: jsonURL)
        let reloadedJSON = try ScanBackAnalyzer.loadReferenceTarget(from: jsonURL, profile: .eSeries)
        XCTAssertEqual(reloadedJSON, expectedTarget)

        let pngURL = tempDir.appendingPathComponent("asset-tag-reference.png")
        try PNG.encode(expectedTarget.bitmap, scale: 1).write(to: pngURL)
        let reloadedPNG = try ScanBackAnalyzer.loadReferenceTarget(from: pngURL, profile: .eSeries)
        XCTAssertEqual(reloadedPNG.widthDots, expectedTarget.widthDots)
        XCTAssertEqual(reloadedPNG.heightDots, expectedTarget.heightDots)
        XCTAssertEqual(reloadedPNG.expectedCodes.first?.payload, "A-0042")

        // Print photo with a DIFFERENT QR payload ("A-9999") and check against expected ("A-0042").
        let wrongTarget = try ScanBackTarget.fromTemplate(template, record: ["name": "Studio Mic", "asset": "A-9999", "owner": "Bench"], profile: .eSeries)
        let (wrongPhoto, quad) = try renderDeskPhoto(
            of: wrongTarget.bitmap,
            scale: 3,
            canvasWidth: 1680,
            canvasHeight: 620,
            paperLuma: 245, inkLuma: 22, backgroundLuma: 38
        )

        let result = try ScanBackAnalyzer.analyze(photo: wrongPhoto, target: reloadedJSON, manualQuad: quad)
        XCTAssertTrue(result.analysis.hasCodeMismatch)
        let mismatch = try XCTUnwrap(result.analysis.measured.codeComparisons.first { $0.outcome == .payloadMismatch })
        XCTAssertEqual(mismatch.expectedPayload, "A-0042")
        XCTAssertEqual(mismatch.decodedPayload, "A-9999")
    }

    // MARK: Fixture Synthesis Helpers

    private func renderDeskPhoto(of bitmap: Bitmap,
                                 scale: Int,
                                 canvasWidth: Int,
                                 canvasHeight: Int,
                                 clipTop: Int = 0,
                                 clipBottom: Int = 0,
                                 clipLeft: Int = 0,
                                 clipRight: Int = 0,
                                 paperLuma: UInt8,
                                 inkLuma: UInt8,
                                 backgroundLuma: UInt8) throws -> (CGImage, ScanBackQuad) {
        let stripW = bitmap.width * scale
        let stripH = bitmap.height * scale
        let ox = (canvasWidth - stripW) / 2
        let oy = (canvasHeight - stripH) / 2
        var pixels = [UInt8](repeating: backgroundLuma, count: canvasWidth * canvasHeight)
        for sy in 0..<stripH {
            let dotY = sy / scale
            for sx in 0..<stripW {
                let dotX = sx / scale
                let clipped = dotY < clipTop || dotY >= bitmap.height - clipBottom || dotX < clipLeft || dotX >= bitmap.width - clipRight
                let isInk = !clipped && bitmap[dotX, dotY]
                pixels[(oy + sy) * canvasWidth + (ox + sx)] = isInk ? inkLuma : paperLuma
            }
        }
        let img = try makeGrayCGImage(width: canvasWidth, height: canvasHeight, pixels: pixels)
        let quad = ScanBackQuad(
            topLeft: ScanBackPoint(x: Double(ox) / Double(canvasWidth), y: Double(oy) / Double(canvasHeight)),
            topRight: ScanBackPoint(x: Double(ox + stripW) / Double(canvasWidth), y: Double(oy) / Double(canvasHeight)),
            bottomRight: ScanBackPoint(x: Double(ox + stripW) / Double(canvasWidth), y: Double(oy + stripH) / Double(canvasHeight)),
            bottomLeft: ScanBackPoint(x: Double(ox) / Double(canvasWidth), y: Double(oy + stripH) / Double(canvasHeight))
        )
        return (img, quad)
    }

    private func renderPerspectivePhoto(of bitmap: Bitmap,
                                        quad: ScanBackQuad,
                                        canvasWidth: Int,
                                        canvasHeight: Int,
                                        clipTop: Int = 0,
                                        clipBottom: Int = 0,
                                        clipLeft: Int = 0,
                                        clipRight: Int = 0,
                                        paperLuma: UInt8,
                                        inkLuma: UInt8,
                                        backgroundLuma: UInt8) throws -> CGImage {
        let scale = 3
        let stripW = bitmap.width * scale
        let stripH = bitmap.height * scale
        var stripPixels = [UInt8](repeating: paperLuma, count: stripW * stripH)
        for sy in 0..<stripH {
            let dotY = sy / scale
            for sx in 0..<stripW {
                let dotX = sx / scale
                let clipped = dotY < clipTop || dotY >= bitmap.height - clipBottom || dotX < clipLeft || dotX >= bitmap.width - clipRight
                if !clipped && bitmap[dotX, dotY] {
                    stripPixels[sy * stripW + sx] = inkLuma
                }
            }
        }
        let stripCG = try makeGrayCGImage(width: stripW, height: stripH, pixels: stripPixels)
        let ciStrip = CIImage(cgImage: stripCG)

        let w = CGFloat(canvasWidth), h = CGFloat(canvasHeight)
        func ciPt(_ p: ScanBackPoint) -> CIVector {
            CIVector(x: CGFloat(p.x) * w, y: CGFloat(1.0 - p.y) * h)
        }
        let transform = CIFilter(name: "CIPerspectiveTransform")!
        transform.setValue(ciStrip, forKey: kCIInputImageKey)
        transform.setValue(ciPt(quad.topLeft), forKey: "inputTopLeft")
        transform.setValue(ciPt(quad.topRight), forKey: "inputTopRight")
        transform.setValue(ciPt(quad.bottomRight), forKey: "inputBottomRight")
        transform.setValue(ciPt(quad.bottomLeft), forKey: "inputBottomLeft")

        let bgVal = CGFloat(backgroundLuma) / 255.0
        let bg = CIImage(color: CIColor(red: bgVal, green: bgVal, blue: bgVal, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let composed = transform.outputImage!.composited(over: bg)

        let ctx = CIContext(options: nil)
        return try XCTUnwrap(ctx.createCGImage(composed, from: CGRect(x: 0, y: 0, width: w, height: h)))
    }

    private func applyGaussianBlur(to image: CGImage, radius: Double) throws -> CGImage {
        let ci = CIImage(cgImage: image)
        let clamped = ci.clampedToExtent()
        let blur = CIFilter(name: "CIGaussianBlur")!
        blur.setValue(clamped, forKey: kCIInputImageKey)
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        let out = blur.outputImage!.cropped(to: ci.extent)
        let ctx = CIContext(options: nil)
        return try XCTUnwrap(ctx.createCGImage(out, from: ci.extent))
    }

    private func makeGrayCGImage(width: Int, height: Int, pixels: [UInt8]) throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    private func writePNG(_ image: CGImage, name: String) throws -> URL {
        let url = tempDir.appendingPathComponent(name)
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }
}
#endif
