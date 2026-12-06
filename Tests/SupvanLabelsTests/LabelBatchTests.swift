import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class LabelBatchTests: XCTestCase {
    func testNamedSheetAndRangePreviewMatchQueuedLabels() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "assets", withExtension: "xlsx", subdirectory: "Fixtures"))
        let source = try SpreadsheetSource(contentsOf: url)
        XCTAssertEqual(source.sheetNames, ["Assets", "Food"])
        let table = try source.table(sheet: "Food")
        let food = textTemplate("{{item}} / {{use_by}}")
        let foodRows = LabelBatch(template: food, table: table, values: ["item": "manual value"])
        XCTAssertEqual(foodRows.rowCount, 1)
        let expected = try Renderer.render(food, record: ["item": "Beef chilli", "use_by": "2027-03-06"])
        XCTAssertEqual(try foodRows.render(row: 1).bitmap, expected.bitmap)

        let assets = LabelBatch(template: textTemplate("{{name}}"), table: try source.table(sheet: "Assets"), values: [:])
        XCTAssertEqual(assets.rowCount, 3)
        let range = try XCTUnwrap(assets.rows(first: "2", last: "3"))
        let labels = try assets.render(rows: range)
        XCTAssertEqual(labels.map(\.name), ["Batch row 2", "Batch row 3"])
        XCTAssertEqual(labels.first?.bitmap, try assets.render(row: range.lowerBound).bitmap)
        XCTAssertNil(assets.rows(first: "0", last: "2"))
        XCTAssertNil(assets.rows(first: "2", last: "1"))
        XCTAssertNil(assets.rows(first: "2", last: "4"))
        XCTAssertNil(assets.rows(first: "", last: "3"))
        XCTAssertThrowsError(try source.table(sheet: "Invalid"))
    }

    func testErrorAfterFirstRowKeepsQueueIntact() throws {
        let table = try CSVTable.parse("sku\nA42\nÜ\nA43\n")
        let template = Template(name: "Codes", lengthMM: 50, elements: [
            .barcode(.init(x: 4, y: 10, h: 64, data: "{{sku}}")),
        ])
        let batch = LabelBatch(template: template, table: table, values: [:])
        let existing = try batch.render(row: 1)
        var queue = [existing]
        XCTAssertThrowsError(try queue.append(contentsOf: batch.render(rows: 1...3))) { error in
            XCTAssertTrue(String(describing: error).contains("Data row 2"))
        }
        XCTAssertEqual(queue.map(\.name), [existing.name])
        XCTAssertEqual(try batch.render(rows: 3...3).map(\.name), ["Codes row 3"])
    }

    func testDelimitedSourcesAndTypedValueFallback() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        for (ext, separator) in [("csv", ","), ("tsv", "\t")] {
            let url = directory.appendingPathComponent("records.\(ext)")
            try "title\(separator)sku\nWrench\(separator)R-2\n".write(to: url, atomically: true, encoding: .utf8)
            let source = try SpreadsheetSource(contentsOf: url)
            XCTAssertTrue(source.sheetNames.isEmpty)
            let template = textTemplate("{{title}} {{sku}} {{department}}")
            let batch = LabelBatch(template: template, table: try source.table(), values: ["department": "Tools"])
            let expected = try Renderer.render(template, record: ["title": "Wrench", "sku": "R-2", "department": "Tools"])
            XCTAssertEqual(try batch.render(row: 1).bitmap, expected.bitmap)
        }
        let empty = LabelBatch(template: textTemplate("{{title}}"), table: try CSVTable.parse("title\n"), values: [:])
        XCTAssertEqual(empty.rowCount, 0)
        XCTAssertNil(empty.rows(first: "1", last: "1"))
        XCTAssertThrowsError(try empty.render(row: 1))
    }

    func testReopenedBatchUsesSavedValuesWithTypedAndRowOverrides() throws {
        let original = Template(name: "Asset", lengthMM: 50, elements: [
            .text(.init(x: 84, y: 12, w: 300, h: 44, text: "{{title}} {{department}}", size: 28)),
            .qr(.init(x: 8, y: 8, size: 68, data: "{{url}}")),
        ], sample: ["title": "Example", "url": "https://example.com/example", "department": "Ops"])
        let edits = ["title": "Press", "url": "https://example.com/custom", "department": "Shipping"]
        let saved = original.updatingSavedValues(with: ["department": "Storage"]).updatingSavedValues(with: edits)
        let reopened = try Template.decode(saved.encoded())
        XCTAssertEqual(reopened.sample, original.sample)
        XCTAssertEqual(reopened.savedValues, edits)
        let table = try CSVTable.parse("title\nFan\n")
        let batch = LabelBatch(template: reopened, table: table, values: ["title": "Shelf", "department": "Tools"])
        let expected = try Renderer.render(original, record: ["title": "Fan", "department": "Tools", "url": "https://example.com/custom"])
        XCTAssertEqual(try batch.render(row: 1).bitmap, expected.bitmap)
    }

    func testSamplesAloneDoNotSupplySpreadsheetFields() throws {
        var template = textTemplate("{{title}} {{department}}")
        template.sample = ["department": "Example Department"]
        let reopened = try Template.decode(template.encoded())
        XCTAssertNil(reopened.savedValues)
        let batch = LabelBatch(template: reopened, table: try CSVTable.parse("title\nDrill\n"), values: [:])
        XCTAssertThrowsError(try batch.render(row: 1)) { error in
            XCTAssertEqual(String(describing: error), "Data row 1 — Missing field: department")
        }
    }

    func testPreviewCentresShortArtworkWithinThePrintableRows() throws {
        let template = Template(name: "Short artwork", lengthMM: 10, heightDots: 88, elements: [
            .line(.init(x1: 24, y1: 0, x2: 24, y2: 87, thickness: 1)),
        ])
        let batch = LabelBatch(template: template, table: try CSVTable.parse("name\nExample\n"), values: [:])
        let label = try batch.render(row: 1)
        let preview = label.preview(for: .g15)
        XCTAssertEqual(preview.page.height, 96)
        XCTAssertTrue(preview.page[24, 4])
        XCTAssertTrue(preview.page[24, 91])
        XCTAssertFalse(preview.page[24, 3])
        XCTAssertFalse(preview.page[24, 92])
        XCTAssertTrue(preview.warnings.isEmpty)
        XCTAssertEqual(preview.page, preview.printed)
    }

    private func textTemplate(_ text: String) -> Template {
        Template(name: "Batch", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 12, w: 360, h: 64, text: text, size: 24)),
        ])
    }
}
