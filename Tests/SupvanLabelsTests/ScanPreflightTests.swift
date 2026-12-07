import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class ScanPreflightTests: XCTestCase {
    func testValidTwoDotQRAndQuietZonePassesGeometry() throws {
        let template = Template(
            name: "Clean QR",
            lengthMM: 50,
            elements: [
                .qr(.init(x: 16, y: 12, size: 72, data: "A-0042", ecc: "M")),
                .text(.init(x: 112, y: 12, w: 260, h: 40, text: "A-0042", size: 24)),
            ]
        )
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries)
        XCTAssertEqual(report.status, .pass)
        XCTAssertEqual(report.expectedCodes.count, 1)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertEqual(code.kind, .qr)
        XCTAssertGreaterThanOrEqual(code.moduleDots, 2)
        XCTAssertFalse(code.clippedByCanvas)
        XCTAssertFalse(code.clippedByEdgeLoss)
        XCTAssertFalse(code.overlappedByOtherInk)
        XCTAssertFalse(code.quietZone.hasInkIntrusion)
        XCTAssertFalse(code.quietZone.hasEdgeShortfall)
        XCTAssertTrue(report.warnings.isEmpty)
        XCTAssertFalse(report.limitations.isEmpty, "Should document offline geometry limitation when decoder is absent")
    }

    func testQuietZoneInkIntrusionFlagsWarningOrFail() throws {
        // Box border 2 dots away from QR modules intrudes into 4-module quiet zone.
        let template = Template(
            name: "Tight Box QR",
            lengthMM: 50,
            elements: [
                .box(.init(x: 12, y: 12, w: 72, h: 72, thickness: 2)),
                .qr(.init(x: 16, y: 16, size: 64, data: "A-0042", ecc: "M")),
            ]
        )
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertTrue(code.quietZone.hasInkIntrusion)
        XCTAssertEqual(report.status, .fail)
        XCTAssertTrue(report.warnings.contains { $0.contains("quiet zone") })
    }

    func testOvercrowdedOneDotQRFlagsHighRiskAndFailsOnBloomDecodeFailure() throws {
        let longURL = "https://example.com/household/inventory/item/2026/bin/kitchen-pantry/extra-long-url-parameter-to-force-dense-version-qr-code-over-180-characters-0123456789abcdefghijklmnopqrstuvwxyz"
        let template = try XCTUnwrap(StarterTemplates.named("url-qr"))
        let record = ["title": "Long link", "url": longURL]

        // Offline geometry-only flags 1-dot modules.
        let offline = try ScanPreflight.evaluate(template: template, record: record, profile: .eSeries)
        let code = try XCTUnwrap(offline.expectedCodes.first)
        XCTAssertEqual(code.moduleDots, 1)
        XCTAssertNotEqual(offline.status, .pass)
        XCTAssertTrue(offline.warnings.contains { $0.contains("1-dot") })

        // With a decoder where raw decodes but bloom fails, escalates to .fail with guidance.
        let stubDecoder = ClosureBarcodeDecoder(engineName: "Stub") { bitmap in
            if bitmap.height == headDots {
                return [ScanPreflight.DecodedCode(kind: .qr, payload: longURL, boundingBox: code.inkRect)]
            }
            return [] // failed bloom decode
        }
        let withDecoder = try ScanPreflight.evaluate(template: template, record: record, profile: .eSeries, decoder: stubDecoder)
        XCTAssertEqual(withDecoder.status, .fail)
        XCTAssertTrue(withDecoder.warnings.contains { $0.contains("failed simulated thermal bloom") })
        XCTAssertEqual(withDecoder.findings.first?.rawDecodedPayload, longURL)
        XCTAssertNil(withDecoder.findings.first?.bloomDecodedPayload)
    }

    func testEdgeClippedCode128FailsPreflight() throws {
        let template = Template(
            name: "Clipped Code128",
            lengthMM: 25, // 200 dots wide, too narrow for a long Code 128 at moduleDots 2
            elements: [
                .barcode(.init(x: 0, y: 20, h: 40, data: "ASSET-123456789", moduleDots: 2, w: 200)),
            ]
        )
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertTrue(code.clippedByCanvas || code.clippedByEdgeLoss)
        XCTAssertEqual(report.status, .fail)
        XCTAssertTrue(report.warnings.contains { $0.contains("past the label edge") || $0.contains("unprintable edge") })
    }

    func testEdgeLossBandClipsTopQRModulesOnESeries() throws {
        // QR ink placed at y = 0 hits e-series top 2 unprintable rows (ADR 0004).
        let template = Template(
            name: "Top Edge QR",
            lengthMM: 50,
            elements: [
                .qr(.init(x: 20, y: 0, size: 63, data: "A-0042", ecc: "M")), // 21 * 3 = 63, off = 0 -> y = 0
            ]
        )
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertTrue(code.clippedByEdgeLoss)
        XCTAssertEqual(report.status, .fail)
    }

    func testOverlappingLayerInkOnTopOfQRIsDetected() throws {
        let template = Template(
            name: "Obscured QR",
            lengthMM: 50,
            elements: [
                .qr(.init(x: 20, y: 12, size: 72, data: "A-0042", ecc: "M")),
                .box(.init(x: 40, y: 30, w: 20, h: 20, fill: true)),
            ]
        )
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertTrue(code.overlappedByOtherInk)
        XCTAssertEqual(report.status, .fail)
        XCTAssertTrue(report.warnings.contains { $0.contains("draws ink inside the code footprint") })
    }

    func testRotatedQRAndCode128CheckRotatedQuietZoneAxis() throws {
        // Rotated 90-degree Code 128 has vertical scan axis (top & bottom quiet zones).
        // Short 1-char Code 128 at moduleDots = 1: bars width = 46 dots, quiet zones = 10 each -> 66 dots total, fits in 96-dot height!
        let rotatedBarcode = Template(
            name: "Vertical Code128",
            lengthMM: 30,
            elements: [
                .barcode(.init(x: 100, y: 15, h: 32, data: "A", moduleDots: 1, rotation: .clockwise)),
            ]
        )
        let report = try ScanPreflight.evaluate(template: rotatedBarcode, profile: .eSeries)
        let code = try XCTUnwrap(report.expectedCodes.first)
        XCTAssertEqual(code.rotation, .clockwise)
        XCTAssertEqual(code.quietZone.checkedSides, [.top, .bottom])
        XCTAssertFalse(code.clippedByCanvas)
        XCTAssertFalse(code.quietZone.hasInkIntrusion)
        XCTAssertFalse(code.quietZone.hasEdgeShortfall)

        // Add ink 3 dots above the rotated barcode (inside its vertical 10-dot top quiet zone).
        var intruded = rotatedBarcode
        intruded.elements.append(.line(.init(x1: 95, y1: code.inkRect.y - 3, x2: 140, y2: code.inkRect.y - 3, thickness: 2)))
        let intrudedReport = try ScanPreflight.evaluate(template: intruded, profile: .eSeries)
        let intrudedCode = try XCTUnwrap(intrudedReport.expectedCodes.first)
        XCTAssertTrue(intrudedCode.quietZone.hasInkIntrusion)
        XCTAssertEqual(intrudedReport.status, .fail)

        // Rotated QR at all 4 orientations keeps exact bounds and 4-sided quiet zones.
        for rot in [Template.Element.Rotation.upright, .clockwise, .halfTurn, .counterclockwise] {
            let qrTemplate = Template(
                name: "Rotated QR \(rot.rawValue)",
                lengthMM: 50,
                elements: [.qr(.init(x: 20, y: 12, size: 72, data: "ROT-\(rot.rawValue)", ecc: "M", rotation: rot))]
            )
            let qrReport = try ScanPreflight.evaluate(template: qrTemplate, profile: .eSeries)
            let qrCode = try XCTUnwrap(qrReport.expectedCodes.first)
            XCTAssertEqual(qrCode.rotation, rot)
            XCTAssertEqual(qrCode.quietZone.checkedSides, ScanPreflight.Side.allCases)
            XCTAssertEqual(qrReport.status, .pass)
        }
    }

    func testThermalBloomCollapsesOneDotGapAndPreservesTwoDotGap() {
        // Default 0.8-dot thermal bloom (scale 5, radius 2): 1-dot white gap collapses from 5 px to 1 px (20%),
        // while a 2-dot white gap retains 6 of 10 px (60%).
        let oneDot = Bitmap(width: 3, height: 1, data: [1, 0, 1])
        let bloomedOne = ScanPreflight.bloom(oneDot)
        XCTAssertEqual(bloomedOne.width, 15)
        XCTAssertEqual(bloomedOne.height, 5)
        let oneWhiteCount = (0..<15).filter { !bloomedOne[$0, 0] }.count
        XCTAssertEqual(oneWhiteCount, 1)

        let twoDot = Bitmap(width: 6, height: 1, data: [1, 1, 0, 0, 1, 1])
        let bloomedTwo = ScanPreflight.bloom(twoDot)
        let twoWhiteCount = (0..<30).filter { !bloomedTwo[$0, 0] }.count
        XCTAssertEqual(twoWhiteCount, 6)

        // Full 1.0-dot bloom (scale 4, radius 2) closes 1-dot gaps completely.
        let closedOne = ScanPreflight.bloom(oneDot, scale: 4, radiusPixels: 2)
        for x in 0..<12 { XCTAssertTrue(closedOne[x, 0], "Expected 1-dot gap pixel \(x) to close") }
    }

    func testPayloadMismatchFailsPreflight() throws {
        let template = Template(
            name: "Mismatch QR",
            lengthMM: 50,
            elements: [.qr(.init(x: 20, y: 12, size: 72, data: "EXPECTED-1", ecc: "M"))]
        )
        let wrongDecoder = ClosureBarcodeDecoder(engineName: "Stub") { _ in
            [ScanPreflight.DecodedCode(kind: .qr, payload: "DIFFERENT-2", boundingBox: DotRect(x: 20, y: 12, w: 72, h: 72))]
        }
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries, decoder: wrongDecoder)
        XCTAssertEqual(report.status, .fail)
        XCTAssertTrue(report.warnings.contains { $0.contains("DIFFERENT-2") && $0.contains("EXPECTED-1") })
    }
}
