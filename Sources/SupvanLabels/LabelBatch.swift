// Spreadsheet-backed label batches. Keep rendering and row validation above
// the print queue so a renderer error cannot commit part of a batch.
import Foundation
import SupvanCore

public struct SpreadsheetSource: Sendable {
    private enum Content: Sendable {
        case workbook(XLSXWorkbook)
        case delimited([[String]])
    }

    private let content: Content

    public init(contentsOf url: URL) throws {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "xlsx", "xlsm":
            content = .workbook(try XLSXWorkbook(contentsOf: url))
        case "xls":
            throw LabelError.xlsx("Old .xls workbooks are not supported; save as .xlsx or .csv")
        default:
            let text = try String(contentsOf: url, encoding: .utf8)
            let rows = try CSVTable.parseRows(text, separator: ext == "tsv" ? "\t" : ",")
            guard !rows.isEmpty else { throw LabelError.csv("The CSV is empty") }
            content = .delimited(rows)
        }
    }

    public var sheetNames: [String] {
        if case .workbook(let workbook) = content { return workbook.sheetNames }
        return []
    }

    public func table(sheet: String? = nil) throws -> CSVTable {
        switch content {
        case .workbook(let workbook): return try workbook.table(sheet: sheet)
        case .delimited(let rows): return try CSVTable.namedTable(rows: rows)
        }
    }

    public func mappingTable(sheet: String? = nil) throws -> SpreadsheetTable {
        switch content {
        case .workbook(let workbook): return try workbook.mappingTable(sheet: sheet)
        case .delimited(let rows): return try SpreadsheetTable(parsedRows: rows)
        }
    }
}

public struct LabelBatch: Sendable {
    public struct Label: Sendable {
        public let name: String
        public let bitmap: Bitmap
        public let warnings: [String]
        public var copies = 1
        /// Set when a Date layer opted in to an expiry reminder.
        public var reminder: ExpiryReminderRequest?

        public init(name: String, bitmap: Bitmap, warnings: [String], copies: Int = 1, reminder: ExpiryReminderRequest? = nil) {
            self.name = name
            self.bitmap = bitmap
            self.warnings = warnings
            self.copies = copies
            self.reminder = reminder
        }

        /// The same centred head layout used when the bitmap is queued.
        public func preview(for profile: ProtocolProfile) -> (page: Bitmap, printed: Bitmap?, warnings: [String]) {
            let layout = LabelLayout(labelLengthMM: LabelLayout.lengthMM(forWidth: bitmap.width), profile: profile)
            return (layout.page(for: bitmap), try? layout.printedDots(for: bitmap), warnings + layout.warnings(for: bitmap))
        }
    }

    private enum Source: Sendable {
        case records([[String: String]])
        case mapped(SpreadsheetTable, SpreadsheetMapping)
    }

    private let template: Template
    private let fields: [String]
    private let source: Source
    private let values: [String: String]
    private let dateContext: LabelDateContext
    public let missingBindings: [String]

    public init(template: Template, table: CSVTable, values: [String: String], dateContext: LabelDateContext = .init()) {
        self.dateContext = dateContext
        self.template = template
        self.fields = template.fields
        self.source = .records(table.records)
        self.values = SpreadsheetMapping.defaults(template: template, values: values)
        self.missingBindings = []
    }

    public init(template: Template, table: SpreadsheetTable, values: [String: String], mapping: SpreadsheetMapping,
                dateContext: LabelDateContext = .init()) {
        self.dateContext = dateContext
        let fields = template.fields
        let defaults = SpreadsheetMapping.defaults(template: template, values: values)
        self.template = template
        self.fields = fields
        self.source = .mapped(table, mapping)
        self.values = defaults
        self.missingBindings = fields.filter { field in
            switch mapping.bindings[field] {
            case .column(let column): return !table.columns.indices.contains(column)
            case .defaultValue: return defaults[field] == nil
            case nil: return true
            }
        }
    }

    public var rowCount: Int {
        switch source {
        case .records(let records): return records.count
        case .mapped(let table, _): return table.rowCount
        }
    }

    /// Data rows are numbered from 1, after the parser removes the header and any blank rows.
    public func rows(first: String, last: String) -> ClosedRange<Int>? {
        guard let first = Int(first), let last = Int(last), first >= 1, last <= rowCount, first <= last else {
            return nil
        }
        return first...last
    }

    public func record(row: Int) throws -> [String: String] {
        guard row >= 1, row <= rowCount else {
            throw LabelError.template("Data row \(row) is outside the table")
        }
        switch source {
        case .records(let records):
            return records[row - 1].merging(values) { rowValue, _ in rowValue }
        case .mapped(let table, let mapping):
            guard missingBindings.isEmpty else {
                let label = missingBindings.count == 1 ? "field" : "fields"
                throw LabelError.template("Choose a source for \(label): \(missingBindings.joined(separator: ", "))")
            }
            var record: [String: String] = [:]
            var missingCells: [String] = []
            for field in fields {
                switch mapping.bindings[field] {
                case .column(let column):
                    if let value = table.cell(row: row, column: column) {
                        record[field] = value
                    } else {
                        missingCells.append("\(field) (column \(table.columns[column].letter))")
                    }
                case .defaultValue:
                    record[field] = values[field]
                case nil:
                    break
                }
            }
            if !missingCells.isEmpty {
                let label = missingCells.count == 1 ? "cell" : "cells"
                throw LabelError.template("Missing \(label) for \(missingCells.joined(separator: ", "))")
            }
            return record
        }
    }

    public func render(row: Int) throws -> Label {
        guard row >= 1, row <= rowCount else {
            throw LabelError.template("Data row \(row) is outside the table")
        }
        do {
            let record = try record(row: row)
            let result = try Renderer.render(template, record: record, dateContext: dateContext)
            return Label(name: "\(template.name) row \(row)", bitmap: result.bitmap, warnings: result.warnings,
                         reminder: try template.expiryReminder(record: record, dateContext: dateContext))
        } catch {
            throw LabelError.template("Data row \(row) — \(error)")
        }
    }

    public func render(rows: ClosedRange<Int>) throws -> [Label] {
        try rows.map { try render(row: $0) }
    }

    /// Render each selected data row once in spreadsheet order. Any failure rejects the whole batch.
    public func render(rows: [Int]) throws -> [Label] {
        try Set(rows).sorted().map { try render(row: $0) }
    }
}
