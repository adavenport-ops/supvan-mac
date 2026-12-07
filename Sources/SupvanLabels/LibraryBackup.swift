// Portable library backup: one versioned JSON file holding the personal templates
// (with their tags, menu-bar pins and embedded image layers) and the pixel stamps.
// It carries no file paths, queue, history, printer or settings data. Reading is
// bounded and fully validated before anything touches a library; restoring is in
// LibraryRestore.swift. Pure Foundation, Linux-testable.

import Foundation
import SupvanCore

public struct LibraryBackup: Codable, Equatable, Sendable {
    public static let formatID = "supvan-library-backup"
    public static let currentVersion = 1

    /// Largest file the app will read or write. A full 2,000-template library of
    /// typical labels is a few megabytes.
    public static let maximumBytes = 32 * 1024 * 1024
    public static let maximumTemplates = 2_000
    public static let maximumStamps = StampLibrary.maximumStamps
    public static let maximumElementsPerTemplate = 5_000
    public static let maximumNameLength = 200
    public static let maximumTagsPerTemplate = 24
    public static let maximumTagLength = 50

    public struct Counts: Codable, Equatable, Sendable {
        public var templates: Int
        public var stamps: Int

        public init(templates: Int, stamps: Int) {
            self.templates = templates; self.stamps = stamps
        }
    }

    /// One personal template. `slug` is its `my:<slug>` id inside the library, never a path.
    public struct TemplateEntry: Codable, Equatable, Sendable {
        public var slug: String
        public var template: Template
        public var tags: [String]
        public var pinned: Bool
        public var updatedAt: Date

        public init(slug: String, template: Template, tags: [String], pinned: Bool, updatedAt: Date) {
            self.slug = slug; self.template = template; self.tags = tags; self.pinned = pinned; self.updatedAt = updatedAt
        }
    }

    public var format: String
    public var version: Int
    public var exportedAt: Date
    public var counts: Counts
    public var templates: [TemplateEntry]
    public var stamps: [PersonalStamp]

    // MARK: Export

    /// Build a backup from what is in the libraries. Order is by id, so the same libraries give the same file.
    /// `includeSavedValues: false` leaves out the values typed into the designer and kept for later jobs;
    /// the template's own example values (`sample`) always stay.
    public static func make(templates: [PersonalTemplate], stamps: StampLibrary,
                            includeSavedValues: Bool = true, now: Date = Date()) throws -> LibraryBackup {
        let entries = templates.sorted { $0.slug < $1.slug }.map { item -> TemplateEntry in
            var template = item.template
            if !includeSavedValues { template.savedValues = nil }
            return TemplateEntry(slug: item.slug, template: template, tags: item.tags, pinned: item.pinned, updatedAt: item.updatedAt)
        }
        let sortedStamps = stamps.stamps.sorted { $0.slug < $1.slug }
        let backup = LibraryBackup(format: formatID, version: currentVersion, exportedAt: now,
                                   counts: Counts(templates: entries.count, stamps: sortedStamps.count),
                                   templates: entries, stamps: sortedStamps)
        try backup.validate()
        let size = try backup.encoded().count
        guard size <= maximumBytes else {
            throw LabelError.template("The library is too large to back up in one file (\(size / 1_048_576) MB; the limit is \(maximumBytes / 1_048_576) MB).")
        }
        return backup
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    // MARK: Import

    /// Read a backup from disk without trusting it: a regular file, no larger than `maximumBytes`,
    /// read in a bounded way, then decoded and validated.
    public static func read(from url: URL) throws -> LibraryBackup {
        let target = url.resolvingSymlinksInPath()
        let values = try? target.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else { throw LabelError.template("That is not a backup file.") }
        if let size = values?.fileSize, size > maximumBytes { throw tooLarge() }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: target) }
        catch { throw LabelError.template("The backup file could not be opened.") }
        defer { try? handle.close() }
        let data: Data
        do { data = try handle.read(upToCount: maximumBytes + 1) ?? Data() }
        catch { throw LabelError.template("The backup file could not be read.") }
        return try decode(data)
    }

    public static func decode(_ data: Data) throws -> LibraryBackup {
        guard data.count <= maximumBytes else { throw tooLarge() }
        struct Header: Decodable { var format: String?; var version: Int? }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let header = try? decoder.decode(Header.self, from: data), header.format == formatID else {
            throw LabelError.template("This is not a Supvan Print library backup.")
        }
        guard let version = header.version, version >= 1 else {
            throw LabelError.template("The backup has no valid version.")
        }
        guard version <= currentVersion else {
            throw LabelError.template("This backup was made by a newer version of Supvan Print (backup format \(version)). Update the app to restore it.")
        }
        let backup: LibraryBackup
        do { backup = try decoder.decode(LibraryBackup.self, from: data) }
        catch { throw LabelError.template("The backup is damaged or incomplete (\(describe(error))).") }
        try backup.validate()
        return backup
    }

    private static func tooLarge() -> LabelError {
        LabelError.template("The backup file is larger than the \(maximumBytes / 1_048_576) MB limit.")
    }

    private static func describe(_ error: Error) -> String {
        guard let decoding = error as? DecodingError else { return "unreadable" }
        switch decoding {
        case .keyNotFound(let key, _): return "missing “\(key.stringValue)”"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? "unreadable" : "problem at \(path)"
        @unknown default: return "unreadable"
        }
    }

    // MARK: Validation

    /// Check structure and limits. Throws on the first problem, naming the item. A backup that fails is never partly used.
    public func validate() throws {
        guard format == Self.formatID else { throw LabelError.template("This is not a Supvan Print library backup.") }
        guard version == Self.currentVersion else { throw LabelError.template("Unsupported backup format \(version).") }
        guard templates.count <= Self.maximumTemplates else {
            throw LabelError.template("The backup has more than \(Self.maximumTemplates) templates.")
        }
        guard stamps.count <= Self.maximumStamps else {
            throw LabelError.template("The backup has more than \(Self.maximumStamps) stamps.")
        }
        guard counts.templates == templates.count, counts.stamps == stamps.count else {
            throw LabelError.template("The backup's item counts do not match its contents; the file may be truncated or edited.")
        }

        var seenTemplates = Set<String>()
        for entry in templates {
            let slug = try Self.strictSlug(entry.slug, what: "template")
            guard seenTemplates.insert(slug).inserted else { throw LabelError.template("The backup lists template “\(slug)” twice.") }
            let name = entry.template.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= Self.maximumNameLength else {
                throw LabelError.template("Template “\(slug)” needs a name of 1 to \(Self.maximumNameLength) characters.")
            }
            guard entry.template.elements.count <= Self.maximumElementsPerTemplate else {
                throw LabelError.template("Template “\(name)” has more than \(Self.maximumElementsPerTemplate) layers.")
            }
            guard entry.tags.count <= Self.maximumTagsPerTemplate,
                  entry.tags.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= Self.maximumTagLength }) else {
                throw LabelError.template("Template “\(name)” has invalid tags.")
            }
            do { _ = try Template.decode(try entry.template.encoded()) }
            catch { throw LabelError.template("Template “\(name)” is not valid: \(error)") }
        }

        var seenStamps = Set<String>()
        for stamp in stamps {
            let slug = try Self.strictSlug(stamp.slug, what: "stamp")
            guard seenStamps.insert(slug).inserted else { throw LabelError.template("The backup lists stamp “\(slug)” twice.") }
            let name = stamp.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= StampLibrary.maximumNameLength else {
                throw LabelError.template("Stamp “\(slug)” needs a name of 1 to \(StampLibrary.maximumNameLength) characters.")
            }
            guard let dots = stamp.bitmap.bitmap,
                  StampEditor.sideRange.contains(dots.width), StampEditor.sideRange.contains(dots.height),
                  dots.data.contains(where: { $0 != 0 }) else {
                throw LabelError.template("Stamp “\(name)” has invalid or blank dots.")
            }
        }
    }

    /// An id must already be in canonical form: no whitespace, capitals, separators or traversal.
    private static func strictSlug(_ raw: String, what: String) throws -> String {
        guard let slug = try? PersonalTemplateLibrary.validateSlug(raw), slug == raw else {
            throw LabelError.template("The backup has a \(what) with an invalid id.")
        }
        return slug
    }
}
