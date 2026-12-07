// Managed personal template library ("My Templates"): searchable local templates
// with household tags, menu-bar pins, safe rename, atomic saves and local MCP
// discovery under the `my:<slug>` namespace. Pure Foundation, Linux-testable.

import Foundation
import SupvanCore

/// A user-saved template stored in the managed local library directory.
public struct PersonalTemplate: Equatable, Sendable, Identifiable {
    public static let namespacePrefix = "my:"

    public let slug: String
    public var id: String { Self.namespacePrefix + slug }
    public let template: Template
    public let tags: [String]
    public let pinned: Bool
    public let updatedAt: Date
    public let fileURL: URL

    public init(slug: String, template: Template, tags: [String], pinned: Bool, updatedAt: Date, fileURL: URL) {
        self.slug = slug
        self.template = template
        self.tags = tags
        self.pinned = pinned
        self.updatedAt = updatedAt
        self.fileURL = fileURL
    }
}

/// Unified discovery item for both bundled starters and local personal templates.
public struct TemplateCatalogEntry: Equatable, Sendable, Identifiable {
    public enum Source: String, Codable, Sendable, CaseIterable {
        case starter
        case personal
    }

    public let id: String
    public let source: Source
    public let slug: String
    public let template: Template
    public let tags: [String]
    public let pinned: Bool
    public let updatedAt: Date?

    public var name: String { template.name }
    public var summary: String { template.summary ?? "" }
    public var lengthMM: Int { template.lengthMM }
    public var tape: String { template.tape ?? "continuous" }
    public var fields: [String] { template.fields }
    public var sample: [String: String] { template.sample ?? [:] }
}

/// Local storage for personal templates with atomic writes, strict slug containment
/// and advisory file locking. Never exposes arbitrary filesystem paths.
public struct PersonalTemplateLibrary: Sendable {
    public static let suggestedTags = ["Kitchen", "Cables", "Kids", "Workshop"]
    private static let indexFileName = "library-index.json"
    private static let lockFileName = ".library.lock"
    private static let maximumSlugLength = 80

    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public static var applicationDefault: PersonalTemplateLibrary {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true)
        return PersonalTemplateLibrary(
            directory: base
                .appendingPathComponent("SupvanMac", isDirectory: true)
                .appendingPathComponent("Templates", isDirectory: true)
        )
    }

    // MARK: Slugs & Tags

    /// Derive a filesystem-safe lowercase slug from a template display name.
    public static func slug(for name: String) -> String {
        let lowered = name.lowercased()
        var out = ""
        var previousHyphen = false
        for scalar in lowered.unicodeScalars {
            let isASCIIAlnum = (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57)
            if isASCIIAlnum {
                out.unicodeScalars.append(scalar)
                previousHyphen = false
            } else if !out.isEmpty && !previousHyphen {
                out.append("-")
                previousHyphen = true
            }
            if out.count >= 64 { break }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out.isEmpty ? "template" : out
    }

    /// Strictly validate a personal template slug (no separators, traversal or dotfiles).
    public static func validateSlug(_ raw: String) throws -> String {
        let slug = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !slug.isEmpty, slug.count <= maximumSlugLength else {
            throw LabelError.template("Template id must be 1 to \(maximumSlugLength) lowercase letters, digits or hyphens.")
        }
        guard !slug.hasPrefix("-"), !slug.hasSuffix("-") else {
            throw LabelError.template("Template id “\(raw)” cannot start or end with a hyphen.")
        }
        let valid = slug.unicodeScalars.allSatisfy { s in
            (s.value >= 97 && s.value <= 122) || (s.value >= 48 && s.value <= 57) || s.value == 45
        }
        guard valid else {
            throw LabelError.template("Invalid personal template id “\(raw)”. Use lowercase letters, digits and hyphens only.")
        }
        return slug
    }

    /// Extract and validate the slug from a `my:<slug>` reference; returns nil for non-personal refs.
    public static func personalSlug(from reference: String) throws -> String? {
        let trimmed = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.lowercased().hasPrefix(PersonalTemplate.namespacePrefix) else { return nil }
        let suffix = String(trimmed.dropFirst(PersonalTemplate.namespacePrefix.count))
        return try validateSlug(suffix)
    }

    public static func normalizeTags(_ raw: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()
        let canonical = Dictionary(uniqueKeysWithValues: suggestedTags.map { ($0.lowercased(), $0) })
        for item in raw {
            for part in item.split(separator: ",") {
                let cleaned = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                let key = cleaned.lowercased()
                guard seen.insert(key).inserted else { continue }
                result.append(canonical[key] ?? cleaned)
            }
        }
        return result
    }

    // MARK: Index

    private struct IndexEntry: Codable, Equatable, Sendable {
        var tags: [String]
        var pinned: Bool
        var updatedAt: Date
    }

    private struct LibraryIndex: Codable, Equatable, Sendable {
        var version = 1
        var entries: [String: IndexEntry] = [:]
    }

    private var indexURL: URL { directory.appendingPathComponent(Self.indexFileName) }
    private var lockURL: URL { directory.appendingPathComponent(Self.lockFileName) }

    private func readIndex() -> LibraryIndex {
        guard let data = try? Data(contentsOf: indexURL) else { return LibraryIndex() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(LibraryIndex.self, from: data)) ?? LibraryIndex()
    }

    private func writeIndex(_ index: LibraryIndex) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(index).write(to: indexURL, options: .atomic)
    }

    private func safeFileURL(for rawSlug: String) throws -> (slug: String, url: URL) {
        let slug = try Self.validateSlug(rawSlug)
        let candidate = directory.appendingPathComponent("\(slug).json")
        guard candidate.deletingLastPathComponent().standardizedFileURL == directory.standardizedFileURL else {
            throw LabelError.template("Invalid personal template path for “\(slug)”.")
        }
        if FileManager.default.fileExists(atPath: candidate.path) {
            let attrs = try FileManager.default.attributesOfItem(atPath: candidate.path)
            if (attrs[.type] as? FileAttributeType) == .typeSymbolicLink {
                throw LabelError.template("Personal template “my:\(slug)” cannot be a symbolic link.")
            }
            let resolvedParent = candidate.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL
            let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL
            guard resolvedParent == resolvedRoot else {
                throw LabelError.template("Personal template “my:\(slug)” points outside the template library.")
            }
        }
        return (slug, candidate)
    }

    private func fileModificationDate(_ url: URL) -> Date {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date) ?? Date.distantPast
    }

    // MARK: Queries

    /// List personal templates matching optional search text, tag and pin filters.
    public func list(query: String = "", tag: String? = nil, pinnedOnly: Bool = false) -> [PersonalTemplate] {
        guard FileManager.default.fileExists(atPath: directory.path),
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
            return []
        }
        let index = readIndex()
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL
        var items: [PersonalTemplate] = []
        for url in files {
            guard url.pathExtension.lowercased() == "json",
                  url.lastPathComponent != Self.indexFileName,
                  !url.lastPathComponent.hasPrefix(".") else { continue }
            let resourceValues = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            if resourceValues?.isSymbolicLink == true { continue }
            guard url.resolvingSymlinksInPath().deletingLastPathComponent().standardizedFileURL == resolvedRoot else { continue }
            let rawSlug = url.deletingPathExtension().lastPathComponent
            guard let slug = try? Self.validateSlug(rawSlug),
                  let data = try? Data(contentsOf: url),
                  let template = try? Template.decode(data) else { continue }
            let meta = index.entries[slug]
            let item = PersonalTemplate(
                slug: slug,
                template: template,
                tags: Self.normalizeTags(meta?.tags ?? []),
                pinned: meta?.pinned ?? false,
                updatedAt: meta?.updatedAt ?? fileModificationDate(url),
                fileURL: url
            )
            items.append(item)
        }
        let filtered = items.filter { item in
            if pinnedOnly && !item.pinned { return false }
            if let tag = tag?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
                let target = tag.lowercased()
                if !item.tags.contains(where: { $0.lowercased() == target }) { return false }
            }
            return Self.matches(query: query, fields: [
                item.slug,
                item.id,
                item.template.name,
                item.template.summary ?? "",
                item.template.tape ?? "continuous",
            ] + item.tags + item.template.fields)
        }
        return filtered.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned && !b.pinned }
            let order = a.template.name.localizedCaseInsensitiveCompare(b.template.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.slug < b.slug
        }
    }

    public func pinnedTemplates() -> [PersonalTemplate] {
        list(pinnedOnly: true)
    }

    public func allTags() -> [String] {
        Self.normalizeTags(Self.suggestedTags + list().flatMap(\.tags))
    }

    /// Load one personal template by validated slug (without `my:` prefix).
    public func load(slug rawSlug: String) throws -> PersonalTemplate {
        let (slug, url) = try safeFileURL(for: rawSlug)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LabelError.template("No personal template named “my:\(slug)”.")
        }
        let template = try Template.decode(try Data(contentsOf: url))
        let meta = readIndex().entries[slug]
        return PersonalTemplate(
            slug: slug,
            template: template,
            tags: Self.normalizeTags(meta?.tags ?? []),
            pinned: meta?.pinned ?? false,
            updatedAt: meta?.updatedAt ?? fileModificationDate(url),
            fileURL: url
        )
    }

    /// Resolve a `my:<slug>` reference; returns nil if `reference` is not in the personal namespace.
    public func resolve(_ reference: String) throws -> PersonalTemplate? {
        guard let slug = try Self.personalSlug(from: reference) else { return nil }
        return try load(slug: slug)
    }

    /// Find the personal template slug corresponding to a local file URL inside this library, if any.
    public func slug(forFileURL url: URL) -> String? {
        let resolvedRoot = directory.resolvingSymlinksInPath().standardizedFileURL
        let resolvedFile = url.resolvingSymlinksInPath().standardizedFileURL
        guard resolvedFile.deletingLastPathComponent() == resolvedRoot,
              resolvedFile.pathExtension.lowercased() == "json",
              resolvedFile.lastPathComponent != Self.indexFileName else { return nil }
        return try? Self.validateSlug(resolvedFile.deletingPathExtension().lastPathComponent)
    }

    /// Search both bundled starters and local personal templates.
    public func catalog(query: String = "", tag: String? = nil, source: TemplateCatalogEntry.Source? = nil, pinnedOnly: Bool = false) -> [TemplateCatalogEntry] {
        var entries: [TemplateCatalogEntry] = []
        if source == nil || source == .personal {
            entries += list(query: query, tag: tag, pinnedOnly: pinnedOnly).map { item in
                TemplateCatalogEntry(
                    id: item.id,
                    source: .personal,
                    slug: item.slug,
                    template: item.template,
                    tags: item.tags,
                    pinned: item.pinned,
                    updatedAt: item.updatedAt
                )
            }
        }
        if (source == nil || source == .starter) && !pinnedOnly {
            let tagFilter = tag?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if tagFilter.isEmpty {
                entries += StarterTemplates.all.compactMap { starter -> TemplateCatalogEntry? in
                    let t = starter.template
                    guard Self.matches(query: query, fields: [
                        starter.id,
                        t.name,
                        t.summary ?? "",
                        t.tape ?? "continuous",
                    ] + t.fields) else { return nil }
                    return TemplateCatalogEntry(
                        id: starter.id,
                        source: .starter,
                        slug: starter.id,
                        template: t,
                        tags: [],
                        pinned: false,
                        updatedAt: nil
                    )
                }
            }
        }
        return entries
    }

    private static func matches(query: String, fields: [String]) -> Bool {
        let tokens = query.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return true }
        let haystack = fields.map { $0.lowercased() }
        return tokens.allSatisfy { token in
            haystack.contains { $0.contains(token) }
        }
    }

    // MARK: Atomic mutations

    /// Save a template into the managed library using atomic write and advisory locking.
    @discardableResult
    public func save(_ template: Template, slug requestedSlug: String? = nil, tags: [String]? = nil,
                     pinned: Bool? = nil, overwrite: Bool = true, now: Date = Date()) throws -> PersonalTemplate {
        let trimmedName = template.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LabelError.template("Give the template a name before saving it to My Templates.")
        }
        var cleanTemplate = template
        cleanTemplate.name = trimmedName
        // Validate round-trip before acquiring lock or mutating disk.
        let encoded = try cleanTemplate.encoded()
        _ = try Template.decode(encoded)

        return try withStorageLock(lockURL) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let baseSlug = try requestedSlug.map(Self.validateSlug) ?? Self.slug(for: trimmedName)
            let chosenSlug: String
            if overwrite {
                chosenSlug = baseSlug
            } else {
                chosenSlug = try nextAvailableSlug(startingFrom: baseSlug)
            }
            let (slug, url) = try safeFileURL(for: chosenSlug)
            try encoded.write(to: url, options: .atomic)

            var index = readIndex()
            let existing = index.entries[slug]
            let finalTags = Self.normalizeTags(tags ?? existing?.tags ?? [])
            let finalPinned = pinned ?? existing?.pinned ?? false
            index.entries[slug] = IndexEntry(tags: finalTags, pinned: finalPinned, updatedAt: now)
            try writeIndex(index)

            return PersonalTemplate(
                slug: slug,
                template: cleanTemplate,
                tags: finalTags,
                pinned: finalPinned,
                updatedAt: now,
                fileURL: url
            )
        }
    }

    /// Safely rename a personal template (display name and slug), preserving tags and pin state.
    /// Never overwrites an existing distinct template and keeps the original intact on failure.
    @discardableResult
    public func rename(slug oldRawSlug: String, to newName: String, newSlug requestedNewSlug: String? = nil,
                       now: Date = Date()) throws -> PersonalTemplate {
        let trimmedName = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw LabelError.template("Template name cannot be empty.")
        }
        let targetRawSlug = try requestedNewSlug.map(Self.validateSlug) ?? Self.slug(for: trimmedName)

        return try withStorageLock(lockURL) {
            let (oldSlug, oldURL) = try safeFileURL(for: oldRawSlug)
            guard FileManager.default.fileExists(atPath: oldURL.path) else {
                throw LabelError.template("No personal template named “my:\(oldSlug)”.")
            }
            let (newSlug, newURL) = try safeFileURL(for: targetRawSlug)
            if newSlug != oldSlug && FileManager.default.fileExists(atPath: newURL.path) {
                throw LabelError.template("A personal template named “my:\(newSlug)” already exists.")
            }

            var updated = try Template.decode(try Data(contentsOf: oldURL))
            updated.name = trimmedName
            let encoded = try updated.encoded()
            _ = try Template.decode(encoded)

            // Atomic write to destination first; old file stays intact if write or index update fails.
            try encoded.write(to: newURL, options: .atomic)

            var index = readIndex()
            let oldMeta = index.entries[oldSlug]
            let tags = Self.normalizeTags(oldMeta?.tags ?? [])
            let pinned = oldMeta?.pinned ?? false
            index.entries[newSlug] = IndexEntry(tags: tags, pinned: pinned, updatedAt: now)
            if newSlug != oldSlug {
                index.entries.removeValue(forKey: oldSlug)
            }
            try writeIndex(index)

            if newSlug != oldSlug {
                try FileManager.default.removeItem(at: oldURL)
            }

            return PersonalTemplate(
                slug: newSlug,
                template: updated,
                tags: tags,
                pinned: pinned,
                updatedAt: now,
                fileURL: newURL
            )
        }
    }

    @discardableResult
    public func setPinned(_ pinned: Bool, slug rawSlug: String, now: Date = Date()) throws -> PersonalTemplate {
        try withStorageLock(lockURL) {
            let (slug, url) = try safeFileURL(for: rawSlug)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LabelError.template("No personal template named “my:\(slug)”.")
            }
            let template = try Template.decode(try Data(contentsOf: url))
            var index = readIndex()
            let existing = index.entries[slug]
            let tags = Self.normalizeTags(existing?.tags ?? [])
            index.entries[slug] = IndexEntry(tags: tags, pinned: pinned, updatedAt: existing?.updatedAt ?? now)
            try writeIndex(index)
            return PersonalTemplate(slug: slug, template: template, tags: tags, pinned: pinned,
                                    updatedAt: existing?.updatedAt ?? now, fileURL: url)
        }
    }

    @discardableResult
    public func setTags(_ tags: [String], slug rawSlug: String, now: Date = Date()) throws -> PersonalTemplate {
        let normalized = Self.normalizeTags(tags)
        return try withStorageLock(lockURL) {
            let (slug, url) = try safeFileURL(for: rawSlug)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LabelError.template("No personal template named “my:\(slug)”.")
            }
            let template = try Template.decode(try Data(contentsOf: url))
            var index = readIndex()
            let existing = index.entries[slug]
            let pinned = existing?.pinned ?? false
            index.entries[slug] = IndexEntry(tags: normalized, pinned: pinned, updatedAt: now)
            try writeIndex(index)
            return PersonalTemplate(slug: slug, template: template, tags: normalized, pinned: pinned,
                                    updatedAt: now, fileURL: url)
        }
    }

    public func delete(slug rawSlug: String) throws {
        try withStorageLock(lockURL) {
            let (slug, url) = try safeFileURL(for: rawSlug)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw LabelError.template("No personal template named “my:\(slug)”.")
            }
            try FileManager.default.removeItem(at: url)
            var index = readIndex()
            if index.entries.removeValue(forKey: slug) != nil {
                try writeIndex(index)
            }
        }
    }

    private func nextAvailableSlug(startingFrom base: String) throws -> String {
        let (_, firstURL) = try safeFileURL(for: base)
        if !FileManager.default.fileExists(atPath: firstURL.path) { return base }
        for n in 2...999 {
            let suffix = "-\(n)"
            let prefixLimit = Self.maximumSlugLength - suffix.count
            var stem = String(base.prefix(prefixLimit))
            while stem.hasSuffix("-") { stem.removeLast() }
            if stem.isEmpty { stem = "template" }
            let candidate = stem + suffix
            let (_, url) = try safeFileURL(for: candidate)
            if !FileManager.default.fileExists(atPath: url.path) { return candidate }
        }
        throw LabelError.template("Too many personal templates share the name “\(base)”.")
    }
}
