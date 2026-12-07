// Offline translation of supported household/rating emoji into bundled 1-bit
// monochrome icons (home:* and Lucide) and helpers for inserting repeated
// monochrome rating marks as editable template layers.

import Foundation
import SupvanCore

public enum MonochromeMarks {
    public struct Preset: Equatable, Hashable, Sendable, Identifiable {
        public let id: String
        public let label: String
        public let sampleEmoji: String

        public init(id: String, label: String, sampleEmoji: String) {
            self.id = id
            self.label = label
            self.sampleEmoji = sampleEmoji
        }
    }

    public struct Translation: Equatable, Sendable {
        public let cleanedText: String
        public let marks: [String]
        public let unsupportedGlyphs: [Character]

        public var warnings: [String] {
            guard !unsupportedGlyphs.isEmpty else { return [] }
            let preview = unsupportedGlyphs.prefix(6).map(String.init).joined(separator: " ")
            let plural = unsupportedGlyphs.count == 1 ? "" : "s"
            return ["Unsupported glyph\(plural) (\(preview)) cannot be translated and will print as ?."]
        }

        public init(cleanedText: String, marks: [String], unsupportedGlyphs: [Character]) {
            self.cleanedText = cleanedText
            self.marks = marks
            self.unsupportedGlyphs = unsupportedGlyphs
        }
    }

    public static let ratingPresets: [Preset] = [
        Preset(id: "home:chili-pepper", label: "Chili pepper", sampleEmoji: "🌶️"),
        Preset(id: "flame", label: "Flame", sampleEmoji: "🔥"),
        Preset(id: "star", label: "Star", sampleEmoji: "⭐"),
        Preset(id: "heart", label: "Heart", sampleEmoji: "❤️"),
        Preset(id: "droplet", label: "Water drop", sampleEmoji: "💧"),
        Preset(id: "home:freezer-safe", label: "Snowflake", sampleEmoji: "❄️"),
        Preset(id: "sun", label: "Sun", sampleEmoji: "☀️"),
    ]

    public static let allowedCounts = 1...5
    public static let allowedSizes = [16, 24, 32, 48, 64, 88]
    public static let allowedSpacing = 0...16
    public static let maximumEmojiMarks = 10

    /// Base emoji sequence (without FE0E/FE0F variation selectors) -> bundled icon ID.
    /// Every entry maps to an icon present in the bundled `home` or `lucide` sets.
    public static let emojiToIcon: [String: String] = [
        "🌶": "home:chili-pepper",
        "🔥": "flame",
        "⭐": "star",
        "★": "star",
        "❤": "heart",
        "♥": "heart",
        "❄": "home:freezer-safe",
        "⚡": "zap",
        "🌱": "sprout",
        "🍃": "leaf",
        "🌿": "leaf",
        "💧": "droplet",
        "☀": "sun",
        "🌙": "moon",
        "🐶": "dog",
        "🐕": "dog",
        "🐱": "cat",
        "🐈": "cat",
        "🐾": "paw-print",
        "⚠": "triangle-alert",
        "☠": "skull",
        "💀": "skull",
        "♻": "recycle",
        "✅": "check",
        "✔": "check",
        "🔑": "key",
        "🔒": "lock",
        "🔧": "wrench",
        "🔌": "plug",
        "☕": "coffee",
        "💊": "pill",
        "✂": "scissors",
        "💡": "lightbulb",
        "🗑": "trash",
        "🫙": "home:pantry-jar",
    ]

    /// Resolve a single character (including emoji with presentation selectors) to a bundled icon ID.
    public static func icon(for character: Character) -> String? {
        let stripped = String(character.unicodeScalars.filter { $0.value != 0xFE0E && $0.value != 0xFE0F })
        guard let id = emojiToIcon[stripped], Icons.find(id) != nil else { return nil }
        return id
    }

    /// Translate supported emoji into monochrome icon IDs, preserving repeated sequences,
    /// and report any remaining glyphs that the bundled bitmap font cannot draw.
    public static func translate(_ text: String, font: BitmapFont = .bold) -> Translation {
        let face = font.faces[0]
        var marks: [String] = []
        var unsupported: [Character] = []
        var seenUnsupported = Set<Character>()
        var lines: [String] = []
        var currentLine = ""
        var removedOnLine = false

        func flushLine() {
            if removedOnLine {
                let collapsed = currentLine
                    .split(separator: " ", omittingEmptySubsequences: true)
                    .joined(separator: " ")
                lines.append(collapsed)
            } else {
                lines.append(currentLine)
            }
            currentLine = ""
            removedOnLine = false
        }

        for ch in text {
            if ch == "\n" || ch == "\r\n" {
                flushLine()
                continue
            }
            if let iconID = icon(for: ch) {
                marks.append(iconID)
                removedOnLine = true
                if !currentLine.isEmpty && currentLine.last != " " {
                    currentLine.append(" ")
                }
            } else if face.supports(ch) {
                currentLine.append(ch)
            } else {
                currentLine.append(ch)
                if seenUnsupported.insert(ch).inserted {
                    unsupported.append(ch)
                }
            }
        }
        flushLine()
        let cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return Translation(cleanedText: cleaned, marks: marks, unsupportedGlyphs: unsupported)
    }

    /// Total width and height in printer dots for a horizontal row of `count` square icons.
    public static func rowDimensions(count: Int, size: Int, spacing: Int) -> (width: Int, height: Int) {
        let safeCount = max(0, count)
        guard safeCount > 0 else { return (0, 0) }
        let safeSize = max(16, size)
        let safeSpacing = max(0, spacing)
        return (safeCount * safeSize + (safeCount - 1) * safeSpacing, safeSize)
    }

    /// Build a horizontal row of editable monochrome icon layers for an ordered list of icon IDs.
    public static func rowElements(icons: [String], size: Int = 24, spacing: Int = 4,
                                   x: Int = 8, y: Int = 8, invert: Bool = false) -> [Template.Element] {
        let valid = icons.filter { Icons.find($0) != nil }
        guard !valid.isEmpty else { return [] }
        let safeSize = allowedSizes.last(where: { $0 <= size }) ?? 16
        let safeSpacing = max(0, min(allowedSpacing.upperBound, spacing))
        return valid.enumerated().map { index, name in
            .icon(.init(x: x + index * (safeSize + safeSpacing), y: y, size: safeSize,
                        name: name, invert: invert ? true : nil))
        }
    }

    /// Build a repeated monochrome rating row (e.g. 3 chili peppers) as editable icon layers.
    public static func ratingElements(icon: String, count: Int, size: Int = 24, spacing: Int = 4,
                                      x: Int = 8, y: Int = 8, invert: Bool = false) -> [Template.Element] {
        let clampedCount = min(allowedCounts.upperBound, max(allowedCounts.lowerBound, count))
        return rowElements(icons: Array(repeating: icon, count: clampedCount),
                           size: size, spacing: spacing, x: x, y: y, invert: invert)
    }
}
