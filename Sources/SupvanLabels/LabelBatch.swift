// Spreadsheet-backed label batches. Keep rendering and row validation above
// the print queue so a renderer error cannot commit part of a batch.
import Foundation
import SupvanCore

public struct SpreadsheetSource: Sendable {
    private enum Content: Sendable {
        case workbook(XLSXWorkbook)
        case delimited(CSVTable)
    }

    private let content: Content

    public init(contentsOf url: URL) throws {
        if url.pathExtension.lowercased() == "xlsx" {
            content = .workbook(try XLSXWorkbook(contentsOf: url))
        } else {
            content = .delimited(try CSVTable.load(path: url.path))
        }
    }

    public var sheetNames: [String] {
        if case .workbook(let workbook) = content { return workbook.sheetNames }
        return []
    }

    public func table(sheet: String? = nil) throws -> CSVTable {
        switch content {
        case .workbook(let workbook): return try workbook.table(sheet: sheet)
        case .delimited(let table): return table
        }
    }
}

public struct LabelBatch: Sendable {
    public struct Label: Sendable {
        public let name: String
        public let bitmap: Bitmap
        public let warnings: [String]

        /// The same centred head layout used when the bitmap is queued.
        public func preview(for profile: ProtocolProfile) -> (page: Bitmap, printed: Bitmap?, warnings: [String]) {
            let layout = LabelLayout(labelLengthMM: LabelLayout.lengthMM(forWidth: bitmap.width), profile: profile)
            return (layout.page(for: bitmap), try? layout.printedDots(for: bitmap), warnings + layout.warnings(for: bitmap))
        }
    }

    private let template: Template
    private let records: [[String: String]]
    private let values: [String: String]

    public init(template: Template, table: CSVTable, values: [String: String]) {
        self.template = template
        self.records = table.records
        self.values = (template.savedValues ?? [:]).merging(values) { _, typed in typed }
    }

    public var rowCount: Int { records.count }

    /// Data rows are numbered from 1, after the parser removes the header and any blank rows.
    public func rows(first: String, last: String) -> ClosedRange<Int>? {
        guard let first = Int(first), let last = Int(last), first >= 1, last <= rowCount, first <= last else {
            return nil
        }
        return first...last
    }

    public func render(row: Int) throws -> Label {
        guard row >= 1, row <= rowCount else {
            throw LabelError.template("Data row \(row) is outside the table")
        }
        do {
            let record = records[row - 1].merging(values) { rowValue, _ in rowValue }
            let result = try Renderer.render(template, record: record)
            return Label(name: "\(template.name) row \(row)", bitmap: result.bitmap, warnings: result.warnings)
        } catch {
            throw LabelError.template("Data row \(row) — \(error)")
        }
    }

    public func render(rows: ClosedRange<Int>) throws -> [Label] {
        try rows.map { try render(row: $0) }
    }
}
