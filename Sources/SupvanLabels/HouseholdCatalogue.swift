// Household object catalogue: the things a home keeps in rooms, bins and
// cupboards, each with a stable local identifier. A printed label carries the
// identifier in a QR link (`supvanprint://item/<id>`), never the room or
// location, so moving a bin changes the record and leaves the label's QR alone.
//
// This file is the pure model: validation, search, maintenance planning and
// the label plan. Persistence, export and import are in
// HouseholdCatalogueStore.swift. Foundation only, tested on Linux. Nothing here
// prints, notifies or talks to the network.

import Foundation

// MARK: Identifier

/// Eight characters of lowercase Crockford base32 (40 bits). Short enough that
/// the whole link still fits a version 2 QR at the Quick Label size.
public struct CatalogueItemID: Hashable, Codable, Sendable, CustomStringConvertible, Comparable {
    public static let length = 8
    static let alphabet = Array("0123456789abcdefghjkmnpqrstvwxyz")

    public let rawValue: String

    /// Accepts what a person might read off a label or paste from a scanner:
    /// any case, with Crockford's look-alike letters folded (`i`/`l` to 1, `o` to 0).
    /// Returns nil for anything that is not exactly one well-formed identifier.
    public init?(_ text: String) {
        let folded = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().map { (c: Character) -> Character in
            switch c {
            case "i", "l": return "1"
            case "o": return "0"
            default: return c
            }
        }
        guard folded.count == Self.length, folded.allSatisfy({ Self.alphabet.contains($0) }) else { return nil }
        rawValue = String(folded)
    }

    public static func random<G: RandomNumberGenerator>(using generator: inout G) -> CatalogueItemID {
        let text = String((0..<length).map { _ in alphabet[Int(generator.next() % UInt64(alphabet.count))] })
        return CatalogueItemID(text)!
    }

    public var description: String { rawValue }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let id = CatalogueItemID(text), id.rawValue == text else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "“\(text)” is not a household item identifier"))
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

// MARK: Errors

public enum CatalogueError: Error, Equatable, LocalizedError, Sendable {
    case invalid(String)
    case duplicate(existing: CatalogueItemID, name: String)
    case unknownItem(String)
    case retired(name: String, day: String)
    /// The record changed after the caller read it. Reload and try again.
    case stale(String)
    case full(Int)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .invalid(let reason): return reason
        case .duplicate(_, let name): return "“\(name)” is already in that room and location. Edit the existing item instead."
        case .unknownItem(let text): return "No household item matches “\(text)”."
        case .retired(let name, let day): return "“\(name)” was removed on \(day). Its printed label no longer matches anything."
        case .stale(let reason): return reason
        case .full(let limit): return "The catalogue is full (\(limit) items)."
        case .unsupported(let reason): return reason
        }
    }
}

// MARK: Days

/// Calendar days as `yyyy-MM-dd` strings: no time zone, no instant, so a
/// maintenance date means the same day wherever the Mac wakes up.
public enum CatalogueDay {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private static func date(_ day: String) -> Date? {
        let parts = day.split(separator: "-", omittingEmptySubsequences: false)
        guard day.utf8.count == 10, parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              day.utf8.allSatisfy({ $0 == 45 || (48...57).contains($0) }),
              let y = Int(parts[0]), let m = Int(parts[1]), let d = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: y, month: m, day: d, hour: 12)),
              case let check = calendar.dateComponents([.year, .month, .day], from: date),
              check.year == y, check.month == m, check.day == d, y >= 1900, y <= 2999 else { return nil }
        return date
    }

    public static func isValid(_ day: String) -> Bool { date(day) != nil }

    public static func string(from date: Date, timeZone: TimeZone = .current) -> String {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = timeZone
        let c = local.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    public static func adding(_ days: Int, to day: String) -> String? {
        guard let start = date(day), let end = calendar.date(byAdding: .day, value: days, to: start) else { return nil }
        let c = calendar.dateComponents([.year, .month, .day], from: end)
        let text = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        return isValid(text) ? text : nil
    }

    /// Whole days from `from` to `to`; positive when `to` is later.
    public static func days(from: String, to: String) -> Int? {
        guard let a = date(from), let b = date(to) else { return nil }
        return calendar.dateComponents([.day], from: a, to: b).day
    }
}

// MARK: Item

public struct CatalogueItem: Codable, Equatable, Sendable, Identifiable {
    public static let nameLimit = 60
    public static let roomLimit = 40
    public static let locationLimit = 60
    public static let notesLimit = 1000
    public static let intervalRange = 1...3650
    public static let logLimit = 50

    public enum EventKind: String, Codable, Sendable {
        case created, edited, moved, maintenance, renewal, labelStaged, replacementStaged
    }

    public struct Event: Codable, Equatable, Sendable {
        public var day: String
        public var kind: EventKind
        public var detail: String
    }

    /// What the most recently staged label said. A label is out of date when
    /// the record now says something different; its QR still opens the record.
    public struct LabelSnapshot: Codable, Equatable, Sendable {
        public var name: String
        public var room: String
        public var location: String
        public var day: String
    }

    public var id: CatalogueItemID
    public var name: String
    public var room: String
    public var location: String
    public var notes: String
    /// The next planned maintenance or renewal, `yyyy-MM-dd`. Optional.
    public var nextMaintenance: String?
    /// With an interval, recording maintenance sets the next date for you.
    public var maintenanceEveryDays: Int?
    public var created: String
    /// Increases on every change, including a move.
    public var revision: Int
    public var label: LabelSnapshot?
    public var log: [Event]

    public var labelOutOfDate: Bool {
        guard let label else { return false }
        return label.name != name || label.room != room || label.location != location
    }

    public var place: String { location.isEmpty ? room : "\(room) › \(location)" }

    /// Everything except the identity and the bookkeeping, for import comparison.
    var content: [String] {
        [name, room, location, notes, nextMaintenance ?? "", maintenanceEveryDays.map(String.init) ?? ""]
    }

    mutating func record(_ kind: EventKind, _ detail: String, on day: String) {
        log.append(Event(day: day, kind: kind, detail: detail))
        if log.count > Self.logLimit { log.removeFirst(log.count - Self.logLimit) }
    }
}

/// What a person types into the form. Validation happens when it is applied.
public struct CatalogueDraft: Equatable, Sendable {
    public var name: String
    public var room: String
    public var location: String
    public var notes: String
    public var nextMaintenance: String?
    public var maintenanceEveryDays: Int?

    public init(name: String = "", room: String = "", location: String = "", notes: String = "",
                nextMaintenance: String? = nil, maintenanceEveryDays: Int? = nil) {
        self.name = name
        self.room = room
        self.location = location
        self.notes = notes
        self.nextMaintenance = nextMaintenance
        self.maintenanceEveryDays = maintenanceEveryDays
    }

    public init(_ item: CatalogueItem) {
        self.init(name: item.name, room: item.room, location: item.location, notes: item.notes,
                  nextMaintenance: item.nextMaintenance, maintenanceEveryDays: item.maintenanceEveryDays)
    }
}

public struct RetiredItem: Codable, Equatable, Sendable {
    public var id: CatalogueItemID
    public var name: String
    public var day: String
}

public enum MaintenanceStatus: Equatable, Sendable {
    case none
    case scheduled(inDays: Int)
    case dueSoon(inDays: Int)
    case overdue(byDays: Int)

    public static let dueSoonWindow = 14

    public var needsAttention: Bool {
        switch self {
        case .dueSoon, .overdue: return true
        case .none, .scheduled: return false
        }
    }

    public var summary: String {
        switch self {
        case .none: return "No maintenance date"
        case .scheduled(let days): return "Maintenance in \(days) days"
        case .dueSoon(0): return "Maintenance due today"
        case .dueSoon(1): return "Maintenance due tomorrow"
        case .dueSoon(let days): return "Maintenance due in \(days) days"
        case .overdue(1): return "Maintenance 1 day overdue"
        case .overdue(let days): return "Maintenance \(days) days overdue"
        }
    }
}

// MARK: Plans

/// A maintenance or renewal the person has not confirmed yet. `apply` checks
/// the item is still at the revision the plan was made from.
public struct MaintenancePlan: Equatable, Sendable {
    public var id: CatalogueItemID
    public var name: String
    public var kind: CatalogueItem.EventKind
    public var day: String
    public var next: String?
    public var revision: Int

    public var verb: String { kind == .renewal ? "renewal" : "maintenance" }

    public var summary: String {
        var text = "Record \(verb) of “\(name)” on \(day)."
        if let next { text += " The next one will be planned for \(next)." }
        else { text += " The planned date will be cleared." }
        return text
    }
}

/// A label the person has not confirmed staging yet. It holds the words the
/// label will carry, so a record edited between review and confirmation is
/// noticed instead of staged with different text.
public struct LabelPlan: Equatable, Sendable {
    public var id: CatalogueItemID
    public var name: String
    public var room: String
    public var location: String
    public var revision: Int
    public var replacement: Bool

    public var link: String { CatalogueLabel.link(for: id) }

    public var summary: String {
        let place = location.isEmpty ? room : "\(room) › \(location)"
        if replacement {
            return "Queue a replacement label for “\(name)” (\(place)). It carries the same QR code as the label already on the item."
        }
        return "Queue a label for “\(name)” (\(place))."
    }
}

// MARK: Lookup

public enum CatalogueLookup: Equatable, Sendable {
    case found(CatalogueItem)
    /// A removed item's label: the scan is real but stale.
    case retired(RetiredItem)
    /// Well-formed, but this catalogue has never held it.
    case unknown(CatalogueItemID)
    /// Not a household item code at all.
    case malformed(String)
}

// MARK: Catalogue

public struct HouseholdCatalogue: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    public static let itemLimit = 5000

    public var version: Int
    public var items: [CatalogueItem]
    public var retired: [RetiredItem]

    public init(items: [CatalogueItem] = [], retired: [RetiredItem] = []) {
        version = Self.schemaVersion
        self.items = items
        self.retired = retired
    }

    public func item(_ id: CatalogueItemID) -> CatalogueItem? { items.first { $0.id == id } }

    /// Distinct rooms, spelled as first entered, in alphabetical order.
    public var rooms: [String] {
        var seen: [String: String] = [:]
        for item in items where seen[Self.fold(item.room)] == nil { seen[Self.fold(item.room)] = item.room }
        return seen.values.sorted { Self.fold($0) < Self.fold($1) }
    }

    // MARK: Text

    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func hasControlCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains { $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\r" && $0 != "\t" }
    }

    /// Normalise and check a draft. Returns the cleaned draft or says what is wrong.
    public static func validated(_ draft: CatalogueDraft) throws -> CatalogueDraft {
        if [draft.name, draft.room, draft.location, draft.notes].contains(where: hasControlCharacters) {
            throw CatalogueError.invalid("Text can’t contain control characters.")
        }
        var clean = draft
        clean.name = singleLine(draft.name)
        clean.room = singleLine(draft.room)
        clean.location = singleLine(draft.location)
        clean.notes = draft.notes.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.name.isEmpty else { throw CatalogueError.invalid("Give the item a name.") }
        guard !clean.room.isEmpty else { throw CatalogueError.invalid("Choose a room for “\(clean.name)”.") }
        guard clean.name.count <= CatalogueItem.nameLimit else {
            throw CatalogueError.invalid("The name is limited to \(CatalogueItem.nameLimit) characters.")
        }
        guard clean.room.count <= CatalogueItem.roomLimit else {
            throw CatalogueError.invalid("The room is limited to \(CatalogueItem.roomLimit) characters.")
        }
        guard clean.location.count <= CatalogueItem.locationLimit else {
            throw CatalogueError.invalid("The location is limited to \(CatalogueItem.locationLimit) characters.")
        }
        guard clean.notes.count <= CatalogueItem.notesLimit else {
            throw CatalogueError.invalid("Notes are limited to \(CatalogueItem.notesLimit) characters.")
        }
        if let next = clean.nextMaintenance, !CatalogueDay.isValid(next) {
            throw CatalogueError.invalid("“\(next)” is not a valid maintenance date. Use yyyy-MM-dd.")
        }
        if let interval = clean.maintenanceEveryDays, !CatalogueItem.intervalRange.contains(interval) {
            throw CatalogueError.invalid("Repeat maintenance every \(CatalogueItem.intervalRange.lowerBound) to \(CatalogueItem.intervalRange.upperBound) days.")
        }
        return clean
    }

    private func place(_ draft: CatalogueDraft) -> String {
        [Self.fold(draft.room), Self.fold(draft.location), Self.fold(draft.name)].joined(separator: "\u{1f}")
    }

    private func duplicate(of draft: CatalogueDraft, excluding id: CatalogueItemID? = nil) -> CatalogueItem? {
        let key = place(draft)
        return items.first { $0.id != id && place(CatalogueDraft($0)) == key }
    }

    // MARK: Changes

    /// Add an item. A second item with the same name in the same room and
    /// location is refused: edit the first, or give the new one a different place.
    @discardableResult
    public mutating func add(_ draft: CatalogueDraft, today: String,
                             id: CatalogueItemID? = nil) throws -> CatalogueItem {
        let clean = try Self.validated(draft)
        guard items.count < Self.itemLimit else { throw CatalogueError.full(Self.itemLimit) }
        if let existing = duplicate(of: clean) { throw CatalogueError.duplicate(existing: existing.id, name: existing.name) }
        let used = taken
        var newID = id ?? Self.freshID()
        if id == nil { while used.contains(newID) { newID = Self.freshID() } }
        guard !used.contains(newID) else { throw CatalogueError.invalid("Identifier \(newID) is already in use.") }
        var item = CatalogueItem(id: newID, name: clean.name, room: clean.room, location: clean.location, notes: clean.notes,
                                 nextMaintenance: clean.nextMaintenance, maintenanceEveryDays: clean.maintenanceEveryDays,
                                 created: today, revision: 1, label: nil, log: [])
        item.record(.created, item.place, on: today)
        items.append(item)
        return item
    }

    var taken: Set<CatalogueItemID> { Set(items.map(\.id)).union(retired.map(\.id)) }

    static func freshID() -> CatalogueItemID {
        var generator = SystemRandomNumberGenerator()
        return CatalogueItemID.random(using: &generator)
    }

    /// Edit or move an item. `expectedRevision` is the revision the form was
    /// opened from; an item changed since then is refused rather than overwritten.
    /// The identifier never changes, so a label printed earlier still finds the item.
    @discardableResult
    public mutating func update(_ id: CatalogueItemID, to draft: CatalogueDraft, expectedRevision: Int,
                                today: String) throws -> CatalogueItem {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw CatalogueError.unknownItem(id.rawValue) }
        guard items[index].revision == expectedRevision else {
            throw CatalogueError.stale("“\(items[index].name)” changed after you opened it. Reopen it to see the latest details.")
        }
        let clean = try Self.validated(draft)
        if let existing = duplicate(of: clean, excluding: id) {
            throw CatalogueError.duplicate(existing: existing.id, name: existing.name)
        }
        var item = items[index]
        let before = item
        item.name = clean.name
        item.room = clean.room
        item.location = clean.location
        item.notes = clean.notes
        item.nextMaintenance = clean.nextMaintenance
        item.maintenanceEveryDays = clean.maintenanceEveryDays
        guard item != before else { return before }
        item.revision += 1
        if before.room != item.room || before.location != item.location {
            item.record(.moved, "\(before.place) → \(item.place)", on: today)
        } else {
            item.record(.edited, "Details changed", on: today)
        }
        items[index] = item
        return item
    }

    /// Remove an item. Its identifier is kept as a tombstone, so scanning an old
    /// label says the item was removed instead of "unknown".
    public mutating func remove(_ id: CatalogueItemID, expectedRevision: Int, today: String) throws {
        guard let index = items.firstIndex(where: { $0.id == id }) else { throw CatalogueError.unknownItem(id.rawValue) }
        guard items[index].revision == expectedRevision else {
            throw CatalogueError.stale("“\(items[index].name)” changed after you opened it. Reopen it before removing it.")
        }
        retired.append(RetiredItem(id: id, name: items[index].name, day: today))
        items.remove(at: index)
    }

    // MARK: Lookup

    /// Resolve a scanned link, a pasted link or a bare identifier. Nothing is created or changed.
    public func lookup(_ text: String) -> CatalogueLookup {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate: String
        if trimmed.lowercased().hasPrefix("\(AppLink.scheme):") {
            guard let url = URL(string: trimmed), case .item(let raw)? = AppLink(url) else { return .malformed(String(trimmed.prefix(80))) }
            candidate = raw
        } else {
            candidate = trimmed
        }
        guard let id = CatalogueItemID(candidate) else { return .malformed(String(trimmed.prefix(80))) }
        if let item = item(id) { return .found(item) }
        if let gone = retired.first(where: { $0.id == id }) { return .retired(gone) }
        return .unknown(id)
    }

    // MARK: Search

    /// Every word must appear somewhere in the name, room, location, notes or
    /// identifier, ignoring case and accents. Name matches rank first.
    public func search(_ query: String = "", room: String? = nil, limit: Int? = nil) -> [CatalogueItem] {
        let words = Self.fold(query).split(separator: " ").map(String.init)
        let roomKey = room.map(Self.fold).flatMap { $0.isEmpty ? nil : $0 }
        var ranked: [(item: CatalogueItem, score: Int)] = []
        for item in items {
            if let roomKey, Self.fold(item.room) != roomKey { continue }
            let name = Self.fold(item.name), room = Self.fold(item.room), location = Self.fold(item.location)
            let notes = Self.fold(item.notes), id = item.id.rawValue
            var score = 0
            var matched = true
            for word in words {
                if name.hasPrefix(word) || name.contains(" \(word)") { score += 8 }
                else if name.contains(word) { score += 6 }
                else if location.contains(word) { score += 4 }
                else if room.contains(word) { score += 3 }
                else if id == word { score += 8 }
                else if notes.contains(word) { score += 1 }
                else { matched = false; break }
            }
            if matched { ranked.append((item, score)) }
        }
        ranked.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            let ka = [Self.fold(a.item.room), Self.fold(a.item.location), Self.fold(a.item.name)]
            let kb = [Self.fold(b.item.room), Self.fold(b.item.location), Self.fold(b.item.name)]
            return ka.lexicographicallyPrecedes(kb)
        }
        let found = ranked.map(\.item)
        return limit.map { Array(found.prefix(max(0, $0))) } ?? found
    }

    // MARK: Maintenance

    public func status(of item: CatalogueItem, today: String) -> MaintenanceStatus {
        guard let next = item.nextMaintenance, let days = CatalogueDay.days(from: today, to: next) else { return .none }
        if days < 0 { return .overdue(byDays: -days) }
        return days <= MaintenanceStatus.dueSoonWindow ? .dueSoon(inDays: days) : .scheduled(inDays: days)
    }

    /// Items needing attention, most overdue first.
    public func needingAttention(today: String) -> [CatalogueItem] {
        items.compactMap { item -> (CatalogueItem, Int)? in
            let status = status(of: item, today: today)
            guard status.needsAttention, let next = item.nextMaintenance,
                  let days = CatalogueDay.days(from: today, to: next) else { return nil }
            return (item, days)
        }.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0.name < $1.0.name }.map(\.0)
    }

    /// Describe a maintenance or renewal without recording it. The day cannot be in the future.
    public func planMaintenance(_ id: CatalogueItemID, kind: CatalogueItem.EventKind, on day: String,
                                today: String) throws -> MaintenancePlan {
        guard kind == .maintenance || kind == .renewal else { throw CatalogueError.invalid("Choose maintenance or renewal.") }
        guard let item = item(id) else { throw CatalogueError.unknownItem(id.rawValue) }
        guard CatalogueDay.isValid(day) else { throw CatalogueError.invalid("“\(day)” is not a valid date. Use yyyy-MM-dd.") }
        guard let ago = CatalogueDay.days(from: day, to: today), ago >= 0 else {
            throw CatalogueError.invalid("You can’t record \(kind == .renewal ? "a renewal" : "maintenance") for a future day.")
        }
        let next = item.maintenanceEveryDays.flatMap { CatalogueDay.adding($0, to: day) }
        return MaintenancePlan(id: id, name: item.name, kind: kind, day: day, next: next, revision: item.revision)
    }

    /// Record a confirmed plan. Refused when the item changed since the plan was made.
    @discardableResult
    public mutating func apply(_ plan: MaintenancePlan, today: String) throws -> CatalogueItem {
        guard let index = items.firstIndex(where: { $0.id == plan.id }) else { throw CatalogueError.unknownItem(plan.id.rawValue) }
        guard items[index].revision == plan.revision else {
            throw CatalogueError.stale("“\(items[index].name)” changed after you reviewed this. Review it again.")
        }
        var item = items[index]
        item.nextMaintenance = plan.next
        item.revision += 1
        item.record(plan.kind, plan.next.map { "Next planned \($0)" } ?? "Planned date cleared", on: plan.day)
        items[index] = item
        return item
    }

    // MARK: Labels

    /// A first label when none has been staged for the item, a replacement afterwards.
    public func planLabel(_ id: CatalogueItemID) throws -> LabelPlan {
        guard let item = item(id) else { throw CatalogueError.unknownItem(id.rawValue) }
        return LabelPlan(id: id, name: item.name, room: item.room, location: item.location,
                         revision: item.revision, replacement: item.label != nil)
    }

    /// Note that the plan's label was staged. Refused when the item changed
    /// after the plan, so the record never claims words the label does not carry.
    @discardableResult
    public mutating func recordStaged(_ plan: LabelPlan, today: String) throws -> CatalogueItem {
        guard let index = items.firstIndex(where: { $0.id == plan.id }) else { throw CatalogueError.unknownItem(plan.id.rawValue) }
        guard items[index].revision == plan.revision else {
            throw CatalogueError.stale("“\(items[index].name)” changed after you reviewed this label. Review it again.")
        }
        var item = items[index]
        item.label = .init(name: plan.name, room: plan.room, location: plan.location, day: today)
        item.revision += 1
        item.record(plan.replacement ? .replacementStaged : .labelStaged, "Same QR code", on: today)
        items[index] = item
        return item
    }
}

// MARK: Label artwork

public enum CatalogueLabel {
    /// The QR payload. It holds only the identifier, so it never changes when the item moves.
    public static func link(for id: CatalogueItemID) -> String { AppLink.item(id.rawValue).url.absoluteString }

    /// The label: name and place beside a QR for the item's link. Built from
    /// the plan, so the artwork is exactly what the person confirmed.
    public static func template(for plan: LabelPlan) -> Template {
        var lines = [plan.name, plan.room]
        if !plan.location.isEmpty { lines.append(plan.location) }
        var template = QuickLabel.template(lines.joined(separator: "\n"), minMM: 30, maxMM: 90, qr: plan.link)
        template.name = plan.name
        template.summary = "Household catalogue label"
        return template
    }
}
