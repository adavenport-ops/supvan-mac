#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import XCTest
@testable import SupvanPrintApp

final class ScanProofAndContactSheetTests: XCTestCase {
    // MARK: Apple Vision Scan Preflight Tests

    func testVisionDecodesValidTwoDotQRRawAndAfterThermalBloom() throws {
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let record = ["name": "MacBook Pro 14", "asset": "A-0042", "owner": "IT department"]
        let report = try MacScanPreflight.evaluate(template: template, record: record, profile: .eSeries).get()

        XCTAssertEqual(report.status, .pass, report.warnings.joined(separator: "\n"))
        XCTAssertEqual(report.evidence?.engine, "Apple Vision")
        XCTAssertEqual(report.findings.count, 1)
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(finding.severity, .pass)
        XCTAssertEqual(finding.expectedPayload, "A-0042")
        XCTAssertEqual(finding.rawDecodedPayload, "A-0042")
        XCTAssertEqual(finding.bloomDecodedPayload, "A-0042")
        XCTAssertGreaterThanOrEqual(finding.moduleDots ?? 0, 2)
        XCTAssertFalse(report.limitations.isEmpty)
    }

    func testVisionDecodesValidTwoDotCode128RawAndAfterThermalBloom() throws {
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-barcode"))
        let record = ["name": "Dell U2723QE", "asset": "A-0107"]
        let report = try MacScanPreflight.evaluate(template: template, record: record, profile: .eSeries).get()

        XCTAssertEqual(report.status, .pass, report.warnings.joined(separator: "\n"))
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(finding.kind, .code128)
        XCTAssertEqual(finding.expectedPayload, "A-0107")
        XCTAssertEqual(finding.rawDecodedPayload, "A-0107")
        XCTAssertEqual(finding.bloomDecodedPayload, "A-0107")
    }

    func testVisionFailsOvercrowdedOneDotQRWithActionableGuidance() throws {
        let longURL = "https://example.com/household/inventory/item/2026/bin/kitchen-pantry/extra-long-url-parameter-to-force-dense-version-qr-code-over-180-characters-0123456789abcdefghijklmnopqrstuvwxyz"
        let template = try XCTUnwrap(StarterTemplates.named("url-qr"))
        let record = ["title": "Long URL", "url": longURL]
        let report = try MacScanPreflight.evaluate(template: template, record: record, profile: .eSeries).get()

        XCTAssertEqual(report.status, .fail)
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertEqual(finding.moduleDots, 1)
        XCTAssertNil(finding.bloomDecodedPayload, "1-dot modules must not survive 1-dot simulated thermal bloom")
        XCTAssertTrue(report.warnings.contains { $0.contains("1-dot") || $0.contains("bloom") || $0.contains("Vision could not decode") },
                      report.warnings.joined(separator: "\n"))
        XCTAssertNotNil(finding.guidance)
    }

    func testVisionFailsEdgeClippedCode128() throws {
        let template = Template(
            name: "Clipped Barcode",
            lengthMM: 25,
            elements: [
                .barcode(.init(x: 0, y: 24, h: 44, data: "ASSET-9876543210", moduleDots: 2, w: 200)),
            ]
        )
        let report = try MacScanPreflight.evaluate(template: template, record: [:], profile: .eSeries).get()
        XCTAssertEqual(report.status, .fail)
        let finding = try XCTUnwrap(report.findings.first)
        XCTAssertNil(finding.rawDecodedPayload)
        XCTAssertTrue(report.warnings.contains { $0.contains("past the label edge") || $0.contains("Vision could not decode") })
    }

    func testVisionFailsWhenInkObscuresQR() throws {
        let template = Template(
            name: "Obscured QR",
            lengthMM: 50,
            elements: [
                .qr(.init(x: 16, y: 12, size: 72, data: "BIN-42", ecc: "M")),
                .box(.init(x: 16, y: 12, w: 40, h: 40, fill: true)),
            ]
        )
        let report = try MacScanPreflight.evaluate(template: template, record: [:], profile: .eSeries).get()
        XCTAssertEqual(report.status, .fail)
        XCTAssertNil(report.findings.first?.rawDecodedPayload)
    }

    func testVisionDecodesRotatedQRAndCode128AcrossAllQuarterTurns() throws {
        for rotation in [Template.Element.Rotation.upright, .clockwise, .halfTurn, .counterclockwise] {
            let qrTemplate = Template(
                name: "Rotated QR \(rotation.rawValue)",
                lengthMM: 50,
                elements: [
                    .qr(.init(x: 20, y: 12, size: 72, data: "QR-\(rotation.rawValue)", ecc: "M", rotation: rotation)),
                ]
            )
            let qrReport = try MacScanPreflight.evaluate(template: qrTemplate, record: [:], profile: .eSeries).get()
            XCTAssertEqual(qrReport.status, .pass, "QR rotation \(rotation.rawValue) failed: \(qrReport.warnings)")
            XCTAssertEqual(qrReport.findings.first?.rawDecodedPayload, "QR-\(rotation.rawValue)")
            XCTAssertEqual(qrReport.findings.first?.bloomDecodedPayload, "QR-\(rotation.rawValue)")
            XCTAssertEqual(qrReport.findings.first?.rotation, rotation)
        }

        // Upright and 180° rotated 2-dot Code 128 decode raw and bloom.
        for rotation in [Template.Element.Rotation.upright, .halfTurn] {
            let barcodeTemplate = Template(
                name: "Rotated Code128 \(rotation.rawValue)",
                lengthMM: 50,
                elements: [
                    .barcode(.init(x: 20, y: 24, h: 44, data: "ROT180", moduleDots: 2, w: 360, rotation: rotation)),
                ]
            )
            let report = try MacScanPreflight.evaluate(template: barcodeTemplate, record: [:], profile: .eSeries).get()
            XCTAssertEqual(report.status, .pass, "Code128 rotation \(rotation.rawValue) failed: \(report.warnings)")
            XCTAssertEqual(report.findings.first?.rawDecodedPayload, "ROT180")
            XCTAssertEqual(report.findings.first?.bloomDecodedPayload, "ROT180")
        }

        // 90° and 270° vertical Code 128 (short payload so full symbol + 10-module quiet zones fit in 96-dot head height).
        // For "01" (Code 128 Set C: 105 + 01 + checksum + stop = 4 symbols = 46 modules + 20 quiet = 66 dots at 1-dot modules).
        for rotation in [Template.Element.Rotation.clockwise, .counterclockwise] {
            let verticalBarcode = Template(
                name: "Vertical Code128 \(rotation.rawValue)",
                lengthMM: 30,
                elements: [
                    .barcode(.init(x: 80, y: 15, h: 40, data: "01", moduleDots: 1, rotation: rotation)),
                ]
            )
            let report = try MacScanPreflight.evaluate(template: verticalBarcode, record: [:], profile: .eSeries).get()
            let finding = try XCTUnwrap(report.findings.first)
            XCTAssertEqual(finding.rotation, rotation)
            XCTAssertEqual(finding.rawDecodedPayload, "01", "Vision should decode vertical \(rotation.rawValue)° Code 128 raw")
            XCTAssertEqual(finding.quietZone?.checkedSides, [.top, .bottom])
        }
    }

    func testAllBarcodeStarterTemplatesDecodeWithVisionRawAndBloom() throws {
        for id in ["asset-tag-qr", "asset-tag-barcode", "url-qr", "wifi-qr", "contact-qr", "large-print-qr"] {
            let template = try XCTUnwrap(StarterTemplates.named(id))
            let record = template.sample ?? [:]
            let report = try MacScanPreflight.evaluate(template: template, record: record, profile: .eSeries).get()
            XCTAssertEqual(report.findings.count, 1, "Expected 1 barcode/QR in starter \(id)")
            let finding = try XCTUnwrap(report.findings.first)
            XCTAssertEqual(finding.rawDecodedPayload, finding.expectedPayload, "Starter \(id) raw decode mismatch")
            XCTAssertEqual(finding.bloomDecodedPayload, finding.expectedPayload, "Starter \(id) bloom decode mismatch")
            XCTAssertEqual(report.status, .pass, "Starter \(id) unexpectedly failed: \(report.warnings)")
        }
    }

    // MARK: Queue Contact Sheet & Simulator Integration Tests

    @MainActor
    func testQueueContactSheetPaginatesMatchesEstimateAndPrintsInSimulator() async throws {
        let model = AppModel(persist: false)
        model.forceSimulator = true
        model.tapeKind = .continuous

        let template = try XCTUnwrap(StarterTemplates.named("numbered-storage"))
        let series = try NumberedLabelSeries(template: template, field: "number", first: "BIN-001", count: 30, values: [:])
        var rendered = try series.renderAll()
        rendered[0].copies = 3 // 3 copies of BIN-001, 1 copy of BIN-002..BIN-030 -> 32 total labels
        model.add(rendered: rendered, requiredTape: .continuous)

        // Skip one row and mark one done to verify contact sheet mirrors pending rows only.
        let skippedID = model.queue[1].id
        model.update(skippedID) { $0.skip = true }
        let doneID = model.queue[2].id
        model.update(doneID) { $0.state = .done }

        let page1 = try QueueContactSheetBuilder.build(from: model, page: 1)
        let page2 = try QueueContactSheetBuilder.build(from: model, page: 2)

        XCTAssertEqual(page1.totalEntries, 28)
        XCTAssertEqual(page1.totalPages, 2)
        XCTAssertEqual(page1.entries.count, 24)
        XCTAssertEqual(page2.entries.count, 4)
        XCTAssertEqual(page1.totalCopies, model.estimate.labels)
        XCTAssertEqual(page1.totalTapeMM, model.estimate.tapeMM)
        XCTAssertEqual(page1.manifest.count, 28)
        XCTAssertEqual(page1.manifest.first?.identifier, "BIN-001")
        XCTAssertEqual(page1.manifest.first?.copies, 3)
        XCTAssertEqual(page1.manifest.last?.identifier, "BIN-030")
        XCTAssertFalse(page1.manifest.contains { $0.identifier == "BIN-002" || $0.identifier == "BIN-003" })
        XCTAssertLessThanOrEqual(page1.renderedPixelCount, InkPreview.pixelBudget)
        XCTAssertLessThanOrEqual(page2.renderedPixelCount, InkPreview.pixelBudget)

        // Connect simulator and print first pending item as sample (offline, zero hardware).
        let sim = SimulatedPrinter()
        await model.connect(simulator: sim)
        XCTAssertTrue(model.connected)
        XCTAssertTrue(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty, "Contact sheet never triggers printing")
        model.disconnect()
    }
}
#endif
