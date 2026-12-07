// Which writing systems a string uses, by Unicode block. Used for hints only:
// choosing the right-to-left note, telling the user which bundled font tables
// cannot draw their text and when to use shaped artwork instead. It does not
// decide what prints; the bitmap font reports exactly which characters it lacks
// (`FontFace.unsupportedCharacters`) and the native shaper reports what it used.
//
// The blocks below are a short list of common household scripts, not a claim
// about every language Unicode encodes.

import Foundation

public enum TextScript: String, CaseIterable, Sendable {
    case latin, greek, cyrillic, hebrew, arabic, devanagari, thai, han, kana, hangul

    public var title: String {
        switch self {
        case .latin: return "Latin"
        case .greek: return "Greek"
        case .cyrillic: return "Cyrillic"
        case .hebrew: return "Hebrew"
        case .arabic: return "Arabic"
        case .devanagari: return "Devanagari"
        case .thai: return "Thai"
        case .han: return "Han (Chinese characters, kanji)"
        case .kana: return "Kana"
        case .hangul: return "Hangul"
        }
    }

    /// Scripts written right to left. Joining and ordering need a shaping engine.
    public var isRightToLeft: Bool { self == .hebrew || self == .arabic }

    /// Scripts whose letters change shape with their neighbours or reorder (beyond plain left-to-right glyph placement).
    public var needsShaping: Bool { self == .arabic || self == .devanagari || self == .thai }
}

public enum TextScripts {
    /// The script of `scalar`, or nil for digits, spaces, punctuation, symbols and marks shared by all scripts.
    public static func script(of scalar: Unicode.Scalar) -> TextScript? {
        switch scalar.value {
        case 0x41...0x5A, 0x61...0x7A, 0xAA, 0xBA, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x24F, 0x1E00...0x1EFF: return .latin
        case 0x370...0x3FF, 0x1F00...0x1FFF: return .greek
        case 0x400...0x52F: return .cyrillic
        case 0x590...0x5FF, 0xFB1D...0xFB4F: return .hebrew
        case 0x600...0x6FF, 0x750...0x77F, 0x8A0...0x8FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF: return .arabic
        case 0x900...0x97F: return .devanagari
        case 0xE00...0xE7F: return .thai
        case 0x3040...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F: return .kana
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2A6DF: return .han
        case 0x1100...0x11FF, 0x3130...0x318F, 0xAC00...0xD7AF: return .hangul
        default: return nil
        }
    }

    /// Scripts used in `text`, in order of first use.
    public static func scripts(in text: String) -> [TextScript] {
        var seen: [TextScript] = []
        for s in text.unicodeScalars {
            if let script = script(of: s), !seen.contains(script) { seen.append(script) }
        }
        return seen
    }

    public static func hasRightToLeft(_ text: String) -> Bool {
        scripts(in: text).contains { $0.isRightToLeft }
    }

    /// Scripts in `text` that the bundled bitmap tables cannot draw at all (any non-Latin script).
    /// Latin text can still hold characters outside a table; use `FontFace.unsupportedCharacters` for those.
    public static func needingShapedArtwork(_ text: String) -> [TextScript] {
        scripts(in: text).filter { $0 != .latin }
    }
}
