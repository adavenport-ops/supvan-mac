// 1-bit glyph tables rasterised from Inter (scripts/gen-bitmap-font.py). Every
// pixel is a whole printer dot, so text prints crisp at 203 dpi with no
// thresholding or dithering, and renders identically on macOS and Linux.
// The tables are a derivative of Inter under the SIL OFL 1.1 (licenses/Inter-OFL.txt).

import Foundation
import SupvanCore

public enum FontWeight: String, Codable, Sendable, CaseIterable {
    case regular, bold
}

public struct Glyph: Sendable {
    public let advance: Int
    public let xOffset: Int
    /// Top of the bitmap relative to the baseline (negative is up).
    public let yOffset: Int
    public let width: Int
    public let height: Int
    let bits: [UInt8]

    @inline(__always) func ink(_ x: Int, _ y: Int) -> Bool {
        let i = y * width + x
        return bits[i >> 3] & (0x80 >> UInt8(i & 7)) != 0
    }
}

public struct FontFace: Sendable {
    public let pixelSize: Int
    public let ascent: Int
    public let descent: Int
    public let lineHeight: Int
    public let glyphs: [UInt32: Glyph]

    public func glyph(_ c: Character) -> Glyph? {
        guard let s = c.unicodeScalars.first else { return nil }
        return glyphs[s.value] ?? glyphs[0x3F] // "?" for anything not in the table
    }

    /// Whether this face contains an exact glyph for `c` without falling back to `?`.
    public func supports(_ c: Character) -> Bool {
        if c == "\n" || c == "\r\n" { return true }
        return c.unicodeScalars.count == 1 && c.unicodeScalars.allSatisfy { glyphs[$0.value] != nil }
    }

    /// Distinct characters in `text` that are missing from this face and render as `?`.
    public func unsupportedCharacters(in text: String) -> [Character] {
        var seen = Set<Character>()
        var unsupported: [Character] = []
        for c in text where !supports(c) {
            if seen.insert(c).inserted { unsupported.append(c) }
        }
        return unsupported
    }

    /// Advance width of a single line, in dots.
    public func width(of text: String) -> Int {
        text.reduce(0) { $0 + (glyph($1)?.advance ?? 0) }
    }
}

public final class BitmapFont: Sendable {
    public let weight: FontWeight
    /// Faces by pixel size, ascending.
    public let faces: [FontFace]

    public var sizes: [Int] { faces.map(\.pixelSize) }

    public init(data: Data, weight: FontWeight) throws {
        self.weight = weight
        var r = Reader(bytes: [UInt8](data))
        guard r.bytes.count > 6, Array(r.bytes[0..<4]) == Array("SVF1".utf8) else { throw LabelError.font("not an SVF1 font table") }
        r.at = 4
        let n = Int(r.u16())
        var faces: [FontFace] = []
        for _ in 0..<n {
            let px = Int(r.u16()), ascent = Int(r.i16()), descent = Int(r.i16()), line = Int(r.u16()), count = Int(r.u16())
            var glyphs: [UInt32: Glyph] = [:]
            for _ in 0..<count {
                let cp = r.u32()
                let adv = Int(r.i16()), xo = Int(r.i16()), yo = Int(r.i16()), w = Int(r.u16()), h = Int(r.u16())
                let len = (w * h + 7) / 8
                glyphs[cp] = Glyph(advance: adv, xOffset: xo, yOffset: yo, width: w, height: h, bits: Array(r.bytes[r.at..<(r.at + len)]))
                r.at += len
            }
            faces.append(FontFace(pixelSize: px, ascent: ascent, descent: descent, lineHeight: line, glyphs: glyphs))
        }
        self.faces = faces.sorted { $0.pixelSize < $1.pixelSize }
    }

    /// The largest face no bigger than `size` (or the smallest face).
    public func face(atMost size: Int) -> FontFace {
        faces.last { $0.pixelSize <= size } ?? faces[0]
    }

    public static let bold: BitmapFont = load(.bold)
    public static let regular: BitmapFont = load(.regular)
    public static func named(_ w: FontWeight) -> BitmapFont { w == .bold ? bold : regular }

    private static func load(_ w: FontWeight) -> BitmapFont {
        guard let url = LabelResources.url("label-sans-\(w.rawValue)", "svf", in: "Resources"),
              let data = try? Data(contentsOf: url), let f = try? BitmapFont(data: data, weight: w) else {
            fatalError("SupvanLabels: font table label-sans-\(w.rawValue).svf missing from the bundle")
        }
        return f
    }

    struct Reader {
        let bytes: [UInt8]
        var at = 0
        mutating func u16() -> UInt16 { defer { at += 2 }; return UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
        mutating func i16() -> Int16 { Int16(bitPattern: u16()) }
        mutating func u32() -> UInt32 { UInt32(u16()) | UInt32(u16()) << 16 }
    }
}
