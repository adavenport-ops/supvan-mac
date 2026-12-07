// Quick Label: text in, a ready-to-print template out. Picks the largest bold
// face whose lines fit the 96-dot head with a 4-dot margin, then a label length
// that holds the text, in whole millimetres. Used by the app's Quick Label
// panel and by `e11print quick`.

import Foundation
import SupvanCore

public enum QuickLabel {
    public static let margin = 4
    public static let maxLines = 3
    public static let maxCharacters = 200

    public struct IconToken: Equatable, Sendable {
        public let query: String
        public let range: Range<String.Index>
    }

    public enum PasteKind: Equatable, Sendable {
        case url(URL)
        case wifi(ssid: String, payload: String)
        case multiline([String])
        case plainText(String)
    }

    public struct PasteSuggestion: Equatable, Sendable {
        public let kind: PasteKind
        public let rawText: String
        public let suggestedTitle: String
        public let qrPayload: String?
    }

    /// Normalize CRLF/CR line endings and cap at `maxLines` lines.
    public static func normalizedLines(_ text: String, maxLines: Int = maxLines) -> [String] {
        let unified = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        return Array(unified.split(separator: "\n", omittingEmptySubsequences: false).prefix(max(1, maxLines)).map(String.init))
    }

    /// Join normalized lines with LF, preserving up to `maxLines` lines.
    public static func normalizedText(_ text: String, maxLines: Int = maxLines) -> String {
        normalizedLines(text, maxLines: maxLines).joined(separator: "\n")
    }

    /// Parse a trailing `:query` icon token separated by start-of-string or whitespace.
    /// Does not match colons inside URLs (`https://...`) or timestamps (`12:30`).
    public static func activeIconToken(in text: String) -> IconToken? {
        guard let colon = text.lastIndex(of: ":") else { return nil }
        if colon > text.startIndex {
            let before = text[text.index(before: colon)]
            guard before.isWhitespace || before.isNewline else { return nil }
        }
        let after = text.index(after: colon)
        guard after < text.endIndex else { return nil }
        let query = String(text[after...])
        guard query.count >= 2,
              query.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
            return nil
        }
        return IconToken(query: query, range: colon..<text.endIndex)
    }

    /// Top icon matches for an active `:query` token in Quick Label text.
    public static func iconSuggestions(for text: String, limit: Int = 5) -> (token: IconToken, matches: [IconMatch])? {
        guard let token = activeIconToken(in: text) else { return nil }
        let matches = Icons.search(token.query, limit: limit)
        guard !matches.isEmpty else { return nil }
        return (token, matches)
    }

    /// Remove an inline `:query` token cleanly after picking an icon.
    public static func removingIconToken(_ token: IconToken, from text: String) -> String {
        var result = text
        let start = token.range.lowerBound
        result.removeSubrange(token.range)
        if start > result.startIndex {
            let prev = result.index(before: start)
            if result[prev] == " " || result[prev] == "\t" {
                result.remove(at: prev)
            }
        }
        return result
    }

    /// Classify pasted clipboard text without modifying regular plain text.
    public static func classifyPaste(_ raw: String) -> PasteSuggestion {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = strictWebURL(from: trimmed) {
            return PasteSuggestion(
                kind: .url(url),
                rawText: trimmed,
                suggestedTitle: readableTitle(for: url),
                qrPayload: trimmed
            )
        }
        if let ssid = wifiSSID(from: trimmed) {
            return PasteSuggestion(
                kind: .wifi(ssid: ssid, payload: trimmed),
                rawText: trimmed,
                suggestedTitle: "Wi-Fi\n\(ssid)",
                qrPayload: trimmed
            )
        }
        let nonEmptyLines = normalizedLines(trimmed, maxLines: maxLines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if nonEmptyLines.count >= 2 {
            return PasteSuggestion(
                kind: .multiline(nonEmptyLines),
                rawText: trimmed,
                suggestedTitle: nonEmptyLines.joined(separator: "\n"),
                qrPayload: nil
            )
        }
        return PasteSuggestion(
            kind: .plainText(trimmed),
            rawText: trimmed,
            suggestedTitle: trimmed,
            qrPayload: nil
        )
    }

    /// Build an explicit URL-to-QR Quick Label template from a valid http(s) URL.
    /// Returns nil when the input is not a web URL so callers preserve regular text and queue state.
    public static func urlQRTemplate(for rawURL: String,
                                     title: String? = nil,
                                     lengthMM: Int? = nil,
                                     minMM: Int = 40,
                                     maxMM: Int = 120,
                                     icon: String? = nil) -> Template? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = strictWebURL(from: trimmed) else { return nil }
        let labelTitle: String
        if let explicit = title?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            labelTitle = explicit
        } else {
            labelTitle = readableTitle(for: url)
        }
        var t = template(labelTitle, lengthMM: lengthMM, minMM: minMM, maxMM: maxMM, icon: icon, qr: trimmed)
        t.name = labelTitle.replacingOccurrences(of: "\n", with: " ")
        t.summary = "Quick Label URL QR"
        return t
    }

    /// - Parameters:
    ///   - text: one to three lines ("\n" separated).
    ///   - lengthMM: fixed length; nil sizes the label to the text.
    ///   - minMM, maxMM: clamp for the automatic length.
    ///   - icon: optional icon name drawn at the left, 88 dots.
    ///   - qr: optional companion QR payload drawn at 88 dots (left when no icon, right when paired with an icon).
    public static func template(_ text: String,
                                lengthMM: Int? = nil,
                                minMM: Int = 20,
                                maxMM: Int = 120,
                                icon: String? = nil,
                                qr: String? = nil) -> Template {
        let lines = normalizedLines(text, maxLines: maxLines)
        let normalized = lines.joined(separator: "\n")
        let trimmedQR = qr?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeQR = (trimmedQR?.isEmpty == false) ? trimmedQR : nil
        let usableH = headDots - 2 * margin
        let font = BitmapFont.bold

        // Preserve exact existing geometry when no QR is requested.
        guard let qrPayload = activeQR else {
            let iconW = icon == nil ? 0 : 88 + margin
            let budget = (lengthMM ?? maxMM) * dotsPerMM - 2 * margin - iconW
            // Largest face whose lines fit the height and the length budget; the smallest face otherwise.
            let face = font.faces.reversed().first { f in
                lines.count * f.lineHeight <= usableH && lines.allSatisfy { f.width(of: $0) <= budget }
            } ?? font.faces[0]
            let textW = lines.map { face.width(of: $0) }.max() ?? 0
            let need = textW + 2 * margin + iconW + 2 * margin   // a little air at both ends
            let mm = lengthMM ?? min(maxMM, max(minMM, (need + dotsPerMM - 1) / dotsPerMM))
            let w = mm * dotsPerMM
            var els: [Template.Element] = []
            if let icon { els.append(.icon(.init(x: margin * 2, y: margin, size: 88, name: icon))) }
            let x = margin * 2 + iconW
            els.append(.text(.init(x: x, y: margin, w: w - x - margin * 2, h: usableH, text: normalized,
                                   size: face.pixelSize, align: icon == nil ? .center : .left, fit: true)))
            return Template(name: "Quick label", lengthMM: mm, elements: els, summary: "Quick Label", tape: "continuous")
        }

        let hasVisibleText = !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let qrSize = 88
        let qrW = qrSize + margin
        let iconW = icon == nil ? 0 : 88 + margin

        if !hasVisibleText && icon == nil {
            let mm = lengthMM ?? min(maxMM, max(minMM, (qrSize + 4 * margin + dotsPerMM - 1) / dotsPerMM))
            let w = mm * dotsPerMM
            let qrX = max(margin * 2, (w - qrSize) / 2)
            return Template(name: "Quick label",
                            lengthMM: mm,
                            elements: [.qr(.init(x: qrX, y: margin, size: qrSize, data: qrPayload, ecc: "L"))],
                            summary: "Quick Label",
                            tape: "continuous")
        }

        let sideW = qrW + iconW
        let budget = max(1, (lengthMM ?? maxMM) * dotsPerMM - 4 * margin - sideW)
        let face = font.faces.reversed().first { f in
            lines.count * f.lineHeight <= usableH && lines.allSatisfy { f.width(of: $0) <= budget }
        } ?? font.faces[0]
        let textW = hasVisibleText ? (lines.map { face.width(of: $0) }.max() ?? 0) : 0
        let need = textW + sideW + 4 * margin
        let mm = lengthMM ?? min(maxMM, max(minMM, (need + dotsPerMM - 1) / dotsPerMM))
        let w = mm * dotsPerMM

        var els: [Template.Element] = []
        if let icon {
            // Icon on left, QR on right, text between.
            els.append(.icon(.init(x: margin * 2, y: margin, size: 88, name: icon)))
            let qrX = max(margin * 2 + iconW, w - margin * 2 - qrSize)
            if hasVisibleText {
                let textX = margin * 2 + iconW
                let textBoxW = max(1, qrX - margin - textX)
                els.append(.text(.init(x: textX, y: margin, w: textBoxW, h: usableH, text: normalized,
                                       size: face.pixelSize, align: .left, fit: true)))
            }
            els.append(.qr(.init(x: qrX, y: margin, size: qrSize, data: qrPayload, ecc: "L")))
        } else {
            // QR on left, text to the right (matching url-qr rhythm).
            els.append(.qr(.init(x: margin * 2, y: margin, size: qrSize, data: qrPayload, ecc: "L")))
            let textX = margin * 2 + qrW
            els.append(.text(.init(x: textX, y: margin, w: max(1, w - textX - margin * 2), h: usableH, text: normalized,
                                   size: face.pixelSize, align: .left, fit: true)))
        }
        return Template(name: "Quick label", lengthMM: mm, elements: els, summary: "Quick Label", tape: "continuous")
    }

    // MARK: Paste Helpers

    private static func strictWebURL(from text: String) -> URL? {
        guard !text.isEmpty,
              !text.contains(where: { $0.isWhitespace || $0.isNewline }),
              let components = URLComponents(string: text),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty,
              let url = components.url else {
            return nil
        }
        return url
    }

    private static func readableTitle(for url: URL) -> String {
        let host = url.host ?? url.absoluteString
        let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        let rawPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !rawPath.isEmpty else { return cleanHost }
        let shortPath = rawPath.count > 24 ? String(rawPath.prefix(23)) + "…" : rawPath
        if cleanHost.count + 1 + shortPath.count <= 22 {
            return "\(cleanHost)/\(shortPath)"
        }
        return "\(cleanHost)\n/\(shortPath)"
    }

    private static func wifiSSID(from text: String) -> String? {
        guard text.uppercased().hasPrefix("WIFI:") else { return nil }
        let body = text.dropFirst(5)
        for part in body.split(separator: ";") {
            if part.hasPrefix("S:") || part.hasPrefix("s:") {
                let ssid = String(part.dropFirst(2))
                if !ssid.isEmpty { return ssid }
            }
        }
        return nil
    }
}
