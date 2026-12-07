// Capture manifest: the open, portable file a phone (or anything else) hands to the
// Mac after a walk-around: named items, how many labels each needs, an optional
// calendar date. It is data, never a command. The Mac re-validates it, shows it
// for review and stages labels only when the person says so
// (docs/MOBILE-CAPTURE.md). Nothing here prints, listens or connects.
//
// It is a list of the single-label requests the local request inbox reads
// (docs/LABEL-REQUESTS.md): each item maps to one of them, see
// `Item.inboxRequestJSON`. Limits here are chosen to fit that contract.
//
// Pure Foundation + SupvanCore, so it builds and tests the same on Linux. The
// capture page (Resources/Capture/walk-around-capture.html) carries a second
// implementation of the same rules in JavaScript; CaptureManifestPageTests keeps
// the two in step, including the digest.

import Foundation
import SupvanCore

public enum CaptureManifestError: Error, Equatable, CustomStringConvertible {
    case tooLarge(bytes: Int)
    case malformed(String)
    case unsupportedSchema(String)
    case invalid(String)
    case duplicateID(String)
    case duplicateItem(String)
    case digestMismatch
    case empty

    public var description: String {
        let limits = CaptureManifest.Limits.self
        switch self {
        case .tooLarge(let bytes):
            return "The list is \(bytes / 1024) KiB; the limit is \(limits.maxFileBytes / 1024) KiB. Split the list in two."
        case .malformed(let why):
            return "This isn’t a readable capture manifest. \(why)"
        case .unsupportedSchema(let found):
            return "This file uses “\(found)”; this app understands “\(CaptureManifest.schemaID)”."
        case .invalid(let why):
            return why
        case .duplicateID(let id):
            return "Two entries share the identifier \(id). The file is damaged; export it again from the phone."
        case .duplicateItem(let name):
            return "“\(name)” is listed more than once with the same date. Merge the entries on the phone and export again."
        case .digestMismatch:
            return "The list changed after it was exported (its checksum does not match), so it was not opened. Export it again from the phone."
        case .empty:
            return "The list has no items."
        }
    }
}

public struct CaptureManifest: Equatable, Sendable {
    public static let schemaID = "supvan.capture-manifest/1"
    public static let fileExtensionHint = ".supvanmanifest.json"

    /// One set of bounds, shared with the capture page (the page publishes the same
    /// numbers in a JSON block and a test compares them).
    public enum Limits {
        public static let maxFileBytes = 64 * 1024
        public static let maxItems = 100
        public static let maxNameCharacters = 60
        public static let maxNoteCharacters = 80
        public static let maxTitleCharacters = 60
        public static let minQuantity = 1
        public static let maxQuantity = 50
        public static let maxTotalLabels = 500
        public static let minYear = 1970
        public static let maxYear = 2199
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let id: String
        /// Exactly as entered. Leading zeros, case and punctuation are never changed.
        public let name: String
        public let quantity: Int
        /// A calendar date, `YYYY-MM-DD`, exactly as entered. Never a point in time.
        public let date: String?
        /// For the reviewer. Not printed.
        public let note: String?

        public init(id: String = UUID().uuidString.lowercased(), name: String, quantity: Int = 1, date: String? = nil, note: String? = nil) {
            self.id = id
            self.name = name
            self.quantity = quantity
            self.date = date
            self.note = note
        }

        /// What goes on the label: the name, then the date on its own line.
        public var labelText: String { date.map { "\(name)\n\($0)" } ?? name }

        /// This item as a single-label request for the local request inbox (docs/LABEL-REQUESTS.md, version 1):
        /// the item's own identifier makes a repeat the same request, `requester` is the list name, and only
        /// fields that contract allows are written. The inbox reads the file with its own validation.
        public func inboxRequestJSON(requester: String) -> Data {
            let object: [String: Any] = ["version": 1, "id": id, "requester": requester, "text": labelText, "copies": quantity]
            return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
        }
        /// Two entries with this key are the same thing counted twice.
        public var duplicateKey: String { CaptureManifest.duplicateKey(name: name, date: date) }
    }

    public let id: String
    public let title: String
    /// `YYYY-MM-DDTHH:MM:SSZ`, kept as written.
    public let createdAt: String
    public let items: [Item]
    public let digest: String

    public var totalLabels: Int { items.reduce(0) { $0 + $1.quantity } }

    // MARK: Building

    /// Validates the parts, then seals them with the digest.
    public init(id: String = UUID().uuidString.lowercased(), title: String, createdAt: String, items: [Item]) throws {
        try Self.validate(id: id, title: title, createdAt: createdAt, items: items)
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.items = items
        self.digest = Self.digest(id: id, title: title, createdAt: createdAt, items: items)
    }

    public static func timestamp(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02dZ", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    // MARK: Reading

    private struct Wire: Decodable {
        struct WireItem: Decodable {
            var id: String
            var name: String
            var quantity: Int
            var date: String?
            var note: String?
        }
        var schema: String
        var id: String
        var title: String
        var createdAt: String
        var items: [WireItem]
        var digest: String
    }

    /// True when the data is JSON that claims to be a capture manifest (any version), so callers can route a
    /// dropped `.json` file here instead of treating it as a template.
    public static func looksLikeCaptureManifest(_ data: Data) -> Bool {
        guard data.count <= Limits.maxFileBytes * 4,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let schema = object["schema"] as? String else { return false }
        return schema.hasPrefix("supvan.capture-manifest/")
    }

    public static func decode(_ data: Data) throws -> CaptureManifest {
        guard data.count <= Limits.maxFileBytes else { throw CaptureManifestError.tooLarge(bytes: data.count) }
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let schema = object["schema"] as? String, schema != schemaID {
            throw CaptureManifestError.unsupportedSchema(schema.count > 40 ? String(schema.prefix(40)) + "…" : schema)
        }
        let wire: Wire
        do { wire = try JSONDecoder().decode(Wire.self, from: data) }
        catch let DecodingError.keyNotFound(key, _) { throw CaptureManifestError.malformed("“\(key.stringValue)” is missing.") }
        catch let DecodingError.typeMismatch(_, context), let DecodingError.valueNotFound(_, context) {
            throw CaptureManifestError.malformed("\(Self.path(context.codingPath)) has the wrong type\(Self.hint(context.codingPath)).")
        }
        catch {
            if (try? JSONSerialization.jsonObject(with: data)) == nil { throw CaptureManifestError.malformed("The file is not valid JSON.") }
            throw CaptureManifestError.malformed("A value in the file is not usable (quantities are whole numbers, everything else is text).")
        }
        let request = try CaptureManifest(
            id: wire.id, title: wire.title, createdAt: wire.createdAt,
            items: wire.items.map { Item(id: $0.id, name: $0.name, quantity: $0.quantity, date: $0.date, note: $0.note) })
        guard request.digest == wire.digest else { throw CaptureManifestError.digestMismatch }
        return request
    }

    private static func hint(_ codingPath: [CodingKey]) -> String {
        codingPath.last?.stringValue == "quantity" ? " (quantities are whole numbers)" : ""
    }

    private static func path(_ codingPath: [CodingKey]) -> String {
        let parts = codingPath.map { $0.intValue.map { "item \($0 + 1)" } ?? $0.stringValue }
        return parts.isEmpty ? "A value" : "“\(parts.joined(separator: " › "))”"
    }

    // MARK: Writing

    /// Stable, human-readable JSON. Fields keep the order below, so a diff of two exports is readable.
    public func encoded() -> Data {
        func q(_ s: String) -> String {
            var out = "\""
            for scalar in s.unicodeScalars {
                switch scalar {
                case "\"": out += "\\\""
                case "\\": out += "\\\\"
                default: out.unicodeScalars.append(scalar)   // validated: no control characters
                }
            }
            return out + "\""
        }
        var lines: [String] = []
        lines.append("{")
        lines.append("  \"schema\": \(q(Self.schemaID)),")
        lines.append("  \"id\": \(q(id)),")
        lines.append("  \"title\": \(q(title)),")
        lines.append("  \"createdAt\": \(q(createdAt)),")
        lines.append("  \"items\": [")
        for (index, item) in items.enumerated() {
            var fields = ["\"id\": \(q(item.id))", "\"name\": \(q(item.name))", "\"quantity\": \(item.quantity)"]
            if let date = item.date { fields.append("\"date\": \(q(date))") }
            if let note = item.note { fields.append("\"note\": \(q(note))") }
            lines.append("    {\(fields.joined(separator: ", "))}\(index == items.count - 1 ? "" : ",")")
        }
        lines.append("  ],")
        lines.append("  \"digest\": \(q(digest))")
        lines.append("}")
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    // MARK: Digest

    private static let unitSeparator = "\u{1F}"
    private static let recordSeparator = "\u{1E}"

    /// SHA-256 over a fixed text form of everything the file says. The capture page computes the same string.
    public static func canonicalText(id: String, title: String, createdAt: String, items: [Item]) -> String {
        let rows = items.map { [$0.id, $0.name, String($0.quantity), $0.date ?? "", $0.note ?? ""].joined(separator: unitSeparator) }
        return ([schemaID, id, title, createdAt] + rows).joined(separator: recordSeparator)
    }

    public static func digest(id: String, title: String, createdAt: String, items: [Item]) -> String {
        BridgeDigest.sha256Hex(Data(canonicalText(id: id, title: title, createdAt: createdAt, items: items).utf8))
    }

    /// The digest with the export time left out. Exporting an unchanged list again gives the same content
    /// digest, so a repeat is recognised as a repeat.
    public var contentDigest: String { Self.digest(id: id, title: title, createdAt: "", items: items) }

    /// A UUID derived from a seed (version-5 style, from SHA-256). Typed lists have no identifiers of their
    /// own, so theirs come from their content: the same text transferred twice has the same identity.
    static func stableID(_ seed: String) -> String {
        let hex = Array(BridgeDigest.sha256Hex(Data(seed.utf8)).utf8.prefix(32))
        var bytes = stride(from: 0, to: 32, by: 2).map { UInt8(String(decoding: hex[$0..<$0 + 2], as: UTF8.self), radix: 16)! }
        bytes[6] = bytes[6] & 0x0F | 0x50
        bytes[8] = bytes[8] & 0x3F | 0x80
        let h = bytes.map { String(format: "%02x", $0) }.joined()
        return "\(h.prefix(8))-\(h.dropFirst(8).prefix(4))-\(h.dropFirst(12).prefix(4))-\(h.dropFirst(16).prefix(4))-\(h.dropFirst(20))"
    }

    // MARK: Validation

    public static func duplicateKey(name: String, date: String?) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased() + unitSeparator + (date ?? "")
    }

    /// Text that prints and reads as typed: no control or line-separator characters, nothing at either end
    /// that a person could not see.
    static func clean(_ text: String, field: String, limit: Int) throws {
        guard !text.isEmpty else { throw CaptureManifestError.invalid("\(field) is empty.") }
        let scalars = text.unicodeScalars
        guard scalars.count <= limit else {
            throw CaptureManifestError.invalid("\(field) “\(text.prefix(20))…” is \(scalars.count) characters; the limit is \(limit).")
        }
        for scalar in scalars {
            let category = scalar.properties.generalCategory
            if category == .control || category == .lineSeparator || category == .paragraphSeparator {
                throw CaptureManifestError.invalid("\(field) “\(text.prefix(20))” contains a hidden or control character (U+\(String(format: "%04X", scalar.value))).")
            }
        }
        if scalars.first!.properties.isWhitespace || scalars.last!.properties.isWhitespace {
            throw CaptureManifestError.invalid("\(field) “\(text)” starts or ends with a space.")
        }
    }

    /// A real calendar date in `YYYY-MM-DD`, with no time zone to shift it.
    public static func isCalendarDate(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 10, bytes[4] == 0x2D, bytes[7] == 0x2D else { return false }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                guard bytes[i] >= 0x30, bytes[i] <= 0x39 else { return nil }
                value = value * 10 + Int(bytes[i] - 0x30)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              (Limits.minYear...Limits.maxYear).contains(year), (1...12).contains(month) else { return false }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        return (1...days).contains(day)
    }

    static func isTimestamp(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard bytes.count == 20, bytes[10] == 0x54, bytes[19] == 0x5A, bytes[13] == 0x3A, bytes[16] == 0x3A,
              isCalendarDate(String(decoding: bytes[0..<10], as: UTF8.self)) else { return false }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                guard bytes[i] >= 0x30, bytes[i] <= 0x39 else { return nil }
                value = value * 10 + Int(bytes[i] - 0x30)
            }
            return value
        }
        guard let h = number(11..<13), let m = number(14..<16), let s = number(17..<19) else { return false }
        return h < 24 && m < 60 && s < 60
    }

    static func isIdentifier(_ text: String) -> Bool {
        UUID(uuidString: text) != nil && text == text.lowercased() && text.utf8.count == 36
    }

    static func validate(id: String, title: String, createdAt: String, items: [Item]) throws {
        guard isIdentifier(id) else { throw CaptureManifestError.invalid("The list identifier is not a lowercase UUID.") }
        try clean(title, field: "The list name", limit: Limits.maxTitleCharacters)
        guard isTimestamp(createdAt) else { throw CaptureManifestError.invalid("The creation time “\(createdAt.prefix(30))” is not UTC like 2026-12-06T18:30:00Z.") }
        guard !items.isEmpty else { throw CaptureManifestError.empty }
        guard items.count <= Limits.maxItems else {
            throw CaptureManifestError.invalid("The list has \(items.count) items; the limit is \(Limits.maxItems).")
        }
        var ids = Set<String>(), keys = Set<String>(), total = 0
        for (index, item) in items.enumerated() {
            let place = "Item \(index + 1)"
            guard isIdentifier(item.id) else { throw CaptureManifestError.invalid("\(place) has an identifier that is not a lowercase UUID.") }
            guard ids.insert(item.id).inserted else { throw CaptureManifestError.duplicateID(item.id) }
            try clean(item.name, field: "\(place) name", limit: Limits.maxNameCharacters)
            guard (Limits.minQuantity...Limits.maxQuantity).contains(item.quantity) else {
                throw CaptureManifestError.invalid("“\(item.name)” asks for \(item.quantity) labels; use \(Limits.minQuantity) to \(Limits.maxQuantity).")
            }
            if let date = item.date {
                guard isCalendarDate(date) else {
                    throw CaptureManifestError.invalid("“\(item.name)” has the date “\(date.prefix(20))”. Use a real date as YYYY-MM-DD.")
                }
            }
            if let note = item.note { try clean(note, field: "\(place) note", limit: Limits.maxNoteCharacters) }
            guard keys.insert(item.duplicateKey).inserted else { throw CaptureManifestError.duplicateItem(item.name) }
            total += item.quantity
        }
        guard total <= Limits.maxTotalLabels else {
            throw CaptureManifestError.invalid("The list asks for \(total) labels; the limit is \(Limits.maxTotalLabels) per list.")
        }
    }

    // MARK: Plain text (a note typed on any phone)

    public struct TextImport: Equatable, Sendable {
        public let request: CaptureManifest
        /// What was merged or skipped, for the review sheet.
        public let notices: [String]
    }

    /// Reads a list typed into any notes or spreadsheet app: one item per line, `Name`, `Name, 2`,
    /// `Name x2` or `Name, 2, 2026-12-31, note` (comma or tab). `#` lines are comments. Repeated names are
    /// added together and the review sheet says so. Anything it cannot read is reported with its line.
    public static func fromText(_ text: String, title: String, now: Date = Date(), id: String? = nil) throws -> TextImport {
        guard text.utf8.count <= Limits.maxFileBytes else { throw CaptureManifestError.tooLarge(bytes: text.utf8.count) }
        let normalised = text.replacingOccurrences(of: "\u{FEFF}", with: "")
        let listID = id ?? stableID("text\(unitSeparator)\(normalised.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))")
        var items: [Item] = [], notices: [String] = [], position: [String: Int] = [:]
        var lineNumber = 0
        for rawLine in normalised.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").split(separator: "\n", omittingEmptySubsequences: false) {
            lineNumber += 1
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let separator: Character = line.contains("\t") && !line.contains(",") ? "\t" : ","
            let fields = try CSVTable.parseRows(line, separator: separator).first ?? []
            guard var name = fields.first.map({ $0.trimmingCharacters(in: .whitespaces) }), !name.isEmpty else { continue }
            var quantity = 1
            let rest = fields.dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            if items.isEmpty, ["name", "item"].contains(name.lowercased()), rest.first?.lowercased().hasPrefix("q") == true { continue }  // header row
            if rest.isEmpty, let suffix = quantitySuffix(in: name) { name = suffix.name; quantity = suffix.quantity }
            var date: String?, note: String?
            if let quantityField = rest.first, !quantityField.isEmpty {
                guard let q = Int(quantityField) else {
                    throw CaptureManifestError.invalid("Line \(lineNumber): the quantity “\(quantityField.prefix(12))” is not a whole number.")
                }
                quantity = q
            }
            if rest.count > 1, !rest[1].isEmpty { date = rest[1] }
            if rest.count > 2, !rest[2].isEmpty { note = rest[2] }
            let item = Item(id: stableID("\(listID)\(unitSeparator)\(duplicateKey(name: name, date: date))"), name: name, quantity: quantity, date: date, note: note)
            if let at = position[item.duplicateKey] {
                let existing = items[at]
                items[at] = Item(id: existing.id, name: existing.name, quantity: existing.quantity + quantity, date: existing.date, note: existing.note)
                notices.append("“\(name)” appears more than once; line \(lineNumber) was added to its quantity.")
            } else {
                try validateOne(item, line: lineNumber)
                position[item.duplicateKey] = items.count
                items.append(item)
            }
        }
        let request = try CaptureManifest(id: listID, title: title, createdAt: timestamp(now), items: items)
        return TextImport(request: request, notices: notices)
    }

    private static func validateOne(_ item: Item, line: Int) throws {
        do { try validate(id: UUID().uuidString.lowercased(), title: "x", createdAt: "2000-01-01T00:00:00Z", items: [item]) }
        catch let error as CaptureManifestError { throw CaptureManifestError.invalid("Line \(line): \(error)") }
    }

    private static func quantitySuffix(in name: String) -> (name: String, quantity: Int)? {
        for marker in [" x", " X", " ×"] {
            guard let range = name.range(of: marker, options: .backwards) else { continue }
            let digits = name[range.upperBound...]
            guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }), let q = Int(digits) else { continue }
            let head = name[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            if !head.isEmpty { return (head, q) }
        }
        return nil
    }

    /// Anything a person might hand over: a capture-manifest file or a typed list.
    public static func read(_ data: Data, fileName: String, now: Date = Date()) throws -> TextImport {
        if looksLikeCaptureManifest(data) { return TextImport(request: try decode(data), notices: []) }
        guard let text = String(data: data, encoding: .utf8) else {
            throw CaptureManifestError.malformed("The file is not UTF-8 text.")
        }
        let first = text.drop { $0.isWhitespace }.first
        if first == "{" || first == "[" { throw CaptureManifestError.malformed("It is JSON, but not a Supvan capture manifest.") }
        let stem = (fileName as NSString).deletingPathExtension
        let title = String(stem.unicodeScalars.prefix(Limits.maxTitleCharacters)).trimmingCharacters(in: .whitespaces)
        return try fromText(text, title: title.isEmpty ? "Capture manifest" : title, now: now)
    }

    // MARK: Hand-off to the label request inbox

    /// One single-label request, ready to write as `<id>.supvanrequest`.
    public struct InboxRequest: Equatable, Sendable {
        public let itemID: String
        public let fileName: String
        public let data: Data
    }

    /// The chosen items (all of them when `selecting` is nil) as the exact single-label JSON the request inbox
    /// reads, in list order. An item's identifier is its request `id`, so the same item sent again is the same
    /// request, and the bytes are identical every time.
    public func inboxRequests(selecting ids: Set<String>? = nil) -> [InboxRequest] {
        items.filter { ids?.contains($0.id) ?? true }.map {
            InboxRequest(itemID: $0.id, fileName: "\($0.id).supvanrequest", data: $0.inboxRequestJSON(requester: title))
        }
    }

    // MARK: Review

    /// The labels this list would stage, as ordinary Quick Label layouts. `lengthMM` nil sizes each to its text.
    public func plan(lengthMM: Int? = nil) -> HouseholdKitPlan {
        HouseholdKitPlan(
            title: title,
            requiredTape: .continuous,
            items: items.map { item in
                var template = QuickLabel.template(item.labelText, lengthMM: lengthMM)
                template.name = item.name
                return .init(name: item.name, template: template, copies: item.quantity)
            })
    }
}

/// The offline page a phone opens to build a capture manifest (Resources/Capture). One self-contained file: no
/// network, no outside scripts, nothing to install.
public enum CaptureManifestPage {
    public static let fileName = "walk-around-capture.html"

    public static var data: Data? {
        LabelResources.url("walk-around-capture", "html", in: "Resources/Capture").flatMap { try? Data(contentsOf: $0) }
    }
}
