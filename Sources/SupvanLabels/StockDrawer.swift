// Stock drawer: the rolls the owner actually has, by name, with where each one
// is, what is left, what it cost and what was learned about it.
//
// One deduction path. Confirmed prints still reduce the balance only through
// PrintUsage.record (app, e11print and MCP all use it). The drawer never deducts.
// A roll in a printer keeps its balance in the PrintUsage slot (`kind/chip` or
// `kind/manual`); a roll on the shelf keeps it in `shelfAmount`. Changing roll
// moves the number between the two inside one locked transaction, so a balance is
// held in exactly one place and two untagged rolls of the same stock stay apart.
//
// Money and shortage appear only from numbers the owner entered. Nothing here
// estimates consumption, predicts wear or recommends a purchase.
// Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

/// Digit grouping in the reader's locale, from NumberFormatter so it also builds on Linux.
public enum DrawerNumber {
    public static func text(_ value: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

// MARK: Errors

public enum StockDrawerError: Error, Equatable, CustomStringConvertible, Sendable {
    case emptyName
    case nameTooLong
    case duplicateName(String)
    case duplicateChip(String)
    case dimensionOutOfRange
    case amountOutOfRange
    case invalidPrice
    case invalidCurrency
    case unknownRoll
    case rollRetired
    case rollInUse(String)
    case noteTooLong
    case testNeedsDetail
    case conditionOutOfRange(String)

    public var description: String {
        switch self {
        case .emptyName: return "Give the roll a name."
        case .nameTooLong: return "Use at most \(DrawerRoll.nameLimit) characters in a roll name."
        case .duplicateName(let name): return "A roll named “\(name)” is already in the drawer."
        case .duplicateChip(let name): return "“\(name)” already has this chip ID."
        case .dimensionOutOfRange: return "Width and length must be between 1 and 255 mm."
        case .amountOutOfRange: return "Enter a whole number from 0 to \(DrawerNumber.text(StockDrawer.amountLimit))."
        case .invalidPrice: return "Enter the price as a number, for example 6.99."
        case .invalidCurrency: return "Use a three-letter currency code, for example GBP."
        case .unknownRoll: return "That roll is not in the drawer."
        case .rollRetired: return "That roll is retired. Restore it first."
        case .rollInUse(let name): return "“\(name)” is loaded in a printer. Load another roll first."
        case .noteTooLong: return "Keep a note to \(MaterialTest.noteLimit) characters."
        case .testNeedsDetail: return "Add a result or a note to the test."
        case .conditionOutOfRange(let what): return "\(what) is outside the range this note can record."
        }
    }
}

// MARK: Money

/// Prices are whole minor units (pence, cents) with the currency the owner chose.
public enum DrawerCurrency {
    private static let zeroDecimal: Set<String> = ["JPY", "KRW", "VND", "CLP", "ISK", "UGX", "PYG", "RWF", "XAF", "XOF", "XPF", "KMF", "DJF", "GNF", "BIF", "VUV"]
    private static let threeDecimal: Set<String> = ["KWD", "BHD", "OMR", "JOD", "TND", "IQD", "LYD"]

    /// Three ASCII letters, upper-cased, or nil.
    public static func normalised(_ code: String) -> String? {
        let value = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return value.count == 3 && value.allSatisfy({ $0.isASCII && $0.isLetter }) ? value : nil
    }

    public static func fractionDigits(_ code: String) -> Int {
        let value = code.uppercased()
        return zeroDecimal.contains(value) ? 0 : threeDecimal.contains(value) ? 3 : 2
    }

    /// "6.99" or "6,99" to 699 for a two-digit currency. One separator at most,
    /// and no more fraction digits than the currency has. Nil otherwise.
    public static func minorUnits(from text: String, currency: String) -> Int? {
        let digits = fractionDigits(currency)
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if !value.contains("."), value.filter({ $0 == "," }).count == 1 { value = value.replacingOccurrences(of: ",", with: ".") }
        let parts = value.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count <= 2, parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let whole = parts[0], fraction = parts.count == 2 ? parts[1] : ""
        guard !(whole.isEmpty && fraction.isEmpty), fraction.count <= digits, whole.count <= 7 else { return nil }
        let padded = fraction + String(repeating: "0", count: digits - fraction.count)
        return (Int(whole.isEmpty ? "0" : whole) ?? 0) * Int(pow(10.0, Double(digits))) + (Int(padded.isEmpty ? "0" : padded) ?? 0)
    }
}

/// What the owner paid for a roll. `rollAmount` (millimetres, or labels for
/// die-cut) turns the price into a cost per unit. Without it there is no unit cost.
public struct RollPurchase: Codable, Equatable, Sendable {
    public var priceMinor: Int
    public var currency: String
    public var rollAmount: Int?

    public init(priceMinor: Int, currency: String, rollAmount: Int?) {
        self.priceMinor = priceMinor
        self.currency = DrawerCurrency.normalised(currency) ?? currency
        self.rollAmount = rollAmount
    }

    public var hasUnitCost: Bool { priceMinor > 0 && (rollAmount ?? 0) > 0 }

    /// Minor units per millimetre (continuous) or per label (die-cut).
    public var minorPerUnit: Double? {
        guard hasUnitCost, let rollAmount else { return nil }
        return Double(priceMinor) / Double(rollAmount)
    }

    /// Minor units, unrounded, for `units` of tape or labels.
    public func cost(units: Int) -> Double? {
        guard units >= 0, let each = minorPerUnit else { return nil }
        return each * Double(units)
    }
}

/// A job's tape cost from the loaded roll's own price. Only built from entered data.
public struct DrawerJobCost: Equatable, Sendable {
    public let rollName: String
    public let units: Int
    public let minorUnits: Double
    public let currency: String
}

// MARK: Balance facts

/// How the owner arrived at a balance. Shown back as stated, never scored.
public enum BalanceBasis: String, Codable, CaseIterable, Sendable, Identifiable {
    case measured, counted, estimated, unstated
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .measured: return "Measured"
        case .counted: return "Counted"
        case .estimated: return "Estimated"
        case .unstated: return "Entered"
        }
    }
}

public struct BalanceCorrection: Codable, Equatable, Sendable {
    public var at: Date
    public var printer: UUID?
    public var previous: Int?
    public var amount: Int
    public var basis: BalanceBasis

    public init(at: Date, printer: UUID?, previous: Int?, amount: Int, basis: BalanceBasis) {
        self.at = at
        self.printer = printer
        self.previous = previous
        self.amount = amount
        self.basis = basis
    }
}

/// The facts behind a balance: who set it, when, how much confirmed output has
/// been deducted since and how many times the roll has changed printers or
/// position since. No confidence score is invented.
public struct BalanceReliability: Equatable, Sendable {
    public var amount: Int?
    public var correction: BalanceCorrection?
    public var usedSince: Int?
    public var movesSince: Int

    public init(amount: Int?, correction: BalanceCorrection?, usedSince: Int?, movesSince: Int) {
        self.amount = amount
        self.correction = correction
        self.usedSince = usedSince
        self.movesSince = movesSince
    }

    public func summary(unit: String, stamp: (Date) -> String) -> String {
        guard let amount else { return "No balance recorded. Enter what is left to start tracking." }
        guard let correction else { return "\(DrawerNumber.text(amount)) \(unit), entered before the drawer. No correction recorded." }
        var parts = ["\(correction.basis.title) \(stamp(correction.at))"]
        if let usedSince {
            parts.append(usedSince == 0 ? "no confirmed output since" : "\(DrawerNumber.text(usedSince)) \(unit) of confirmed output since")
        }
        if movesSince > 0 { parts.append("loaded \(movesSince) \(movesSince == 1 ? "time" : "times") since") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Material tests

public enum TestEnvironment: String, Codable, CaseIterable, Sendable, Identifiable {
    case freezer, fridge, dishwasher, moisture, heat, sunlight, outdoors, other
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .freezer: return "Freezer"
        case .fridge: return "Fridge"
        case .dishwasher: return "Dishwasher"
        case .moisture: return "Moisture"
        case .heat: return "Heat"
        case .sunlight: return "Sunlight"
        case .outdoors: return "Outdoors"
        case .other: return "Other"
        }
    }
}

public enum TestResult: String, Codable, CaseIterable, Sendable, Identifiable {
    case held, partial, failed
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .held: return "Held up"
        case .partial: return "Partly held"
        case .failed: return "Failed"
        }
    }
}

/// The owner's own note about one roll, with the conditions it was tried under.
/// It describes what happened to that roll. It is never turned into advice.
public struct MaterialTest: Codable, Equatable, Identifiable, Sendable {
    public static let noteLimit = 500

    public var id: UUID
    public var at: Date
    public var environment: TestEnvironment
    public var temperatureC: Int?
    public var humidityPercent: Int?
    public var durationHours: Int?
    /// What the label was stuck to, in the owner's words.
    public var surface: String?
    public var density: Int?
    public var result: TestResult?
    public var note: String

    public init(id: UUID = UUID(), at: Date, environment: TestEnvironment, temperatureC: Int? = nil,
                humidityPercent: Int? = nil, durationHours: Int? = nil, surface: String? = nil,
                density: Int? = nil, result: TestResult? = nil, note: String = "") {
        self.id = id
        self.at = at
        self.environment = environment
        self.temperatureC = temperatureC
        self.humidityPercent = humidityPercent
        self.durationHours = durationHours
        let trimmedSurface = surface?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.surface = trimmedSurface?.isEmpty == false ? trimmedSurface : nil
        self.density = density
        self.result = result
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func validate() throws {
        guard result != nil || !note.isEmpty else { throw StockDrawerError.testNeedsDetail }
        guard note.count <= Self.noteLimit, (surface?.count ?? 0) <= 80 else { throw StockDrawerError.noteTooLong }
        if let temperatureC, !(-60...200).contains(temperatureC) { throw StockDrawerError.conditionOutOfRange("Temperature") }
        if let humidityPercent, !(0...100).contains(humidityPercent) { throw StockDrawerError.conditionOutOfRange("Humidity") }
        if let durationHours, !(0...87_600).contains(durationHours) { throw StockDrawerError.conditionOutOfRange("Duration") }
        if let density, !StockPreset.densityRange.contains(density) { throw StockDrawerError.conditionOutOfRange("Density") }
    }

    /// "Freezer · −18 °C · 72 h · 40 % humidity · density 5", only what was recorded.
    public var conditionsSummary: String {
        var parts = [environment.title]
        if let temperatureC { parts.append("\(temperatureC) °C") }
        if let durationHours { parts.append("\(DrawerNumber.text(durationHours)) h") }
        if let humidityPercent { parts.append("\(humidityPercent)% humidity") }
        if let surface { parts.append("on \(surface)") }
        if let density { parts.append("density \(density)") }
        return parts.joined(separator: " · ")
    }
}

// MARK: Roll

public struct DrawerRoll: Codable, Equatable, Identifiable, Sendable {
    public static let nameLimit = 40

    public var id: UUID
    public var name: String
    public let kind: TapeKind
    public var widthMM: Int?
    /// Die-cut label length.
    public var lengthMM: Int?
    /// Normalised 14-hex chip ID, fixed at creation. Nil for an untagged roll.
    public let tag: String?
    public var createdAt: Date
    public var retiredAt: Date?
    /// A stock preset to apply when this roll is loaded. Presets still match by chip or size on their own.
    public var presetID: UUID?
    public var purchase: RollPurchase?
    /// The balance while the roll is out of a printer. While loaded the PrintUsage slot is the only copy.
    public var shelfAmount: Int?
    public var lastPrinter: UUID?
    public var lastCorrection: BalanceCorrection?
    /// Loads since the last correction. A roll that has moved is less certain than one that has not.
    public var movedSinceCorrection: Int
    public var tests: [MaterialTest]

    public init(id: UUID = UUID(), name: String, kind: TapeKind, tag: String? = nil, widthMM: Int? = nil,
                lengthMM: Int? = nil, createdAt: Date, presetID: UUID? = nil, purchase: RollPurchase? = nil) {
        self.id = id
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.kind = kind
        self.tag = UsageRoll(kind: kind, tag: tag).tag
        self.widthMM = widthMM
        self.lengthMM = lengthMM
        self.createdAt = createdAt
        self.presetID = presetID
        self.purchase = purchase
        self.movedSinceCorrection = 0
        self.tests = []
    }

    /// The PrintUsage slot this roll uses in a printer.
    public var usageRoll: UsageRoll { UsageRoll(kind: kind, tag: tag) }

    public var unit: String { kind == .continuous ? "mm" : "labels" }

    public var specification: String {
        var parts = [kind == .dieCut ? "Die-cut" : "Continuous"]
        if let widthMM {
            parts.append(kind == .dieCut ? "\(widthMM) × \(lengthMM.map(String.init) ?? "?") mm" : "\(widthMM) mm")
        }
        parts.append(tag.map { "chip …\($0.suffix(6))" } ?? "no chip")
        return parts.joined(separator: " · ")
    }

    /// Short by how much, only when a balance is known.
    public func shortage(needed: Int, balance: Int?) -> Int? {
        guard let balance, needed > balance else { return nil }
        return needed - balance
    }

    func validate() throws {
        guard !name.isEmpty else { throw StockDrawerError.emptyName }
        guard name.count <= Self.nameLimit else { throw StockDrawerError.nameTooLong }
        for value in [widthMM, lengthMM].compactMap({ $0 }) where !(1...255).contains(value) {
            throw StockDrawerError.dimensionOutOfRange
        }
        if let purchase {
            guard purchase.priceMinor >= 0, purchase.priceMinor <= 100_000_000 else { throw StockDrawerError.invalidPrice }
            guard DrawerCurrency.normalised(purchase.currency) != nil else { throw StockDrawerError.invalidCurrency }
            if let amount = purchase.rollAmount, !(1...StockDrawer.amountLimit).contains(amount) { throw StockDrawerError.amountOutOfRange }
        }
    }
}

// MARK: Events

/// An append-only line of the drawer's history. Balance changes carry before and after.
public struct DrawerEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case added, edited, loaded, unloaded, corrected, costChanged, tested, retired, restored
    }

    public var id: UUID
    public var at: Date
    public var roll: UUID
    public var printer: UUID?
    public var kind: Kind
    public var from: Int?
    public var to: Int?
    public var detail: String?
}

// MARK: Drawer

public struct StockDrawer: Codable, Equatable, Sendable {
    public static let amountLimit = 10_000_000
    public static let eventLimit = 2_000

    public private(set) var rolls: [DrawerRoll]
    /// Printer UUID string to the roll the owner says is in it.
    public private(set) var loaded: [String: UUID]
    public private(set) var events: [DrawerEvent]

    public init() {
        rolls = []
        loaded = [:]
        events = []
    }

    // MARK: Reading

    public func roll(id: UUID) -> DrawerRoll? { rolls.first { $0.id == id } }

    public var activeRolls: [DrawerRoll] {
        rolls.filter { $0.retiredAt == nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public var retiredRolls: [DrawerRoll] {
        rolls.filter { $0.retiredAt != nil }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    public func loadedRoll(on printer: UUID) -> DrawerRoll? {
        loaded[printer.uuidString].flatMap(roll(id:))
    }

    /// The printer a roll is recorded in, if any.
    public func holder(of roll: UUID) -> UUID? {
        loaded.first { $0.value == roll }.flatMap { UUID(uuidString: $0.key) }
    }

    /// Newest first, in the order the ledger recorded them. Clocks on two devices can disagree, the append order cannot.
    public func events(for roll: UUID) -> [DrawerEvent] {
        events.filter { $0.roll == roll }.reversed()
    }

    /// Loaded rolls read the PrintUsage slot; shelf rolls read their parked amount.
    public func balance(of roll: DrawerRoll, usage: PrintUsage) -> Int? {
        if let printer = holder(of: roll.id) { return usage.remaining(for: roll.usageRoll, printer: printer) }
        return roll.shelfAmount
    }

    public func reliability(of roll: DrawerRoll, usage: PrintUsage) -> BalanceReliability {
        let amount = balance(of: roll, usage: usage)
        var used: Int?
        if let amount, let correction = roll.lastCorrection, correction.amount >= amount { used = correction.amount - amount }
        return BalanceReliability(amount: amount, correction: roll.lastCorrection, usedSince: used, movesSince: roll.movedSinceCorrection)
    }

    /// The loaded roll's job cost, only when its price and roll length were entered.
    public func jobCost(on printer: UUID, units: Int) -> DrawerJobCost? {
        guard let roll = loadedRoll(on: printer), let purchase = roll.purchase,
              let cost = purchase.cost(units: units) else { return nil }
        return DrawerJobCost(rollName: roll.name, units: units, minorUnits: cost, currency: purchase.currency)
    }

    // MARK: Editing rolls

    /// Add a roll. A starting amount becomes the first recorded balance.
    public mutating func add(_ roll: DrawerRoll, startingAmount: Int? = nil, basis: BalanceBasis = .unstated, at now: Date) throws {
        var roll = roll
        try roll.validate()
        guard rolls.allSatisfy({ $0.id != roll.id }) else { throw StockDrawerError.duplicateName(roll.name) }
        try checkNameAndChip(of: roll)
        if let startingAmount {
            guard (0...Self.amountLimit).contains(startingAmount) else { throw StockDrawerError.amountOutOfRange }
            roll.shelfAmount = startingAmount
            roll.lastCorrection = BalanceCorrection(at: now, printer: nil, previous: nil, amount: startingAmount, basis: basis)
        }
        rolls.append(roll)
        log(.added, roll: roll.id, at: now, to: startingAmount)
    }

    public mutating func edit(_ id: UUID, name: String, widthMM: Int?, lengthMM: Int?, presetID: UUID?, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        var changed = rolls[index]
        changed.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        changed.widthMM = widthMM
        changed.lengthMM = lengthMM
        changed.presetID = presetID
        try changed.validate()
        try checkNameAndChip(of: changed)
        guard changed != rolls[index] else { return }
        rolls[index] = changed
        log(.edited, roll: id, at: now)
    }

    public mutating func setPurchase(_ purchase: RollPurchase?, for id: UUID, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        var changed = rolls[index]
        changed.purchase = purchase
        try changed.validate()
        guard changed != rolls[index] else { return }
        rolls[index] = changed
        log(.costChanged, roll: id, at: now)
    }

    public mutating func retire(_ id: UUID, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        guard holder(of: id) == nil else { throw StockDrawerError.rollInUse(rolls[index].name) }
        guard rolls[index].retiredAt == nil else { return }
        rolls[index].retiredAt = now
        log(.retired, roll: id, at: now)
    }

    public mutating func restore(_ id: UUID, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        guard rolls[index].retiredAt != nil else { return }
        var restored = rolls[index]
        restored.retiredAt = nil
        try checkNameAndChip(of: restored)
        rolls[index] = restored
        log(.restored, roll: id, at: now)
    }

    public mutating func addTest(_ test: MaterialTest, to id: UUID, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        try test.validate()
        guard rolls[index].tests.allSatisfy({ $0.id != test.id }) else { return }
        rolls[index].tests.append(test)
        log(.tested, roll: id, at: now, detail: test.conditionsSummary)
    }

    public mutating func removeTest(_ testID: UUID, from id: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return }
        rolls[index].tests.removeAll { $0.id == testID }
    }

    // MARK: Changing roll (balances move; confirmed prints are never replayed)

    /// Put a roll in a printer. The printer's current roll goes to the shelf with
    /// its balance. A roll recorded in another printer comes out of that one.
    public mutating func load(_ id: UUID, on printer: UUID, usage: inout PrintUsage, at now: Date, detail: String? = nil) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        guard rolls[index].retiredAt == nil else { throw StockDrawerError.rollRetired }
        let key = printer.uuidString
        guard loaded[key] != id else { return }
        let hadRoll = loaded[key] != nil
        if let current = loaded[key], let currentIndex = rolls.firstIndex(where: { $0.id == current }) {
            park(currentIndex, from: printer, usage: &usage, at: now)
        } else {
            loaded[key] = nil
        }
        if let other = holder(of: id) { park(index, from: other, usage: &usage, at: now) }

        let roll = rolls[index]
        let existing = usage.remaining(for: roll.usageRoll, printer: printer)
        var note = detail
        let amount: Int?
        if roll.tag == nil {
            // Untagged stock shares one slot per printer. The shelf amount is the truth for this roll.
            // With no roll recorded before, an amount already in the slot is adopted rather than discarded.
            amount = roll.shelfAmount ?? (hadRoll ? nil : existing)
            if roll.shelfAmount == nil, !hadRoll, existing != nil { note = [detail, "kept the estimate already in the ledger"].compactMap { $0 }.joined(separator: "; ") }
        } else if let shelf = roll.shelfAmount, !(roll.lastPrinter == printer && existing != nil) {
            amount = shelf
        } else {
            amount = existing
        }
        if let amount { usage.setRemaining(amount, for: roll.usageRoll, printer: printer) }
        else { usage.clearRemaining(for: roll.usageRoll, printer: printer) }

        rolls[index].shelfAmount = nil
        rolls[index].lastPrinter = printer
        rolls[index].movedSinceCorrection += 1
        loaded[key] = id
        log(.loaded, roll: id, printer: printer, at: now, to: amount, detail: note)
    }

    /// Take the printer's roll out. Its balance moves to the shelf.
    public mutating func unload(on printer: UUID, usage: inout PrintUsage, at now: Date) {
        guard let id = loaded[printer.uuidString], let index = rolls.firstIndex(where: { $0.id == id }) else {
            loaded[printer.uuidString] = nil
            return
        }
        park(index, from: printer, usage: &usage, at: now)
    }

    /// A deliberate correction. The balance is written where the roll currently lives.
    public mutating func correct(_ id: UUID, to amount: Int, basis: BalanceBasis, usage: inout PrintUsage, at now: Date) throws {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { throw StockDrawerError.unknownRoll }
        guard (0...Self.amountLimit).contains(amount) else { throw StockDrawerError.amountOutOfRange }
        let holder = holder(of: id)
        let previous: Int?
        if let holder {
            previous = usage.remaining(for: rolls[index].usageRoll, printer: holder)
            usage.setRemaining(amount, for: rolls[index].usageRoll, printer: holder)
        } else {
            previous = rolls[index].shelfAmount
            rolls[index].shelfAmount = amount
        }
        rolls[index].lastCorrection = BalanceCorrection(at: now, printer: holder, previous: previous, amount: amount, basis: basis)
        rolls[index].movedSinceCorrection = 0
        log(.corrected, roll: id, printer: holder, at: now, from: previous, to: amount)
    }

    private mutating func park(_ index: Int, from printer: UUID, usage: inout PrintUsage, at now: Date) {
        let roll = rolls[index]
        let amount = usage.remaining(for: roll.usageRoll, printer: printer)
        rolls[index].shelfAmount = amount
        // An untagged slot is shared by every roll of that kind, so it must not keep this roll's number.
        // A chip slot belongs to this roll alone and stays valid for its next load in the same printer.
        if roll.tag == nil { usage.clearRemaining(for: roll.usageRoll, printer: printer) }
        if loaded[printer.uuidString] == roll.id { loaded[printer.uuidString] = nil }
        log(.unloaded, roll: roll.id, printer: printer, at: now, from: amount, to: amount)
    }

    // MARK: Matching the printer's report

    public struct Observation: Equatable, Sendable {
        /// The drawer roll the chip identifies, if any.
        public var rollID: UUID?
        /// A chip-identified roll is not the one recorded in this printer.
        public var needsLoad: Bool
        /// A chip the drawer has never seen.
        public var unknownChip: String?
        public var warnings: [String]

        public init(rollID: UUID? = nil, needsLoad: Bool = false, unknownChip: String? = nil, warnings: [String] = []) {
            self.rollID = rollID
            self.needsLoad = needsLoad
            self.unknownChip = unknownChip
            self.warnings = warnings
        }
    }

    /// Compare what the printer reports with what the drawer says. A chip that
    /// names exactly one drawer roll settles which roll is loaded. Everything
    /// else is reported as a warning and never changes the record.
    public func observe(printer: UUID, detected: DetectedStock?) -> Observation {
        var result = Observation()
        guard let detected else { return result }
        let recorded = loadedRoll(on: printer)
        if let tag = detected.tag {
            if let match = rolls.first(where: { $0.retiredAt == nil && $0.tag == tag }) {
                result.rollID = match.id
                result.needsLoad = recorded?.id != match.id
                if !result.needsLoad, let recorded { result.warnings += Self.mismatches(of: recorded, with: detected) }
            } else {
                result.unknownChip = tag
                if let recorded {
                    result.warnings.append("The printer reports a roll chip (…\(tag.suffix(6))) that is not in the drawer. “\(recorded.name)” is recorded as loaded.")
                }
            }
        } else if let recorded {
            if recorded.tag != nil {
                result.warnings.append("“\(recorded.name)” has a chip ID, but the printer reports no chip. Check which roll is loaded.")
            }
            result.warnings += Self.mismatches(of: recorded, with: detected)
        }
        return result
    }

    /// Apply `observe`, loading the chip's roll if the record disagrees.
    @discardableResult
    public mutating func applyObservation(printer: UUID, detected: DetectedStock?, usage: inout PrintUsage, at now: Date) throws -> Observation {
        var observation = observe(printer: printer, detected: detected)
        if observation.needsLoad, let id = observation.rollID {
            try load(id, on: printer, usage: &usage, at: now, detail: "recognised by chip")
            observation.needsLoad = false
            if let roll = roll(id: id), let detected { observation.warnings += Self.mismatches(of: roll, with: detected) }
        }
        return observation
    }

    static func mismatches(of roll: DrawerRoll, with detected: DetectedStock) -> [String] {
        var warnings = [String]()
        if roll.kind != detected.kind {
            warnings.append("“\(roll.name)” is saved as \(TapePreflight.name(of: roll.kind)) stock, but the printer reports \(TapePreflight.name(of: detected.kind)) tape.")
        } else {
            if let width = roll.widthMM, detected.widthMM > 0, width != detected.widthMM {
                warnings.append("“\(roll.name)” is saved as \(width) mm wide, but the printer reports \(detected.widthMM) mm.")
            }
            if roll.kind == .dieCut, let length = roll.lengthMM, detected.lengthMM > 0, length != detected.lengthMM {
                warnings.append("“\(roll.name)” is saved with \(length) mm labels, but the printer reports \(detected.lengthMM) mm.")
            }
        }
        return warnings
    }

    // MARK: Internals

    private func checkNameAndChip(of roll: DrawerRoll) throws {
        guard roll.retiredAt == nil else { return }
        if let other = rolls.first(where: { $0.id != roll.id && $0.retiredAt == nil && $0.name.caseInsensitiveCompare(roll.name) == .orderedSame }) {
            throw StockDrawerError.duplicateName(other.name)
        }
        if let tag = roll.tag, let other = rolls.first(where: { $0.id != roll.id && $0.retiredAt == nil && $0.tag == tag }) {
            throw StockDrawerError.duplicateChip(other.name)
        }
    }

    private mutating func log(_ kind: DrawerEvent.Kind, roll: UUID, printer: UUID? = nil, at: Date,
                              from: Int? = nil, to: Int? = nil, detail: String? = nil) {
        events.append(DrawerEvent(id: UUID(), at: at, roll: roll, printer: printer, kind: kind, from: from, to: to, detail: detail))
        if events.count > Self.eventLimit { events.removeFirst(events.count - Self.eventLimit) }
    }
}

// MARK: Storage

public struct StockDrawerStore: Sendable {
    public let directory: URL
    var file: URL { directory.appendingPathComponent("stock-drawer.json") }

    public init(directory: URL) { self.directory = directory }

    /// ISO 8601 with milliseconds, so events in the same second keep their order. Whole seconds are read too.
    private static let fractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let whole = ISO8601DateFormatter()

    fileprivate static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let date = fractional.date(from: text) ?? whole.date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO 8601 date: \(text)")
            }
            return date
        }
        return decoder
    }

    fileprivate static func encoded<T: Encodable>(_ drawer: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(fractional.string(from: date))
        }
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(drawer)
    }

    /// A missing file is an empty drawer. A damaged one throws and stays on disk.
    public func load() throws -> StockDrawer {
        try StockDrawerLedger(directory: directory).read { try readUnlocked() }
    }

    fileprivate func readUnlocked() throws -> StockDrawer {
        do { return try Self.decoder().decode(StockDrawer.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return StockDrawer() }
    }

    @discardableResult
    public func update(_ change: (inout StockDrawer) throws -> Void) throws -> StockDrawer {
        try StockDrawerLedger(directory: directory).withRecoveredState {
            var drawer = try readUnlocked()
            try change(&drawer)
            try write(drawer)
            return drawer
        }
    }

    func write(_ drawer: StockDrawer) throws { try Self.encoded(drawer).write(to: file, options: .atomic) }
}

/// The usage lock also protects roll transfers. Persist both intended balances
/// before replacing either file, so every reader or recorder can finish an
/// interrupted transfer without double counting or discarding a later print.
public struct StockDrawerLedger: Sendable {
    public let usage: PrintUsageStore
    public let drawer: StockDrawerStore
    private var journal: URL { usage.directory.appendingPathComponent("stock-drawer-transfer.json") }

    private struct Transfer: Codable {
        let drawer: StockDrawer
        let usage: PrintUsage
    }

    public init(directory: URL) {
        usage = PrintUsageStore(directory: directory)
        drawer = StockDrawerStore(directory: directory)
    }

    /// A normal single-file read needs no writable directory. Atomic replacement
    /// makes either revision readable; a pending transfer must settle first.
    func read<T>(_ body: () throws -> T) throws -> T {
        if FileManager.default.fileExists(atPath: journal.path) { return try withRecoveredState(body) }
        return try body()
    }

    func withRecoveredState<T>(_ body: () throws -> T) throws -> T {
        try withStorageLock(usage.lockFile) {
            let data: Data?
            do { data = try Data(contentsOf: journal) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { data = nil }
            if let data { try finish(StockDrawerStore.decoder().decode(Transfer.self, from: data)) }
            return try body()
        }
    }

    private func finish(_ transfer: Transfer) throws {
        try drawer.write(transfer.drawer)
        try usage.write(transfer.usage)
        try FileManager.default.removeItem(at: journal)
    }

    @discardableResult
    public func transact<T>(_ change: (inout StockDrawer, inout PrintUsage) throws -> T) throws -> (value: T, drawer: StockDrawer, usage: PrintUsage) {
        try withRecoveredState {
            var currentUsage = try usage.readUnlocked()
            var currentDrawer = try drawer.readUnlocked()
            let value = try change(&currentDrawer, &currentUsage)
            let transfer = Transfer(drawer: currentDrawer, usage: currentUsage)
            try StockDrawerStore.encoded(transfer).write(to: journal, options: .atomic)
            try finish(transfer)
            return (value, currentDrawer, currentUsage)
        }
    }
}
