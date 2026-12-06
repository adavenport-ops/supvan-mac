import Foundation

/// A spreadsheet in which headers and data cells retain their column positions.
public struct SpreadsheetTable: Equatable, Sendable {
    public struct Column: Equatable, Identifiable, Sendable {
        public let id: Int
        public let header: String

        public var letter: String {
            let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            var position = id + 1
            var letters: [Character] = []
            while position > 0 {
                position -= 1
                letters.append(alphabet[position % alphabet.count])
                position /= alphabet.count
            }
            return String(letters.reversed())
        }

        public var title: String {
            header.isEmpty ? "\(letter) (blank header)" : "\(header) (\(letter))"
        }
    }

    public let columns: [Column]
    private let rows: [[Int: String]]

    init(header: [Int: String], rows: [[Int: String]]) {
        let lastDataColumn = rows.lazy.compactMap { $0.keys.max() }.max() ?? -1
        let lastColumn = max(header.keys.max() ?? -1, lastDataColumn)
        self.columns = (0..<(lastColumn + 1)).map { index in
            Column(id: index, header: header[index]?.trimmingCharacters(in: .whitespaces) ?? "")
        }
        self.rows = rows
    }

    public var rowCount: Int { rows.count }

    /// Rows are numbered from 1 and columns from 0. A present blank cell is "".
    public func cell(row: Int, column: Int) -> String? {
        guard row > 0, row <= rows.count else { return nil }
        return rows[row - 1][column]
    }

    public static func parse(_ text: String, separator: Character = ",") throws -> SpreadsheetTable {
        try Self(parsedRows: CSVTable.parseRows(text, separator: separator))
    }

    init(parsedRows: [[String]]) throws {
        guard let header = parsedRows.first else { throw LabelError.csv("The CSV is empty") }
        func indexed(_ cells: [String]) -> [Int: String] {
            Dictionary(uniqueKeysWithValues: cells.enumerated().map { ($0.offset, $0.element) })
        }
        self.init(header: indexed(header), rows: parsedRows.dropFirst().map(indexed))
    }
}

public struct SpreadsheetMapping: Hashable, Sendable {
    public enum Binding: Hashable, Sendable {
        case column(Int)
        case defaultValue
    }

    /// Absence of a binding leaves the template field unresolved.
    public var bindings: [String: Binding]

    public init(bindings: [String: Binding] = [:]) {
        self.bindings = bindings
    }

    static func defaults(template: Template, values: [String: String]) -> [String: String] {
        (template.savedValues ?? [:]).merging(values) { _, typed in typed }
    }

    /// Prefer a unique exact match, then a unique match ignoring case and separators.
    /// A field with no column match can use its current designer value.
    public static func suggested(template: Template, table: SpreadsheetTable, values: [String: String]) -> Self {
        let named = table.columns.filter { !$0.header.isEmpty }
        let exact = Dictionary(grouping: named, by: \.header)
        func normalised(_ name: String) -> String {
            String(name.lowercased().filter { $0.isLetter || $0.isNumber })
        }
        let normalisedColumns = Dictionary(grouping: named) { normalised($0.header) }
        let defaults = defaults(template: template, values: values)
        var bindings: [String: Binding] = [:]
        for field in template.fields {
            let normalisedField = normalised(field)
            if let matches = exact[field], matches.count == 1 {
                bindings[field] = .column(matches[0].id)
            } else if !normalisedField.isEmpty, let matches = normalisedColumns[normalisedField], matches.count == 1 {
                bindings[field] = .column(matches[0].id)
            } else if defaults[field] != nil {
                bindings[field] = .defaultValue
            }
        }
        return Self(bindings: bindings)
    }
}

/// A reusable mapping stores column names, so reordering named columns is safe.
public struct SavedSpreadsheetMapping: Codable, Sendable {
    public struct Key: Codable, Hashable, Sendable {
        fileprivate let templateID: String
        fileprivate let fields: [String]
        fileprivate let headers: [String]
    }

    private enum Binding: Codable, Sendable {
        case column(String)
        case defaultValue
    }

    public let key: Key
    private let bindings: [String: Binding]
    public let quantityHeader: String?

    public static func key(templateID: String, template: Template, table: SpreadsheetTable) -> Key {
        Key(templateID: templateID, fields: template.fields.sorted(), headers: table.columns.map(\.header).sorted())
    }

    /// A blank or repeated header cannot identify the same column in a future file.
    public init?(templateID: String, template: Template, table: SpreadsheetTable, mapping: SpreadsheetMapping, quantityColumn: Int? = nil) {
        let groups = Dictionary(grouping: table.columns, by: \.header)
        if let quantityColumn {
            guard table.columns.indices.contains(quantityColumn) else { return nil }
            let header = table.columns[quantityColumn].header
            guard !header.isEmpty, groups[header]?.count == 1 else { return nil }
            quantityHeader = header
        } else {
            quantityHeader = nil
        }
        var saved: [String: Binding] = [:]
        for field in template.fields {
            switch mapping.bindings[field] {
            case .column(let column):
                guard table.columns.indices.contains(column) else { return nil }
                let header = table.columns[column].header
                guard !header.isEmpty, groups[header]?.count == 1 else { return nil }
                saved[field] = .column(header)
            case .defaultValue:
                saved[field] = .defaultValue
            case nil:
                return nil
            }
        }
        key = Self.key(templateID: templateID, template: template, table: table)
        bindings = saved
    }

    public func restored(templateID: String, template: Template, table: SpreadsheetTable) -> SpreadsheetMapping? {
        guard key == Self.key(templateID: templateID, template: template, table: table) else { return nil }
        let groups = Dictionary(grouping: table.columns, by: \.header)
        var restored: [String: SpreadsheetMapping.Binding] = [:]
        for field in template.fields {
            switch bindings[field] {
            case .column(let header):
                guard !header.isEmpty, let columns = groups[header], columns.count == 1 else { return nil }
                restored[field] = .column(columns[0].id)
            case .defaultValue:
                restored[field] = .defaultValue
            case nil:
                return nil
            }
        }
        return SpreadsheetMapping(bindings: restored)
    }
}
