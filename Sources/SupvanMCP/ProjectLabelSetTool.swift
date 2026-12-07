import Foundation
import SupvanCore
import SupvanLabels

public extension Tool {
    static func projectLabelSet(
        profiles: [String] = ["e-series", "g15"],
        enterRender: @escaping @Sendable () -> Bool = { true },
        leaveRender: @escaping @Sendable () -> Void = {},
        stage: @escaping @Sendable (ProjectLabelSet.Review, ProtocolProfile) throws -> ToolResult
    ) -> Tool {
        let rowSchema: JSON = ["type": "object", "required": ["name"], "additionalProperties": false, "properties": [
            "name": ["type": "string", "maxLength": 80],
            "detail": ["type": "string", "maxLength": 80],
            "copies": ["type": "integer", "minimum": 1, "maximum": 50],
            "include": ["type": "boolean", "description": "Override the suggested selection. Set true explicitly to keep a duplicate."]
        ]]
        let keys: Set<String> = ["project", "items", "existing_labels", "page", "profile", "stage", "review_id"]
        return Tool(name: "build_project_label_set",
                    description: "Turn a project and its item list into editable labels, e.g. organising a pantry. Shows every row, duplicate and selection, label count, tape estimate and numbered PNG proofs. To edit, resend the items with changed name, detail, copies or include. Stage only after the user has reviewed, by resending the same plan with stage true and its review_id.",
                    inputSchema: ["type": "object", "required": ["project", "items"], "additionalProperties": false, "properties": [
                        "project": ["type": "string", "maxLength": 500],
                        "items": ["type": "array", "minItems": 1, "maxItems": .number(Double(ProjectLabelSet.maxRows)), "items": rowSchema],
                        "existing_labels": ["type": "array", "maxItems": 100, "items": ["type": "string", "maxLength": 165],
                                            "description": "Optional names of existing labels to compare, using Name · Detail when present."],
                        "profile": ["type": "string", "enum": .array(profiles.map(JSON.string))],
                        "page": ["type": "integer", "minimum": 1, "description": "Contact sheet page to show. Default 1."],
                        "stage": ["type": "boolean", "default": false],
                        "review_id": ["type": "string", "description": "Return value from the preview of this exact plan. Required for staging."]
                    ]]) { args in
            guard case .object(let object) = args, Set(object.keys).isSubset(of: keys),
                  let project = args["project"]?.string, (1...500).contains(project.count),
                  let rows = args["items"]?.array, (1...ProjectLabelSet.maxRows).contains(rows.count),
                  args["stage"] == nil || args["stage"]?.bool != nil,
                  args["profile"] == nil || args["profile"]?.string != nil else {
                throw ToolError("Pass a project description and 1 to \(ProjectLabelSet.maxRows) items.")
            }
            let items = try rows.enumerated().map { index, row -> ProjectLabelSet.Item in
                guard case .object(let fields) = row, Set(fields.keys).isSubset(of: ["name", "detail", "copies", "include"]),
                      let name = row["name"]?.string, row["detail"] == nil || row["detail"]?.string != nil,
                      row["copies"] == nil || row["copies"]?.int != nil,
                      row["include"] == nil || row["include"]?.bool != nil else {
                    throw ToolError("Item \(index + 1) needs a name. Detail, copies and include are optional.")
                }
                return .init(name: name, detail: row["detail"]?.string ?? "", copies: row["copies"]?.int ?? 1,
                             include: row["include"]?.bool)
            }
            let existing: [String]
            if let values = args["existing_labels"] {
                guard let array = values.array, array.count <= 100 else { throw ToolError("Provide up to 100 existing label names.") }
                existing = try array.map {
                    guard let name = $0.string, name.count <= 165 else { throw ToolError("Existing names may use up to 165 characters.") }
                    return name
                }
            } else { existing = [] }

            let profileValue = args["profile"]?.string ?? "e-series"
            guard profiles.contains(profileValue) else { throw ToolError("Choose " + profiles.joined(separator: " or ") + ".") }
            let profile: ProtocolProfile
            switch profileValue {
            case "e-series": profile = .eSeries
            case "g15": profile = .g15
            default: throw ToolError("Choose e-series or g15.")
            }
            guard enterRender() else { throw ToolError("The renderer is busy. Try again in a moment.") }
            defer { leaveRender() }
            let review = try ProjectLabelSet.review(project: project, items: items, existing: existing, profile: profile)
            let manifest: [JSON] = review.rows.map { row in
                ["row": .number(Double(row.id)), "name": .string(row.item.name), "detail": .string(row.item.detail),
                 "copies": .number(Double(row.item.copies)), "include": .bool(row.included), "matches_existing": .bool(row.matchesExisting),
                 "duplicate_of": row.duplicateOf.map { .number(Double($0)) } ?? .null,
                 "warnings": .array(row.warnings.map(JSON.string)), "problem": row.problem.map(JSON.string) ?? .null]
            }
            let result: JSON = ["style": .string(review.style), "length_mm": .number(Double(review.lengthMM)), "tape": "continuous",
                                "profile": .string(profile.rawValue), "label_count": .number(Double(review.estimate.labels)),
                                "tape_mm": .number(Double(review.estimate.tapeMM)), "items": .array(manifest),
                                "problems": .array(review.problems.map(JSON.string)), "can_stage": .bool(review.canStage)]
            let entries = review.selected.compactMap { row -> BatchContactSheet.Entry? in
                guard let label = row.label, let printed = row.printed else { return nil }
                return .init(index: row.id, identifier: label.name, page: label.bitmap, printed: printed,
                             lengthMM: review.lengthMM, copies: label.copies, warnings: row.warnings)
            }
            var fingerprint = result.serialized()
            for entry in entries {
                fingerprint.append(contentsOf: PackedBitmap(entry.printed).bits.utf8)
            }
            let receipt = BridgeDigest.sha256Hex(fingerprint)
            if args["stage"]?.bool == true {
                guard review.canStage else { throw ToolError("Choose at least one valid label and resolve the review problems before staging.") }
                guard args["review_id"]?.string == receipt else { throw ToolError("Preview this version of the project and use its review_id.") }
                return try stage(review, profile)
            }

            let pageSize = 8
            let pages = (entries.count + pageSize - 1) / pageSize
            let page = args["page"]?.int ?? 1
            guard (args["page"] == nil || args["page"]?.int != nil), (1...max(1, pages)).contains(page) else {
                throw ToolError("Proof page must be within 1 to \(max(1, pages)).")
            }
            guard case .object(var response) = result else { return .error("Could not build the project review.") }
            response["review_id"] = .string(receipt)
            response["proof_page"] = .number(Double(page))
            response["proof_pages"] = .number(Double(pages))
            response["proof_order"] = .array(entries.map { .number(Double($0.index)) })
            response["printed"] = false
            var output: [ToolResult.Content] = [.text(String(decoding: JSON.object(response).serialized(), as: UTF8.self))]
            if !entries.isEmpty {
                let sheet = try BatchContactSheet.render(entries, options: .init(page: page, pageSize: pageSize))
                output.append(.image(data: PNG.encode(sheet.bitmap, scale: sheet.renderedScale), mimeType: "image/png"))
            }
            return ToolResult(output)
        }
    }
}

extension PrinterTools {
    var projectLabelSetTool: Tool {
        .projectLabelSet { [self] review, profile in
            var setting = Settings()
            setting.profile = profile
            setting.lengthMM = review.lengthMM
            let pages = try review.selected.flatMap { row -> [Prepared] in
                guard let label = row.label else { throw ToolError("A selected row is missing its proof.") }
                let printed = try prepare(label.bitmap, name: label.name, extraWarnings: label.warnings, s: setting)
                return Array(repeating: printed, count: label.copies)
            }
            return try stage(pages, s: setting)
        }
    }
}
