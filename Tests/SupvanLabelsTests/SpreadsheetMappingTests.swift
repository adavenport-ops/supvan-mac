import Foundation
import XCTest
@testable import SupvanLabels

final class SpreadsheetMappingTests: XCTestCase {
    func testCSVColumnPositionsKeepDuplicateAndBlankHeaders() throws {
        let source = "name,,name\r\nFirst,,Last,Other\r\nOnly\r\n"
        let table = try SpreadsheetTable.parse(source)
        XCTAssertEqual(table.columns.map(\.header), ["name", "", "name", ""])
        XCTAssertEqual(table.columns.map(\.title), ["name (A)", "B (blank header)", "name (C)", "D (blank header)"])
        XCTAssertEqual(table.rowCount, 2)
        XCTAssertEqual(table.cell(row: 1, column: 1), "")
        XCTAssertEqual(table.cell(row: 1, column: 3), "Other")
        XCTAssertNil(table.cell(row: 2, column: 1))
        XCTAssertEqual(try SpreadsheetTable.parse("name\n\n\"\"").cell(row: 1, column: 0), "")
        XCTAssertThrowsError(try CSVTable.parse(source))
        XCTAssertEqual(try CSVTable.parse("name,place\nFirst").records, [["name": "First", "place": ""]])

        let template = textTemplate("{{first}} {{last}} {{extra}}")
        let mapping = SpreadsheetMapping(bindings: ["first": .column(0), "last": .column(2), "extra": .column(3)])
        let batch = LabelBatch(template: template, table: table, values: [:], mapping: mapping)
        XCTAssertEqual(try batch.record(row: 1), ["first": "First", "last": "Last", "extra": "Other"])
    }

    func testXLSXMappingKeepsSparsePositionsAndLegacyProjection() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "handmade", withExtension: "xlsx", subdirectory: "Fixtures"))
        let source = try SpreadsheetSource(contentsOf: url)
        let table = try source.mappingTable(sheet: "Labels")
        XCTAssertEqual(table.columns.map(\.header), ["label", "qty", "", "when"])
        XCTAssertEqual(table.rowCount, 3)
        XCTAssertNil(table.cell(row: 1, column: 2))
        XCTAssertEqual(table.cell(row: 1, column: 3), "1904-01-01")
        XCTAssertEqual(table.cell(row: 3, column: 0), "TRUE")
        XCTAssertNil(table.cell(row: 3, column: 3))
        XCTAssertEqual(try source.table().rows.last, ["TRUE", "#N/A", ""])
    }

    func testSuggestionsUseExactThenUniqueNormalisedNamesAndDesignerDefaults() throws {
        var template = textTemplate("{{item}} {{asset_id}} {{name}} {{department}} {{example}}")
        template.sample = ["example": "Example"]
        template.savedValues = ["department": "Stored"]
        let table = try SpreadsheetTable.parse("item,Item,Asset ID,Name,name\nFan,x,A42,First,Second\n")
        let mapping = SpreadsheetMapping.suggested(template: template, table: table, values: [:])
        XCTAssertEqual(mapping.bindings, ["item": .column(0), "asset_id": .column(2), "name": .column(4), "department": .defaultValue])
        XCTAssertEqual(LabelBatch(template: template, table: table, values: [:], mapping: mapping).missingBindings, ["example"])

        let ambiguous = try SpreadsheetTable.parse("Name,Name,asset id,Asset-ID\nFirst,Second,A42,B24\n")
        let mappingWithoutMatches = SpreadsheetMapping.suggested(template: template, table: ambiguous, values: ["name": "Typed"])
        XCTAssertEqual(mappingWithoutMatches.bindings, ["name": .defaultValue, "department": .defaultValue])
    }

    func testExplicitDefaultDoesNotOverrideMappedEmptyOrMissingCells() throws {
        let template = textTemplate("{{name}} {{department}}").updatingSavedValues(with: ["name": "Saved name", "department": "Saved department"])
        let table = try SpreadsheetTable.parse("id,person\nA-1,Job\nA-2,\nA-3\n")
        let mapping = SpreadsheetMapping(bindings: ["name": .column(1), "department": .defaultValue])
        let batch = LabelBatch(template: template, table: table, values: ["department": "Typed department"], mapping: mapping)
        XCTAssertEqual(try batch.record(row: 1), ["name": "Job", "department": "Typed department"])
        XCTAssertEqual(try batch.record(row: 2), ["name": "", "department": "Typed department"])
        XCTAssertThrowsError(try batch.render(row: 3)) { error in
            XCTAssertEqual(String(describing: error), "Data row 3 — Missing cell for name (column B)")
        }

        let defaults = SpreadsheetMapping(bindings: ["name": .defaultValue, "department": .defaultValue])
        let withDefaults = LabelBatch(template: template, table: table, values: ["department": ""], mapping: defaults)
        XCTAssertEqual(try withDefaults.record(row: 3), ["name": "Saved name", "department": ""])

        let unavailable = SpreadsheetMapping(bindings: ["name": .defaultValue, "department": .column(7)])
        let unresolved = LabelBatch(template: textTemplate("{{name}} {{department}}"), table: table, values: [:], mapping: unavailable)
        XCTAssertEqual(unresolved.missingBindings, ["name", "department"])
        XCTAssertThrowsError(try unresolved.render(row: 1)) { error in
            XCTAssertEqual(String(describing: error), "Data row 1 — Choose a source for fields: name, department")
        }
    }

    func testReusableMappingFollowsReorderedNamedColumnsAndChecksTemplateAndSchema() throws {
        let template = textTemplate("{{item}} {{asset}} {{site}}").updatingSavedValues(with: ["site": "Original defaults"])
        let original = try SpreadsheetTable.parse("Equipment,Inventory,,Notes,Notes\nWrench,A-42,unused,first,second\n")
        let mapping = SpreadsheetMapping(bindings: ["item": .column(0), "asset": .column(1), "site": .defaultValue])
        let saved = try XCTUnwrap(SavedSpreadsheetMapping(templateID: "asset", template: template, table: original, mapping: mapping))
        let encoded = try JSONEncoder().encode(saved)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("Original defaults"))
        let reopened = try JSONDecoder().decode(SavedSpreadsheetMapping.self, from: encoded)
        let reordered = try SpreadsheetTable.parse("Notes,Inventory,Notes,Equipment,\nthird,A-43,fourth,Saw,unused\n")
        XCTAssertEqual(reopened.key, SavedSpreadsheetMapping.key(templateID: "asset", template: template, table: reordered))
        let restored = try XCTUnwrap(reopened.restored(templateID: "asset", template: template, table: reordered))
        XCTAssertEqual(restored.bindings, ["item": .column(3), "asset": .column(1), "site": .defaultValue])
        let batch = LabelBatch(template: template, table: reordered, values: ["site": "Current default"], mapping: restored)
        XCTAssertEqual(try batch.record(row: 1), ["item": "Saw", "asset": "A-43", "site": "Current default"])
        XCTAssertNil(reopened.restored(templateID: "other", template: template, table: reordered))
        XCTAssertNil(reopened.restored(templateID: "asset", template: textTemplate("{{item}}"), table: reordered))
        let changed = try SpreadsheetTable.parse("Equipment,Inventory,Extra,Notes,Notes\nWrench,A-42,unused,first,second\n")
        XCTAssertNil(reopened.restored(templateID: "asset", template: template, table: changed))

        for column in [2, 3, 4] {
            var ambiguous = mapping
            ambiguous.bindings["item"] = .column(column)
            XCTAssertNil(SavedSpreadsheetMapping(templateID: "asset", template: template, table: original, mapping: ambiguous))
        }
    }

    func testSelectedRowsRenderAtomicallyInOriginalOrderAndMatchPreview() throws {
        let template = Template(name: "Codes", lengthMM: 50, elements: [
            .barcode(.init(x: 4, y: 10, h: 64, data: "{{code}}")),
        ])
        let table = try SpreadsheetTable.parse("Unmatched header\nA42\nÜ\nA43\n")
        let batch = LabelBatch(template: template, table: table, values: [:],
                               mapping: SpreadsheetMapping(bindings: ["code": .column(0)]))
        let preview = try batch.render(row: 3)
        var queue = [preview]
        XCTAssertThrowsError(try queue.append(contentsOf: batch.render(rows: [3, 2, 1]))) { error in
            XCTAssertTrue(String(describing: error).contains("Data row 2"))
        }
        XCTAssertEqual(queue.map(\.name), ["Codes row 3"])

        let labels = try batch.render(rows: [3, 1, 3])
        XCTAssertEqual(labels.map(\.name), ["Codes row 1", "Codes row 3"])
        XCTAssertEqual(labels.last?.bitmap, preview.bitmap)
        XCTAssertEqual(labels.last?.warnings, preview.warnings)
    }

    private func textTemplate(_ content: String) -> Template {
        Template(name: "Shared label", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 12, w: 360, h: 64, text: content, size: 24)),
        ])
    }
}
