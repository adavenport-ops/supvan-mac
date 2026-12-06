// RFC 4180 CSV: quoted fields, doubled quotes, embedded commas and newlines,
// CRLF or LF. The first row is the header. A UTF-8 byte-order mark is dropped.

import Foundation

public struct CSVTable: Equatable, Sendable {
    public let header: [String]
    public let rows: [[String]]

    /// Rows as field-name records; short rows are padded with "".
    public var records: [[String: String]] {
        rows.map { r in Dictionary(uniqueKeysWithValues: header.enumerated().map { ($1, $0 < r.count ? r[$0] : "") }) }
    }

    public static func parse(_ text: String, separator: Character = ",") throws -> CSVTable {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var chars = Array(text)
        if chars.first == "\u{FEFF}" { chars.removeFirst() }
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if quoted {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" { field.append("\""); i += 1 } else { quoted = false }
                } else { field.append(ch) }
            } else if ch == "\"" && field.isEmpty {
                quoted = true
            } else if ch == separator {
                row.append(field); field = ""
            } else if ch == "\n" || ch == "\r\n" || ch == "\r" {
                row.append(field); field = ""
                rows.append(row); row = []
            } else { field.append(ch) }
            i += 1
        }
        if quoted { throw LabelError.csv("Unterminated quoted field") }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        rows.removeAll { $0 == [""] }
        guard let header = rows.first else { throw LabelError.csv("The CSV is empty") }
        let names = header.map { $0.trimmingCharacters(in: .whitespaces) }
        guard Set(names).count == names.count else { throw LabelError.csv("Duplicate column names in the header") }
        return CSVTable(header: names, rows: Array(rows.dropFirst()))
    }
}
