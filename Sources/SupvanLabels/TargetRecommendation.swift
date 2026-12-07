// A compact "which printer and profile suits this stock, and what has been proved"
// answer for the job sheet. It extends the hardware qualification that Printer Doctor
// already uses with the evidence this project holds per protocol profile and stock.
//
// Evidence is data, written down here with its source, never inferred:
//   hardwareVerified  printed on a real unit; the result is recorded in an ADR with a frame log.
//   referenceVectors  the driver matches a pinned reference byte for byte offline. No hardware run.
//   none              no driver, or the protocol is unknown.
// A model that is not qualified can be inspected and planned for. It is never offered a write.
// Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

public enum EvidenceLevel: String, Codable, Sendable, Comparable, CaseIterable {
    case none
    case referenceVectors = "reference-vectors"
    case hardwareVerified = "hardware-verified"

    private var rank: Int {
        switch self {
        case .none: return 0
        case .referenceVectors: return 1
        case .hardwareVerified: return 2
        }
    }

    public static func < (lhs: EvidenceLevel, rhs: EvidenceLevel) -> Bool { lhs.rank < rhs.rank }

    public var title: String {
        switch self {
        case .none: return "No evidence"
        case .referenceVectors: return "Matches the reference offline"
        case .hardwareVerified: return "Verified on hardware"
        }
    }
}

/// What a set of labels needs from the loaded stock. Width and length are nil when not recorded.
public struct TargetNeed: Hashable, Codable, Sendable {
    public let tape: TapeKind
    public let widthMM: Int?
    public let lengthMM: Int?

    public init(tape: TapeKind, widthMM: Int? = nil, lengthMM: Int? = nil) {
        self.tape = tape
        self.widthMM = widthMM
        self.lengthMM = lengthMM
    }

    public var title: String {
        let kind = tape == .dieCut ? "Die-cut" : "Continuous"
        switch (widthMM, lengthMM) {
        case (let width?, let length?) where tape == .dieCut: return "\(kind) \(width) × \(length) mm"
        case (let width?, _): return "\(kind) \(width) mm"
        case (nil, let length?) where tape == .dieCut: return "\(kind), \(length) mm labels"
        default: return "\(kind), width not recorded"
        }
    }
}

public struct EvidenceRecord: Equatable, Codable, Sendable {
    public let family: Family
    /// nil: the record holds whichever profile the family uses.
    public let profile: ProtocolProfile?
    /// nil: any stock kind.
    public let tape: TapeKind?
    /// nil: any width.
    public let widthMM: Int?
    public let level: EvidenceLevel
    /// What was actually tested, in plain words.
    public let scope: String
    /// Where the claim is written down.
    public let source: String

    public init(family: Family, profile: ProtocolProfile?, tape: TapeKind?, widthMM: Int?, level: EvidenceLevel,
                scope: String, source: String) {
        self.family = family
        self.profile = profile
        self.tape = tape
        self.widthMM = widthMM
        self.level = level
        self.scope = scope
        self.source = source
    }
}

public enum DeviceEvidence {
    static let e11Hardware = "One E11, macOS command-line tool over Bluetooth LE, 15 mm continuous, density 5. The Mac app's own print path has not run on hardware."

    /// Most specific first. `lookup` returns the first record that fits.
    public static let records: [EvidenceRecord] = [
        EvidenceRecord(family: .e11, profile: .eSeries, tape: .continuous, widthMM: 15, level: .hardwareVerified,
                       scope: e11Hardware,
                       source: "ADR 0004"),
        EvidenceRecord(family: .e11, profile: .g15, tape: .continuous, widthMM: 15, level: .hardwareVerified,
                       scope: "Same unit and tests as the E-series profile. Prints; see the clipping note.",
                       source: "ADR 0004"),
        EvidenceRecord(family: .e11, profile: nil, tape: nil, widthMM: nil, level: .referenceVectors,
                       scope: "30 of 30 golden scenarios match the vendor app's print code byte for byte, die-cut and continuous. No hardware run for this stock.",
                       source: "ADR 0001, Tests/SupvanCoreTests"),
        EvidenceRecord(family: .e12, profile: nil, tape: nil, widthMM: nil, level: .referenceVectors,
                       scope: "The core driver passes its reference vectors and the simulator. It is not enabled in the app or CLI.",
                       source: "docs/PRINTER-CAPABILITIES.md"),
    ]

    public static func lookup(family: Family, profile: ProtocolProfile?, need: TargetNeed) -> EvidenceRecord {
        let match = records.first { record in
            record.family == family
                && (record.profile == nil || record.profile == profile)
                && (record.tape == nil || record.tape == need.tape)
                && (record.widthMM == nil || record.widthMM == need.widthMM)
        }
        return match ?? EvidenceRecord(
            family: family, profile: profile, tape: need.tape, widthMM: need.widthMM, level: .none,
            scope: "No driver ships for this family, or its protocol is not documented.",
            source: "docs/PRINTER-CAPABILITIES.md")
    }
}

public struct TargetRecommendation: Equatable, Codable, Sendable, Identifiable {
    public enum Action: String, Codable, Sendable {
        /// The app may print with its normal confirmation. Evidence covers this stock.
        case printVerified = "print-verified"
        /// The app may print with its normal confirmation, but no hardware run covers this stock. Simulate first.
        case printUnverified = "print-unverified"
        /// Inspect and plan only. No print, feed or other write is sent.
        case planOnly = "plan-only"

        /// True only when the app may send anything to a physical printer for this target.
        public var allowsPrinterWrites: Bool { self != .planOnly }
    }

    public let need: TargetNeed
    /// nil for an unclassified Bluetooth device.
    public let family: Family?
    public let model: String
    public let profile: ProtocolProfile?
    public let evidence: EvidenceLevel
    public let action: Action
    public let headline: String
    public let evidenceNote: String
    public let caveats: [String]
    /// Facts from the catalogue that help plan for a model that cannot print.
    public let planningFacts: [String]
    /// The stock preset that matches the loaded roll, if exactly one does.
    public let preset: String?

    public var id: String { "\(need.title)/\(model)/\(profile?.rawValue ?? "-")" }

    public init(need: TargetNeed, family: Family?, model: String, profile: ProtocolProfile?, evidence: EvidenceLevel, action: Action,
                headline: String, evidenceNote: String, caveats: [String] = [], planningFacts: [String] = [], preset: String? = nil) {
        self.need = need
        self.family = family
        self.model = model
        self.profile = profile
        self.evidence = evidence
        self.action = action
        self.headline = headline
        self.evidenceNote = evidenceNote
        self.caveats = caveats
        self.planningFacts = planningFacts
        self.preset = preset
    }

    /// One line for a table cell or a CSV column.
    public var summary: String {
        var parts = [headline, evidence.title]
        if let preset { parts.append("preset: \(preset)") }
        return parts.joined(separator: " · ")
    }
}

public enum TargetMatcher {
    /// At most three rows per need: the E11 e-series profile, the E11 G15 profile, and, when the connected
    /// model cannot print, that model as plan-only. Hardware that is not qualified never gets a write action.
    public static func recommendations(for need: TargetNeed, connected: ObservedHardware? = nil,
                                       stock: DetectedStock? = nil, presets: StockPresetBook = StockPresetBook()) -> [TargetRecommendation] {
        var rows: [TargetRecommendation] = []
        let presetNote = presetSummary(for: need, stock: stock, presets: presets)
        for profile in [ProtocolProfile.eSeries, .g15] {
            let record = DeviceEvidence.lookup(family: .e11, profile: profile, need: need)
            var caveats: [String] = []
            if record.level < .hardwareVerified {
                caveats.append(need.widthMM == nil
                    ? "Hardware verification covers 15 mm continuous. This sheet does not record the roll width."
                    : "No hardware run covers this stock. Print a single label on the simulator, then one real label, and check it.")
            }
            if profile == .g15 {
                caveats.append("Prints the middle 88 rows and trims 16 dots at each end, so 1:1 labels are clipped. Use only for labels designed for it.")
            } else {
                caveats.append("Rows 0–1, about 2 leading columns and 1 trailing column did not print on the tested unit. Keep ink 2 dots from those edges.")
            }
            rows.append(TargetRecommendation(
                need: need, family: .e11, model: "E11", profile: profile, evidence: record.level,
                action: record.level == .hardwareVerified ? .printVerified : .printUnverified,
                headline: "E11 · \(profile == .eSeries ? "E-series" : "G15") profile",
                evidenceNote: "\(record.scope) (\(record.source))", caveats: caveats,
                preset: profile == .eSeries ? presetNote : nil))
        }
        if let connected, connected.qualification.isReadOnlyOnly {
            rows.append(plan(for: connected, need: need))
        }
        return rows
    }

    /// A model that is recognised but not qualified for printing. The row says what is known and sends nothing.
    public static func plan(for hardware: ObservedHardware, need: TargetNeed) -> TargetRecommendation {
        let family = hardware.family
        let record = family.map { DeviceEvidence.lookup(family: $0, profile: nil, need: need) }
        var facts: [String] = []
        if let usb = Lineup.usbModels.first(where: { $0.name == hardware.modelName }) {
            let width = Double(usb.headDots) / usb.dotsPerMM
            let density = usb.dotsPerMM == usb.dotsPerMM.rounded() ? String(Int(usb.dotsPerMM)) : String(usb.dotsPerMM)
            facts.append("Print head \(usb.headDots) dots at \(density) dots/mm, about \(Int(width.rounded())) mm wide")
        }
        if let family { facts.append("Links: \(family.transports.joined(separator: ", "))") }
        let note = hardware.readOnlyQualificationSummary
            ?? "This device is not qualified for printing in Supvan Print."
        return TargetRecommendation(
            need: need, family: family, model: hardware.modelName, profile: nil,
            evidence: record?.level ?? .none, action: .planOnly,
            headline: "\(hardware.modelName) · plan only",
            evidenceNote: record.map { "\($0.scope) (\($0.source))" } ?? note,
            caveats: [note], planningFacts: facts)
    }

    private static func presetSummary(for need: TargetNeed, stock: DetectedStock?, presets: StockPresetBook) -> String? {
        guard let stock, stock.kind == need.tape else { return nil }
        if let width = need.widthMM, width != stock.widthMM { return nil }
        switch presets.match(stock) {
        case .exact(let preset): return "\(preset.name), \(preset.summary)"
        case .ambiguous: return "more than one preset matches; choose in Print Settings"
        case .none: return nil
        }
    }
}
