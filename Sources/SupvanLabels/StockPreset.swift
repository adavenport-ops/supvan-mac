// Named stock presets (#24): one saved density per roll or stock size. Presets
// only choose print settings. Remaining-length tracking stays in PrintUsage and
// the tape requirement checks stay in TapePreflight; neither is bypassed here.
// Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

/// What the printer reported about the loaded roll, reduced to the fields a preset can match.
public struct DetectedStock: Equatable, Sendable {
    public let kind: TapeKind
    /// Normalised 14-hex chip ID, or nil for a missing, all-zero or all-one tag.
    public let tag: String?
    public let widthMM: Int
    public let lengthMM: Int

    public init(kind: TapeKind, tag: String?, widthMM: Int, lengthMM: Int) {
        self.kind = kind
        self.tag = UsageRoll(kind: kind, tag: tag).tag
        self.widthMM = widthMM
        self.lengthMM = lengthMM
    }

    public init(_ tape: TapeInfo) {
        self.init(kind: tape.kind, tag: tape.uuid, widthMM: tape.widthMM, lengthMM: tape.lengthMM)
    }

    /// Changes when the operator swaps to a different roll or stock size.
    public var identity: String { "\(kind.rawValue)/\(tag ?? "untagged")/\(widthMM)x\(lengthMM)" }
}

public struct StockPreset: Codable, Equatable, Sendable, Identifiable {
    public static let nameLimit = 40
    public static let densityRange = 1...19

    public var id: UUID
    public var name: String
    public var kind: TapeKind
    public var substrate: PaperSubstrate?
    public var density: Int
    /// A specific roll's 14-hex chip ID. Matches only that roll.
    public var rollTag: String?
    /// Stock size for rolls without a chip. Die-cut also needs the label length.
    public var widthMM: Int?
    public var lengthMM: Int?

    public init(id: UUID = UUID(), name: String, kind: TapeKind, density: Int, rollTag: String? = nil,
                widthMM: Int? = nil, lengthMM: Int? = nil, substrate: PaperSubstrate? = nil) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.substrate = substrate
        self.density = density
        self.rollTag = rollTag.flatMap { UsageRoll(kind: kind, tag: $0).tag }
        self.widthMM = widthMM
        self.lengthMM = lengthMM
    }

    /// A preset with neither a roll tag nor a size never matches automatically.
    /// It is still available from the menu as a manual choice.
    public var matchesAutomatically: Bool {
        rollTag != nil || (widthMM != nil && (kind == .continuous || lengthMM != nil))
    }

    /// Density clamped to what the active profile accepts.
    public func density(within range: ClosedRange<Int>) -> Int {
        min(max(density, range.lowerBound), range.upperBound)
    }

    /// Where a preset came from, for the list of presets.
    public var summary: String {
        var parts = [kind == .dieCut ? "Die-cut" : "Continuous"]
        if let widthMM { parts.append(kind == .dieCut ? "\(widthMM) × \(lengthMM.map(String.init) ?? "?") mm" : "\(widthMM) mm") }
        if let substrate { parts.append(substrate.title) }
        parts.append("density \(density)")
        if let rollTag { parts.append("roll \(rollTag.suffix(6))") }
        return parts.joined(separator: " · ")
    }

    fileprivate func matches(tag detected: String) -> Bool { rollTag == detected }

    fileprivate func matchesSize(of stock: DetectedStock) -> Bool {
        guard rollTag == nil, kind == stock.kind, let widthMM, widthMM == stock.widthMM else { return false }
        return kind == .continuous || lengthMM == stock.lengthMM
    }
}

public enum StockMatch: Equatable, Sendable {
    case exact(StockPreset)
    /// More than one preset claims this roll. The operator chooses.
    case ambiguous([StockPreset])
    case none
}

public enum StockPresetError: Error, Equatable, CustomStringConvertible, Sendable {
    case emptyName
    case nameTooLong
    case duplicateName(String)
    case densityOutOfRange
    case dimensionOutOfRange
    case rollAlreadyClaimed(String)

    public var description: String {
        switch self {
        case .emptyName: return "Give the preset a name."
        case .nameTooLong: return "Use at most \(StockPreset.nameLimit) characters in a preset name."
        case .duplicateName(let name): return "A preset named “\(name)” already exists."
        case .densityOutOfRange: return "Density must be from \(StockPreset.densityRange.lowerBound) to \(StockPreset.densityRange.upperBound)."
        case .dimensionOutOfRange: return "Width and length must be between 1 and 255 mm."
        case .rollAlreadyClaimed(let name): return "The preset “\(name)” is already saved for this roll."
        }
    }
}

public struct StockPresetBook: Codable, Equatable, Sendable {
    public private(set) var presets: [StockPreset]

    public init(presets: [StockPreset] = []) { self.presets = presets }

    public func preset(id: UUID) -> StockPreset? { presets.first { $0.id == id } }

    /// Add or replace by ID. Names are unique ignoring case so the menu is unambiguous.
    public mutating func save(_ preset: StockPreset) throws {
        guard !preset.name.isEmpty else { throw StockPresetError.emptyName }
        guard preset.name.count <= StockPreset.nameLimit else { throw StockPresetError.nameTooLong }
        guard StockPreset.densityRange.contains(preset.density) else { throw StockPresetError.densityOutOfRange }
        for value in [preset.widthMM, preset.lengthMM].compactMap({ $0 }) where !(1...255).contains(value) {
            throw StockPresetError.dimensionOutOfRange
        }
        if let other = presets.first(where: { $0.id != preset.id && $0.name.caseInsensitiveCompare(preset.name) == .orderedSame }) {
            throw StockPresetError.duplicateName(other.name)
        }
        if let tag = preset.rollTag,
           let other = presets.first(where: { $0.id != preset.id && $0.rollTag == tag && $0.kind == preset.kind }) {
            throw StockPresetError.rollAlreadyClaimed(other.name)
        }
        if let index = presets.firstIndex(where: { $0.id == preset.id }) {
            presets[index] = preset
        } else {
            presets.append(preset)
        }
    }

    public mutating func remove(id: UUID) { presets.removeAll { $0.id == id } }

    /// Exact matching only. A chip ID beats a stock size. Anything unclear
    /// falls back to the manual settings rather than guessing.
    public func match(_ stock: DetectedStock?) -> StockMatch {
        guard let stock else { return .none }
        if let tag = stock.tag {
            let tagged = presets.filter { $0.kind == stock.kind && $0.matches(tag: tag) }
            if tagged.count == 1 { return .exact(tagged[0]) }
            if tagged.count > 1 { return .ambiguous(tagged) }
        }
        let sized = presets.filter { $0.matchesSize(of: stock) }
        if sized.count == 1 { return .exact(sized[0]) }
        return sized.isEmpty ? .none : .ambiguous(sized)
    }
}

/// Presets beside the print-usage ledger. A damaged file stays on disk untouched.
public struct StockPresetStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("stock-presets.json") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> StockPresetBook {
        do { return try JSONDecoder().decode(StockPresetBook.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return StockPresetBook() }
    }

    @discardableResult
    public func update(_ change: (inout StockPresetBook) throws -> Void) throws -> StockPresetBook {
        try withStorageLock(directory.appendingPathComponent("stock-presets.lock")) {
            var book = try load()
            try change(&book)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(book).write(to: file, options: .atomic)
            return book
        }
    }
}
