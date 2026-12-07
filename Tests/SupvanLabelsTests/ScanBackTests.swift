import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class ScanBackTests: XCTestCase {
    func testGuidedStripGeometryAndTargetJSONRoundTrip() throws {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        XCTAssertEqual(target.kind, .guidedReferenceStrip)
        XCTAssertEqual(target.lengthMM, 55)
        XCTAssertEqual(target.widthDots, 440)
        XCTAssertEqual(target.heightDots, headDots)
        XCTAssertEqual(target.expectedCodes.count, 2)
        XCTAssertEqual(target.expectedCodes[0].payload, ScanBackReference.GuidedStrip.primaryQRPayload)
        XCTAssertEqual(target.expectedCodes[1].payload, ScanBackReference.GuidedStrip.secondaryQRPayload)

        let bitmap = target.bitmap
        // Verify all four edge staircase outer dots are inked in the reference strip.
        for step in 0..<ScanBackReference.GuidedStrip.staircaseSteps {
            let top = ScanBackReference.GuidedStrip.topStaircaseRect(step: step)
            let bottom = ScanBackReference.GuidedStrip.bottomStaircaseRect(step: step)
            let left = ScanBackReference.GuidedStrip.leftStaircaseRect(step: step)
            let right = ScanBackReference.GuidedStrip.rightStaircaseRect(step: step)
            XCTAssertTrue(bitmap[top.x + top.w / 2, top.y], "Top step \(step) must be inked")
            XCTAssertTrue(bitmap[bottom.x + bottom.w / 2, bottom.y], "Bottom step \(step) must be inked")
            XCTAssertTrue(bitmap[left.x, left.y + left.h / 2], "Left step \(step) must be inked")
            XCTAssertTrue(bitmap[right.x, right.y + right.h / 2], "Right step \(step) must be inked")
        }

        // Verify clean paper swatch has zero ink and solid ink swatch is completely filled.
        let paper = ScanBackReference.GuidedStrip.cleanPaperPatch
        for y in paper.y..<paper.bottom {
            for x in paper.x..<paper.right {
                XCTAssertFalse(bitmap[x, y], "Clean paper swatch must remain blank at (\(x), \(y))")
            }
        }
        let ink = ScanBackReference.GuidedStrip.solidInkPatch
        for y in ink.y..<ink.bottom {
            for x in ink.x..<ink.right {
                XCTAssertTrue(bitmap[x, y], "Solid ink swatch must be inked at (\(x), \(y))")
            }
        }

        // Lossless JSON round trip.
        let encoded = try target.encodeJSON()
        let decoded = try ScanBackTarget.decodeJSON(encoded)
        XCTAssertEqual(decoded, target)
    }

    func testWordAlignmentAloneKeepsOpticalMeasurementsUnavailable() {
        let reference = ScanBackReference.GuidedStrip.target(profile: .eSeries).bitmap
        let target = ScanBackTarget.fromBitmap(reference, name: "Pantry")
        let blank = ScanBackGrayscale(width: reference.width, height: reference.height,
                                      pixels: Array(repeating: 255, count: reference.width * reference.height))
        let analysis = ScanBackEvaluator.evaluate(target: target, rectified: blank, alignmentMode: .printedText,
                                                  quad: .fullImage, decodedCodes: [], decoderEngine: nil)
        XCTAssertEqual(analysis.measured.alignmentSummary, "Text matched · dots unconfirmed")
        XCTAssertFalse(analysis.measured.referenceFound)
        XCTAssertNil(analysis.measured.edgeClipping.measuredEdgeLoss)
        XCTAssertNil(analysis.measured.contrast)
    }

    func testImportedReferencesRequireSupportedSchemaGeometryAndGuidedArtwork() throws {
        let strip = ScanBackReference.GuidedStrip.target()
        var incoming = strip
        incoming.schema = "future-version"
        XCTAssertThrowsError(try ScanBackTarget.decodeJSON(incoming.encodeJSON()))
        incoming = strip
        incoming.lengthMM += 1
        XCTAssertThrowsError(try ScanBackTarget.decodeJSON(incoming.encodeJSON()))
        incoming = strip
        incoming.expectedCodes = []
        XCTAssertThrowsError(try ScanBackTarget.decodeJSON(incoming.encodeJSON()))
        incoming.kind = .importedReference
        XCTAssertEqual(try ScanBackTarget.decodeJSON(incoming.encodeJSON()), incoming)
    }

    func testQuadValidationRejectsBowtieAndDegenerateQuads() {
        let valid = ScanBackQuad.defaultInset(0.1, 0.2)
        XCTAssertTrue(valid.isValid)
        XCTAssertEqual(valid.rotated180.topLeft, valid.bottomRight)
        XCTAssertEqual(valid.rotated180.bottomRight, valid.topLeft)

        let bowtie = ScanBackQuad(
            topLeft: ScanBackPoint(x: 0.1, y: 0.1),
            topRight: ScanBackPoint(x: 0.9, y: 0.9),
            bottomRight: ScanBackPoint(x: 0.9, y: 0.1),
            bottomLeft: ScanBackPoint(x: 0.1, y: 0.9)
        )
        XCTAssertFalse(bowtie.isValid)

        let collapsed = ScanBackQuad(
            topLeft: ScanBackPoint(x: 0.5, y: 0.5),
            topRight: ScanBackPoint(x: 0.5, y: 0.5),
            bottomRight: ScanBackPoint(x: 0.5, y: 0.5),
            bottomLeft: ScanBackPoint(x: 0.5, y: 0.5)
        )
        XCTAssertFalse(collapsed.isValid)

        let aspect = ScanBackQuad.fullImage.pixelAspectRatio(imageWidth: 880, imageHeight: 192)
        XCTAssertEqual(aspect, 880.0 / 192.0, accuracy: 0.001)
    }

    func testPureEvaluatorMeasuresKnownEdgeClippingAndStrongContrast() {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        let rectified = synthesizeGrayscale(
            from: target.bitmap,
            scale: 4,
            clipTop: 2, clipBottom: 0, clipLeft: 2, clipRight: 1,
            paperLuma: 242, inkLuma: 28
        )
        let decoded = [
            ScanPreflight.DecodedCode(kind: .qr, payload: ScanBackReference.GuidedStrip.primaryQRPayload),
            ScanPreflight.DecodedCode(kind: .qr, payload: ScanBackReference.GuidedStrip.secondaryQRPayload),
        ]

        let analysis = ScanBackEvaluator.evaluate(
            target: target,
            rectified: rectified,
            alignmentMode: .automaticRectangle,
            quad: .defaultInset(),
            decodedCodes: decoded,
            decoderEngine: "Test Decoder"
        )

        XCTAssertTrue(analysis.measured.referenceFound)
        XCTAssertEqual(analysis.measured.overallConfidence, .high)
        XCTAssertEqual(analysis.measured.fiducialsDetected, 4)
        XCTAssertEqual(analysis.measured.edgeClipping.measuredEdgeLoss, EdgeLoss(top: 2, bottom: 0, left: 2, right: 1))
        XCTAssertEqual(analysis.measured.contrast?.classification, .strong)
        XCTAssertEqual(analysis.measured.contrast?.blurDetected, false)
        XCTAssertFalse(analysis.hasCodeMismatch)
        XCTAssertFalse(analysis.hasMissingCodes)
        XCTAssertTrue(analysis.suggestions.allSatisfy { !$0.appliedToHardware })
    }

    func testPureEvaluatorFlagsLowContrastAndBlurWithoutModifyingHardware() {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        // Faint print (paper 235, ink 192 -> delta ~0.17)
        let faint = synthesizeGrayscale(from: target.bitmap, scale: 4, paperLuma: 235, inkLuma: 192)
        let faintAnalysis = ScanBackEvaluator.evaluate(
            target: target,
            rectified: faint,
            alignmentMode: .manualCorners,
            quad: .defaultInset(),
            decodedCodes: [],
            decoderEngine: "Test Decoder"
        )
        XCTAssertTrue(faintAnalysis.measured.referenceFound)
        XCTAssertEqual(faintAnalysis.measured.contrast?.classification, .faint)
        XCTAssertTrue(faintAnalysis.suggestions.contains { $0.category == .density && !$0.appliedToHardware })
        XCTAssertTrue(faintAnalysis.limits.contains { $0.contains("never writes an uncalibrated density") })

        // Blurred image via box blur
        let crisp = synthesizeGrayscale(from: target.bitmap, scale: 4, paperLuma: 245, inkLuma: 25)
        let blurred = boxBlur(crisp, radius: 5)
        let blurAnalysis = ScanBackEvaluator.evaluate(
            target: target,
            rectified: blurred,
            alignmentMode: .automaticRectangle,
            quad: .defaultInset(),
            decodedCodes: [],
            decoderEngine: "Test Decoder"
        )
        XCTAssertTrue(blurAnalysis.measured.contrast?.blurDetected == true || !blurAnalysis.measured.referenceFound)
        XCTAssertLessThanOrEqual(blurAnalysis.measured.overallConfidence, .low)
    }

    func testPureEvaluatorReportsMissingReferenceAndQRPayloadMismatch() {
        let target = ScanBackReference.GuidedStrip.target(profile: .eSeries)
        let blank = ScanBackGrayscale(width: target.widthDots * 4, height: target.heightDots * 4,
                                      pixels: [UInt8](repeating: 210, count: target.widthDots * 4 * target.heightDots * 4))
        let missing = ScanBackEvaluator.evaluate(
            target: target,
            rectified: blank,
            alignmentMode: .automaticRectangle,
            quad: .defaultInset(),
            decodedCodes: [],
            decoderEngine: "Test Decoder"
        )
        XCTAssertFalse(missing.measured.referenceFound)
        XCTAssertEqual(missing.measured.overallConfidence, .unavailable)
        XCTAssertNil(missing.measured.edgeClipping.measuredEdgeLoss)
        XCTAssertNil(missing.measured.contrast)

        let crisp = synthesizeGrayscale(from: target.bitmap, scale: 4, paperLuma: 245, inkLuma: 20)
        let wrongQR = [
            ScanPreflight.DecodedCode(kind: .qr, payload: "WRONG-QR-PAYLOAD"),
            ScanPreflight.DecodedCode(kind: .qr, payload: ScanBackReference.GuidedStrip.secondaryQRPayload),
        ]
        let mismatch = ScanBackEvaluator.evaluate(
            target: target,
            rectified: crisp,
            alignmentMode: .automaticRectangle,
            quad: .defaultInset(),
            decodedCodes: wrongQR,
            decoderEngine: "Test Decoder"
        )
        XCTAssertTrue(mismatch.hasCodeMismatch)
        XCTAssertTrue(mismatch.measured.codeComparisons.contains { $0.outcome == .payloadMismatch && $0.decodedPayload == "WRONG-QR-PAYLOAD" })
    }

    func testPortableUnitReportContainsNoPrivateIDsOrNonSyntheticPayloads() throws {
        let template = try XCTUnwrap(StarterTemplates.named("wifi-qr"))
        let secretRecord = ["ssid": "StudioGuest", "password": "SuperSecretWifiPassword-991"]
        let target = try ScanBackTarget.fromTemplate(template, record: secretRecord, profile: .eSeries)
        let rectified = synthesizeGrayscale(from: target.bitmap, scale: 4, paperLuma: 245, inkLuma: 24)
        let expectedQRPayload = try XCTUnwrap(target.expectedCodes.first?.payload)
        let decoded = [ScanPreflight.DecodedCode(kind: .qr, payload: expectedQRPayload)]
        let analysis = ScanBackEvaluator.evaluate(
            target: target,
            rectified: rectified,
            alignmentMode: .automaticRectangle,
            quad: .defaultInset(),
            decodedCodes: decoded,
            decoderEngine: "Test Decoder"
        )

        let fakeBTUUID = "12345678-90AB-CDEF-1234-567890ABCDEF"
        let fakeRollTag = "0123456789ABCDEF"
        let fakeHomePath = "/Users/alex/Desktop/private-strip.png"
        let printer = ScanBackUnitReport.PrinterSummary(
            model: "G15 \(fakeBTUUID) \(fakeRollTag) \(fakeHomePath)",
            firmware: 1,
            reportedDotsPerMM: 8.0,
            profile: .eSeries,
            tapeKind: .continuous,
            tapeWidthMM: 15,
            tapeLengthMM: 0,
            operatorNotedDensity: 5,
            simulatedPrinter: false
        )

        let report = ScanBackUnitReport(analysis: analysis, printer: printer, generatedDateISO: "2026-12-06T18:00:00Z")
        let md = report.markdown()
        let jsonText = String(decoding: try report.jsonData(), as: UTF8.self)

        for output in [md, jsonText] {
            XCTAssertFalse(output.contains(fakeBTUUID), "UUID must not leak into portable report")
            XCTAssertFalse(output.contains(fakeRollTag), "Roll chip tag must not leak into portable report")
            XCTAssertFalse(output.contains(fakeHomePath), "Local user path must not leak into portable report")
            XCTAssertFalse(output.contains("SuperSecretWifiPassword-991"), "Private QR payload must be redacted in portable report")
            XCTAssertFalse(output.contains("StudioGuest"), "Private SSID must not appear in portable report")
        }
        XCTAssertFalse(report.hardwareSettingsModified)
    }

    // MARK: Synthetic Helpers

    private func synthesizeGrayscale(from bitmap: Bitmap,
                                     scale: Int,
                                     clipTop: Int = 0,
                                     clipBottom: Int = 0,
                                     clipLeft: Int = 0,
                                     clipRight: Int = 0,
                                     paperLuma: UInt8,
                                     inkLuma: UInt8) -> ScanBackGrayscale {
        let w = bitmap.width * scale
        let h = bitmap.height * scale
        var pixels = [UInt8](repeating: paperLuma, count: w * h)
        for py in 0..<h {
            let y = py / scale
            for px in 0..<w {
                let x = px / scale
                let clipped = y < clipTop || y >= bitmap.height - clipBottom || x < clipLeft || x >= bitmap.width - clipRight
                if !clipped && bitmap[x, y] {
                    pixels[py * w + px] = inkLuma
                }
            }
        }
        return ScanBackGrayscale(width: w, height: h, pixels: pixels)
    }

    private func boxBlur(_ image: ScanBackGrayscale, radius: Int) -> ScanBackGrayscale {
        guard radius > 0 else { return image }
        let w = image.width, h = image.height
        var temp = [Double](repeating: 0, count: w * h)
        let span = Double(2 * radius + 1)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0.0
                for dx in -radius...radius {
                    let sx = min(w - 1, max(0, x + dx))
                    sum += Double(image.pixels[y * w + sx])
                }
                temp[y * w + x] = sum / span
            }
        }
        var out = [UInt8](repeating: 255, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                var sum = 0.0
                for dy in -radius...radius {
                    let sy = min(h - 1, max(0, y + dy))
                    sum += temp[sy * w + x]
                }
                out[y * w + x] = UInt8(min(255, max(0, Int(sum / span))))
            }
        }
        return ScanBackGrayscale(width: w, height: h, pixels: out)
    }
}
