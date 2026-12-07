import Foundation
import SupvanCore

public enum ProjectLabelSet {
    /// Bundled first-party editor assets used by the temporary phone session.
    public static func phoneEditorAsset(_ name: String) -> Data? {
        let parts = name.split(separator: ".")
        guard parts.count == 2, parts[0] == "phone-project",
              ["html", "js", "css"].contains(String(parts[1])),
              let url = LabelResources.url(String(parts[0]), String(parts[1]), in: "Resources/Capture") else { return nil }
        return try? Data(contentsOf: url)
    }

    public static let maxRows = 24
    public static let maxCopies = 200

    public struct Item: Equatable, Sendable {
        public var name: String
        public var detail: String
        public var copies: Int
        public var include: Bool?

        public init(name: String, detail: String = "", copies: Int = 1, include: Bool? = nil) {
            self.name = name
            self.detail = detail
            self.copies = copies
            self.include = include
        }
    }

    public struct Row: Identifiable, Sendable {
        public let id: Int
        public let item: Item
        public let included: Bool
        public let duplicateOf: Int?
        public let matchesExisting: Bool
        public let label: LabelBatch.Label?
        public let printed: Bitmap?
        public let warnings: [String]
        public let problem: String?
    }

    public struct Review: Sendable {
        public let style: String
        public let lengthMM: Int
        public let rows: [Row]
        public let estimate: QueuePlan.Estimate
        public let problems: [String]

        public var canStage: Bool { problems.isEmpty && estimate.labels > 0 }
        public var selected: [Row] { rows.filter(\.included) }
    }

    public static func review(project: String, items: [Item], existing: [String] = [],
                              profile: ProtocolProfile = .eSeries) throws -> Review {
        guard !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, project.count <= 500, project.utf8.count <= 2000 else {
            throw LabelError.template("Describe the project in 1 to 500 characters.")
        }
        guard (1...maxRows).contains(items.count) else {
            throw LabelError.template("Enter 1 to \(maxRows) items.")
        }
        let suggestion = ProjectSuggestion.matching(project).first
        let wire = suggestion?.id == "wire-flag" ? StarterTemplates.named("wire-flag") : nil
        let length = wire?.lengthMM ?? 45
        let style = wire != nil ? "Wire flag" : (suggestion?.title ?? "Name label")
        let layout = LabelLayout(labelLengthMM: length, profile: profile)
        let known = Set(existing.map(HouseholdCatalogue.fold))
        var firstRow: [[String]: Int] = [:]
        var includedNames = Set<[String]>()
        let rows = items.enumerated().map { offset, input in
            let index = offset + 1
            let name = input.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = input.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            let text = detail.isEmpty ? name : name + "\n" + detail
            let displayName = detail.isEmpty ? name : name + " · " + detail
            let key = [HouseholdCatalogue.fold(name), HouseholdCatalogue.fold(detail)]
            let older = firstRow[key]
            if !name.isEmpty && older == nil { firstRow[key] = index }
            let existing = known.contains(HouseholdCatalogue.fold(displayName)) && !name.isEmpty
            let included = input.include ?? (!existing && !includedNames.contains(key))
            let item = Item(name: name, detail: detail, copies: input.copies, include: input.include)
            func invalid(_ problem: String) -> Row {
                Row(id: index, item: item, included: included, duplicateOf: older, matchesExisting: existing,
                    label: nil, printed: nil, warnings: [], problem: problem)
            }
            guard !name.isEmpty, name.count <= 80, detail.count <= 80, text.utf8.count <= 640,
                  !name.contains(where: \.isNewline), !detail.contains(where: \.isNewline) else {
                return invalid("Enter a name and optional second line, each up to 80 characters.")
            }
            guard (1...50).contains(item.copies) else { return invalid("Enter 1 to 50 copies.") }
            do {
                var template = wire ?? QuickLabel.template(text, lengthMM: length, icon: suggestion?.iconID)
                if wire == nil {
                    template.elements = template.elements.map { element in
                        guard case .text(var value) = element else { return element }
                        value.text = "{{name}}"
                        return .text(value)
                    }
                }
                let result = try Renderer.render(template, record: ["name": text])
                let printed = try layout.printedDots(for: result.bitmap)
                guard printed.data.contains(1) else { return invalid("This text did not produce any printable ink.") }
                let warnings = result.warnings + layout.warnings(for: result.bitmap)
                let clipped = result.warnings.contains { $0.hasSuffix("it is clipped") }
                if included && !clipped { includedNames.insert(key) }
                return Row(id: index, item: item, included: included, duplicateOf: older, matchesExisting: existing,
                           label: LabelBatch.Label(name: displayName, bitmap: result.bitmap, warnings: warnings, copies: item.copies),
                           printed: printed, warnings: warnings, problem: clipped ? "Shorten the text to fit this label." : nil)
            } catch {
                return invalid(String(describing: error))
            }
        }
        let selected = rows.filter(\.included)
        let estimate = QueuePlan.estimate(selected.compactMap { row in
            row.label.map { .init(lengthMM: length, copies: $0.copies) }
        })
        var problems = selected.compactMap { row in row.problem.map { "Row \(row.id) · \($0)" } }
        if estimate.labels > maxCopies { problems.append("Select at most \(maxCopies) labels in one project.") }
        return Review(style: style, lengthMM: length, rows: rows, estimate: estimate, problems: problems)
    }
}
