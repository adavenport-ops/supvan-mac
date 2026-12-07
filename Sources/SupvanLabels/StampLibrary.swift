// Personal stamps: pixel drawings saved on this Mac and reused in any label.
// A stamp is a monochrome bitmap with a name. Inserting one into a label embeds
// its dots in the template as an ordinary image layer, so the template stays
// printable (and reopens identically) if the stamp is later edited or deleted.

import Foundation
import SupvanCore

public struct PersonalStamp: Codable, Equatable, Sendable, Identifiable {
    /// Lower-case name with dashes; unique in the library. `custom:<slug>` in the stamp pack.
    public var slug: String
    public var name: String
    public var bitmap: PackedBitmap
    public var created: Date
    public var modified: Date

    public var id: String { slug }

    /// The stamp as an image layer at (x, y), at its native size.
    public func element(x: Int, y: Int) -> Template.Element { .image(.init(x: x, y: y, bitmap: bitmap)) }

    public var dots: Bitmap? { bitmap.bitmap }
}

public struct StampLibrary: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumStamps = 500
    public static let maximumNameLength = 60

    public var version: Int
    public private(set) var stamps: [PersonalStamp]

    public init() { version = Self.currentVersion; stamps = [] }

    public func stamp(slug: String) -> PersonalStamp? { stamps.first { $0.slug == slug } }

    /// Save dots under a name. With `replacing`, update that stamp (keeping its slug) instead of adding one.
    /// A new name that matches an existing stamp's slug gets a numeric suffix rather than overwriting it.
    @discardableResult
    public mutating func save(name: String, bitmap: Bitmap, replacing slug: String? = nil, now: Date = Date()) throws -> PersonalStamp {
        let name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumNameLength))
        guard !name.isEmpty else { throw LabelError.template("Give the stamp a name.") }
        guard StampEditor.sideRange.contains(bitmap.width), StampEditor.sideRange.contains(bitmap.height) else {
            throw LabelError.template("A stamp is \(StampEditor.sideRange.lowerBound) to \(StampEditor.sideRange.upperBound) dots on each side.")
        }
        guard bitmap.data.contains(where: { $0 != 0 }) else { throw LabelError.template("The stamp is blank. Draw something first.") }
        let packed = PackedBitmap(bitmap)
        if let slug, let index = stamps.firstIndex(where: { $0.slug == slug }) {
            stamps[index].name = name
            stamps[index].bitmap = packed
            stamps[index].modified = now
            return stamps[index]
        }
        guard stamps.count < Self.maximumStamps else { throw LabelError.template("The stamp library is full (\(Self.maximumStamps)).") }
        let stamp = PersonalStamp(slug: uniqueSlug(for: name), name: name, bitmap: packed, created: now, modified: now)
        stamps.append(stamp)
        return stamp
    }

    /// Add a stamp from a backup, keeping its dots and dates. It keeps its id when that is free; otherwise
    /// (or when `keepSlug` is false, for a renamed copy) the id comes from the name with a numeric suffix.
    /// Never replaces an existing stamp.
    @discardableResult
    public mutating func restore(_ stamp: PersonalStamp, name newName: String? = nil, keepSlug: Bool = true) throws -> PersonalStamp {
        let name = String((newName ?? stamp.name).trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maximumNameLength))
        guard !name.isEmpty else { throw LabelError.template("Give the stamp a name.") }
        guard let dots = stamp.bitmap.bitmap,
              StampEditor.sideRange.contains(dots.width), StampEditor.sideRange.contains(dots.height),
              dots.data.contains(where: { $0 != 0 }) else {
            throw LabelError.template("Stamp \"\(name)\" has invalid or blank dots.")
        }
        guard stamps.count < Self.maximumStamps else { throw LabelError.template("The stamp library is full (\(Self.maximumStamps)).") }
        let slug = keepSlug && !stamps.contains(where: { $0.slug == stamp.slug }) ? stamp.slug : uniqueSlug(for: name)
        let restored = PersonalStamp(slug: slug, name: name, bitmap: stamp.bitmap, created: stamp.created, modified: stamp.modified)
        stamps.append(restored)
        return restored
    }

    public mutating func remove(slug: String) { stamps.removeAll { $0.slug == slug } }

    /// Newest edit first.
    public var recentFirst: [PersonalStamp] { stamps.sorted { $0.modified > $1.modified } }

    static func slug(for name: String) -> String {
        var out = "", pendingDash = false
        for scalar in name.lowercased().unicodeScalars {
            if (scalar.isASCII && (CharacterSet.lowercaseLetters.contains(scalar) || CharacterSet.decimalDigits.contains(scalar))) {
                if pendingDash, !out.isEmpty { out.append("-") }
                pendingDash = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingDash = true
            }
        }
        return out.isEmpty ? "stamp" : out
    }

    private func uniqueSlug(for name: String) -> String {
        let base = Self.slug(for: name)
        guard stamps.contains(where: { $0.slug == base }) else { return base }
        var n = 2
        while stamps.contains(where: { $0.slug == "\(base)-\(n)" }) { n += 1 }
        return "\(base)-\(n)"
    }

    // MARK: Files

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public func encoded() throws -> Data { try Self.encoder.encode(self) }

    public static func decode(_ data: Data) throws -> StampLibrary {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let library: StampLibrary
        do { library = try decoder.decode(StampLibrary.self, from: data) }
        catch { throw LabelError.template("Not a valid stamp library: \(error)") }
        guard library.version == currentVersion else { throw LabelError.template("Stamp library version \(library.version) is not supported") }
        guard library.stamps.count <= maximumStamps else { throw LabelError.template("The stamp library has too many stamps") }
        var seen = Set<String>()
        for stamp in library.stamps {
            guard seen.insert(stamp.slug).inserted, !stamp.slug.isEmpty else { throw LabelError.template("Stamp \"\(stamp.name)\" has a duplicate or empty id") }
            guard let dots = stamp.bitmap.bitmap, StampEditor.sideRange.contains(dots.width), StampEditor.sideRange.contains(dots.height) else {
                throw LabelError.template("Stamp \"\(stamp.name)\" has invalid dots")
            }
        }
        return library
    }
}

/// The library file on disk. Reads never modify it; a damaged file is moved aside, never overwritten.
public struct StampStore: Sendable {
    public let url: URL

    public init(url: URL) { self.url = url }

    /// A missing file is an empty library. A file that cannot be read as a library is renamed to
    /// `<name>.damaged-<n>.json` and reported in `movedAside`, so the next save cannot destroy it.
    public func load() -> (library: StampLibrary, movedAside: URL?) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return (StampLibrary(), nil) }
        if let data = try? Data(contentsOf: url), let library = try? StampLibrary.decode(data) { return (library, nil) }
        let base = url.deletingPathExtension()
        var n = 1
        var target = URL(fileURLWithPath: base.path + ".damaged-\(n).json")
        while fm.fileExists(atPath: target.path) { n += 1; target = URL(fileURLWithPath: base.path + ".damaged-\(n).json") }
        do { try fm.moveItem(at: url, to: target); return (StampLibrary(), target) }
        catch { return (StampLibrary(), nil) }
    }

    public func save(_ library: StampLibrary) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try library.encoded().write(to: url, options: .atomic)
    }
}
