#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers
import XCTest
@testable import SupvanMac

final class LocalCaptureAnalyzerTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-capture-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    // MARK: - Synthetic Image & PDF Helpers

    private func makeBitmapCGImage(_ bitmap: Bitmap, scale: Int = 4, padding: Int = 24) throws -> CGImage {
        let w = bitmap.width * scale + 2 * padding
        let h = bitmap.height * scale + 2 * padding
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap.data[y * bitmap.width + x] != 0 {
                for dy in 0..<scale {
                    for dx in 0..<scale {
                        let px = padding + x * scale + dx
                        let py = padding + y * scale + dy
                        let i = (py * w + px) * 4
                        rgba[i] = 0; rgba[i + 1] = 0; rgba[i + 2] = 0; rgba[i + 3] = 255
                    }
                }
            }
        }
        return try cgImageFromRGBA(rgba, width: w, height: h)
    }

    private func rotate90Clockwise(_ image: CGImage) throws -> CGImage {
        let newW = image.height
        let newH = image.width
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: newW, height: newH, bitsPerComponent: 8,
                                  bytesPerRow: newW * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LocalCaptureError.cropFailed
        }
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: newW, height: newH))
        ctx.translateBy(x: CGFloat(newW) / 2, y: CGFloat(newH) / 2)
        ctx.rotate(by: -.pi / 2)
        ctx.draw(image, in: CGRect(x: -CGFloat(image.width) / 2, y: -CGFloat(image.height) / 2,
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
        return try XCTUnwrap(ctx.makeImage())
    }

    private func cgImageFromRGBA(_ rgba: [UInt8], width: Int, height: Int) throws -> CGImage {
        let data = Data(rgba)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }

    private func writePNG(_ image: CGImage, to url: URL) throws {
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
    }

    private func drawCanvas(width: Int, height: Int, _ draw: (CGContext) -> Void) throws -> CGImage {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(ctx)
        return try XCTUnwrap(ctx.makeImage())
    }

    private func drawText(_ text: String, at point: CGPoint, fontSize: CGFloat, in ctx: CGContext) {
        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, fontSize, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let attributed = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attributed)
        ctx.saveGState()
        ctx.textPosition = point
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    // MARK: - Tests

    func testSyntheticImageOCRAndExactQRPayloadPreservedWithoutModifyingOriginal() throws {
        let expectedQR = "https://example.local/bin?id=042&ref=A1-B"
        let qrTemplate = Template(name: "QR", lengthMM: 22, elements: [
            .qr(.init(x: 8, y: 4, size: 88, data: expectedQR, ecc: "M", includesQuietZone: true))
        ])
        let qrBitmap = try Renderer.render(qrTemplate).bitmap
        let qrCG = try makeBitmapCGImage(qrBitmap, scale: 3, padding: 12)

        let synthetic = try drawCanvas(width: 900, height: 320) { ctx in
            ctx.draw(qrCG, in: CGRect(x: 30, y: 30, width: 260, height: 260))
            drawText("SPARE CABLES", at: CGPoint(x: 330, y: 185), fontSize: 54, in: ctx)
            drawText("DRAWER 04", at: CGPoint(x: 330, y: 105), fontSize: 40, in: ctx)
        }

        let pngURL = tempDir.appendingPathComponent("synthetic-label.png")
        try writePNG(synthetic, to: pngURL)
        let originalBytes = try Data(contentsOf: pngURL)

        let source = try LocalCaptureSource(url: pngURL)
        XCTAssertEqual(source.pageCount, 1)
        XCTAssertFalse(source.isPDF)
        let page = try source.renderPage(index: 0)
        let analysis = try LocalCaptureAnalyzer.analyze(page, crop: .full)

        XCTAssertEqual(analysis.barcodes.first?.symbology, .qr)
        XCTAssertEqual(analysis.barcodes.first?.payload, expectedQR)
        XCTAssertEqual(analysis.suggestedDraft.barcodePayload, expectedQR)
        XCTAssertEqual(analysis.suggestedDraft.barcodeKind, .qr)

        let joinedOCR = analysis.textBlocks.map(\.text).joined(separator: " ").uppercased()
        XCTAssertTrue(joinedOCR.contains("SPARE") && joinedOCR.contains("CABLES"), "Expected SPARE CABLES in OCR: \(joinedOCR)")
        for block in analysis.textBlocks {
            let cropImg = analysis.textBlockCrops[block.id]
            XCTAssertNotNil(cropImg, "Expected source crop thumbnail next to OCR text block")
            XCTAssertGreaterThan(cropImg?.width ?? 0, 4)
            XCTAssertGreaterThan(cropImg?.height ?? 0, 4)
        }

        // Original source file on disk must remain byte-for-byte intact.
        XCTAssertEqual(try Data(contentsOf: pngURL), originalBytes)
    }

    func testRotatedCode128AndRotatedQRBarcodesDecodeVerbatimAndReencodeCleanly() throws {
        let codePayload = "INV-2026-091"
        let barTemplate = Template(name: "Bar", lengthMM: 65, elements: [
            .barcode(.init(x: 16, y: 12, h: 72, data: codePayload, symbology: "code128", moduleDots: 2))
        ])
        let barBitmap = try Renderer.render(barTemplate).bitmap
        let barUpright = try makeBitmapCGImage(barBitmap, scale: 3, padding: 36)
        let barRotated90 = try rotate90Clockwise(barUpright)

        let barAnalysis = try LocalCaptureAnalyzer.analyze(barRotated90, crop: .full)
        let decodedBar = try XCTUnwrap(barAnalysis.barcodes.first { $0.symbology == .code128 },
                                       "Expected rotated Code 128 to decode")
        XCTAssertEqual(decodedBar.payload, codePayload)
        XCTAssertEqual(barAnalysis.suggestedDraft.barcodePayload, codePayload)
        XCTAssertEqual(barAnalysis.suggestedDraft.barcodeKind, .code128)

        // Re-encode verbatim into native 1-bit template and verify Vision decodes the exact payload back.
        let nativeTemplate = try barAnalysis.suggestedDraft.buildTemplate(profile: .eSeries)
        let nativeBitmap = try Renderer.render(nativeTemplate).bitmap
        let roundTrip = try VisionBarcodeScanner.decode(nativeBitmap)
        XCTAssertTrue(roundTrip.contains { $0.symbology == .code128 && $0.payload == codePayload },
                      "Expected native re-encoded Code 128 to scan cleanly with exact payload")

        // Also test a 90°-rotated QR code.
        let qrPayload = "ROTATED:QR/90"
        let qrTemplate = Template(name: "QR", lengthMM: 22, elements: [
            .qr(.init(x: 8, y: 4, size: 88, data: qrPayload, ecc: "M", includesQuietZone: true))
        ])
        let qrUpright = try makeBitmapCGImage(try Renderer.render(qrTemplate).bitmap, scale: 3, padding: 28)
        let qrRotated90 = try rotate90Clockwise(qrUpright)
        let qrAnalysis = try LocalCaptureAnalyzer.analyze(qrRotated90, crop: .full)
        XCTAssertTrue(qrAnalysis.barcodes.contains { $0.symbology == .qr && $0.payload == qrPayload })
    }

    func testUserSelectedCropIsolatesTargetRegion() throws {
        let leftQR = try makeBitmapCGImage(
            try Renderer.render(Template(name: "L", lengthMM: 22, elements: [
                .qr(.init(x: 8, y: 4, size: 88, data: "LEFT-CODE-1", ecc: "M", includesQuietZone: true))
            ])).bitmap, scale: 3, padding: 16
        )
        let rightQR = try makeBitmapCGImage(
            try Renderer.render(Template(name: "R", lengthMM: 22, elements: [
                .qr(.init(x: 8, y: 4, size: 88, data: "RIGHT-CODE-2", ecc: "M", includesQuietZone: true))
            ])).bitmap, scale: 3, padding: 16
        )

        let combined = try drawCanvas(width: 800, height: 340) { ctx in
            ctx.draw(leftQR, in: CGRect(x: 40, y: 40, width: 260, height: 260))
            ctx.draw(rightQR, in: CGRect(x: 480, y: 40, width: 260, height: 260))
        }

        let rightHalf = NormalizedCropRect(x: 0.5, y: 0.0, width: 0.5, height: 1.0)
        let analysis = try LocalCaptureAnalyzer.analyze(combined, crop: rightHalf)
        XCTAssertEqual(analysis.barcodes.map(\.payload), ["RIGHT-CODE-2"])
    }

    func testMultiPagePDFRenderingAndLabelSheetSegmentationPreserveOriginal() throws {
        let pdfURL = tempDir.appendingPathComponent("sheet-sample.pdf")
        let qrA = try makeBitmapCGImage(
            try Renderer.render(Template(name: "A", lengthMM: 22, elements: [
                .qr(.init(x: 8, y: 4, size: 88, data: "PDF-P1-A", ecc: "M", includesQuietZone: true))
            ])).bitmap, scale: 3, padding: 12
        )
        let qrB = try makeBitmapCGImage(
            try Renderer.render(Template(name: "B", lengthMM: 22, elements: [
                .qr(.init(x: 8, y: 4, size: 88, data: "PDF-P1-B", ecc: "M", includesQuietZone: true))
            ])).bitmap, scale: 3, padding: 12
        )
        let page2Bar = try makeBitmapCGImage(
            try Renderer.render(Template(name: "P2", lengthMM: 60, elements: [
                .barcode(.init(x: 16, y: 12, h: 72, data: "PDF-PAGE-2", symbology: "code128", moduleDots: 2))
            ])).bitmap, scale: 3, padding: 16
        )

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 300)
        let pdfCtx = try XCTUnwrap(CGContext(pdfURL as CFURL, mediaBox: &mediaBox, nil))

        // Page 1: Two clearly separated sticker regions side by side.
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        pdfCtx.fill(mediaBox)
        pdfCtx.draw(qrA, in: CGRect(x: 40, y: 60, width: 170, height: 170))
        pdfCtx.draw(qrB, in: CGRect(x: 380, y: 60, width: 170, height: 170))
        pdfCtx.endPDFPage()

        // Page 2: Single Code 128 label.
        pdfCtx.beginPDFPage(nil)
        pdfCtx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        pdfCtx.fill(mediaBox)
        pdfCtx.draw(page2Bar, in: CGRect(x: 60, y: 90, width: 490, height: 120))
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        let originalPDFBytes = try Data(contentsOf: pdfURL)

        let source = try LocalCaptureSource(url: pdfURL)
        XCTAssertTrue(source.isPDF)
        XCTAssertEqual(source.pageCount, 2)

        // Segment Page 1 automatically and decode each segment independently.
        let page1Image = try source.renderPage(index: 0, dpi: 150)
        let segments = LocalCaptureAnalyzer.segmentSheet(page1Image, pageIndex: 0, mode: .automatic)
        XCTAssertEqual(segments.count, 2, "Expected 2 distinct label regions on PDF page 1")

        let seg1Analysis = try LocalCaptureAnalyzer.analyze(page1Image, crop: segments[0].crop)
        let seg2Analysis = try LocalCaptureAnalyzer.analyze(page1Image, crop: segments[1].crop)
        XCTAssertEqual(seg1Analysis.barcodes.map(\.payload), ["PDF-P1-A"])
        XCTAssertEqual(seg2Analysis.barcodes.map(\.payload), ["PDF-P1-B"])

        // Page 2 renders and decodes its Code 128 barcode verbatim.
        let page2Image = try source.renderPage(index: 1, dpi: 150)
        let page2Analysis = try LocalCaptureAnalyzer.analyze(page2Image, crop: .full)
        XCTAssertTrue(page2Analysis.barcodes.contains { $0.symbology == .code128 && $0.payload == "PDF-PAGE-2" })

        // Original PDF must remain untouched.
        XCTAssertEqual(try Data(contentsOf: pdfURL), originalPDFBytes)
    }

    func testPreparedArtworkFromCroppedCGImageSupportsAllModes() throws {
        let synthetic = try drawCanvas(width: 400, height: 100) { ctx in
            ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 40, y: 20, width: 320, height: 60))
        }
        for mode in ArtworkMode.allCases {
            let dots = try ArtworkPreparer.prepare(cgImage: synthetic, heightDots: 88, mode: mode, threshold: 144)
            XCTAssertEqual(dots.height, 88)
            XCTAssertGreaterThan(dots.width, 0)
            XCTAssertTrue(dots.data.contains(1), "Mode \(mode) should render ink dots")
        }
    }
}
#endif
