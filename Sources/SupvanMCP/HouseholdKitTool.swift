import SupvanLabels

extension PrinterTools {
    var householdKitTool: Tool {
        Tool(name: "build_household_kit",
             description: "Preview paired cable flags, a uniformly sized spice rack, or a breaker directory. Shows label count and tape. Set stage to true to get a job for confirm_print.",
             inputSchema: ["type": "object", "required": ["kit", "items"], "properties": [
                "kit": ["type": "string", "enum": ["cable_pairs", "spice_rack", "breaker_panel"]],
                "items": ["type": "array", "minItems": 1, "maxItems": 200,
                          "description": "Cable pairs use {end_a,end_b,id?}, spices use names, and circuits use {number,title,detail?}."],
                "length_mm": ["type": "integer", "description": "Defaults to 70 for cables, 45 for spices or 50 for circuits."],
                "copies": ["type": "integer", "minimum": 1, "maximum": 20],
                "stage": ["type": "boolean", "default": false],
                "sensitive": ["type": "boolean", "default": false, "description": "Opt-in private label mode. Keeps label text and raster out of history, frame payload logs and assistant diagnostics."],
             ]]) { [self] args in
            let settings = try settings(args)
            guard settings.tape == .continuous, let rows = args["items"]?.array, (1...200).contains(rows.count),
                  (1...20).contains(settings.copies) else { throw ToolError("Provide 1–200 items and 1–20 copies on continuous tape.") }

            func name(_ value: JSON?) throws -> String {
                guard let string = value?.string, !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      string.utf8.count <= 512 else { throw ToolError("Each name must contain 1–512 bytes of text.") }
                return string
            }

            let plan: HouseholdKitPlan
            switch args["kit"]?.string {
            case "cable_pairs":
                let pairs = try rows.map { item in
                    try HouseholdKits.CablePair(endA: name(item["end_a"]), endB: name(item["end_b"]),
                                                cableID: item["id"].map(name) ?? "")
                }
                plan = try HouseholdKits.cablePairs(pairs, lengthMM: settings.lengthMM ?? 70)
            case "spice_rack":
                plan = try HouseholdKits.spiceRack(names: rows.map { try name($0) }, lengthMM: settings.lengthMM ?? 45)
            case "breaker_panel":
                let circuits = try rows.map { item in
                    guard let number = item["number"]?.int, (1...999).contains(number) else {
                        throw ToolError("Each circuit needs a number from 1 to 999.")
                    }
                    return try HouseholdKits.BreakerCircuit(number: number, title: name(item["title"]),
                                                            detail: item["detail"].map(name) ?? "")
                }
                plan = try HouseholdKits.breakerPanel(circuits, lengthMM: settings.lengthMM ?? 50)
            default: throw ToolError("Choose cable_pairs, spice_rack or breaker_panel.")
            }
            let labels = try plan.items.indices.map { index in
                let label = try plan.render(at: index)
                let displayName = settings.sensitive
                    ? SensitiveLabel.redactedName(index: index + 1, total: plan.items.count)
                    : label.name
                let warnings = settings.sensitive
                    ? label.warnings.map { $0.contains("\"") ? "Layout warning (redacted)." : $0 }
                    : label.warnings
                return try prepare(label.bitmap, name: displayName, extraWarnings: warnings, s: settings)
            }
            if args["stage"]?.bool == true { return try stage(labels, s: settings) }
            return ToolResult([.text(describe(labels, s: settings))] + previews(labels, sensitive: settings.sensitive))
        }
    }
}
