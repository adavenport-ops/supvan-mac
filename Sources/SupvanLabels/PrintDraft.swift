import Foundation
import SupvanCore

/// A transport-independent preview from a description or a one-name-per-line list.
public enum PrintDraft {
    public enum Source: String, CaseIterable, Identifiable, Sendable {
        case description
        case list
        public var id: Self { self }
    }

    public struct Input: Equatable, Sendable {
        public let source: Source
        public let text: String
        public let profile: ProtocolProfile
        public let tape: TapeKind
        public let lengthMM: Int
        public let gapMM: Int
        public let existing: [String]

        public init(source: Source, text: String, profile: ProtocolProfile, tape: TapeKind,
                    lengthMM: Int, gapMM: Int = 0, existing: [String] = []) {
            self.source = source
            self.text = text
            self.profile = profile
            self.tape = tape
            self.lengthMM = lengthMM
            self.gapMM = gapMM
            self.existing = existing
        }
    }

    public struct Review: Sendable {
        public struct Row: Identifiable, Sendable {
            public let id: Int
            public let name: String
            public let dots: Bitmap?
            public let included: Bool
            public let note: String?
            public let warnings: [String]
        }

        public let rows: [Row]
        public let labels: [LabelBatch.Label]
        public let estimate: QueuePlan.Estimate
        public let problems: [String]
        public let tape: TapeKind

        public var canStage: Bool { !labels.isEmpty && problems.isEmpty }
    }

    public static func render(_ input: Input) throws -> Review {
        switch input.source {
        case .description:
            let draft = try DescriptionDraft.interpreting(input.text)
            let base = Template(name: "Described label", lengthMM: input.lengthMM, elements: [])
            let date = LabelDateContext()
            let template = try draft.template(on: base, profile: input.profile, dateContext: date)
            let rendered = try Renderer.render(template, dateContext: date)
            let layout = LabelLayout(labelLengthMM: base.lengthMM, profile: input.profile)
            let printed = try layout.printedDots(for: rendered.bitmap)
            guard printed.data.contains(1) else { throw LabelError.template("This description did not produce printable ink.") }
            let name = draft.title.isEmpty ? base.name : draft.title
            let warnings = rendered.warnings + layout.warnings(for: rendered.bitmap)
            let label = LabelBatch.Label(name: name, bitmap: rendered.bitmap, warnings: warnings, copies: 1)
            let row = Review.Row(id: 1, name: name, dots: printed, included: true, note: nil, warnings: warnings)
            let clipped = rendered.warnings.contains { $0.hasSuffix("it is clipped") }
            let estimate = QueuePlan.estimate([.init(lengthMM: base.lengthMM, copies: 1)], gapMM: input.gapMM)
            return Review(rows: [row], labels: [label], estimate: estimate,
                          problems: clipped ? ["Shorten the text or choose a longer label."] : [], tape: input.tape)
        case .list:
            guard input.text.utf8.count <= 24_000 else { throw LabelError.template("Paste at most \(ProjectLabelSet.maxRows) label names.") }
            let names = input.text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            let project = try ProjectLabelSet.review(project: "Name labels", items: names.map { .init(name: $0) },
                                                      existing: input.existing, profile: input.profile)
            let rows = project.rows.map { row in
                let note: String?
                if let problem = row.problem { note = problem }
                else if row.matchesExisting { note = "Already in Queue or History · skipped" }
                else if let duplicate = row.duplicateOf { note = "Matches row \(duplicate) · skipped" }
                else { note = nil }
                return Review.Row(id: row.id, name: row.item.name, dots: row.printed,
                                  included: row.included, note: note, warnings: row.warnings)
            }
            return Review(rows: rows, labels: project.selected.compactMap(\.label), estimate: project.estimate,
                          problems: project.problems, tape: .continuous)
        }
    }
}
