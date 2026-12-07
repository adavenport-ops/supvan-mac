// Bounded label rendering for the preview service. It takes a starter-template id, an inline template
// or a plain-language description: never a path, URL or folder. Rendering is the same
// `Renderer.render` the app, the CLI and stdio MCP use, so the dots are the same dots.

import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP

public struct RenderedLabel: Sendable {
    public let name: String
    public let lengthMM: Int
    public let tapeHint: TapeKind?
    /// The design bitmap: exactly `lengthMM * 8` wide and 96 high with the design vertically centred.
    public let bitmap: Bitmap
    /// What prints: end trim and unprintable rows removed, as the app's proof shows it.
    public let printed: Bitmap
    public let warnings: [String]
    public let sensitive: Bool
}

public enum RenderInputError: Error, CustomStringConvertible {
    case invalid(String)
    public var description: String { if case .invalid(let m) = self { return m }; return "" }
}

/// Counts renders in flight so a burst cannot starve the process. Never blocks a thread.
final class RenderGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = 0
    private let limit: Int
    init(limit: Int) { self.limit = limit }
    func enter() -> Bool { lock.lock(); defer { lock.unlock() }; guard active < limit else { return false }; active += 1; return true }
    func leave() { lock.lock(); active -= 1; lock.unlock() }
}

struct LabelRendering {
    let limits: PreviewLimits
    let gate: RenderGate

    /// Allowed keys for any call that renders. Anything else (`path`, `folder`, `url`, `data`...) is refused.
    static let inputKeys: Set<String> = ["template_id", "template_json", "description", "fields", "records", "length_mm", "sensitive"]

    func labels(from a: JSON, preview: Bool) throws -> [RenderedLabel] {
        let sensitive: Bool
        if let raw = a["sensitive"] {
            guard let flag = raw.bool else { throw RenderInputError.invalid("sensitive must be true or false.") }
            sensitive = flag
        } else {
            sensitive = false
        }
        let sources = ["template_id", "template_json", "description"].filter { a[$0] != nil }
        guard sources.count == 1 else { throw RenderInputError.invalid("Pass exactly one of template_id, template_json or description.") }
        guard gate.enter() else { throw RenderInputError.invalid("The renderer is busy; try again in a moment.") }
        defer { gate.leave() }

        if let prompt = a["description"] {
            guard a["records"] == nil, a["fields"] == nil, let text = prompt.string, !text.isEmpty, text.utf8.count <= 2000 else {
                throw RenderInputError.invalid("description is text of up to 2000 bytes, used on its own.")
            }
            let length = try a["length_mm"].map { try intIn($0, "length_mm", 5...Template.maximumLengthMM) } ?? 50
            let draft: DescriptionDraft
            let t: Template
            do {
                draft = try DescriptionDraft.interpreting(text)
                let base = Template(name: "Described label", lengthMM: length, elements: [])
                t = try draft.template(on: base, profile: .eSeries)
            } catch {
                if sensitive {
                    throw RenderInputError.invalid("Could not interpret sensitive label description (details redacted).")
                }
                throw error
            }
            let name = sensitive ? SensitiveLabel.redactedDisplayName : (draft.title.isEmpty ? "Described label" : String(draft.title.prefix(80)))
            return [try render(t, record: [:], name: name, sensitive: sensitive)]
        }

        let template: Template
        if let id = a["template_id"] {
            guard let s = id.string, let t = StarterTemplates.named(s) else {
                throw RenderInputError.invalid("template_id must be a starter template id from list_templates.")
            }
            template = t
        } else {
            guard let inline = a["template_json"], case .object = inline else { throw RenderInputError.invalid("template_json must be an object.") }
            template = try Template.decode(inline.serialized())
        }
        try check(template)

        let fields = try strings(a["fields"], what: "fields")
        var records: [[String: String]]
        if let rs = a["records"] {
            guard let array = rs.array, !array.isEmpty, array.count <= limits.maxRecords else {
                throw RenderInputError.invalid("records is 1 to \(limits.maxRecords) objects.")
            }
            records = try array.map { try strings($0, what: "records").merging(fields) { r, _ in r } }
        } else {
            // A preview with no values uses the template's samples; staging never does.
            records = [preview && fields.isEmpty ? template.sample ?? [:] : fields]
        }
        return try records.enumerated().map { n, r in
            let name = sensitive
                ? SensitiveLabel.redactedName(index: n + 1, total: records.count)
                : (records.count == 1 ? template.name : "\(template.name) row \(n + 1)")
            return try render(template, record: r, name: name, sensitive: sensitive)
        }
    }

    private func render(_ t: Template, record: [String: String], name: String, sensitive: Bool) throws -> RenderedLabel {
        var remaining = limits.maxTemplateTextBytes
        for element in t.elements {
            let content: String
            switch element {
            case .text(let value) where value.dateField == nil: content = value.text
            case .qr(let value): content = value.data
            case .barcode(let value): content = value.data
            case .icon(let value): content = value.name
            default: continue
            }
            guard let bytes = Template.resolvedUTF8Count(of: content, upTo: remaining, fieldUTF8Count: { record[$0]?.utf8.count ?? 0 }) else {
                throw RenderInputError.invalid("The label exceeds the text limit after fields are filled.")
            }
            remaining -= bytes
        }
        let result: RenderResult
        do { result = try Renderer.render(t, record: record, redactWarnings: sensitive) }
        catch {
            if sensitive {
                if case LabelError.missingFields(let missing) = error {
                    throw RenderInputError.invalid("\(LabelError.missingFields(missing))")
                }
                throw RenderInputError.invalid("Could not render sensitive label (details redacted).")
            }
            throw RenderInputError.invalid("\(error)")
        }
        let bitmap = result.bitmap
        guard bitmap.width == t.lengthMM * dotsPerMM, (1...headDots).contains(bitmap.height) else {
            throw RenderInputError.invalid("The label did not render to a valid size.")
        }
        let layout = LabelLayout(labelLengthMM: t.lengthMM, profile: .eSeries)
        return RenderedLabel(name: String(name.prefix(80)), lengthMM: t.lengthMM, tapeHint: t.tapeHint, bitmap: layout.page(for: bitmap),
                             printed: try layout.printedDots(for: bitmap),
                             warnings: result.warnings + layout.warnings(for: bitmap),
                             sensitive: sensitive)
    }

    /// Reject templates that would be expensive or enormous before any drawing happens.
    func check(_ t: Template) throws {
        guard t.elements.count <= limits.maxElements else { throw RenderInputError.invalid("A template has at most \(limits.maxElements) elements.") }
        var bytes = t.name.utf8.count
        for e in t.elements {
            switch e {
            case .text(let x): bytes += x.text.utf8.count
            case .qr(let x): bytes += x.data.utf8.count
            case .barcode(let x): bytes += x.data.utf8.count
            case .icon(let x): bytes += x.name.utf8.count
            default: break
            }
        }
        guard bytes <= limits.maxTemplateTextBytes else { throw RenderInputError.invalid("Template text is limited to \(limits.maxTemplateTextBytes) bytes.") }
    }

    func strings(_ j: JSON?, what: String) throws -> [String: String] {
        guard let j else { return [:] }
        guard case .object(let o) = j, o.count <= limits.maxFields else { throw RenderInputError.invalid("\(what) holds at most \(limits.maxFields) fields.") }
        var out: [String: String] = [:]
        for (k, v) in o {
            let s: String
            switch v {
            case .string(let x): s = x
            case .number(let n): s = n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
            case .bool(let b): s = String(b)
            default: throw RenderInputError.invalid("\(what).\(k) must be text, a number or true/false.")
            }
            guard s.utf8.count <= limits.maxFieldValueBytes, k.utf8.count <= 128 else {
                throw RenderInputError.invalid("\(what).\(k) is longer than \(limits.maxFieldValueBytes) bytes.")
            }
            out[k] = s
        }
        return out
    }

    func intIn(_ j: JSON, _ name: String, _ range: ClosedRange<Int>) throws -> Int {
        guard let v = j.int, range.contains(v) else { throw RenderInputError.invalid("\(name) is \(range.lowerBound) to \(range.upperBound).") }
        return v
    }
}
