// Bundled 1-bit icons, pre-rasterised at fixed dot sizes (scripts/gen-icons.mjs)
// and stored raw-deflated in Resources/Icons/*.sif.z. Lookup by name, search by
// name and tag.
//   lucide: Lucide icons, ISC licence (licenses/Lucide-ISC.txt).
//   brands: Simple Icons brand marks, CC0 entries only. Trademarks of their
//           owners; see TRADEMARKS.md.

import Foundation

public struct IconMatch: Sendable, Equatable {
    public let name: String
    public let set: String
    public let tags: [String]
    public let score: Int
    public var identifier: String { self.set == "lucide" ? name : "\(set):\(name)" }
}

public final class IconSet: @unchecked Sendable {   // immutable after init
    public let id: String
    /// Dot sizes stored for every icon, ascending.
    public let sizes: [Int]
    public let names: [String]
    let tags: [[String]]
    /// Each tag split into words, for search ("raspberry pi" -> raspberry, pi).
    let tagWords: [[String]]
    /// Name split on "-", precomputed so search allocates nothing per icon.
    let nameParts: [[String]]
    private let table: [UInt8]
    private let offsets: [Int]   // start of each icon's first bitmap
    private let index: [String: Int]

    init(id: String, deflated: [UInt8]) throws {
        let raw = try Inflate.inflate(deflated)
        func u16(_ p: Int) -> Int { Int(raw[p]) | Int(raw[p + 1]) << 8 }
        guard raw.count > 9, raw[0..<4].elementsEqual(Array("SIF1".utf8)) else { throw LabelError.template("Icon table \(id) is not SIF1") }
        let n = Int(raw[4])
        let sizes = (0..<n).map { Int(raw[5 + $0]) }
        let count = u16(5 + n) | u16(7 + n) << 16
        let perIcon = sizes.reduce(0) { $0 + ($1 * $1 + 7) / 8 }
        var p = 9 + n
        var names: [String] = [], tags: [[String]] = [], offsets: [Int] = []
        for _ in 0..<count {
            guard p < raw.count else { throw LabelError.template("Icon table \(id) is cut short") }
            let l = Int(raw[p])
            names.append(String(decoding: raw[(p + 1)..<(p + 1 + l)], as: UTF8.self)); p += 1 + l
            let tl = u16(p)
            let t = String(decoding: raw[(p + 2)..<(p + 2 + tl)], as: UTF8.self); p += 2 + tl
            tags.append(t.isEmpty ? [] : t.split(separator: ",").map(String.init))
            offsets.append(p); p += perIcon
        }
        guard p == raw.count else { throw LabelError.template("Icon table \(id) has \(raw.count - p) stray bytes") }
        self.id = id; self.sizes = sizes; self.names = names; self.tags = tags
        self.nameParts = names.map { $0.split(separator: "-").map(String.init) }
        self.tagWords = tags.map { ts in Array(Set(ts.flatMap { $0.split { $0 == " " || $0 == "-" || $0 == "." }.map(String.init) })) }
        self.table = raw; self.offsets = offsets
        self.index = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
    }

    public func contains(_ name: String) -> Bool { index[name] != nil }

    /// The icon at the largest stored size not above `size` dots (or the smallest
    /// stored size), as a square 1-bit bitmap: rows of Bool, true = ink.
    public func bitmap(_ name: String, atMost size: Int) -> (size: Int, ink: [[Bool]])? {
        guard let i = index[name] else { return nil }
        let k = sizes.lastIndex { $0 <= size } ?? 0
        var p = offsets[i]
        for s in sizes[..<k] { p += (s * s + 7) / 8 }
        let s = sizes[k]
        let ink = (0..<s).map { y in (0..<s).map { x in let b = y * s + x; return table[p + b >> 3] & (0x80 >> UInt8(b & 7)) != 0 } }
        return (s, ink)
    }
}

public enum Icons {
    /// Every bundled set, in lookup order: a bare name resolves to the first set that has it.
    public static let sets: [IconSet] = {
        ["lucide", "brands", "home"].compactMap { id in
            guard let url = LabelResources.url(id, "sif.z", in: "Resources/Icons"),
                  let data = try? Data(contentsOf: url) else { return nil }
            return try? IconSet(id: id, deflated: Array(data))
        }
    }()

    /// Resolve "wifi" or "lucide:wifi".
    public static func find(_ name: String) -> (IconSet, String)? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if let colon = n.firstIndex(of: ":") {
            let set = String(n[..<colon]), icon = String(n[n.index(after: colon)...])
            return sets.first { $0.id == set && $0.contains(icon) }.map { ($0, icon) }
        }
        return sets.first { $0.contains(n) }.map { ($0, n) }
    }

    /// Ranked matches for a free-text query. Every word must hit the name or a tag.
    /// Exact name beats name prefix beats name word beats tag.
    /// Shown wherever brand marks are offered.
    public static let trademarkNote = "Brand marks are trademarks of their owners. Use them to label your own equipment or to refer to the brand (nominative use); no endorsement is implied. See TRADEMARKS.md."

    public static func search(_ query: String, limit: Int = 50, setID: String? = nil, includeBrands: Bool = true) -> [IconMatch] {
        let words = query.lowercased().split { $0 == " " || $0 == "-" || $0 == "," }.map(String.init)
        let collections = includeBrands ? sets : sets.filter { $0.id != "brands" }
        guard limit > 0 else { return [] }
        if words.isEmpty {
            guard let set = collections.first(where: { $0.id == setID }) else { return [] }
            return set.names.indices.prefix(limit).map { i in
                IconMatch(name: set.names[i], set: set.id, tags: set.tags[i], score: 0)
            }
        }
        let whole = words.joined(separator: "-")
        var out: [IconMatch] = []
        for set in collections where setID == nil || set.id == setID {
            for (i, name) in set.names.enumerated() {
                let parts = set.nameParts[i]
                var score = 0
                var all = true
                for w in words {
                    var best = 0
                    if parts.contains(w) { best = 40 } else if parts.contains(where: { $0.hasPrefix(w) }) { best = 25 }
                    for t in set.tagWords[i] where best < 20 {
                        if t == w { best = 20 } else if t.hasPrefix(w) { best = max(best, 10) }
                    }
                    if best == 0 { all = false; break }
                    score += best
                }
                guard all else { continue }
                if name == whole { score += 100 } else if name.hasPrefix(whole) { score += 50 }
                score -= parts.count   // shorter names first among equals
                out.append(IconMatch(name: name, set: set.id, tags: set.tags[i], score: score))
            }
        }
        out.sort { $0.score != $1.score ? $0.score > $1.score : $0.name < $1.name }
        return Array(out.prefix(limit))
    }
}
