// Guided household kit builders: Cable Pairs, Uniform Spice Rack and Breaker Panel.
// Each kit builds ordinary Template v1 layouts, computes exact tape estimates via
// QueuePlan, and renders an ordered [LabelBatch.Label] array for normal staging.

import Foundation
import SupvanCore

public struct HouseholdKitPlan: Equatable, Sendable {
    public struct PlannedLabel: Equatable, Sendable {
        public let name: String
        public let template: Template
        public let copies: Int
        public let role: String?

        public init(name: String, template: Template, copies: Int = 1, role: String? = nil) {
            self.name = name
            self.template = template
            self.copies = copies
            self.role = role
        }
    }

    public let title: String
    public let requiredTape: TapeKind
    /// Locked font pixel size shared across every label in uniform kits (Spice Rack, Breaker Panel).
    public let sharedFontSize: Int?
    public let items: [PlannedLabel]

    public init(title: String, requiredTape: TapeKind = .continuous, sharedFontSize: Int? = nil, items: [PlannedLabel]) {
        self.title = title
        self.requiredTape = requiredTape
        self.sharedFontSize = sharedFontSize
        self.items = items
    }

    public func estimate(gapMM: Int = 0, mmPerSecond: Double? = nil) -> QueuePlan.Estimate {
        QueuePlan.estimate(
            items.map { .init(lengthMM: $0.template.lengthMM, copies: $0.copies) },
            gapMM: gapMM,
            mmPerSecond: mmPerSecond
        )
    }

    public func render(at index: Int) throws -> LabelBatch.Label {
        guard items.indices.contains(index) else {
            throw LabelError.template("Choose a label in this kit.")
        }
        let item = items[index]
        do {
            let result = try Renderer.render(item.template)
            return LabelBatch.Label(name: item.name, bitmap: result.bitmap, warnings: result.warnings, copies: item.copies)
        } catch {
            throw LabelError.template("\(item.name): \(error)")
        }
    }

    public func renderAll() throws -> [LabelBatch.Label] {
        try items.indices.map(render)
    }
}

public enum HouseholdKits {
    public struct CablePair: Equatable, Sendable, Identifiable {
        public let id: UUID
        public var endA: String
        public var endB: String
        public var cableID: String

        public init(id: UUID = UUID(), endA: String, endB: String, cableID: String = "") {
            self.id = id
            self.endA = endA
            self.endB = endB
            self.cableID = cableID
        }
    }

    public struct BreakerCircuit: Equatable, Sendable, Identifiable {
        public let id: UUID
        public var number: Int
        public var title: String
        public var detail: String

        public init(id: UUID = UUID(), number: Int, title: String, detail: String = "") {
            self.id = id
            self.number = number
            self.title = title
            self.detail = detail
        }
    }

    public enum BreakerAlignment: String, CaseIterable, Codable, Sendable {
        case alternatingTwoColumn
        case leftColumn
        case rightColumn

        public var label: String {
            switch self {
            case .alternatingTwoColumn: return "Alternating left / right"
            case .leftColumn: return "Left column"
            case .rightColumn: return "Right column"
            }
        }
    }

    public static let cableLengthRange = 50...120
    public static let spiceLengthRange = 25...120
    public static let breakerLengthRange = 35...100
    public static let copiesRange = 1...20

    // MARK: Cable Pairs

    /// Parse multiline cable definitions (`A -> B`, `A → B`, `A | B` or `A, B`).
    public static func parseCablePairs(_ text: String) -> [CablePair] {
        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
        var out: [CablePair] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            var parts: [String]?
            for sep in ["->", "→", "|", ","] {
                if let range = line.range(of: sep) {
                    let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    parts = [left, right]
                    break
                }
            }
            if let parts, !parts[0].isEmpty, !parts[1].isEmpty {
                out.append(CablePair(endA: parts[0], endB: parts[1]))
            }
        }
        return out
    }

    /// Generate two matching wrap-flag labels per cable (End A -> B, then End B -> A)
    /// with inverted local-end emphasis and mirrored destination text on both flag faces.
    public static func cablePairs(_ pairs: [CablePair],
                                  lengthMM: Int = 70,
                                  copiesPerEnd: Int = 1) throws -> HouseholdKitPlan {
        guard cableLengthRange.contains(lengthMM) else {
            throw LabelError.template("Cable flag length must be \(cableLengthRange.lowerBound) to \(cableLengthRange.upperBound) mm.")
        }
        guard copiesRange.contains(copiesPerEnd) else {
            throw LabelError.template("Copies per end must be \(copiesRange.lowerBound) to \(copiesRange.upperBound).")
        }
        let cleaned = pairs.map {
            CablePair(id: $0.id,
                      endA: $0.endA.trimmingCharacters(in: .whitespacesAndNewlines),
                      endB: $0.endB.trimmingCharacters(in: .whitespacesAndNewlines),
                      cableID: $0.cableID.trimmingCharacters(in: .whitespacesAndNewlines))
        }.filter { !$0.endA.isEmpty || !$0.endB.isEmpty }
        guard !cleaned.isEmpty else {
            throw LabelError.template("Add at least one cable pair with both ends filled in.")
        }
        guard cleaned.count <= 100 else {
            throw LabelError.template("Choose at most 100 cable pairs (200 labels) per kit.")
        }
        for (index, pair) in cleaned.enumerated() {
            if pair.endA.isEmpty || pair.endB.isEmpty {
                throw LabelError.template("Cable \(index + 1) needs both End A and End B.")
            }
        }

        var items: [HouseholdKitPlan.PlannedLabel] = []
        items.reserveCapacity(cleaned.count * 2)
        for pair in cleaned {
            let prefix = pair.cableID.isEmpty ? "" : "\(pair.cableID): "
            let destA = pair.cableID.isEmpty ? "→ \(pair.endB)" : "\(pair.cableID) → \(pair.endB)"
            let destB = pair.cableID.isEmpty ? "→ \(pair.endA)" : "\(pair.cableID) → \(pair.endA)"

            let templateA = cableFlagTemplate(localEnd: pair.endA, destination: destA, lengthMM: lengthMM)
            let templateB = cableFlagTemplate(localEnd: pair.endB, destination: destB, lengthMM: lengthMM)

            items.append(.init(name: "\(prefix)\(pair.endA) -> \(pair.endB) (End A)",
                               template: templateA, copies: copiesPerEnd, role: "End A"))
            items.append(.init(name: "\(prefix)\(pair.endB) -> \(pair.endA) (End B)",
                               template: templateB, copies: copiesPerEnd, role: "End B"))
        }
        return HouseholdKitPlan(title: "Cable pairs", requiredTape: .continuous, sharedFontSize: nil, items: items)
    }

    private static func cableFlagTemplate(localEnd: String, destination: String, lengthMM: Int) -> Template {
        let width = lengthMM * dotsPerMM
        // Keep exact cable-flag proportions (at 70 mm / 560 dots: 198 + 160 wrap + 199, clear of eSeries edges).
        let wrapDots = min(160, max(96, width * 2 / 7))
        let panelW = (width - 3 - wrapDots) / 2
        let leftX = 2
        let rightX = width - 1 - panelW
        let lineStart = leftX + panelW
        let lineEnd = rightX - 1
        let innerW = max(16, panelW - 8)

        let elements: [Template.Element] = [
            // Left flag face
            .box(.init(x: leftX, y: 2, w: panelW, h: 94, thickness: 2)),
            .text(.init(x: leftX + 4, y: 6, w: innerW, h: 44, text: localEnd, size: 24,
                        weight: .bold, align: .center, valign: .middle, fit: true, invert: true)),
            .text(.init(x: leftX + 4, y: 52, w: innerW, h: 38, text: destination, size: 16,
                        weight: .regular, align: .center, valign: .middle, fit: true)),
            // Centre cable wrap fold guide
            .line(.init(x1: lineStart, y1: 47, x2: lineEnd, y2: 47, thickness: 1)),
            // Right flag face (backs onto left face so the flag reads identically from both sides)
            .box(.init(x: rightX, y: 2, w: panelW, h: 94, thickness: 2)),
            .text(.init(x: rightX + 4, y: 6, w: innerW, h: 44, text: localEnd, size: 24,
                        weight: .bold, align: .center, valign: .middle, fit: true, invert: true)),
            .text(.init(x: rightX + 4, y: 52, w: innerW, h: 38, text: destination, size: 16,
                        weight: .regular, align: .center, valign: .middle, fit: true)),
        ]
        return Template(name: "Cable pair flag",
                        lengthMM: lengthMM,
                        elements: elements,
                        summary: "Two-sided cable wrap flag with inverted local end",
                        tape: "continuous")
    }

    // MARK: Uniform Spice Rack

    /// Generate spice-rack jar labels locked to one shared font size so short and long
    /// jar names align visually across the entire rack.
    public static func spiceRack(names rawNames: [String],
                                 lengthMM: Int = 45,
                                 framed: Bool = true,
                                 inverted: Bool = false,
                                 uppercase: Bool = false,
                                 copiesEach: Int = 1) throws -> HouseholdKitPlan {
        guard spiceLengthRange.contains(lengthMM) else {
            throw LabelError.template("Spice label length must be \(spiceLengthRange.lowerBound) to \(spiceLengthRange.upperBound) mm.")
        }
        guard copiesRange.contains(copiesEach) else {
            throw LabelError.template("Copies per label must be \(copiesRange.lowerBound) to \(copiesRange.upperBound).")
        }
        let cleaned = rawNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            throw LabelError.template("Enter at least one spice or jar name.")
        }
        guard cleaned.count <= 200 else {
            throw LabelError.template("Choose at most 200 labels per kit.")
        }

        let displayNames = uppercase ? cleaned.map { $0.uppercased() } : cleaned
        let width = lengthMM * dotsPerMM
        let textRect: (x: Int, y: Int, w: Int, h: Int) = inverted
            ? (12, 6, max(16, width - 24), 84)
            : (framed ? (12, 8, max(16, width - 24), 80) : (8, 4, max(16, width - 16), 88))

        let sharedSize = uniformFontSize(for: displayNames, boxWidth: textRect.w, boxHeight: textRect.h, weight: .bold)

        let items: [HouseholdKitPlan.PlannedLabel] = zip(cleaned, displayNames).map { original, display in
            var elements: [Template.Element] = []
            if inverted {
                elements.append(.box(.init(x: 6, y: 4, w: max(16, width - 12), h: 88, fill: true)))
                elements.append(.text(.init(x: textRect.x, y: textRect.y, w: textRect.w, h: textRect.h,
                                            text: display, size: sharedSize, weight: .bold,
                                            align: .center, valign: .middle, fit: false, invert: true)))
            } else {
                if framed {
                    elements.append(.box(.init(x: 4, y: 4, w: max(16, width - 8), h: 88, thickness: 2)))
                }
                elements.append(.text(.init(x: textRect.x, y: textRect.y, w: textRect.w, h: textRect.h,
                                            text: display, size: sharedSize, weight: .bold,
                                            align: .center, valign: .middle, fit: false)))
            }
            let template = Template(name: original,
                                    lengthMM: lengthMM,
                                    elements: elements,
                                    summary: "Uniform spice-rack label (\(sharedSize) px)",
                                    tape: "continuous")
            return .init(name: original, template: template, copies: copiesEach, role: "\(sharedSize) px")
        }

        return HouseholdKitPlan(title: "Uniform spice rack", requiredTape: .continuous, sharedFontSize: sharedSize, items: items)
    }

    // MARK: Breaker Panel

    /// Generate electrical breaker-panel directory labels with mirrored left/right
    /// two-column alignment and a locked shared title font size.
    public static func breakerPanel(_ circuits: [BreakerCircuit],
                                    lengthMM: Int = 50,
                                    alignment: BreakerAlignment = .alternatingTwoColumn,
                                    copiesEach: Int = 1) throws -> HouseholdKitPlan {
        guard breakerLengthRange.contains(lengthMM) else {
            throw LabelError.template("Breaker label length must be \(breakerLengthRange.lowerBound) to \(breakerLengthRange.upperBound) mm.")
        }
        guard copiesRange.contains(copiesEach) else {
            throw LabelError.template("Copies per circuit must be \(copiesRange.lowerBound) to \(copiesRange.upperBound).")
        }
        let cleaned = circuits.map {
            BreakerCircuit(id: $0.id,
                           number: $0.number,
                           title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines),
                           detail: $0.detail.trimmingCharacters(in: .whitespacesAndNewlines))
        }.filter { !$0.title.isEmpty }
        guard !cleaned.isEmpty else {
            throw LabelError.template("Add at least one circuit with a name.")
        }
        guard cleaned.count <= 100 else {
            throw LabelError.template("Choose at most 100 circuits per kit.")
        }

        let width = lengthMM * dotsPerMM
        let badgeW = 68
        let textW = max(16, width - badgeW - 22)
        let hasAnyDetail = cleaned.contains { !$0.detail.isEmpty }
        let titleH = hasAnyDetail ? 52 : 80
        let sharedSize = uniformFontSize(for: cleaned.map(\.title), boxWidth: textW, boxHeight: titleH, weight: .bold)

        let items: [HouseholdKitPlan.PlannedLabel] = cleaned.map { circuit in
            let isRight: Bool
            switch alignment {
            case .alternatingTwoColumn: isRight = circuit.number % 2 == 0
            case .leftColumn: isRight = false
            case .rightColumn: isRight = true
            }
            let side = isRight ? "Right" : "Left"
            let badgeX = isRight ? (width - 4 - badgeW) : 4
            let textX = isRight ? 10 : (4 + badgeW + 8)
            let hAlign: Template.HAlign = isRight ? .right : .left

            var elements: [Template.Element] = [
                .box(.init(x: 4, y: 4, w: max(16, width - 8), h: 88, thickness: 2)),
                .text(.init(x: badgeX, y: 4, w: badgeW, h: 88, text: "\(circuit.number)",
                            size: 32, weight: .bold, align: .center, valign: .middle, fit: true, invert: true)),
            ]
            if !circuit.detail.isEmpty {
                elements.append(.text(.init(x: textX, y: 8, w: textW, h: 52, text: circuit.title,
                                            size: sharedSize, weight: .bold, align: hAlign, valign: .middle, fit: false)))
                elements.append(.text(.init(x: textX, y: 62, w: textW, h: 24, text: circuit.detail,
                                            size: 16, weight: .regular, align: hAlign, valign: .middle, fit: true)))
            } else {
                elements.append(.text(.init(x: textX, y: 8, w: textW, h: 80, text: circuit.title,
                                            size: sharedSize, weight: .bold, align: hAlign, valign: .middle, fit: false)))
            }

            let labelName = "#\(circuit.number) \(circuit.title) (\(side))"
            let template = Template(name: labelName,
                                    lengthMM: lengthMM,
                                    elements: elements,
                                    summary: "Breaker panel circuit (\(side.lowercased()))",
                                    tape: "continuous")
            return .init(name: labelName, template: template, copies: copiesEach, role: side)
        }

        return HouseholdKitPlan(title: "Breaker panel", requiredTape: .continuous, sharedFontSize: sharedSize, items: items)
    }

    // MARK: Shared Font Size Helper

    /// Largest font face that fits every string in `boxWidth x boxHeight`, preferring
    /// single-line fit across all items before falling back to wrapped fit.
    public static func uniformFontSize(for texts: [String],
                                       boxWidth: Int,
                                       boxHeight: Int,
                                       weight: FontWeight = .bold) -> Int {
        let font = BitmapFont.named(weight)
        // First pass: largest face where every label fits on a single line.
        if let singleLine = font.faces.reversed().first(where: { face in
            face.lineHeight <= boxHeight && texts.allSatisfy { face.width(of: $0) <= boxWidth }
        }) {
            return singleLine.pixelSize
        }
        // Second pass: largest face where every label fits wrapped within the box.
        if let wrapped = font.faces.reversed().first(where: { face in
            texts.allSatisfy { text in
                let lines = Renderer.wrap(text, face: face, width: boxWidth)
                return lines.count * face.lineHeight <= boxHeight && lines.allSatisfy { face.width(of: $0) <= boxWidth }
            }
        }) {
            return wrapped.pixelSize
        }
        return font.faces[0].pixelSize
    }
}
