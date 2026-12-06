import Foundation
import SupvanCore

/// The two presentation choices available to the description drafter.
public struct DraftStyle: Equatable, Sendable {
    public var framed: Bool
    public var centred: Bool

    public init(framed: Bool = false, centred: Bool = false) {
        self.framed = framed
        self.centred = centred
    }
}

/// A model can identify source text. Every proposed value is checked against the request before use.
public struct DraftContentSuggestion: Sendable {
    public let title: String?
    public let subtitle: String?
    public let qr: String?

    public init(title: String?, subtitle: String?, qr: String?) {
        self.title = title
        self.subtitle = subtitle
        self.qr = qr
    }
}

public struct DescriptionDraft: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var qr: String
    public var style: DraftStyle

    public init(title: String = "", subtitle: String = "", qr: String = "", style: DraftStyle = DraftStyle()) {
        self.title = title
        self.subtitle = subtitle
        self.qr = qr
        self.style = style
    }

    /// Explicit quotes have priority over a model's proposed source spans.
    public static func interpreting(_ prompt: String, previous: Self? = nil, suggested: DraftStyle? = nil,
                                    content: DraftContentSuggestion? = nil) throws -> Self {
        guard prompt.count <= 2000 else { throw LabelError.template("Keep the description under 2,001 characters.") }
        var draft = previous ?? Self()
        draft.style = suggested ?? draft.style
        var directions = ""
        var lead = ""
        var literal = ""
        var unquoted: [String] = []
        var closingQuote: Character?
        var assigned = Set<String>()
        for character in prompt {
            if let closing = closingQuote {
                if character != closing {
                    literal.append(character)
                    continue
                }
                let key: String
                if matches(#"\bqr(?:\s+code)?(?:\s+(?:with|for|of|to|containing|encoding|linking|data|payload|set|is|reads?|reading))*\s*[:=]?\s*$"#, lead) {
                    key = "qr"
                } else if matches(#"\b(?:subtitle|second line|below)(?:\s+(?:to|is|reading|reads?|saying))*\s*[:=]?\s*$"#, lead) {
                    key = "subtitle"
                } else if matches(#"\b(?:title|heading|first line)(?:\s+(?:to|is|reading|reads?|saying))*\s*[:=]?\s*$"#, lead) {
                    key = "title"
                } else {
                    key = assigned.contains("title") ? "subtitle" : "title"
                }
                guard assigned.insert(key).inserted else {
                    throw LabelError.template("Use one title, one subtitle and one QR value per label.")
                }
                guard !literal.isEmpty else { throw LabelError.template("Enter a value inside each pair of quotes.") }
                switch key {
                case "qr": draft.qr = literal
                case "subtitle": draft.subtitle = literal
                default: draft.title = literal
                }
                closingQuote = nil
                literal = ""
                lead = ""
                directions.append(" ")
            } else if character == "\"" || character == "“" {
                unquoted.append(lead)
                closingQuote = character == "“" ? "”" : "\""
            } else {
                lead.append(character)
                directions.append(character)
            }
        }
        unquoted.append(lead)
        guard closingQuote == nil else { throw LabelError.template("Close the quote around the label text or QR value.") }
        // The built-in interpreter accepts a bare title only when a cue separates it from directions.
        let cue = #"(?i)^\s*(?:(?:please\s+)?(?:make|create|design)\s+(?:me\s+)?(?:an?\s+)?)?(?:label\s+(?:that\s+says|reading|saying|for|called|named|titled)|(?:change|set)\s+(?:the\s+)?title\s+to|title:)\s+"#
        let titleCue = prompt.range(of: cue, options: .regularExpression)
        if assigned.isEmpty, let prefix = titleCue {
            let title = String(prompt[prefix.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty && !matches(#"\b(with|add|qr|subtitle|below|border|centered|centred|and)\b"#, title) {
                draft.title = title
                assigned.insert("title")
                directions = ""
            }
        }
        let wantsSubtitle = matches(#"\b(subtitle|second line|subheading)\b"#, directions)
        let wantsQR = matches(#"\bqr\b"#, directions)
        let removesSubtitle = matches(#"\b(no|without|remove)\s+(?:the\s+)?subtitle\b"#, directions)
        let removesQR = matches(#"\b(no|without|remove)\s+(?:the\s+)?qr\b"#, directions)
        if let content {
            let wantsTitle = titleCue != nil || matches(#"\b(title|titled|heading|first line|called|named|says|saying|reads|reading)\b"#, directions)
            let requests = [("title", content.title, previous == nil || wantsTitle),
                            ("subtitle", content.subtitle, wantsSubtitle && !removesSubtitle),
                            ("qr", content.qr, wantsQR && !removesQR)]
            for (key, value, requested) in requests {
                guard requested, !assigned.contains(key), let value, !value.isEmpty else { continue }
                // QR data must cover the entire token: decimal points, escapes and query markers
                // are part of the payload. Quotes support destinations with surrounding spaces.
                guard unquoted.contains(where: { wholeValue(value, for: key, in: $0) }) else {
                    throw LabelError.template("Put the exact \(key == "qr" ? "QR data" : key) in quotes so it can be copied verbatim.")
                }
                switch key {
                case "title": draft.title = value
                case "subtitle": draft.subtitle = value
                default: draft.qr = value
                }
                assigned.insert(key)
                directions = directions.replacingOccurrences(of: value, with: " ", options: .literal)
            }
        }
        if titleCue != nil && !assigned.contains("title") {
            throw LabelError.template("Put the label title in quotes so it can be copied verbatim.")
        }
        if wantsSubtitle, !removesSubtitle, !assigned.contains("subtitle") {
            throw LabelError.template("Put the subtitle in quotes after “subtitle” so it can be copied verbatim.")
        }
        if matches(#"\b(barcode|rotate|rotation|photos?|images?|logos?|icons?|italics?|right[ -]align(?:ed)?)\b"#, directions) {
            throw LabelError.template("This tool lays out text, borders and QR codes. Use the designer for other layers and rotation.")
        }
        var recognised = !assigned.isEmpty
        if matches(#"\b(borderless|unframed|plain)\b|\b(no|without|remove)\s+(?:the\s+|a\s+)?(border|frame)\b"#, directions) {
            draft.style.framed = false
            recognised = true
        } else if matches(#"\b(border|frame|framed|bordered)\b"#, directions) {
            draft.style.framed = true
            recognised = true
        }
        if matches(#"\bcent(er|re)(ed|d)?\b"#, directions) {
            draft.style.centred = true
            recognised = true
        } else if matches(#"\bleft(?:[ -]align(?:ed)?)?\b"#, directions) {
            draft.style.centred = false
            recognised = true
        }
        if removesSubtitle {
            draft.subtitle = ""
            recognised = true
        }
        if wantsQR, !assigned.contains("qr") {
            if removesQR {
                draft.qr = ""
                recognised = true
            } else {
                throw LabelError.template("Put the exact QR value in quotes after “QR for”, or enter it in the QR field.")
            }
        }
        guard recognised || (previous != nil && suggested != nil && suggested != previous?.style) else {
            throw LabelError.template("Quote the text to print, or request a border or centred text. For example, Label “Spare keys”.")
        }
        guard !draft.title.isEmpty || !draft.qr.isEmpty else {
            throw LabelError.template("Include a quoted title or QR value for this label.")
        }
        return draft
    }

    /// A suggested value must occupy its own complete clause. Match bytes first so case, escapes
    /// and Unicode normalisation all survive. If a sentence has no clear boundaries, ask for quotes.
    private static func wholeValue(_ value: String, for key: String, in source: String) -> Bool {
        let cue: String
        switch key {
        case "title":
            cue = #"\b(?:label\s+(?:for|that\s+(?:says|reads)|called|named|titled|reading|saying)|(?:title|heading|first line)(?:\s+(?:to|is|of|should be|reading|saying))?)\s*[:=]?\s*$"#
        case "subtitle":
            cue = #"\b(?:subtitle|subheading|second line)(?:\s+(?:to|is|of|should be|reading|saying))?\s*[:=]?\s*$"#
        default:
            cue = #"\bqr(?:\s+code)?(?:\s+(?:with|for|of|to|containing|encoding|linking|that|points|links|data|payload|set|is|reads?|reading))*\s*[:=]?\s*$"#
        }
        let nextClause = #"^(?:\s+(?:and|with|then|plus|add)\s+|\s*[,;]\s*)(?:(?:and|with|then|add)\s+)*(?:an?\s+|the\s+)?(?:subtitle|title|heading|subheading|second line|qr|border|frame|cent(?:re|er)|left[ -]align)\b"#
        let data = Data(source.utf8)
        let needle = Data(value.utf8)
        var start = 0
        while start < data.count, let range = data.range(of: needle, in: start..<data.count) {
            let prefix = String(decoding: data[..<range.lowerBound], as: UTF8.self)
            let suffix = String(decoding: data[range.upperBound...], as: UTF8.self)
            // Require separation from the cue (“QR forbin” is not a QR request for “bin”).
            let boundary = prefix.last.map { $0.isWhitespace || $0 == ":" || $0 == "=" } ?? false
            if boundary, matches(cue, prefix),
               suffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || matches(nextClause, suffix) {
                return true
            }
            start = range.lowerBound + 1
        }
        return false
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Sizes layers inside the actual printable region. QR codes reserve four clear modules on each edge.
    public func template(on original: Template, profile: ProtocolProfile) throws -> Template {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !qr.isEmpty else {
            throw LabelError.template("Enter a title or QR value.")
        }
        guard (5...Template.maximumLengthMM).contains(original.lengthMM), (8...headDots).contains(original.heightDots) else {
            throw LabelError.template("Invalid label dimensions.")
        }
        guard [title, subtitle, qr].allSatisfy({ $0.utf8.count <= 2048 }) else {
            throw LabelError.template("Keep each field within 2,048 bytes.")
        }
        for (text, font) in [(title, BitmapFont.bold), (subtitle, BitmapFont.regular)] {
            guard let face = font.faces.first, text.allSatisfy({ c in
                c.unicodeScalars.count == 1 && c.unicodeScalars.allSatisfy { face.glyphs[$0.value] != nil }
            }) else {
                throw LabelError.template("The printer font cannot draw one or more characters. Edit the text or use artwork.")
            }
        }
        let edge = profile.edgeLoss
        let offsetY = (headDots - original.heightDots) / 2
        let top = max(0, edge.top - offsetY) + 1
        let bottom = original.heightDots - max(0, edge.bottom - (headDots - original.heightDots - offsetY)) - 1
        let left = edge.left + 1
        let right = original.widthDots - edge.right - 1
        let inset = style.framed ? 4 : 2
        let y = top + inset
        let h = bottom - top - 2 * inset
        let x = left + inset
        var w = right - left - 2 * inset
        guard w > 0, h > 0 else { throw LabelError.template("Choose a larger label for this layout.") }
        var elements: [Template.Element] = []
        if style.framed {
            elements.append(.box(.init(x: left, y: top, w: right - left, h: bottom - top, thickness: 1)))
        }
        if !qr.isEmpty {
            let code = try QRCode.encode(text: qr)
            let textMinimum = [(title, BitmapFont.bold), (subtitle, BitmapFont.regular)].flatMap { text, font in
                text.split(separator: " ").map { font.faces[0].width(of: String($0)) }
            }.max() ?? 0
            let scale = min(h, w - textMinimum) / (code.size + 8)
            guard scale >= 2 else { throw LabelError.template("The QR data needs more space to scan. Shorten it or choose a larger label.") }
            let reserve = (code.size + 8) * scale
            let qrX = title.isEmpty && subtitle.isEmpty ? x + (w - reserve) / 2 : x + w - reserve
            elements.append(.qr(.init(x: qrX + 4 * scale, y: y + (h - reserve) / 2 + 4 * scale,
                                      size: code.size * scale, data: qr)))
            w -= reserve
        }
        if !title.isEmpty || !subtitle.isEmpty {
            guard w > 0 else { throw LabelError.template("Choose a longer label for text next to the QR code.") }
            let split = title.isEmpty ? 0 : subtitle.isEmpty ? h : h * 3 / 5
            let align: Template.HAlign = style.centred ? .center : .left
            if !title.isEmpty {
                elements.append(.text(.init(x: x, y: y, w: w, h: split, text: title, size: 48,
                                            weight: .bold, align: align, fit: true)))
            }
            if !subtitle.isEmpty {
                elements.append(.text(.init(x: x, y: y + split, w: w, h: h - split, text: subtitle, size: 24,
                                            weight: .regular, align: align, fit: true)))
            }
        }
        var template = original
        template.elements = elements
        guard template.fields.isEmpty else {
            throw LabelError.template("Field placeholders in double braces are expanded by the designer. Enter literal label data here.")
        }
        return template
    }
}
