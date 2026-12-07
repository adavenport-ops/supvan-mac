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
    public var icon: String?
    public var style: DraftStyle
    public var dateField: LabelDateField?
    public var embeddedArtwork: Template.Element.Image?

    public init(title: String = "", subtitle: String = "", qr: String = "", icon: String? = nil,
                style: DraftStyle = DraftStyle(), dateField: LabelDateField? = nil,
                embeddedArtwork: Template.Element.Image? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.qr = qr
        self.icon = icon
        self.style = style
        self.dateField = dateField
        self.embeddedArtwork = embeddedArtwork
    }

    /// Extract locked literal facts from an existing template when it contains concrete values
    /// (title, subtitle, date field, QR payload, catalogue icon or embedded artwork).
    /// Returns nil when the template has no extractable content.
    public static func fromExisting(_ template: Template, record: [String: String] = [:],
                                    dateContext: LabelDateContext = .init()) -> Self? {
        let resolvedRecord = TemplatePatch.resolvedRecord(for: template, values: record, fallbackToSamples: true)
        var texts: [Template.Element.Text] = []
        var dateField: LabelDateField?
        var qr = ""
        var icon: String?
        var artwork: Template.Element.Image?
        var framed = false
        var centred = false

        for element in template.elements {
            switch element {
            case .text(let t):
                if let df = t.dateField {
                    if dateField == nil { dateField = df }
                } else {
                    let filledText = Template.fill(t.text, resolvedRecord)
                    if !filledText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        var copy = t
                        copy.text = filledText
                        texts.append(copy)
                    }
                }
            case .qr(let q):
                if qr.isEmpty {
                    let filledQR = Template.fill(q.data, resolvedRecord)
                    if !filledQR.isEmpty { qr = filledQR }
                }
            case .icon(let i):
                if icon == nil {
                    let filledIcon = Template.fill(i.name, resolvedRecord)
                    if let (set, name) = Icons.find(filledIcon), set.id != "brands" {
                        icon = set.id == "home" ? "home:" + name : name
                    }
                }
            case .image(let img):
                if artwork == nil { artwork = img }
            case .box(let b) where b.fill != true:
                if b.w >= Int(Double(template.widthDots) * 0.8), b.h >= Int(Double(template.heightDots) * 0.7) {
                    framed = true
                }
            case .frame:
                framed = true
            default:
                continue
            }
        }

        // Order text layers top-to-bottom, then left-to-right so primary title comes first.
        texts.sort { a, b in
            if abs(a.y - b.y) > 4 { return a.y < b.y }
            if a.size != b.size { return a.size > b.size }
            return a.x < b.x
        }
        let title = texts.first?.text ?? ""
        let subtitle = texts.count > 1 ? texts[1].text : ""
        if let first = texts.first, first.align == .center { centred = true }

        guard !title.isEmpty || !subtitle.isEmpty || !qr.isEmpty || icon != nil || dateField != nil || artwork != nil else {
            return nil
        }
        return DescriptionDraft(
            title: title,
            subtitle: subtitle,
            qr: qr,
            icon: icon,
            style: DraftStyle(framed: framed, centred: centred),
            dateField: dateField,
            embeddedArtwork: artwork
        )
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
            let rest = String(prompt[prefix.upperBound...])
            let iconSuffix = rest.range(of: #"\s+(?:with|and)\s+(?:an?\s+)?(?:[a-z0-9-]+\s+icon|icon\s+of\s+(?:an?\s+)?[a-z0-9-]+)\s*[.!]?\s*$"#,
                                        options: [.regularExpression, .caseInsensitive])
            let title = String(rest[..<(iconSuffix?.lowerBound ?? rest.endIndex)]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty && !matches(#"\b(with|add|qr|subtitle|below|border|centered|centred|and)\b"#, title) {
                draft.title = title
                assigned.insert("title")
                directions = iconSuffix.map { String(rest[$0]) } ?? ""
            }
        }
        let wantsSubtitle = matches(#"\b(subtitle|second line|subheading)\b"#, directions)
        let wantsQR = matches(#"\bqr\b"#, directions)
        let removesSubtitle = matches(#"\b(no|without|remove)\s+(?:the\s+)?subtitle\b"#, directions)
        let removesQR = matches(#"\b(no|without|remove)\s+(?:the\s+)?qr\b"#, directions)
        if let content {
            let wantsTitle = titleCue != nil || matches(#"\b(title|titled|heading|first line|called|named|says|saying|reads|reading)\b"#, directions)
            let requests = [("title", content.title, (previous == nil && !matches(#"\bicon\b"#, directions)) || wantsTitle),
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
        if matches(#"\b(barcode|rotate|rotation|photos?|images?|logos?|italics?|right[ -]align(?:ed)?)\b"#, directions) {
            throw LabelError.template("This tool lays out text, borders, catalogue icons and QR codes. Use the designer for other layers and rotation.")
        }
        var recognised = !assigned.isEmpty
        if matches(#"\bicons?\b"#, directions) {
            draft.icon = try requestedIcon(in: directions)
            if assigned.isEmpty, let previous { draft.style = previous.style }
            recognised = true
        }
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
        if matches(#"\b(no|without|remove)\s+(?:the\s+)?date\b"#, directions) {
            draft.dateField = nil
            recognised = true
        } else if matches(#"\b(?:add|with|include)\s+(?:a\s+|the\s+)?(?:today['’]?s?\s+)?date\b"#, directions) {
            if draft.dateField == nil {
                draft.dateField = LabelDateField(format: .isoDate, daysOffset: 0)
            }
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
        guard !draft.title.isEmpty || !draft.qr.isEmpty || draft.icon != nil || draft.dateField != nil || draft.embeddedArtwork != nil else {
            throw LabelError.template("Include a title, date, QR value or artwork for this label.")
        }
        return draft
    }

    private static func draftIcon(_ name: String) -> (IconSet, String)? {
        guard let match = Icons.find(name), match.0.id != "brands" else { return nil }
        return match
    }

    /// Resolve a single named catalogue icon. Search hits are for browsing in the picker only.
    private static func requestedIcon(in directions: String) throws -> String? {
        let word = #"\bicons?\b"#
        let words = try NSRegularExpression(pattern: word, options: .caseInsensitive)
        let range = NSRange(directions.startIndex..., in: directions)
        guard words.numberOfMatches(in: directions, range: range) == 1 else {
            throw LabelError.template("Choose one icon for the draft. You can add more layers in the designer.")
        }
        if matches(#"\b(?:remove|clear|delete|drop|no|without)\s+(?:(?:the|an?|any)\s+)?(?:[\w-]+\s+)?icons?\b"#, directions) { return nil }
        let named = #"\bicon\s+(?:of|named|showing)\s+(?:(?:an?|the)\s+)?([a-z0-9:-]+)\b(?=\s*(?:$|[.,;]|\b(?:on|and|with|for|beside)\b))"#
        let before = #"\b([a-z0-9:-]+)\s+icon\b"#
        for pattern in [named, before] {
            let regex = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            guard let match = regex.firstMatch(in: directions, range: range),
                  let span = Range(match.range(at: 1), in: directions) else { continue }
            let name = directions[span].lowercased()
            if let (set, canonical) = draftIcon(name) { return set.id == "home" ? "home:" + canonical : canonical }
            if !["a", "an", "the", "add", "with"].contains(name) {
                throw LabelError.template("There is no household or Lucide icon named “\(name)”. Search the icon picker for a different one.")
            }
        }
        throw LabelError.template("Name one catalogue icon, for example “a cat icon”, or use the icon picker.")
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
        let nextClause = #"^(?:\s+(?:and|with|then|plus|add)\s+|\s*[,;]\s*)(?:(?:and|with|then|add)\s+)*(?:an?\s+|the\s+)?(?:subtitle|title|heading|subheading|second line|qr|border|frame|(?:[a-z0-9-]+\s+)?icon|cent(?:re|er)|left[ -]align)\b"#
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
    public func template(on original: Template, profile: ProtocolProfile,
                         dateContext: LabelDateContext = .init()) throws -> Template {
        let hasDate = dateField != nil
        let hasArtwork = embeddedArtwork != nil
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !qr.isEmpty || icon != nil || hasDate || hasArtwork else {
            throw LabelError.template("Enter a title, date, QR value or artwork.")
        }
        guard (5...Template.maximumLengthMM).contains(original.lengthMM), (8...headDots).contains(original.heightDots) else {
            throw LabelError.template("Invalid label dimensions.")
        }
        guard [title, subtitle, qr].allSatisfy({ $0.utf8.count <= 2048 }) else {
            throw LabelError.template("Keep each field within 2,048 bytes.")
        }
        let titleTranslation = MonochromeMarks.translate(title, font: .bold)
        let subtitleTranslation = MonochromeMarks.translate(subtitle, font: .regular)
        var unsupported: [Character] = []
        for glyph in titleTranslation.unsupportedGlyphs + subtitleTranslation.unsupportedGlyphs
            where !unsupported.contains(glyph) {
            unsupported.append(glyph)
        }
        guard unsupported.isEmpty else {
            let list = unsupported.prefix(6).map(String.init).joined(separator: " ")
            throw LabelError.template("The printer font cannot draw \(list). Edit the text or use supported emoji or artwork.")
        }
        let translatedMarks = titleTranslation.marks + subtitleTranslation.marks
        guard translatedMarks.count <= MonochromeMarks.maximumEmojiMarks else {
            throw LabelError.template("Use at most \(MonochromeMarks.maximumEmojiMarks) emoji marks on one described label.")
        }
        let resolvedTitle = titleTranslation.cleanedText
        let resolvedSubtitle = subtitleTranslation.cleanedText
        let formattedDate = try dateField?.value(in: dateContext)

        let edge = profile.edgeLoss
        let offsetY = (headDots - original.heightDots) / 2
        let top = max(0, edge.top - offsetY) + 1
        let bottom = original.heightDots - max(0, edge.bottom - (headDots - original.heightDots - offsetY)) - 1
        let left = edge.left + 1
        let right = original.widthDots - edge.right - 1
        let inset = style.framed ? 4 : 2
        let y = top + inset
        let h = bottom - top - 2 * inset
        var x = left + inset
        var w = right - left - 2 * inset
        guard w > 0, h > 0 else { throw LabelError.template("Choose a larger label for this layout.") }
        var elements: [Template.Element] = []
        if style.framed {
            elements.append(.box(.init(x: left, y: top, w: right - left, h: bottom - top, thickness: 1)))
        }
        let hasText = !resolvedTitle.isEmpty || !resolvedSubtitle.isEmpty || hasDate
        var textWords = [(resolvedTitle, BitmapFont.bold), (resolvedSubtitle, BitmapFont.regular)].flatMap { text, font in
            text.split(separator: " ").map { font.faces[0].width(of: String($0)) }
        }
        if let formattedDate {
            textWords.append(BitmapFont.regular.faces[0].width(of: formattedDate))
        }
        let textMinimum = textWords.max() ?? 0
        // The first 24-dot master preserves the detail of the catalogue's outline drawings.
        let iconGap = hasText ? 4 : 0
        let iconMinimum = icon == nil ? 0 : 24 + iconGap
        let artworkGap = (hasText || icon != nil) ? 4 : 0
        let artworkMinimum = embeddedArtwork.map { $0.bitmap.width + artworkGap } ?? 0
        let marksGap = 4
        let marksLeadGap = (hasText || icon != nil || hasArtwork) ? 4 : 0
        let marksMinimum = translatedMarks.isEmpty ? 0 : MonochromeMarks.rowDimensions(count: translatedMarks.count, size: 16, spacing: marksGap).width + marksLeadGap
        if !qr.isEmpty {
            let code = try QRCode.encode(text: qr)
            let scale = min(h, w - textMinimum - iconMinimum - artworkMinimum - marksMinimum) / (code.size + 8)
            if scale < 2 && (icon != nil || hasArtwork || !translatedMarks.isEmpty) {
                throw LabelError.template("The artwork and QR code need more room. Remove the artwork, shorten the data or choose a larger label.")
            }
            guard scale >= 2 else { throw LabelError.template("The QR data needs more space to scan. Shorten it or choose a larger label.") }
            let reserve = (code.size + 8) * scale
            let qrX = !hasText && icon == nil && !hasArtwork && translatedMarks.isEmpty ? x + (w - reserve) / 2 : x + w - reserve
            elements.append(.qr(.init(x: qrX + 4 * scale, y: y + (h - reserve) / 2 + 4 * scale,
                                      size: code.size * scale, data: qr)))
            w -= reserve
        }
        if let artwork = embeddedArtwork {
            guard artwork.bitmap.width <= w, artwork.bitmap.height <= h else {
                throw LabelError.template("The selected artwork (\(artwork.bitmap.width) × \(artwork.bitmap.height) dots) does not fit inside this layout.")
            }
            let artX = (hasText || icon != nil || !translatedMarks.isEmpty) ? x : x + (w - artwork.bitmap.width) / 2
            let artY = y + (h - artwork.bitmap.height) / 2
            var placed = artwork
            placed.x = artX
            placed.y = artY
            placed.rotation = nil
            elements.append(.image(placed))
            if hasText || icon != nil || !translatedMarks.isEmpty {
                x += artwork.bitmap.width + artworkGap
                w -= artwork.bitmap.width + artworkGap
            }
        }
        if let icon {
            guard let (set, name) = Self.draftIcon(icon) else {
                throw LabelError.template("Choose a household or Lucide icon.")
            }
            let limit = min(h, w - textMinimum - iconGap - marksMinimum, hasText || !qr.isEmpty || hasArtwork || !translatedMarks.isEmpty ? 48 : 88)
            guard let size = set.sizes.last(where: { $0 >= 24 && $0 <= limit }) else {
                throw LabelError.template("The icon needs at least 24 clear dots. Remove it or choose a larger label.")
            }
            let iconX = (hasText || !translatedMarks.isEmpty) ? x : x + (w - size) / 2
            elements.append(.icon(.init(x: iconX, y: y + (h - size) / 2, size: size, name: set.id == "home" ? "home:" + name : name)))
            x += size + iconGap
            w -= size + iconGap
        }
        if !translatedMarks.isEmpty {
            let maxSize = hasText ? 32 : 48
            let candidates = MonochromeMarks.allowedSizes.filter { $0 <= min(h, maxSize) }
            guard let markSize = candidates.last(where: { candidate in
                let rowW = MonochromeMarks.rowDimensions(count: translatedMarks.count, size: candidate, spacing: marksGap).width
                return rowW + (hasText ? 4 : 0) <= w - textMinimum
            }) else {
                throw LabelError.template("The translated marks need more room. Use fewer marks or choose a larger label.")
            }
            let row = MonochromeMarks.rowDimensions(count: translatedMarks.count, size: markSize, spacing: marksGap)
            let markX = hasText ? x + w - row.width : x + (w - row.width) / 2
            let markY = y + (h - markSize) / 2
            elements.append(contentsOf: MonochromeMarks.rowElements(icons: translatedMarks, size: markSize, spacing: marksGap, x: markX, y: markY))
            if hasText {
                w -= row.width + 4
            }
        }
        if hasText {
            guard w > 0 else { throw LabelError.template("Choose a longer label for text next to the QR code.") }
            let align: Template.HAlign = style.centred ? .center : .left
            let hasTitle = !resolvedTitle.isEmpty
            let hasSubtitle = !resolvedSubtitle.isEmpty
            if hasTitle && hasSubtitle, let dateField {
                let titleH = h * 5 / 9
                let bottomY = y + titleH
                let bottomH = h - titleH
                elements.append(.text(.init(x: x, y: y, w: w, h: titleH, text: resolvedTitle, size: 48,
                                            weight: .bold, align: align, fit: true)))
                let dateText = formattedDate ?? ""
                let dateFace = BitmapFont.regular.face(atMost: 16)
                let dateW = min(w / 2, dateFace.width(of: dateText) + 4)
                let subMinW = BitmapFont.regular.faces[0].width(of: resolvedSubtitle)
                if w - dateW - 6 >= max(24, min(subMinW, w / 2)) {
                    let subW = w - dateW - 6
                    elements.append(.text(.init(x: x, y: bottomY, w: subW, h: bottomH, text: resolvedSubtitle, size: 20,
                                                weight: .regular, align: align, fit: true)))
                    elements.append(.text(.init(x: x + subW + 6, y: bottomY, w: dateW, h: bottomH, text: "", size: 16,
                                                weight: .regular, align: .right, fit: true, dateField: dateField)))
                } else {
                    let subH = bottomH / 2
                    elements.append(.text(.init(x: x, y: bottomY, w: w, h: subH, text: resolvedSubtitle, size: 16,
                                                weight: .regular, align: align, fit: true)))
                    elements.append(.text(.init(x: x, y: bottomY + subH, w: w, h: bottomH - subH, text: "", size: 16,
                                                weight: .regular, align: align, fit: true, dateField: dateField)))
                }
            } else if hasTitle, let dateField {
                let titleH = h * 3 / 5
                elements.append(.text(.init(x: x, y: y, w: w, h: titleH, text: resolvedTitle, size: 48,
                                            weight: .bold, align: align, fit: true)))
                elements.append(.text(.init(x: x, y: y + titleH, w: w, h: h - titleH, text: "", size: 20,
                                            weight: .regular, align: align, fit: true, dateField: dateField)))
            } else if hasSubtitle, let dateField {
                let subH = h * 3 / 5
                elements.append(.text(.init(x: x, y: y, w: w, h: subH, text: resolvedSubtitle, size: 24,
                                            weight: .regular, align: align, fit: true)))
                elements.append(.text(.init(x: x, y: y + subH, w: w, h: h - subH, text: "", size: 20,
                                            weight: .regular, align: align, fit: true, dateField: dateField)))
            } else if let dateField {
                elements.append(.text(.init(x: x, y: y, w: w, h: h, text: "", size: 32,
                                            weight: .bold, align: align, fit: true, dateField: dateField)))
            } else {
                let split = resolvedTitle.isEmpty ? 0 : resolvedSubtitle.isEmpty ? h : h * 3 / 5
                if hasTitle {
                    elements.append(.text(.init(x: x, y: y, w: w, h: split, text: resolvedTitle, size: 48,
                                                weight: .bold, align: align, fit: true)))
                }
                if hasSubtitle {
                    elements.append(.text(.init(x: x, y: y + split, w: w, h: h - split, text: resolvedSubtitle, size: 24,
                                                weight: .regular, align: align, fit: true)))
                }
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
