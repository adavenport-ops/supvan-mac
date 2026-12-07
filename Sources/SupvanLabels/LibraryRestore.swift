// Restoring a LibraryBackup: a preview of what each item would do, then a selective,
// add-only import. Nothing in the existing libraries is replaced or deleted.
//
// A backup item is one of:
//   new       not in the library; it is added under its own id and name.
//   duplicate the same content is already in the library (the name may differ only by
//             the "(imported)" marker an earlier restore added); it is skipped, so
//             restoring the same file again changes nothing.
//   conflict  the id or the name is taken by something with different content; both are
//             kept and the incoming item is added as "<name> (imported)".
//
// Pure Foundation, Linux-testable.

import Foundation
import SupvanCore

public struct LibraryRestorePreview: Equatable, Sendable {
    public enum Kind: String, Sendable { case template, stamp }
    public enum Status: String, Sendable { case new, duplicate, conflict }

    public struct Item: Equatable, Sendable, Identifiable {
        /// `template:<slug>` or `stamp:<slug>`, the slug being the one in the backup.
        public var id: String
        public var kind: Kind
        public var slug: String
        public var name: String
        public var status: Status
        /// The name it will have after restoring: the backup name, or the preserved-both name for a conflict.
        public var restoredName: String
        /// The existing item this one is identical to, or clashes with.
        public var matchName: String?
        public var matchID: String?
        public var tags: [String]
        public var pinned: Bool
        public var lengthMM: Int?
        public var tape: String?
        public var embeddedImages: Int
        public var dotsWidth: Int?
        public var dotsHeight: Int?

        /// Duplicates are never imported, so they cannot be selected.
        public var isRestorable: Bool { status != .duplicate }
    }

    public var items: [Item]

    public var templates: [Item] { items.filter { $0.kind == .template } }
    public var stamps: [Item] { items.filter { $0.kind == .stamp } }

    public func count(_ status: Status, kind: Kind? = nil) -> Int {
        items.filter { $0.status == status && (kind == nil || $0.kind == kind) }.count
    }

    /// New items and conflicts (kept as copies). Duplicates are left out.
    public var defaultSelection: Set<String> { Set(items.filter(\.isRestorable).map(\.id)) }
    public var restorableCount: Int { items.filter(\.isRestorable).count }
}

public struct LibraryRestoreResult: Equatable, Sendable {
    public struct Added: Equatable, Sendable {
        public var kind: LibraryRestorePreview.Kind
        public var slug: String
        public var name: String
        /// True when the name differs from the backup's because something else already had it.
        public var keptBoth: Bool
    }

    public var added: [Added] = []
    public var skippedDuplicates = 0
    public var failures: [String] = []

    public init() {}

    public func addedCount(_ kind: LibraryRestorePreview.Kind) -> Int { added.filter { $0.kind == kind }.count }
}

public enum LibraryRestore {
    /// Appended to a name that clashes: "Soup (imported)", then "Soup (imported 2)".
    static let marker = " (imported"

    // MARK: Identity

    /// What an item is, apart from its name and id.
    struct Known {
        enum Content: Equatable {
            case template(Template)      // name blanked
            case stamp(PackedBitmap)
        }
        var slug: String
        var name: String
        var content: Content

        static func template(slug: String, template: Template) -> Known {
            var body = template; body.name = ""
            return Known(slug: slug, name: template.name.trimmingCharacters(in: .whitespacesAndNewlines), content: .template(body))
        }

        static func stamp(_ stamp: PersonalStamp) -> Known {
            Known(slug: stamp.slug, name: stamp.name.trimmingCharacters(in: .whitespacesAndNewlines), content: .stamp(stamp.bitmap))
        }
    }

    static func classify(_ incoming: Known, among locals: [Known], nameLimit: Int) -> (status: LibraryRestorePreview.Status, match: Known?) {
        if let same = locals.first(where: { $0.content == incoming.content && related($0.name, to: incoming.name, limit: nameLimit) }) {
            return (.duplicate, same)
        }
        let key = incoming.name.lowercased()
        if let clash = locals.first(where: { $0.slug == incoming.slug || $0.name.lowercased() == key }) {
            return (.conflict, clash)
        }
        return (.new, nil)
    }

    /// True when `local` is `incoming` itself or the copy an earlier restore made of it.
    static func related(_ local: String, to incoming: String, limit: Int) -> Bool {
        let l = local.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let i = incoming.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if l == i { return true }
        guard l.hasSuffix(")"), let range = l.range(of: marker, options: .backwards) else { return false }
        let tail = l[range.upperBound...].dropLast()      // "" or " 2"
        guard tail.isEmpty || (tail.hasPrefix(" ") && tail.dropFirst().allSatisfy(\.isNumber) && tail.count > 1) else { return false }
        let stem = String(l[..<range.lowerBound])
        let used = marker.count + tail.count + 1
        return String(i.prefix(max(1, limit - used))).trimmingCharacters(in: .whitespaces) == stem
    }

    /// "Soup (imported)", or the first of "Soup (imported 2)", "(imported 3)" … not in `taken` (lower-cased names).
    static func preservedName(_ base: String, limit: Int, taken: Set<String>) -> String {
        var n = 1
        while true {
            let suffix = marker + (n == 1 ? "" : " \(n)") + ")"
            let stem = String(base.prefix(max(1, limit - suffix.count))).trimmingCharacters(in: .whitespaces)
            let candidate = stem + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
            n += 1
        }
    }

    // MARK: Preview

    /// What restoring `backup` into these libraries would do. Reads only; changes nothing.
    public static func preview(_ backup: LibraryBackup, templates: PersonalTemplateLibrary, stamps: StampLibrary) -> LibraryRestorePreview {
        var items: [LibraryRestorePreview.Item] = []

        var known = templates.list().map { Known.template(slug: $0.slug, template: $0.template) }
        var taken = Set(known.map { $0.name.lowercased() })
        for entry in backup.templates {
            let incoming = Known.template(slug: entry.slug, template: entry.template)
            let verdict = classify(incoming, among: known, nameLimit: LibraryBackup.maximumNameLength)
            var restored = incoming.name
            switch verdict.status {
            case .duplicate: break
            case .new:
                known.append(incoming); taken.insert(incoming.name.lowercased())
            case .conflict:
                restored = preservedName(incoming.name, limit: LibraryBackup.maximumNameLength, taken: taken)
                taken.insert(restored.lowercased())
                var copy = incoming
                copy.slug = PersonalTemplateLibrary.slug(for: restored); copy.name = restored
                known.append(copy)
            }
            let images = entry.template.elements.filter { if case .image = $0 { return true } else { return false } }.count
            items.append(.init(
                id: "template:\(entry.slug)", kind: .template, slug: entry.slug, name: incoming.name, status: verdict.status,
                restoredName: restored, matchName: verdict.match?.name,
                matchID: verdict.match.map { PersonalTemplate.namespacePrefix + $0.slug },
                tags: PersonalTemplateLibrary.normalizeTags(entry.tags), pinned: entry.pinned,
                lengthMM: entry.template.lengthMM, tape: entry.template.tape ?? "continuous",
                embeddedImages: images, dotsWidth: nil, dotsHeight: nil))
        }

        var knownStamps = stamps.stamps.map(Known.stamp)
        var takenStamps = Set(knownStamps.map { $0.name.lowercased() })
        for stamp in backup.stamps {
            let incoming = Known.stamp(stamp)
            let verdict = classify(incoming, among: knownStamps, nameLimit: StampLibrary.maximumNameLength)
            var restored = incoming.name
            switch verdict.status {
            case .duplicate: break
            case .new:
                knownStamps.append(incoming); takenStamps.insert(incoming.name.lowercased())
            case .conflict:
                restored = preservedName(incoming.name, limit: StampLibrary.maximumNameLength, taken: takenStamps)
                takenStamps.insert(restored.lowercased())
                var copy = incoming
                copy.slug = StampLibrary.slug(for: restored); copy.name = restored
                knownStamps.append(copy)
            }
            items.append(.init(
                id: "stamp:\(stamp.slug)", kind: .stamp, slug: stamp.slug, name: incoming.name, status: verdict.status,
                restoredName: restored, matchName: verdict.match?.name, matchID: verdict.match?.slug,
                tags: [], pinned: false, lengthMM: nil, tape: nil, embeddedImages: 0,
                dotsWidth: stamp.bitmap.width, dotsHeight: stamp.bitmap.height))
        }
        return LibraryRestorePreview(items: items)
    }

    // MARK: Restore

    /// Add the selected templates. Each is checked again against the library as it stands, so
    /// an item that became a duplicate is skipped; an existing template is never overwritten.
    /// A template that cannot be written is reported and the rest carry on.
    public static func restoreTemplates(_ backup: LibraryBackup, selection: Set<String>,
                                        into library: PersonalTemplateLibrary) -> LibraryRestoreResult {
        var result = LibraryRestoreResult()
        var known = library.list().map { Known.template(slug: $0.slug, template: $0.template) }
        var taken = Set(known.map { $0.name.lowercased() })
        for entry in backup.templates where selection.contains("template:\(entry.slug)") {
            let incoming = Known.template(slug: entry.slug, template: entry.template)
            let verdict = classify(incoming, among: known, nameLimit: LibraryBackup.maximumNameLength)
            if verdict.status == .duplicate { result.skippedDuplicates += 1; continue }
            var template = entry.template
            var slug: String? = entry.slug
            if verdict.status == .conflict {
                template.name = preservedName(incoming.name, limit: LibraryBackup.maximumNameLength, taken: taken)
                slug = PersonalTemplateLibrary.slug(for: template.name)
            }
            do {
                let saved = try library.save(template, slug: slug, tags: entry.tags, pinned: entry.pinned,
                                             overwrite: false, now: entry.updatedAt)
                known.append(.template(slug: saved.slug, template: saved.template))
                taken.insert(saved.template.name.lowercased())
                result.added.append(.init(kind: .template, slug: saved.slug, name: saved.template.name,
                                          keptBoth: verdict.status == .conflict))
            } catch {
                result.failures.append("Template “\(incoming.name)”: \(error)")
            }
        }
        return result
    }

    /// Add the selected stamps to `library` in memory; the caller saves it. Same rules as templates.
    public static func restoreStamps(_ backup: LibraryBackup, selection: Set<String>,
                                     into library: inout StampLibrary) -> LibraryRestoreResult {
        var result = LibraryRestoreResult()
        for stamp in backup.stamps where selection.contains("stamp:\(stamp.slug)") {
            let known = library.stamps.map(Known.stamp)
            let incoming = Known.stamp(stamp)
            let verdict = classify(incoming, among: known, nameLimit: StampLibrary.maximumNameLength)
            if verdict.status == .duplicate { result.skippedDuplicates += 1; continue }
            do {
                let saved: PersonalStamp
                if verdict.status == .conflict {
                    let name = preservedName(incoming.name, limit: StampLibrary.maximumNameLength,
                                             taken: Set(known.map { $0.name.lowercased() }))
                    saved = try library.restore(stamp, name: name, keepSlug: false)
                } else {
                    saved = try library.restore(stamp)
                }
                result.added.append(.init(kind: .stamp, slug: saved.slug, name: saved.name, keptBoth: verdict.status == .conflict))
            } catch {
                result.failures.append("Stamp “\(incoming.name)”: \(error)")
            }
        }
        return result
    }
}
