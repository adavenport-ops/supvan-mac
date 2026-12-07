import Foundation
import SupvanLabels

public extension Tool {
    /// The label intent layer over MCP: the same ideas Describe a Label shows on the Mac.
    static let suggestLabelIdeas = Tool(
        name: "suggest_label_ideas",
        description: "Turn a loose description of something to label, for example \"smoked paprika, opened today\" or \"batteries in the hall cupboard\", into up to five rendered label ideas for one label length. Each idea lists its fields, the printed title height in mm and a template_json to pass to preview_label or print_labels after the person chooses. Quoted text is kept verbatim. This tool only renders: it never stages or prints.",
        inputSchema: ["type": "object", "required": ["description"], "additionalProperties": false,
                      "properties": [
                        "description": ["type": "string", "minLength": 1, "maxLength": 500,
                                        "description": "What the label is for, in the person's own words."],
                        "length_mm": ["type": "integer", "minimum": 15, "maximum": 120, "description": "Label length in mm. Default 50."],
                        "limit": ["type": "integer", "minimum": 1, "maximum": 5, "description": "Ideas to return. Default 3."],
                        "preview": ["type": "boolean", "description": "Include PNG proofs at twice the dot size. Default true."],
                      ]]
    ) { args in
        guard case .object(let values) = args,
              Set(values.keys).isSubset(of: ["description", "length_mm", "limit", "preview"]) else {
            throw ToolError("Use description, and optionally length_mm, limit and preview.")
        }
        guard let description = values["description"]?.string, (1...500).contains(description.count),
              !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError("Describe what the label is for, up to 500 characters.")
        }
        var length = 50
        if let raw = values["length_mm"] {
            guard let n = raw.int, (15...120).contains(n) else { throw ToolError("length_mm must be a whole number from 15 to 120.") }
            length = n
        }
        var limit = 3
        if let raw = values["limit"] {
            guard let n = raw.int, (1...5).contains(n) else { throw ToolError("limit must be from 1 to 5.") }
            limit = n
        }
        var preview = true
        if let raw = values["preview"] {
            guard let b = raw.bool else { throw ToolError("preview must be true or false.") }
            preview = b
        }

        let base = Template(name: "Label idea", lengthMM: length, elements: [], tape: "continuous")
        let ideas = LabelIdeas.suggest(description, on: base, limit: limit)
        var entries: [JSON] = []
        for idea in ideas {
            let templateJSON = try JSON.parse(JSONEncoder().encode(idea.template))
            var entry: [String: JSON] = [
                "id": .string(idea.id),
                "name": .string(idea.name),
                "reason": .string(idea.reason),
                "title": .string(idea.draft.title),
                "template_json": templateJSON,
            ]
            if !idea.draft.subtitle.isEmpty { entry["subtitle"] = .string(idea.draft.subtitle) }
            if let icon = idea.draft.icon { entry["icon"] = .string(icon) }
            if !idea.draft.qr.isEmpty { entry["qr"] = .string(idea.draft.qr) }
            if let date = idea.draft.dateField { entry["date_days_from_today"] = .number(Double(date.daysOffset)) }
            if let cap = idea.titleCapHeightMM { entry["title_cap_height_mm"] = .number((cap * 10).rounded() / 10) }
            if idea.isSmall { entry["small_on_this_label"] = .bool(true) }
            if !idea.warnings.isEmpty { entry["warnings"] = .array(idea.warnings.map(JSON.string)) }
            entries.append(.object(entry))
        }
        let response: JSON = [
            "length_mm": .number(Double(length)),
            "ideas": .array(entries),
            "next": .string(entries.isEmpty
                ? "Ask what the item is, or put the exact wording in quotes."
                : "Show the ideas, let the person choose, then call preview_label with that idea's template_json. Staging and printing still need print_labels and confirm_print."),
        ]
        var content: [ToolResult.Content] = [.text(String(decoding: response.serialized(), as: UTF8.self))]
        if preview {
            content += ideas.map { ToolResult.Content.image(data: PNG.encode($0.preview, scale: 2), mimeType: "image/png") }
        }
        return ToolResult(content)
    }
}
