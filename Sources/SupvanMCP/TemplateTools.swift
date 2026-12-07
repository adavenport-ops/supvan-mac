// MCP tools for local template library discovery (`list_templates`),
// template inspection (`inspect_template`), and atomic non-destructive
// patching (`patch_template`) backed by TemplateEditor.

import Foundation
import SupvanCore
import SupvanLabels

extension PrinterTools {
    var templateLibraryTools: [Tool] {
        [listTemplatesTool, inspectTemplateTool, patchTemplateTool]
    }

    private var listTemplatesTool: Tool {
        Tool(
            name: "list_templates",
            description: "List built-in starter templates and local personal templates (`my:<slug>`) with size, tape, tags, pin state, required fields and sample values. Pass an id as `template` to preview_label, print_labels, inspect_template or patch_template. Never prints and never exposes filesystem paths.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "Optional search text matching name, summary, id, tags or fields."],
                    "tag": ["type": "string", "description": "Optional tag filter for personal templates (e.g. Kitchen, Cables, Kids, Workshop)."],
                    "source": ["type": "string", "enum": ["all", "starter", "personal"], "description": "Limit to starter or personal templates. Default all."],
                    "pinned_only": ["type": "boolean", "description": "Return only pinned personal templates. Default false."],
                ],
            ]
        ) { [self] args in
            let query = args["query"]?.string ?? ""
            let tag = args["tag"]?.string
            let pinnedOnly = args["pinned_only"]?.bool ?? false
            let source: TemplateCatalogEntry.Source?
            switch args["source"]?.string {
            case nil, "all": source = nil
            case "starter": source = .starter
            case "personal": source = .personal
            default: throw ToolError("source is all, starter or personal")
            }
            let items: [JSON] = templateLibrary.catalog(query: query, tag: tag, source: source, pinnedOnly: pinnedOnly).map { entry in
                .object([
                    "id": .string(entry.id),
                    "source": .string(entry.source.rawValue),
                    "name": .string(entry.name),
                    "summary": .string(entry.summary),
                    "length_mm": .number(Double(entry.lengthMM)),
                    "tape": .string(entry.tape),
                    "fields": .array(entry.fields.map { .string($0) }),
                    "sample": .object(entry.sample.mapValues { .string($0) }),
                    "tags": .array(entry.tags.map { .string($0) }),
                    "pinned": .bool(entry.pinned),
                ])
            }
            return .text(String(decoding: JSON.array(items).serialized(), as: UTF8.self))
        }
    }

    private var inspectTemplateTool: Tool {
        Tool(
            name: "inspect_template",
            description: "Inspect a starter, personal (`my:<slug>`), local file or inline `template_json`: returns layer indices/IDs, dot bounds, unused printable regions, clipping/edge warnings and an optional 1-bit PNG proof. Does not print or modify files.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "template": ["type": "string", "description": "A starter id, personal id (`my:<slug>`), or local template JSON path."],
                    "template_json": ["type": "object", "description": "An inline template object."],
                    "fields": ["type": "object", "description": "Optional field values for bounds and preview rendering."],
                    "profile": ["type": "string", "enum": ["e-series", "g15"], "description": "Wire profile for printable bounds and edge-loss checks. Default e-series."],
                    "preview": ["type": "boolean", "description": "Include a 1-bit PNG proof. Default true."],
                ],
            ]
        ) { [self] args in
            let template = try resolveTemplate(from: args)
            let profile = try parseProfile(args["profile"]?.string)
            let fields = parseStringDictionary(args["fields"])
            let outcome = try TemplatePatch.inspect(template, record: fields, profile: profile)
            let payload = Self.inspectionJSON(outcome.inspection)
            let text = String(decoding: payload.serialized(), as: UTF8.self)
            if args["preview"]?.bool == false { return .text(text) }
            return ToolResult([
                .text(text),
                .image(data: PNG.encode(outcome.printed, scale: 2), mimeType: "image/png"),
            ])
        }
    }

    private var patchTemplateTool: Tool {
        Tool(
            name: "patch_template",
            description: "Apply atomic, non-destructive edits to a template via TemplateEditor without rewriting unrelated layers. Supports nudge, move, place_edge, resize_text, update_field, resize_length, align, swap_icon, border, rotate, add, delete and reorder. Returns the updated `template_json`, changed-element summary, warnings and 1-bit proof. Never prints and never writes to disk.",
            inputSchema: [
                "type": "object",
                "required": ["patches"],
                "properties": [
                    "template": ["type": "string", "description": "A starter id, personal id (`my:<slug>`), or local template JSON path."],
                    "template_json": ["type": "object", "description": "An inline template object."],
                    "patches": [
                        "type": "array",
                        "description": "Ordered list of atomic patch operations.",
                        "items": [
                            "type": "object",
                            "required": ["op"],
                            "properties": [
                                "op": ["type": "string", "enum": [
                                    "nudge", "move", "place_edge", "resize_text", "update_field",
                                    "resize_length", "align", "swap_icon", "border", "rotate",
                                    "add", "delete", "reorder",
                                ]],
                                "index": ["description": "Target layer 0-based index or id (`el-<n>`)."],
                                "indices": ["type": "array", "description": "Target layer indices or ids (`el-<n>`)."],
                                "dx": ["type": "integer"],
                                "dy": ["type": "integer"],
                                "x": ["type": "integer"],
                                "y": ["type": "integer"],
                                "w": ["type": "integer"],
                                "h": ["type": "integer"],
                                "edge": ["type": "string", "enum": ["left", "right", "top", "bottom", "horizontal_centre", "vertical_centre"]],
                                "margin": ["type": "integer"],
                                "size": ["type": "integer"],
                                "delta_steps": ["type": "integer"],
                                "text": ["type": "string"],
                                "data": ["type": "string"],
                                "weight": ["type": "string", "enum": ["bold", "regular"]],
                                "align": ["type": "string", "enum": ["left", "center", "right"]],
                                "valign": ["type": "string", "enum": ["top", "middle", "bottom"]],
                                "fit": ["type": "boolean"],
                                "invert": ["type": "boolean"],
                                "ecc": ["type": "string", "enum": ["L", "M", "Q", "H"]],
                                "module_dots": ["type": "integer"],
                                "thickness": ["type": "integer"],
                                "fill": ["type": "boolean"],
                                "length_mm": ["type": "integer"],
                                "alignment": ["type": "string", "enum": ["left", "horizontal_centre", "right", "top", "vertical_centre", "bottom"]],
                                "name": ["type": "string"],
                                "enabled": ["type": "boolean"],
                                "inset": ["type": "integer"],
                                "clockwise": ["type": "boolean"],
                                "up": ["type": "boolean"],
                                "element": ["type": "object"],
                            ],
                        ],
                    ],
                    "fields": ["type": "object", "description": "Optional field values for preview rendering."],
                    "profile": ["type": "string", "enum": ["e-series", "g15"], "description": "Wire profile. Default e-series."],
                    "preview": ["type": "boolean", "description": "Include updated 1-bit PNG proof. Default true."],
                ],
            ]
        ) { [self] args in
            let template = try resolveTemplate(from: args)
            let profile = try parseProfile(args["profile"]?.string)
            let fields = parseStringDictionary(args["fields"])
            guard let rawPatches = args["patches"]?.array, !rawPatches.isEmpty else {
                throw ToolError("patches must be a non-empty array of patch objects.")
            }
            let operations = try rawPatches.map(Self.parsePatchOperation)
            let outcome = try TemplatePatch.apply(operations, to: template, record: fields, profile: profile)
            let encodedTemplate = try JSON.parse(try outcome.template.encoded())
            let payload: JSON = .object([
                "changed_indices": .array(outcome.changedIndices.map { .number(Double($0)) }),
                "changed_elements": .array(outcome.changedIndices.map { .string("el-\($0)") }),
                "changes": .array(outcome.changes.map { .string($0) }),
                "warnings": .array(outcome.warnings.map { .string($0) }),
                "inspection": Self.inspectionJSON(outcome.inspection),
                "template_json": encodedTemplate,
            ])
            let text = String(decoding: payload.serialized(), as: UTF8.self)
            if args["preview"]?.bool == false { return .text(text) }
            return ToolResult([
                .text(text),
                .image(data: PNG.encode(outcome.printed, scale: 2), mimeType: "image/png"),
            ])
        }
    }

    // MARK: Argument parsing & JSON formatting

    private func resolveTemplate(from args: JSON) throws -> Template {
        let hasTemplate = args["template"] != nil
        let hasInline = args["template_json"] != nil
        guard hasTemplate != hasInline else {
            throw ToolError("Pass either template (starter id, my:<slug> or path) or template_json.")
        }
        if let path = args["template"]?.string {
            return try Template.load(path, library: templateLibrary)
        }
        if let inline = args["template_json"] {
            return try Template.decode(inline.serialized())
        }
        throw ToolError("template must be a string; use template_json for an inline object.")
    }

    private func parseProfile(_ raw: String?) throws -> ProtocolProfile {
        switch raw {
        case nil, "e-series": return .eSeries
        case "g15": return .g15
        default: throw ToolError("profile is e-series or g15")
        }
    }

    private func parseStringDictionary(_ json: JSON?) -> [String: String] {
        guard case .object(let obj) = json else { return [:] }
        return obj.compactMapValues { value in
            switch value {
            case .string(let s): return s
            case .number(let n): return Int(exactly: n).map { String($0) } ?? String(n)
            case .bool(let b): return String(b)
            default: return nil
            }
        }
    }

    private static func rectJSON(_ r: DotRect) -> JSON {
        .object([
            "x": .number(Double(r.x)),
            "y": .number(Double(r.y)),
            "w": .number(Double(r.w)),
            "h": .number(Double(r.h)),
        ])
    }

    private static func inspectionJSON(_ info: TemplateInspection) -> JSON {
        let elements: [JSON] = info.elements.map { layer in
            var obj: [String: JSON] = [
                "index": .number(Double(layer.index)),
                "id": .string(layer.id),
                "type": .string(layer.type),
                "summary": .string(layer.summary),
                "bounds": rectJSON(layer.bounds),
                "rotation": .number(Double(layer.rotation.rawValue)),
                "out_of_bounds": .bool(layer.outOfBounds),
                "fields": .array(layer.fields.map { .string($0) }),
            ]
            if let size = layer.textSize { obj["text_size"] = .number(Double(size)) }
            if let icon = layer.iconName { obj["icon_name"] = .string(icon) }
            return .object(obj)
        }
        return .object([
            "name": .string(info.name),
            "length_mm": .number(Double(info.lengthMM)),
            "width_dots": .number(Double(info.widthDots)),
            "height_dots": .number(Double(info.heightDots)),
            "printable_bounds": rectJSON(info.printableBounds),
            "tape": .string(info.tape ?? "continuous"),
            "fields": .array(info.fields.map { .string($0) }),
            "elements": .array(elements),
            "unused_regions": .array(info.unusedRegions.map(rectJSON)),
            "warnings": .array(info.warnings.map { .string($0) }),
        ])
    }

    private static func parseLayerIndex(_ value: JSON?) throws -> Int {
        guard let value else { throw ToolError("Missing target layer index.") }
        if let n = value.int { return n }
        if let s = value.string {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasPrefix("el-"), let n = Int(trimmed.dropFirst(3)) { return n }
            if let n = Int(trimmed) { return n }
        }
        throw ToolError("Layer index must be an integer or id like \"el-0\".")
    }

    private static func parseLayerIndices(_ patch: JSON) throws -> [Int] {
        if let list = patch["indices"]?.array {
            return try list.map(parseLayerIndex)
        }
        if let single = patch["index"] {
            return [try parseLayerIndex(single)]
        }
        throw ToolError("Provide index or indices for this patch operation.")
    }

    private static func parseEdge(_ raw: String?) throws -> TemplatePatch.Edge {
        switch raw?.lowercased() {
        case "left": return .left
        case "right": return .right
        case "top": return .top
        case "bottom": return .bottom
        case "horizontal_centre", "horizontal_center", "center_x", "centre_x": return .horizontalCentre
        case "vertical_centre", "vertical_center", "center_y", "centre_y": return .verticalCentre
        default: throw ToolError("edge must be left, right, top, bottom, horizontal_centre or vertical_centre.")
        }
    }

    private static func parseAlignment(_ raw: String?) throws -> TemplateEditor.LayerAlignment {
        switch raw?.lowercased() {
        case "left": return .left
        case "horizontal_centre", "horizontal_center", "center_x", "centre_x": return .horizontalCentre
        case "right": return .right
        case "top": return .top
        case "vertical_centre", "vertical_center", "center_y", "centre_y": return .verticalCentre
        case "bottom": return .bottom
        default: throw ToolError("alignment must be left, horizontal_centre, right, top, vertical_centre or bottom.")
        }
    }

    private static func parsePatchOperation(_ patch: JSON) throws -> TemplatePatch.Operation {
        guard let op = patch["op"]?.string?.lowercased() else {
            throw ToolError("Each patch needs an \"op\" string.")
        }
        switch op {
        case "nudge":
            let indices = try parseLayerIndices(patch)
            let dx = patch["dx"]?.int ?? 0
            let dy = patch["dy"]?.int ?? 0
            return .nudge(indices: indices, dx: dx, dy: dy)

        case "move":
            let index = try parseLayerIndex(patch["index"])
            let x = patch["x"]?.int
            let y = patch["y"]?.int
            guard x != nil || y != nil else { throw ToolError("move requires x and/or y.") }
            return .move(index: index, x: x, y: y)

        case "place_edge":
            let indices = try parseLayerIndices(patch)
            let edge = try parseEdge(patch["edge"]?.string)
            let margin = patch["margin"]?.int ?? 2
            return .placeAtEdge(indices: indices, edge: edge, margin: margin)

        case "resize_text":
            let index = try parseLayerIndex(patch["index"])
            let size = patch["size"]?.int
            let delta = patch["delta_steps"]?.int
            let fit = patch["fit"]?.bool
            let w = patch["w"]?.int
            let h = patch["h"]?.int
            guard size != nil || delta != nil || fit != nil || w != nil || h != nil else {
                throw ToolError("resize_text needs size, delta_steps, fit, w or h.")
            }
            return .resizeText(index: index, size: size, deltaSteps: delta, fit: fit, w: w, h: h)

        case "update_field":
            let index = try parseLayerIndex(patch["index"])
            var updates = TemplatePatch.FieldUpdates()
            updates.text = patch["text"]?.string
            updates.data = patch["data"]?.string
            updates.size = patch["size"]?.int
            if let weightStr = patch["weight"]?.string {
                guard let w = FontWeight(rawValue: weightStr.lowercased()) else {
                    throw ToolError("weight must be bold or regular.")
                }
                updates.weight = w
            }
            if let alignStr = patch["align"]?.string {
                let normalized = alignStr.lowercased() == "centre" ? "center" : alignStr.lowercased()
                guard let a = Template.HAlign(rawValue: normalized) else {
                    throw ToolError("align must be left, center or right.")
                }
                updates.align = a
            }
            if let valignStr = patch["valign"]?.string {
                guard let v = Template.VAlign(rawValue: valignStr.lowercased()) else {
                    throw ToolError("valign must be top, middle or bottom.")
                }
                updates.valign = v
            }
            updates.fit = patch["fit"]?.bool
            updates.invert = patch["invert"]?.bool
            updates.ecc = patch["ecc"]?.string
            updates.moduleDots = patch["module_dots"]?.int
            updates.w = patch["w"]?.int
            updates.h = patch["h"]?.int
            updates.thickness = patch["thickness"]?.int
            updates.fill = patch["fill"]?.bool
            return .updateField(index: index, updates: updates)

        case "resize_length":
            guard let lengthMM = patch["length_mm"]?.int else {
                throw ToolError("resize_length requires integer length_mm.")
            }
            return .resizeLength(lengthMM: lengthMM)

        case "align":
            let indices = try parseLayerIndices(patch)
            let alignment = try parseAlignment(patch["alignment"]?.string)
            return .align(indices: indices, alignment: alignment)

        case "swap_icon":
            let index = try parseLayerIndex(patch["index"])
            guard let name = patch["name"]?.string else {
                throw ToolError("swap_icon requires icon name.")
            }
            return .swapIcon(index: index, name: name, size: patch["size"]?.int)

        case "border":
            guard let enabled = patch["enabled"]?.bool else {
                throw ToolError("border requires boolean enabled.")
            }
            return .setBorder(enabled: enabled, thickness: patch["thickness"]?.int ?? 2, inset: patch["inset"]?.int ?? 0)

        case "rotate":
            let indices = try parseLayerIndices(patch)
            return .rotate(indices: indices, clockwise: patch["clockwise"]?.bool ?? true)

        case "add":
            guard let elementJSON = patch["element"] else {
                throw ToolError("add requires an element object.")
            }
            let element = try JSONDecoder().decode(Template.Element.self, from: elementJSON.serialized())
            return .add(element: element)

        case "delete":
            let indices = try parseLayerIndices(patch)
            return .delete(indices: indices)

        case "reorder":
            let indices = try parseLayerIndices(patch)
            guard let up = patch["up"]?.bool else { throw ToolError("reorder requires boolean up.") }
            return .reorder(indices: indices, up: up)

        default:
            throw ToolError("Unknown patch op “\(op)”.")
        }
    }
}
