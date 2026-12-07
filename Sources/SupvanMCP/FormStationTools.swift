// MCP tools over the same locked fill-and-print review the Mac app uses
// (FormStation) and the patch-panel strip generator (PatchPanelStrip). Both
// preview by default; `stage` only creates a job that still needs confirm_print.

import Foundation
import SupvanLabels

extension PrinterTools {
    var formStationTools: [Tool] { [fillTemplateFormTool, patchPanelStripTool] }

    private var fillTemplateFormTool: Tool {
        Tool(name: "fill_template_form",
             description: "Fill the named fields of a saved or starter template without touching its layout, with the same checks as the Mac app's Fill and Print Form: every field needs a value, a QR code or barcode that would not scan is refused, copies are 1 to 99. Never edits or saves the template. Previews the exact dots; set stage to true to get a job for confirm_print.",
             inputSchema: ["type": "object", "required": ["template", "values"], "properties": [
                "template": ["type": "string", "description": "A starter id or personal id (`my:<slug>`)."],
                "values": ["type": "object", "description": "Field name to text. Every field the template uses must be present."],
                "blank_allowed": ["type": "array", "items": ["type": "string"], "description": "Text-only fields that may be left empty."],
                "copies": ["type": "integer", "minimum": 1, "maximum": 99],
                "profile": ["type": "string", "enum": ["e-series", "g15"]],
                "stage": ["type": "boolean", "default": false],
             ]]) { [self] args in
            guard let id = args["template"]?.string, case .object(let raw)? = args["values"] else {
                throw ToolError("Pass template (a starter or my:<slug> id) and values (an object of field text).")
            }
            var values: [String: String] = [:]
            for (name, value) in raw {
                guard let text = value.string else { throw ToolError("Field “\(name)” must be a string.") }
                values[name] = text
            }
            let template = try Template.load(id, library: templateLibrary)
            let s = try settings(args)
            let blank = Set((args["blank_allowed"]?.array ?? []).compactMap(\.string))
            return try fill(FormStation(template: template), values: values, blank: blank, settings: s, stage: args["stage"]?.bool == true)
        }
    }

    private var patchPanelStripTool: Tool {
        Tool(name: "build_patch_panel_strip",
             description: "Preview a graduated patch-panel strip: a divider at every port pitch and a tick at every port centre, one label per port. Spacing and printable width are yours; divider columns are exact (8 dots per mm) and a pitch that is not a whole number of dots is rounded from the strip origin, never cumulatively. Set stage to true to get a job for confirm_print.",
             inputSchema: ["type": "object", "required": ["ports", "pitch_mm"], "properties": [
                "ports": ["type": "integer", "minimum": 1, "maximum": 48],
                "pitch_mm": ["type": "number", "minimum": 5, "maximum": 60, "description": "Centre to centre, at most two decimals (14.5)."],
                "printable_width_mm": ["type": "integer", "minimum": 3, "maximum": 12, "description": "Across the tape. Default 12."],
                "lead_in_mm": ["type": "integer", "minimum": 0, "maximum": 10, "description": "Blank tape before the first divider. Default 1."],
                "labels": ["type": "array", "items": ["type": "string"], "description": "One label per port, in order. A missing or empty label shows the port number."],
                "profile": ["type": "string", "enum": ["e-series", "g15"]],
                "stage": ["type": "boolean", "default": false],
             ]]) { [self] args in
            guard let ports = args["ports"]?.int, case .number(let pitch)? = args["pitch_mm"] else {
                throw ToolError("Pass ports (a whole number) and pitch_mm (a number such as 14.5).")
            }
            let hundredths = Int((pitch * 100).rounded())
            guard abs(Double(hundredths) - pitch * 100) < 1e-6 else { throw ToolError("pitch_mm has at most two decimals.") }
            let spec = PatchPanelStrip.Spec(ports: ports, pitchHundredthsMM: hundredths,
                                            printableWidthMM: args["printable_width_mm"]?.int ?? 12,
                                            leadInMM: args["lead_in_mm"]?.int ?? 1)
            let labels = (args["labels"]?.array ?? []).map { $0.string ?? "" }
            let template: Template, check: PatchPanelStrip.Check
            do {
                check = try PatchPanelStrip.check(spec)
                template = try PatchPanelStrip.template(for: spec, labels: labels)
            } catch { throw ToolError("\(error)") }
            var values: [String: String] = [:]
            for port in 1...ports {
                let name = PatchPanelStrip.fieldName(port: port, ports: ports)
                let label = port <= labels.count ? FormStation.clean(labels[port - 1]) : ""
                values[name] = label.isEmpty ? String(port) : label
            }
            var s = try settings(args)
            s.copies = 1
            let result = try fill(FormStation(template: template), values: values, blank: [], settings: s, stage: args["stage"]?.bool == true)
            let geometry = """
                \(spec.ports) ports at \(PatchPanelStrip.format(hundredths: spec.pitchHundredthsMM)) mm (\(check.pitchDots) dots), \(spec.printableWidthMM) mm printable width, \(check.geometry.lengthMM) mm long.
                Dividers at dot columns \(check.geometry.dividerColumns.map(String.init).joined(separator: ", ")); \(check.wholeDotPitch ? "pitch is a whole number of dots, so every divider is exact" : "largest placement error \(String(format: "%.3f", check.maxPlacementErrorMM)) mm, not cumulative").
                Align the first divider with the left edge of port 1. Feed accuracy over a long strip is unverified on hardware.
                """
            return ToolResult([.text(geometry)] + result.content, isError: result.isError)
        }
    }

    /// Review, then preview or stage. Staging only creates a pending job; printing needs confirm_print.
    private func fill(_ station: FormStation, values: [String: String], blank: Set<String>, settings s: Settings, stage: Bool) throws -> ToolResult {
        guard FormStation.copiesRange.contains(s.copies) else { throw ToolError("copies is 1 to 99 for a form.") }
        let review = station.review(values: values, copies: s.copies, blankAllowed: blank, profile: s.profile)
        guard review.canStage, let label = review.label else {
            var content: [ToolResult.Content] = [.text("Not staged:\n- " + review.errors.joined(separator: "\n- "))]
            if let draft = review.draft { content.append(.image(data: PNG.encode(draft.bitmap, scale: 2), mimeType: "image/png")) }
            return ToolResult(content, isError: true)
        }
        let filled = try station.template.filled(with: review.record)
        let prepared = try prepare(label.bitmap, name: label.name, extraWarnings: label.warnings, s: s, filledTemplate: filled)
        if stage { return try self.stage([prepared], s: s) }
        return ToolResult([.text(describe([prepared], s: s))] + previews([prepared]))
    }
}
