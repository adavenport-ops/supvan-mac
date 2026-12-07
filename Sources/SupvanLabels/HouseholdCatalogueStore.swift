// Saving, exporting and importing the household catalogue. Everything stays on
// this Mac: one JSON file beside the queue, and export files the person
// chooses. Nothing is uploaded and nothing is merged silently.
//
// The store never replaces a file it could not read. A damaged or newer-format
// catalogue makes every change fail with the reason, and the file is left as it
// is for the person to look at. Pure Foundation, tested on Linux.

import Foundation

public struct HouseholdCatalogueStore: Sendable {
    public static let fileName = "household-catalogue.json"

    public let directory: URL
    public var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: HouseholdCatalogueStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return HouseholdCatalogueStore(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    /// A missing file is an empty catalogue. Anything unreadable throws.
    public func load() throws -> HouseholdCatalogue {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return HouseholdCatalogue()
        }
        return try Self.decode(data, what: "The household catalogue file")
    }

    static func decode(_ data: Data, what: String) throws -> HouseholdCatalogue {
        let book: HouseholdCatalogue
        do { book = try JSONDecoder().decode(HouseholdCatalogue.self, from: data) }
        catch { throw CatalogueError.unsupported("\(what) could not be read, so it was left untouched. \(Self.reason(error))") }
        guard book.version == HouseholdCatalogue.schemaVersion else {
            throw CatalogueError.unsupported("\(what) is version \(book.version); this app understands version \(HouseholdCatalogue.schemaVersion). It was left untouched.")
        }
        guard Set(book.items.map(\.id)).count == book.items.count else {
            throw CatalogueError.unsupported("\(what) lists the same identifier twice, so it was left untouched.")
        }
        return book
    }

    private static func reason(_ error: Error) -> String {
        if case DecodingError.dataCorrupted(let context) = error { return context.debugDescription }
        return "It isn’t valid catalogue JSON."
    }

    /// Read the latest file, apply `change`, write atomically. The change runs on
    /// what is on disk now, so two processes cannot overwrite each other's items.
    @discardableResult
    public func update<T>(_ change: (inout HouseholdCatalogue) throws -> T) throws -> (book: HouseholdCatalogue, result: T) {
        try withStorageLock(directory.appendingPathComponent("household-catalogue.lock")) {
            var book = try load()
            let result = try change(&book)
            try Self.encoder.encode(book).write(to: file, options: .atomic)
            return (book, result)
        }
    }

    static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }
}

// MARK: Export and import

public enum CatalogueExchange {
    public static let format = "supvan-household-catalogue"
    public static let maximumBytes = 4 * 1024 * 1024

    struct ExportFile: Encodable {
        var format: String
        var version: Int
        var exported: String
        var items: [CatalogueItem]
        var retired: [RetiredItem]
    }

    /// One bad item must not sink the file: it is reported and the rest are read.
    struct Lossy<Element: Decodable>: Decodable {
        var value: Element?
        var problem: String?

        init(from decoder: Decoder) throws {
            do { value = try Element(from: decoder) }
            catch {
                value = nil
                if case DecodingError.dataCorrupted(let context) = error { problem = context.debugDescription }
                else { problem = "Some details are missing or the wrong type." }
            }
        }
    }

    struct ImportFile: Decodable {
        var format: String
        var version: Int
        var items: [Lossy<CatalogueItem>]
        var retired: [Lossy<RetiredItem>]?
    }

    /// The whole catalogue as a self-describing file.
    public static func export(_ book: HouseholdCatalogue, now: Date = Date()) throws -> Data {
        let formatter = ISO8601DateFormatter()
        let envelope = ExportFile(format: format, version: HouseholdCatalogue.schemaVersion, exported: formatter.string(from: now),
                                items: book.items, retired: book.retired)
        return try HouseholdCatalogueStore.encoder.encode(envelope)
    }

    public struct Report: Equatable, Sendable {
        public struct Skipped: Equatable, Sendable {
            public var name: String
            public var reason: String
        }

        public var added: [String] = []
        public var unchanged = 0
        public var skipped: [Skipped] = []

        public var summary: String {
            var parts = ["\(added.count) to add"]
            if unchanged > 0 { parts.append("\(unchanged) already here") }
            if !skipped.isEmpty { parts.append("\(skipped.count) skipped") }
            return parts.joined(separator: ", ")
        }
    }

    /// What importing would do. Nothing changes until `apply`.
    public struct Plan: Equatable, Sendable {
        public let report: Report
        let additions: [CatalogueItem]
        let tombstones: [RetiredItem]

        /// Adds the planned items to `book`. Re-checks identifiers and places
        /// against `book`, which may have changed since the file was read.
        public func apply(to book: inout HouseholdCatalogue) -> Report {
            var report = Report(unchanged: self.report.unchanged, skipped: self.report.skipped)
            for item in additions {
                do {
                    try CatalogueExchange.insert(item, into: &book)
                    report.added.append(item.name)
                } catch {
                    report.skipped.append(.init(name: item.name, reason: error.localizedDescription))
                }
            }
            let live = Set(book.items.map(\.id)), known = Set(book.retired.map(\.id))
            for gone in tombstones where !live.contains(gone.id) && !known.contains(gone.id) { book.retired.append(gone) }
            return report
        }
    }

    /// Read an export file and work out what it would add to `book`. A file that
    /// is too large, damaged, not ours or from a newer version is refused whole.
    /// Items that are invalid, repeated, already present with different content,
    /// removed here earlier, or in the same place as an existing item are skipped
    /// and listed. Nothing in `book` is ever overwritten.
    public static func plan(_ data: Data, into book: HouseholdCatalogue) throws -> Plan {
        guard data.count <= maximumBytes else {
            throw CatalogueError.unsupported("That file is larger than \(maximumBytes / 1024 / 1024) MB, which is more than a catalogue export.")
        }
        let envelope: ImportFile
        do { envelope = try JSONDecoder().decode(ImportFile.self, from: data) }
        catch { throw CatalogueError.unsupported("That file isn’t a household catalogue export.") }
        guard envelope.format == format else { throw CatalogueError.unsupported("That file isn’t a household catalogue export.") }
        guard envelope.version == HouseholdCatalogue.schemaVersion else {
            throw CatalogueError.unsupported(envelope.version > HouseholdCatalogue.schemaVersion
                ? "That export is from a newer version of Supvan Print (format \(envelope.version)). Update the app to read it."
                : "That export uses an unsupported format version (\(envelope.version)).")
        }
        guard envelope.items.count <= HouseholdCatalogue.itemLimit else {
            throw CatalogueError.unsupported("That file holds more than \(HouseholdCatalogue.itemLimit) items.")
        }

        var report = Report()
        var working = book
        var seen = Set<CatalogueItemID>()
        var additions: [CatalogueItem] = []
        for (position, entry) in envelope.items.enumerated() {
            guard let incoming = entry.value else {
                report.skipped.append(.init(name: "Item \(position + 1)", reason: entry.problem ?? "Invalid item."))
                continue
            }
            let label = incoming.name.isEmpty ? incoming.id.rawValue : incoming.name
            guard seen.insert(incoming.id).inserted else {
                report.skipped.append(.init(name: label, reason: "The file lists identifier \(incoming.id) more than once."))
                continue
            }
            if let local = book.item(incoming.id) {
                if local.content == incoming.content { report.unchanged += 1 }
                else { report.skipped.append(.init(name: label, reason: "Already here as “\(local.name)” with different details. The existing record was kept.")) }
                continue
            }
            do {
                let clean = try CatalogueExchange.sanitised(incoming)
                try insert(clean, into: &working)
                additions.append(clean)
                report.added.append(clean.name)
            } catch {
                report.skipped.append(.init(name: label, reason: error.localizedDescription))
            }
        }
        let tombstones = (envelope.retired ?? []).compactMap(\.value).filter { gone in
            !working.items.contains { $0.id == gone.id } && CatalogueDay.isValid(gone.day)
        }.map { RetiredItem(id: $0.id, name: String($0.name.prefix(CatalogueItem.nameLimit)), day: $0.day) }
        return Plan(report: report, additions: additions, tombstones: tombstones)
    }

    /// Revalidate every field of an incoming item. The log and label notes come
    /// along, but bookkeeping is reset: the revision restarts at 1 on this Mac.
    static func sanitised(_ incoming: CatalogueItem) throws -> CatalogueItem {
        let clean = try HouseholdCatalogue.validated(CatalogueDraft(incoming))
        guard CatalogueDay.isValid(incoming.created) else { throw CatalogueError.invalid("The created date is not valid.") }
        guard incoming.log.allSatisfy({ CatalogueDay.isValid($0.day) && $0.detail.count <= 200 }),
              incoming.label.map({ CatalogueDay.isValid($0.day) && $0.name.count <= CatalogueItem.nameLimit
                  && $0.room.count <= CatalogueItem.roomLimit && $0.location.count <= CatalogueItem.locationLimit }) ?? true else {
            throw CatalogueError.invalid("The activity record is not valid.")
        }
        var item = incoming
        item.name = clean.name
        item.room = clean.room
        item.location = clean.location
        item.notes = clean.notes
        item.revision = 1
        item.log = Array(incoming.log.suffix(CatalogueItem.logLimit))
        return item
    }

    /// Add an item with its own identifier, refusing identifier and place clashes.
    static func insert(_ item: CatalogueItem, into book: inout HouseholdCatalogue) throws {
        guard !book.items.contains(where: { $0.id == item.id }) else {
            throw CatalogueError.invalid("Identifier \(item.id) is already in use.")
        }
        if let gone = book.retired.first(where: { $0.id == item.id }) {
            throw CatalogueError.retired(name: gone.name, day: gone.day)
        }
        guard book.items.count < HouseholdCatalogue.itemLimit else { throw CatalogueError.full(HouseholdCatalogue.itemLimit) }
        let key = CatalogueDraft(item)
        if let existing = book.items.first(where: {
            HouseholdCatalogue.fold($0.room) == HouseholdCatalogue.fold(key.room)
                && HouseholdCatalogue.fold($0.location) == HouseholdCatalogue.fold(key.location)
                && HouseholdCatalogue.fold($0.name) == HouseholdCatalogue.fold(key.name)
        }) {
            throw CatalogueError.duplicate(existing: existing.id, name: existing.name)
        }
        book.items.append(item)
    }
}
