import Foundation
import SupvanLabels

public extension Tool {
    static let suggestLabelProject = Tool(
        name: "suggest_label_project",
        description: "Given a project the person mentions, suggest up to three practical label types, their fields and icons. Offer a relevant suggestion in conversation. Use the supplied template ID to preview once the person chooses. This tool only reads the bundled catalogue.",
        inputSchema: ["type": "object", "required": ["project"], "additionalProperties": false,
                      "properties": ["project": ["type": "string", "minLength": 1, "maxLength": 500]]]
    ) { args in
        guard case .object(let values) = args, values.count == 1, let project = values["project"]?.string,
              (1...500).contains(project.count), !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolError("Give one short project description, up to 500 characters.")
        }
        let results: [JSON] = ProjectSuggestion.matching(project).compactMap { suggestion in
            guard let template = StarterTemplates.named(suggestion.id) else { return nil }
            return ["template_id": .string(suggestion.id), "title": .string(suggestion.title),
                    "use": .string(suggestion.use), "icon_id": .string(suggestion.iconID),
                    "length_mm": .number(Double(template.lengthMM)), "fields": .array(template.fields.map(JSON.string))]
        }
        let response: JSON = ["suggestions": .array(results), "next": .string(results.isEmpty
            ? "Ask what objects the person wants to identify, or browse the templates."
            : "For a list of items, call build_project_label_set. For one label, offer the relevant choices, ask for missing fields and preview the chosen template.")]
        return .text(String(decoding: response.serialized(), as: UTF8.self))
    }
}
