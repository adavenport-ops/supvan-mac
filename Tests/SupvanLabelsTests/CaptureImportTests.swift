import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class CaptureImportTests: XCTestCase {
    private let inventoryTemplate = Template(name: "Inventory", lengthMM: 45, elements: [
        .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
        .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}")),
    ])

    func testTSVParsingReusesSpreadsheetMappingAndPreservesCells() throws {
        let raw = "\u{FEFF}title\tcode\tNotes\r\nPliers\tP-001\t\"Top\tdrawer\"\r\nHammer\tH-003\tBench\r\n\t\t\r\n"
        let detected = CapturedTableParser.detectTSV(raw)
        XCTAssertEqual(detected?.columnCount, 3)
        XCTAssertEqual(detected?.rowCount, 2)
        XCTAssertEqual(detected?.headers, ["title", "code", "Notes"])

        let table = try CapturedTableParser.parseTSV(raw)
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.cell(row: 1, column: 2), "Top\tdrawer")

        let mapping = SpreadsheetMapping.suggested(template: inventoryTemplate, table: table, values: [:])
        let batch = LabelBatch(template: inventoryTemplate, table: table, values: [:], mapping: mapping)
        XCTAssertTrue(batch.missingBindings.isEmpty)
        XCTAssertEqual(try batch.record(row: 1), ["title": "Pliers", "code": "P-001"])
        XCTAssertEqual(try batch.record(row: 2), ["title": "Hammer", "code": "H-003"])
        let rendered = try batch.render(rows: 1...2)
        XCTAssertEqual(rendered.count, 2)
        XCTAssertNotEqual(rendered[0].bitmap, rendered[1].bitmap)
    }

    func testMalformedAndEmptyTSVTablesThrowClearErrors() {
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("")) { error in
            XCTAssertEqual(error as? CapturedTableError, .empty)
        }
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("   \n\t\n  ")) { error in
            XCTAssertEqual(error as? CapturedTableError, .empty)
        }
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("Pliers\nHammer")) { error in
            XCTAssertEqual(error as? CapturedTableError, .noTabDelimiter)
        }
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("title\tcode\n")) { error in
            XCTAssertEqual(error as? CapturedTableError, .noDataRows)
        }
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("title\tcode\n\t\n   \t  \n")) { error in
            XCTAssertEqual(error as? CapturedTableError, .noDataRows)
        }
        XCTAssertThrowsError(try CapturedTableParser.parseTSV("title\tcode\n\"Unterminated\tP1")) { error in
            guard case .malformed = error as? CapturedTableError else {
                return XCTFail("Expected .malformed, got \(error)")
            }
        }

        for invalid in ["", "   ", "Pliers\nHammer", "title\tcode\n", "title\tcode\n\"Broken\t1"] {
            XCTAssertNil(CapturedTableParser.detectTSV(invalid))
        }
    }

    func testOCRLinesToTableFeedsLabelBatch() throws {
        let table = try CapturedTableParser.tableFromLines(["  Basil  ", "", "Smoked Paprika", "  \n "], columnHeader: "Line")
        XCTAssertEqual(table.columns.map(\.header), ["Line"])
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.cell(row: 1, column: 0), "Basil")
        XCTAssertEqual(table.cell(row: 2, column: 0), "Smoked Paprika")

        XCTAssertThrowsError(try CapturedTableParser.tableFromLines(["", "   "])) { error in
            XCTAssertEqual(error as? CapturedTableError, .noDataRows)
        }
    }

    func testCapturedTextAmbiguityDetectionFlagsLowConfidenceAlternatesAndConfusables() {
        let clear = CapturedTextBlock(text: "Kitchen", confidence: 0.99, boundingBox: .full, candidates: ["Kitchen"])
        XCTAssertFalse(clear.isAmbiguous)
        XCTAssertNil(clear.ambiguityReason)

        let lowConf = CapturedTextBlock(text: "A10B", confidence: 0.72, boundingBox: .full, candidates: ["A10B", "A1OB"])
        XCTAssertTrue(lowConf.isAmbiguous)
        XCTAssertEqual(lowConf.alternateCandidates, ["A1OB"])

        let confusable = CapturedTextBlock(text: "SN-01lO", confidence: 0.91, boundingBox: .full, candidates: ["SN-01lO"])
        XCTAssertTrue(confusable.containsConfusableCodeCharacters)
        XCTAssertTrue(confusable.isAmbiguous)

        let alternates = CapturedTextBlock(text: "Shelf", confidence: 0.90, boundingBox: .full, candidates: ["Shelf", "Shell"])
        XCTAssertTrue(alternates.isAmbiguous)
        XCTAssertEqual(alternates.alternateCandidates, ["Shell"])
    }

    func testDraftPreservesExactBarcodePayloadVerbatim() throws {
        // Leading/trailing spaces, mixed case and punctuation must survive intact.
        let exactQR = "  WIFI:S:Lab-01;P:A1l0O!?;T:WPA;; "
        let qrDraft = CaptureLabelDraft(
            title: "Lab Wi-Fi",
            subtitle: "Guest",
            barcodePayload: exactQR,
            barcodeKind: .qr
        )
        let qrTemplate = try qrDraft.buildTemplate(profile: .eSeries)
        let qrElement = qrTemplate.elements.compactMap { el -> Template.Element.QR? in
            if case .qr(let q) = el { return q }
            return nil
        }.first
        XCTAssertEqual(qrElement?.data, exactQR)
        let qrRendered = try Renderer.render(qrTemplate)
        XCTAssertTrue(qrRendered.bitmap.data.contains(1))

        let exactCode128 = "SN-0019/A-99"
        let c128Draft = CaptureLabelDraft(
            title: "Meter",
            subtitle: "",
            barcodePayload: exactCode128,
            barcodeKind: .code128
        )
        let c128Template = try c128Draft.buildTemplate(profile: .eSeries)
        let barElement = c128Template.elements.compactMap { el -> Template.Element.Barcode? in
            if case .barcode(let b) = el { return b }
            return nil
        }.first
        XCTAssertEqual(barElement?.data, exactCode128)
        let barRendered = try Renderer.render(c128Template)
        XCTAssertTrue(barRendered.bitmap.data.contains(1))

        // Empty draft must throw rather than silently producing a blank label.
        XCTAssertThrowsError(try CaptureLabelDraft().buildTemplate())
    }

    func testLabelSheetSegmentationAutomaticAndGrid() {
        let w = 200, h = 120
        var luma = [UInt8](repeating: 255, count: w * h)
        func fillRect(_ x0: Int, _ y0: Int, _ rw: Int, _ rh: Int) {
            for y in y0..<(y0 + rh) {
                for x in x0..<(x0 + rw) { luma[y * w + x] = 0 }
            }
        }
        // Four separated label stickers (2x2) plus a 1-pixel noise speck.
        fillRect(15, 12, 65, 34)
        fillRect(115, 12, 65, 34)
        fillRect(15, 70, 65, 34)
        fillRect(115, 70, 65, 34)
        luma[5 * w + 100] = 0 // 1-pixel noise speck should be ignored

        let detected = LabelSheetSegmenter.detectInkRegions(luminance: luma, width: w, height: h)
        XCTAssertEqual(detected.count, 4)
        // Reading order: top-left, top-right, bottom-left, bottom-right.
        XCTAssertLessThan(detected[0].crop.x, detected[1].crop.x)
        XCTAssertLessThan(detected[0].crop.y, detected[2].crop.y)
        XCTAssertLessThan(detected[2].crop.x, detected[3].crop.x)

        let grid = LabelSheetSegmenter.gridSegments(rows: 2, columns: 3, marginX: 0.05, marginY: 0.05, gutterX: 0.02, gutterY: 0.02, pageIndex: 1)
        XCTAssertEqual(grid.count, 6)
        XCTAssertEqual(grid.first?.title, "Cell R1C1")
        XCTAssertEqual(grid.last?.title, "Cell R2C3")
        XCTAssertEqual(grid.first?.pageIndex, 1)
    }
}
