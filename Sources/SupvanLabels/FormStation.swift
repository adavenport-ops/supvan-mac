// Locked fill-and-print ("form station"): an operator fills the named fields of a
// saved template, reviews the rendered dots and copies, then stages. The layout
// is a value that is only ever read: nothing here edits layers, saves a template
// or prints. Pure Foundation, so the Mac app and the local MCP server share it
// and it tests on Linux.
//
// Rules the review enforces before a label can be staged:
//   - every field has a value (a text-only field may be explicitly allowed blank);
//   - a value feeding a QR code or barcode must produce a symbol that scans:
//     QR modules of at least 2 dots, a Code 128 symbol that fits its layer and
//     the label (the renderer only warns about these);
//   - copies are a whole number from 1 to 99;
//   - a template whose field names are ambiguous cannot be filled; the operator
//     is sent to edit the original instead.

import Foundation
import SupvanCore

public struct FormStation: Sendable {
    public static let copiesRange = 1...99
    public static let maximumValueBytes = 512

    /// One input on the form. A name used by several layers is a single field.
    public struct Field: Equatable, Sendable, Identifiable {
        public let name: String
        public var id: String { name }
        /// Name for people: `use_by` reads "Use by".
        public let title: String
        /// 1-based numbers of the layers this field drives.
        public let layers: [Int]
        public let feedsText: Bool
        public let feedsCode: Bool
        public let feedsIcon: Bool
        /// The template's example value; shown as a prompt, never printed.
        public let example: String?
        /// A value the template author explicitly saved; the only prefill.
        public let savedValue: String?
        /// Only a field that feeds text alone may be left empty.
        public var mayBeBlank: Bool { !feedsCode && !feedsIcon }
    }

    /// Every layer is locked. `fields` names the inputs that change what a layer draws.
    public struct LayerInfo: Equatable, Sendable, Identifiable {
        public let number: Int
        public var id: Int { number }
        public let kind: String
        public let summary: String
        public let bounds: DotRect
        public let fields: [String]
        public var followsFields: Bool { !fields.isEmpty }
    }

    public let template: Template
    public let fields: [Field]
    public let layers: [LayerInfo]
    /// Reasons this template cannot be filled as a form. Edit the original to fix them.
    public let templateProblems: [String]

    public init(template: Template) {
        self.template = template

        struct Use { var layers: [Int] = []; var text = false; var code = false; var icon = false }
        var order: [String] = []
        var uses: [String: Use] = [:]
        var problems: [String] = []
        var infos: [LayerInfo] = []
        var emptyPlaceholderLayers: [Int] = []

        for (index, element) in template.elements.enumerated() {
            let number = index + 1
            var source: String?
            var role = 0   // 0 text, 1 code, 2 icon
            switch element {
            case .text(let t) where t.dateField == nil: source = t.text
            case .barcode(let b): source = b.data; role = 1
            case .qr(let q): source = q.data; role = 1
            case .icon(let i): source = i.name; role = 2
            default: break
            }
            var names: [String] = []
            for name in source.map(Template.placeholders(in:)) ?? [] {
                if name.isEmpty {
                    if !emptyPlaceholderLayers.contains(number) { emptyPlaceholderLayers.append(number) }
                    continue
                }
                if !names.contains(name) { names.append(name) }
                if uses[name] == nil { order.append(name) }
                var use = uses[name] ?? Use()
                if !use.layers.contains(number) { use.layers.append(number) }
                switch role {
                case 1: use.code = true
                case 2: use.icon = true
                default: use.text = true
                }
                uses[name] = use
            }
            infos.append(LayerInfo(number: number, kind: element.kindName, summary: Self.summary(of: element),
                                   bounds: element.bounds, fields: names))
        }
        if !emptyPlaceholderLayers.isEmpty {
            let list = emptyPlaceholderLayers.map(String.init).joined(separator: ", ")
            problems.append("Layer\(emptyPlaceholderLayers.count == 1 ? "" : "s") \(list) contain an empty {{ }} field name.")
        }
        // Two names that differ only by case or punctuation cannot be told apart on a form.
        func canonical(_ name: String) -> String { String(name.lowercased().filter { $0.isLetter || $0.isNumber }) }
        for group in Dictionary(grouping: order, by: canonical).values where group.count > 1 {
            let quoted = group.map { "“\($0)”" }.joined(separator: " and ")
            problems.append("Fields \(quoted) differ only by case or punctuation; rename one in the original.")
        }
        if template.elements.isEmpty {
            problems.append("This template has no layers to print.")
        }

        layers = infos
        templateProblems = problems.sorted()
        fields = order.map { name in
            let use = uses[name] ?? Use()
            let saved = template.savedValues?[name]
            return Field(name: name, title: Self.title(for: name), layers: use.layers,
                         feedsText: use.text, feedsCode: use.code, feedsIcon: use.icon,
                         example: template.sample?[name], savedValue: saved)
        }
    }

    // MARK: Names and entry

    /// `use_by` reads "Use by"; `SSID` is left alone.
    public static func title(for name: String) -> String {
        let spaced = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        guard let first = spaced.first else { return name }
        return first.uppercased() + spaced.dropFirst()
    }

    /// Strictly whole ASCII digits within the copies range.
    public static func copies(from text: String) throws -> Int {
        let digits = text.trimmingCharacters(in: .whitespaces)
        guard !digits.isEmpty, digits.utf8.count <= 3, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let n = Int(digits), copiesRange.contains(n) else {
            throw LabelError.template("Copies must be a whole number from \(copiesRange.lowerBound) to \(copiesRange.upperBound).")
        }
        return n
    }

    /// Operators type one line: line breaks and tabs become spaces, other control characters are dropped.
    public static func clean(_ raw: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in raw.unicodeScalars {
            if s == "\n" || s == "\r" || s == "\t" { scalars.append(" ") }
            else if s.properties.generalCategory == .control { continue }
            else { scalars.append(s) }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /// Values to start from: only what the template author explicitly saved.
    public var initialValues: [String: String] {
        Dictionary(uniqueKeysWithValues: fields.compactMap { f in f.savedValue.map { (f.name, $0) } })
    }

    /// Dot rectangles of the layers that follow a field, for these values. Everything outside them is locked artwork.
    public func fieldRegions(record: [String: String]) -> [DotRect] {
        template.elements.enumerated().compactMap { index, element in
            layers[index].followsFields ? element.bounds(record: record) : nil
        }
    }

    // MARK: Review

    public struct Review: Sendable {
        /// Why staging is blocked. Empty when the label can be staged.
        public var errors: [String]
        /// Per-field reason, for marking the input.
        public var fieldErrors: [String: String]
        public var warnings: [String]
        /// The cleaned values the label was rendered from.
        public var record: [String: String]
        public var copies: Int
        public var lengthMM: Int
        public var requiredTape: TapeKind?
        /// Locked date layers and the values they resolve to now.
        public var automaticDates: [String]
        /// Present only when `errors` is empty; exactly what stages.
        public var label: LabelBatch.Label?
        /// With blanks shown as [field], so the operator sees where values land. Never stageable.
        public var draft: LabelBatch.Label?

        public var canStage: Bool { errors.isEmpty && label != nil }

        public func estimate(gapMM: Int = 0) -> QueuePlan.Estimate {
            QueuePlan.estimate([.init(lengthMM: lengthMM, copies: copies)], gapMM: gapMM)
        }
    }

    public func review(values: [String: String], copies: Int = 1, blankAllowed: Set<String> = [],
                       profile: ProtocolProfile = .eSeries, dateContext: LabelDateContext = .init()) -> Review {
        var review = Review(errors: [], fieldErrors: [:], warnings: [], record: [:], copies: copies,
                            lengthMM: template.lengthMM, requiredTape: template.tapeHint, automaticDates: [])
        guard templateProblems.isEmpty else {
            review.errors = templateProblems
            return review
        }
        if !Self.copiesRange.contains(copies) {
            review.errors.append("Copies must be a whole number from \(Self.copiesRange.lowerBound) to \(Self.copiesRange.upperBound).")
        }
        let known = Set(fields.map(\.name))
        let unknown = values.keys.filter { !known.contains($0) }.sorted()
        if !unknown.isEmpty {
            let names = unknown.map { "“\($0)”" }.joined(separator: ", ")
            let accepted = fields.isEmpty ? "This template has no fields." : "Fields: \(fields.map(\.name).joined(separator: ", "))."
            review.errors.append("No field named \(names). \(accepted)")
        }

        func fail(_ name: String, _ message: String) {
            review.fieldErrors[name] = review.fieldErrors[name] ?? message
            review.errors.append(message)
        }
        for field in fields {
            let value = Self.clean(values[field.name] ?? "")
            review.record[field.name] = value
            if value.utf8.count > Self.maximumValueBytes {
                fail(field.name, "\(field.title) is \(value.utf8.count) bytes; the most a field holds is \(Self.maximumValueBytes).")
            } else if value.isEmpty {
                if !field.mayBeBlank {
                    fail(field.name, "\(field.title) is required: it is encoded in \(field.feedsCode ? "a QR code or barcode" : "an icon name").")
                } else if !blankAllowed.contains(field.name) {
                    fail(field.name, "\(field.title) is empty. Enter a value or choose to leave it blank.")
                }
            }
        }

        // Codes must scan, not just render. The renderer only warns about these.
        for (index, element) in template.elements.enumerated() where layers[index].followsFields {
            let number = index + 1
            let names = layers[index].fields
            func reject(_ message: String) { for name in names { fail(name, message) } }
            switch element {
            case .qr(let q):
                let data = Template.fill(q.data, review.record)
                guard let ecc = QRCode.Ecc(letter: q.ecc ?? "M") else { reject("QR code (layer \(number)): error correction must be L, M, Q or H."); continue }
                guard let code = try? QRCode.encode(text: data, ecc: ecc) else {
                    reject("QR code (layer \(number)) cannot hold “\(Self.excerpt(data))” (\(data.utf8.count) bytes). Shorten it."); continue
                }
                let quiet = q.includesQuietZone == true ? 8 : 0
                if q.moduleDots(for: code.size) < 2 {
                    reject("QR code (layer \(number)) is too large for its \(q.size) dots: “\(Self.excerpt(data))” needs \((code.size + quiet) * 2) dots for 2-dot modules. Shorten it.")
                }
            case .barcode(let b):
                let data = Template.fill(b.data, review.record)
                let symbol: Code128.Symbol
                do { symbol = try Code128.symbol(data, moduleDots: b.moduleDots ?? 2) }
                catch { reject("Barcode (layer \(number)): \(error)"); continue }
                var canvas = Canvas(width: template.widthDots, height: template.heightDots)
                if b.rotation != nil, b.rotation != .upright {
                    canvas.transform = ElementTransform(frame: b.frame(symbolWidth: symbol.width), rotation: b.rotation ?? .upright)
                }
                let footprint = canvas.mapped(DotRect(x: b.symbolStart(symbol.width), y: b.y, w: symbol.width, h: b.h))
                let room = b.w.map { "its \($0)-dot layer" } ?? "the label"
                if !canvas.bounds.contains(footprint) || (b.w.map { symbol.width > $0 } ?? false) {
                    reject("Barcode (layer \(number)): “\(Self.excerpt(data))” makes a symbol \(symbol.width) dots wide with quiet zones; it does not fit \(room) and will not scan. Shorten it.")
                }
            default: break
            }
        }

        // Date layers are locked; show what they resolve to.
        for (index, element) in template.elements.enumerated() {
            guard case .text(let text) = element, let date = text.dateField else { continue }
            do { review.automaticDates.append("Layer \(index + 1): \(try date.value(in: dateContext))") }
            catch { review.errors.append("Layer \(index + 1): \(error)") }
        }

        if review.errors.isEmpty {
            do {
                let result = try Renderer.render(template, record: review.record, dateContext: dateContext)
                let layout = LabelLayout(labelLengthMM: template.lengthMM, profile: profile)
                review.warnings = result.warnings + layout.warnings(for: result.bitmap)
                for field in fields where review.record[field.name]?.isEmpty == true {
                    review.warnings.append("\(field.title) is blank.")
                }
                review.label = LabelBatch.Label(name: labelName(record: review.record), bitmap: result.bitmap,
                                                warnings: review.warnings, copies: copies,
                                                reminder: try template.expiryReminder(record: review.record, dateContext: dateContext))
            } catch {
                review.errors.append("\(error)")
            }
        }
        if review.label == nil {
            var shown = review.record
            for field in fields where (shown[field.name] ?? "").isEmpty { shown[field.name] = "[\(field.name)]" }
            if let draft = try? Renderer.render(template, record: shown, dateContext: dateContext) {
                review.draft = LabelBatch.Label(name: template.name, bitmap: draft.bitmap, warnings: [], copies: copies)
            }
        }
        return review
    }

    /// The template name and the first value, so the queue row says which label it is.
    private func labelName(record: [String: String]) -> String {
        let first = fields.lazy.compactMap { record[$0.name] }.first { !$0.isEmpty }
        guard let first else { return template.name }
        return "\(template.name) — \(Self.excerpt(first, limit: 40))"
    }

    private static func excerpt(_ text: String, limit: Int = 24) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    private static func summary(of element: Template.Element) -> String {
        switch element {
        case .text(let t):
            if let date = t.dateField { return "Date, today \(date.daysOffset >= 0 ? "+" : "−")\(abs(date.daysOffset)) days" }
            return excerpt(t.text.isEmpty ? "(empty text)" : t.text, limit: 40)
        case .box(let b): return b.fill == true ? "Filled box" : "Box"
        case .line: return "Line"
        case .barcode(let b): return "Code 128 of \(excerpt(b.data, limit: 30))"
        case .qr(let q): return "QR code of \(excerpt(q.data, limit: 30))"
        case .icon(let i): return "Icon \(excerpt(i.name, limit: 30))"
        case .image(let i): return "Image \(i.bitmap.width) × \(i.bitmap.height) dots"
        case .frame(let f): return "Frame \(f.style.displayName)"
        }
    }
}
