// Read .xlsx sheets as tables, the same shape as CSV: first non-empty row is
// the header, later rows become records. Zero dependencies: a ZIP reader over
// Inflate, a small XML tokenizer, and the parts of SpreadsheetML that hold
// cell values. Formulas give their cached value; dates come out as ISO 8601.

import Foundation

public struct XLSXWorkbook: Sendable {
    /// Sheet names in workbook order.
    public let sheetNames: [String]
    private let entries: [String: [UInt8]]
    private let sheetPaths: [String]
    private let shared: [String]
    private let dateStyles: Set<Int>
    private let date1904: Bool

    public init(data: Data) throws {
        let zip = try ZIP(Array(data))
        func part(_ name: String) throws -> XML.Node? {
            guard let bytes = try zip.file(name) else { return nil }
            return try XML.parse(bytes)
        }
        guard let wb = try part("xl/workbook.xml") else { throw LabelError.xlsx("Not an .xlsx workbook (no xl/workbook.xml)") }
        var targets: [String: String] = [:]
        for r in try part("xl/_rels/workbook.xml.rels")?.all("Relationship") ?? [] {
            if let id = r["Id"], let t = r["Target"] {
                targets[id] = t.hasPrefix("/") ? String(t.dropFirst()) : "xl/" + t
            }
        }
        var names: [String] = [], paths: [String] = []
        for s in wb.all("sheet") {
            guard let name = s["name"], let rid = s["r:id"] ?? s.attrs.first(where: { $0.key.hasSuffix(":id") })?.value, let path = targets[rid] else { continue }
            names.append(name); paths.append(path)
        }
        guard !names.isEmpty else { throw LabelError.xlsx("The workbook has no worksheets") }
        sheetNames = names; sheetPaths = paths
        date1904 = ["1", "true"].contains(wb.first("workbookPr")?["date1904"] ?? "")
        shared = try part("xl/sharedStrings.xml")?.all("si").map { si in
            si.all("t", skipping: "rPh").map(\.text).joined()
        } ?? []
        var styles = Set<Int>()
        if let st = try part("xl/styles.xml") {
            var custom: [Int: String] = [:]
            for f in st.all("numFmt") { if let id = f["numFmtId"].flatMap(Int.init) { custom[id] = f["formatCode"] ?? "" } }
            for (i, xf) in (st.first("cellXfs")?.children.filter { $0.name == "xf" } ?? []).enumerated() {
                let id = xf["numFmtId"].flatMap(Int.init) ?? 0
                if Self.isDateFormat(id: id, code: custom[id]) { styles.insert(i) }
            }
        }
        dateStyles = styles
        var e: [String: [UInt8]] = [:]
        for p in paths { e[p] = try zip.file(p) }
        entries = e
    }

    public init(contentsOf url: URL) throws { try self.init(data: try Data(contentsOf: url)) }

    /// The sheet as a table. `sheet` is a name or 1-based number; default the first sheet.
    public func table(sheet: String? = nil) throws -> CSVTable {
        let data = try sheetData(sheet)
        let columns = data.header.keys.sorted().filter { !data.header[$0, default: ""].isEmpty }
        let header = columns.map { data.header[$0, default: ""] }
        guard Set(header).count == header.count else { throw LabelError.xlsx("Duplicate column names in the header row") }
        let rows = data.rows.map { row in columns.map { row[$0, default: ""] } }
        return CSVTable(header: header, rows: rows)
    }

    /// Keep the original column positions for interactive mapping.
    public func mappingTable(sheet: String? = nil) throws -> SpreadsheetTable {
        let data = try sheetData(sheet)
        return SpreadsheetTable(header: data.header, rows: data.rows)
    }

    private func sheetData(_ sheet: String?) throws -> (header: [Int: String], rows: [[Int: String]]) {
        var index = 0
        if let s = sheet {
            if let n = sheetNames.firstIndex(of: s) { index = n }
            else if let n = Int(s), (1...sheetNames.count).contains(n) { index = n - 1 }
            else { throw LabelError.xlsx("No sheet \"\(s)\". Sheets: \(sheetNames.joined(separator: ", "))") }
        }
        guard let bytes = entries[sheetPaths[index]] else { throw LabelError.xlsx("Sheet \(sheetNames[index]) is missing from the file") }
        var rows: [[Int: String]] = []
        for row in try XML.parse(bytes).all("row") {
            var cells: [Int: String] = [:]
            var nextColumn = 0
            for c in row.children where c.name == "c" {
                let column = c["r"].flatMap(Self.column) ?? nextColumn
                cells[column] = value(c)
                nextColumn = column + 1
            }
            if cells.values.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                rows.append(cells)
            }
        }
        guard let header = rows.first else { throw LabelError.xlsx("Sheet \(sheetNames[index]) is empty") }
        return (header.mapValues { $0.trimmingCharacters(in: .whitespaces) }, Array(rows.dropFirst()))
    }

    private func value(_ c: XML.Node) -> String {
        let v = c.first("v")?.text ?? ""
        switch c["t"] ?? "n" {
        case "s": return Int(v).flatMap { $0 < shared.count ? shared[$0] : nil } ?? ""
        case "inlineStr": return c.first("is")?.all("t", skipping: "rPh").map(\.text).joined() ?? ""
        case "b": return v == "1" ? "TRUE" : "FALSE"
        case "str", "e", "d": return v
        default:
            guard let d = Double(v) else { return v }
            if let s = c["s"].flatMap(Int.init), dateStyles.contains(s) { return Self.dateString(d, date1904: date1904) }
            return Self.number(d)
        }
    }

    static func number(_ d: Double) -> String {
        if d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }

    /// "C12" -> 2 (0-based column).
    static func column(_ ref: String) -> Int? {
        var n = 0
        for u in ref.unicodeScalars {
            guard (65...90).contains(u.value) || (97...122).contains(u.value) else { break }
            n = n * 26 + Int((u.value & ~0x20) - 64)
            guard n <= 16_384 else { return nil }
        }
        return n > 0 ? n - 1 : nil
    }

    static func isDateFormat(id: Int, code: String?) -> Bool {
        if (14...22).contains(id) || (27...36).contains(id) || (45...47).contains(id) || (50...58).contains(id) { return true }
        guard let code else { return false }
        var plain = "", inQuote = false, inBracket = false, skip = false
        for ch in code {
            if skip { skip = false; continue }
            switch ch {
            case "\\", "_", "*": skip = true
            case "\"": inQuote.toggle()
            case "[" where !inQuote: inBracket = true
            case "]" where !inQuote: inBracket = false
            default: if !inQuote && !inBracket { plain.append(ch) }
            }
        }
        let l = plain.lowercased()
        return l.contains("y") || l.contains("d") || l.contains("h") || l.contains("s") && !l.contains("0") || l.contains("m") && !l.contains("0")
    }

    /// Excel serial -> "2026-12-06", "2026-12-06 14:30" or "14:30". Days count from
    /// 1899-12-30 (the 1900 leap-year bug folded in) or 1904-01-01.
    static func dateString(_ serial: Double, date1904: Bool) -> String {
        var days = Int(serial.rounded(.down))
        var secs = Int(((serial - Double(days)) * 86400).rounded())
        if secs >= 86400 { days += 1; secs -= 86400 }
        // Days from 1970-01-01.
        let z0 = days + (date1904 ? -24107 : -25569)
        // Howard Hinnant's civil_from_days.
        let z = z0 + 719468
        let era = (z >= 0 ? z : z - 146096) / 146097
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        let date = String(format: "%04d-%02d-%02d", y, m, d)
        let hh = secs / 3600, mm = secs % 3600 / 60, ss = secs % 60
        let time = ss == 0 ? String(format: "%02d:%02d", hh, mm) : String(format: "%02d:%02d:%02d", hh, mm, ss)
        if days == 0 && secs > 0 && !date1904 { return time }
        return secs == 0 ? date : "\(date) \(time)"
    }
}

// MARK: - ZIP

struct ZIP {
    struct Entry { let method: Int; let compressed: Int; let size: Int; let crc: UInt32; let offset: Int }
    let bytes: [UInt8]
    let entries: [String: Entry]

    init(_ b: [UInt8]) throws {
        bytes = b
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        guard b.count >= 22 else { throw LabelError.xlsx("Not an .xlsx file (too short)") }
        var eocd = -1
        var i = b.count - 22
        while i >= max(0, b.count - 65557) {
            if b[i] == 0x50, b[i + 1] == 0x4B, b[i + 2] == 0x05, b[i + 3] == 0x06 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw LabelError.xlsx("Not an .xlsx file (no ZIP directory)") }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        guard count != 0xFFFF, p != 0xFFFF_FFFF else { throw LabelError.xlsx("ZIP64 workbooks are not supported") }
        var e: [String: Entry] = [:]
        for _ in 0..<count {
            guard p + 46 <= b.count, u32(p) == 0x02014B50 else { throw LabelError.xlsx("Damaged ZIP directory") }
            let n = u16(p + 28), x = u16(p + 30), c = u16(p + 32)
            guard p + 46 + n <= b.count else { throw LabelError.xlsx("Damaged ZIP directory") }
            let name = String(decoding: b[(p + 46)..<(p + 46 + n)], as: UTF8.self)
            e[name] = Entry(method: u16(p + 10), compressed: u32(p + 20), size: u32(p + 24), crc: UInt32(u32(p + 16)), offset: u32(p + 42))
            p += 46 + n + x + c
        }
        entries = e
    }

    /// Uncompressed bytes of `name`, or nil if the archive has no such entry.
    func file(_ name: String) throws -> [UInt8]? {
        guard let e = entries[name] else { return nil }
        let b = bytes
        guard e.offset + 30 <= b.count, b[e.offset] == 0x50, b[e.offset + 1] == 0x4B else { throw LabelError.xlsx("Damaged ZIP entry \(name)") }
        let start = e.offset + 30 + (Int(b[e.offset + 26]) | Int(b[e.offset + 27]) << 8) + (Int(b[e.offset + 28]) | Int(b[e.offset + 29]) << 8)
        guard start + e.compressed <= b.count else { throw LabelError.xlsx("ZIP entry \(name) is cut short") }
        let raw = Array(b[start..<(start + e.compressed)])
        let out: [UInt8]
        switch e.method {
        case 0: out = raw
        case 8:
            do { out = try Inflate.inflate(raw, expectedSize: e.size) }
            catch { throw LabelError.xlsx("Could not decompress \(name): \(error)") }
        default: throw LabelError.xlsx("ZIP method \(e.method) in \(name) is not supported")
        }
        guard out.count == e.size, PNG.crc32(out) == e.crc else { throw LabelError.xlsx("\(name) failed its checksum") }
        return out
    }
}

// MARK: - XML

/// Just enough XML for SpreadsheetML: elements, attributes, text, entities, CDATA.
/// Namespace prefixes are dropped from element names; attribute names keep them.
enum XML {
    final class Node {
        let name: String
        let attrs: [String: String]
        var children: [Node] = []
        var ownText = ""
        init(name: String, attrs: [String: String]) { self.name = name; self.attrs = attrs }
        subscript(_ k: String) -> String? { attrs[k] }
        var text: String { ownText + children.map(\.text).joined() }
        func first(_ n: String) -> Node? {
            for c in children { if c.name == n { return c }; if let f = c.first(n) { return f } }
            return nil
        }
        func all(_ n: String, skipping skip: String? = nil) -> [Node] {
            var out: [Node] = []
            func walk(_ x: Node) { for c in x.children where c.name != skip { if c.name == n { out.append(c) } else { walk(c) } } }
            walk(self)
            return out
        }
    }

    static func parse(_ b: [UInt8]) throws -> Node {
        let root = Node(name: "#document", attrs: [:])
        var stack = [root]
        var i = 0
        let n = b.count
        func fail(_ m: String) -> LabelError { .xlsx("Malformed XML: \(m)") }
        func local(_ s: String) -> String { s.split(separator: ":").last.map(String.init) ?? s }
        while i < n {
            if b[i] != 0x3C {   // text
                let s = i
                while i < n && b[i] != 0x3C { i += 1 }
                stack.last!.ownText += decode(b[s..<i])
                continue
            }
            if b[i...].starts(with: Array("<![CDATA[".utf8)) {
                guard let e = find(b, Array("]]>".utf8), from: i + 9) else { throw fail("unterminated CDATA") }
                stack.last!.ownText += String(decoding: b[(i + 9)..<e], as: UTF8.self)
                i = e + 3; continue
            }
            if b[i...].starts(with: Array("<!--".utf8)) {
                guard let e = find(b, Array("-->".utf8), from: i + 4) else { throw fail("unterminated comment") }
                i = e + 3; continue
            }
            if i + 1 < n && (b[i + 1] == 0x3F || b[i + 1] == 0x21) {   // <? ... ?> or <!DOCTYPE>
                guard let e = find(b, [0x3E], from: i) else { throw fail("unterminated declaration") }
                i = e + 1; continue
            }
            if i + 1 < n && b[i + 1] == 0x2F {   // </name>
                guard let e = find(b, [0x3E], from: i) else { throw fail("unterminated end tag") }
                let name = local(String(decoding: b[(i + 2)..<e], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
                guard stack.count > 1, stack.last!.name == name else { throw fail("unexpected </\(name)>") }
                stack.removeLast()
                i = e + 1; continue
            }
            // Start tag: scan to '>' outside quotes.
            var j = i + 1
            var quote: UInt8 = 0
            while j < n {
                let c = b[j]
                if quote != 0 { if c == quote { quote = 0 } }
                else if c == 0x22 || c == 0x27 { quote = c }
                else if c == 0x3E { break }
                j += 1
            }
            guard j < n else { throw fail("unterminated start tag") }
            let selfClosing = b[j - 1] == 0x2F
            let body = Array(b[(i + 1)..<(selfClosing ? j - 1 : j)])
            var k = 0
            while k < body.count && !isSpace(body[k]) { k += 1 }
            let name = local(String(decoding: body[0..<k], as: UTF8.self))
            var attrs: [String: String] = [:]
            while k < body.count {
                while k < body.count && isSpace(body[k]) { k += 1 }
                let ks = k
                while k < body.count && body[k] != 0x3D && !isSpace(body[k]) { k += 1 }
                let key = String(decoding: body[ks..<k], as: UTF8.self)
                while k < body.count && (isSpace(body[k]) || body[k] == 0x3D) { k += 1 }
                guard k < body.count, body[k] == 0x22 || body[k] == 0x27 else { if key.isEmpty { break }; throw fail("attribute \(key) has no quoted value") }
                let q = body[k]; k += 1
                let vs = k
                while k < body.count && body[k] != q { k += 1 }
                attrs[key] = decode(body[vs..<min(k, body.count)])
                k += 1
            }
            let node = Node(name: name, attrs: attrs)
            stack.last!.children.append(node)
            if !selfClosing { stack.append(node) }
            i = j + 1
        }
        guard stack.count == 1 else { throw fail("<\(stack.last!.name)> is never closed") }
        return root
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D }

    private static func find(_ b: [UInt8], _ pat: [UInt8], from: Int) -> Int? {
        guard pat.count > 0, b.count >= pat.count else { return nil }
        var i = from
        while i <= b.count - pat.count {
            if b[i] == pat[0] && b[i..<(i + pat.count)].elementsEqual(pat) { return i }
            i += 1
        }
        return nil
    }

    private static func decode(_ s: ArraySlice<UInt8>) -> String {
        let str = String(decoding: s, as: UTF8.self)
        guard str.contains("&") else { return str }
        var out = ""
        var rest = Substring(str)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            guard let semi = rest[amp...].firstIndex(of: ";"), rest.distance(from: amp, to: semi) <= 10 else {
                out += "&"; rest = rest[rest.index(after: amp)...]; continue
            }
            let ent = rest[rest.index(after: amp)..<semi]
            switch ent {
            case "amp": out += "&"
            case "lt": out += "<"
            case "gt": out += ">"
            case "quot": out += "\""
            case "apos": out += "'"
            default:
                var scalar: UInt32?
                if ent.hasPrefix("#x") || ent.hasPrefix("#X") { scalar = UInt32(ent.dropFirst(2), radix: 16) }
                else if ent.hasPrefix("#") { scalar = UInt32(ent.dropFirst()) }
                if let v = scalar, let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) } else { out += "&" + ent + ";" }
            }
            rest = rest[rest.index(after: semi)...]
        }
        return out + rest
    }
}

extension CSVTable {
    /// Rows from a .csv, .tsv or .xlsx file, picked by extension. `sheet` (name or
    /// 1-based number) applies to .xlsx only.
    public static func load(path: String, sheet: String? = nil) throws -> CSVTable {
        let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        switch url.pathExtension.lowercased() {
        case "xlsx", "xlsm":
            return try XLSXWorkbook(contentsOf: url).table(sheet: sheet)
        case "xls":
            throw LabelError.xlsx("Old .xls workbooks are not supported; save as .xlsx or .csv")
        default:
            guard sheet == nil else { throw LabelError.csv("--sheet only applies to .xlsx files") }
            let text = try String(contentsOf: url, encoding: .utf8)
            return try CSVTable.parse(text, separator: url.pathExtension.lowercased() == "tsv" ? "\t" : ",")
        }
    }
}
