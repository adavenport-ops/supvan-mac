// Deterministic on-device layout alternatives for Describe a Label and Scoped Draft Edit.
// Reuses the local Renderer, LabelLayout, BitmapFont and ScanPreflight engines so every
// alternative shows exact 1-bit printer dots, measured dot heights, actual scan warnings,
// approximate reading-distance guidance, and strict verification that locked literal facts
// (title, subtitle, date, QR payload, barcode data, icons and embedded artwork) are never
// fabricated or silently substituted.
//
// Pure Foundation + SupvanCore; builds and tests identically on macOS and Linux.

import Foundation
import SupvanCore

public enum DesignVariants {
    /// Explicit honesty notice shown wherever approximate reading distance is reported.
    public static let approximateReadDistanceDisclaimer =
        "Read distance is approximate and depends on eyesight, lighting, tape finish and thermal burn density."

    public enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case keepCurrent = "keep-current"
        case balanced = "balanced"
        case framedCentred = "framed-centred"
        case highContrast = "high-contrast"
        case bilingualPair = "bilingual-pair"
        case distanceArmsLength = "distance-arms-length"
        case distanceShelf = "distance-shelf"

        public var id: String { rawValue }

        public var defaultTitle: String {
            switch self {
            case .keepCurrent: return "Keep Current"
            case .balanced: return "Balanced"
            case .framedCentred: return "Framed Centred"
            case .highContrast: return "High-Contrast"
            case .bilingualPair: return "Bilingual Pair"
            case .distanceArmsLength: return "Arm’s Length"
            case .distanceShelf: return "Shelf Glance"
            }
        }
    }

    /// Measured typography metrics taken from the exact BitmapFont face and glyphs drawn by Renderer.
    public struct TextMeasurement: Equatable, Sendable, Identifiable {
        public var id: String { "text-\(layerIndex)" }
        public let layerIndex: Int
        public let role: String
        public let literalText: String
        public let fontFamily: FontFamily
        public let weight: FontWeight
        public let resolvedPixelSize: Int
        public let capHeightDots: Int
        public let inkHeightDots: Int
        public let lineCount: Int
        public let isClipped: Bool

        public var capHeightMM: Double { Double(capHeightDots) / Double(dotsPerMM) }
        public var inkHeightMM: Double { Double(inkHeightDots) / Double(dotsPerMM) }

        /// Approximate comfortable reading distance in metres (~1:200 cap-height-to-distance ratio).
        /// Always accompanied by `DesignVariants.approximateReadDistanceDisclaimer`.
        public var approximateReadDistanceMeters: Double {
            (capHeightMM / 5.0 * 10.0).rounded() / 10.0
        }

        public var approximateReadDistanceLabel: String {
            let metres = max(0.1, approximateReadDistanceMeters)
            return String(format: "~%.1f m approx.", metres)
        }

        public var measuredDotsSummary: String {
            let mm = String(format: "%.1f", capHeightMM)
            return "\(resolvedPixelSize) px (\(capHeightDots) dots / \(mm) mm cap, \(inkHeightDots) dots ink · \(approximateReadDistanceLabel))"
        }
    }

    /// Immutable facts locked by the user or carried from the open label.
    public struct LockedFacts: Equatable, Sendable {
        public var title: String
        public var subtitle: String
        public var dateField: LabelDateField?
        public var qrPayload: String?
        public var barcodeData: String?
        public var iconName: String?
        public var translatedMarkIcons: [String]
        public var embeddedArtworks: [PackedBitmap]

        public init(title: String = "", subtitle: String = "", dateField: LabelDateField? = nil,
                    qrPayload: String? = nil, barcodeData: String? = nil, iconName: String? = nil,
                    translatedMarkIcons: [String] = [], embeddedArtworks: [PackedBitmap] = []) {
            self.title = title
            self.subtitle = subtitle
            self.dateField = dateField
            self.qrPayload = qrPayload
            self.barcodeData = barcodeData
            self.iconName = iconName
            self.translatedMarkIcons = translatedMarkIcons
            self.embeddedArtworks = embeddedArtworks
        }

        public var summaryBadges: [String] {
            var badges: [String] = []
            if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                badges.append("Title “\(title.prefix(24))\(title.count > 24 ? "…" : "")”")
            }
            if !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                badges.append("Subtitle “\(subtitle.prefix(24))\(subtitle.count > 24 ? "…" : "")”")
            }
            if let dateField {
                let offsetText = dateField.daysOffset == 0 ? "" : (dateField.daysOffset > 0 ? " +\(dateField.daysOffset)d" : " \(dateField.daysOffset)d")
                badges.append("Date (\(dateField.format.rawValue)\(offsetText))")
            }
            if let qrPayload, !qrPayload.isEmpty {
                badges.append("QR “\(qrPayload.prefix(22))\(qrPayload.count > 22 ? "…" : "")”")
            }
            if let barcodeData, !barcodeData.isEmpty {
                badges.append("Barcode “\(barcodeData.prefix(22))”")
            }
            if let iconName, !iconName.isEmpty {
                badges.append("Icon “\(iconName)”")
            }
            if !embeddedArtworks.isEmpty {
                let count = embeddedArtworks.count
                badges.append(count == 1 ? "Selected artwork" : "\(count) artworks")
            }
            return badges
        }
    }

    public struct FactVerification: Equatable, Sendable {
        public let titlePreserved: Bool
        public let subtitlePreserved: Bool
        public let datePreserved: Bool
        public let qrPreserved: Bool
        public let barcodePreserved: Bool
        public let artworkPreserved: Bool

        public var allPreserved: Bool {
            titlePreserved && subtitlePreserved && datePreserved && qrPreserved && barcodePreserved && artworkPreserved
        }
    }

    /// Explains honestly why a preset (such as Shelf Glance or Bilingual Pair) was excluded.
    public struct UnavailablePreset: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public let title: String
        public let reason: String
        public var id: String { kind.rawValue }

        public init(kind: Kind, title: String, reason: String) {
            self.kind = kind
            self.title = title
            self.reason = reason
        }
    }

    /// One visually comparable on-device layout alternative with rendered 1-bit proof and metrics.
    public struct Variant: Equatable, Sendable, Identifiable {
        public let id: String
        public let kind: Kind
        public let title: String
        public let summary: String
        public let changesFromBaseline: [String]
        public let template: Template
        public let bitmap: Bitmap
        public let printed: Bitmap
        public let textMeasurements: [TextMeasurement]
        public let renderWarnings: [String]
        public let scanReport: ScanPreflight.Report?
        public let verification: FactVerification

        public var scanWarnings: [String] { scanReport?.warnings ?? [] }

        public var allWarnings: [String] {
            var merged: [String] = []
            for w in renderWarnings + scanWarnings where !merged.contains(w) {
                merged.append(w)
            }
            return merged
        }

        public var hasBlockingIssues: Bool {
            if !renderWarnings.isEmpty { return true }
            if let report = scanReport, report.status == .fail { return true }
            return false
        }

        public var primaryTextMeasurement: TextMeasurement? {
            textMeasurements.first { $0.role != "Date" } ?? textMeasurements.first
        }

        public var accessibilityDescription: String {
            var parts: [String] = [title, summary]
            if let primary = primaryTextMeasurement {
                parts.append("Primary text \(primary.measuredDotsSummary)")
            }
            if textMeasurements.count > 1 {
                for extra in textMeasurements.dropFirst() {
                    parts.append("\(extra.role) \(extra.resolvedPixelSize) px, \(extra.capHeightDots) dots cap height")
                }
            }
            if allWarnings.isEmpty {
                if let report = scanReport, report.hasCodes {
                    parts.append("No layout or scan warnings")
                } else {
                    parts.append("No layout warnings")
                }
            } else {
                parts.append("\(allWarnings.count) warning\(allWarnings.count == 1 ? "" : "s"): \(allWarnings.joined(separator: "; "))")
            }
            parts.append(DesignVariants.approximateReadDistanceDisclaimer)
            return parts.joined(separator: ". ")
        }
    }

    /// Full comparison bundle returned to Describe a Label or Scoped Draft Edit.
    public struct Comparison: Equatable, Sendable {
        public let lockedFacts: LockedFacts
        public let variants: [Variant]
        public let unavailablePresets: [UnavailablePreset]
        public let readDistanceDisclaimer: String

        public var defaultSelectionID: String {
            variants.first { $0.kind != .keepCurrent }?.id ?? variants.first?.id ?? Kind.keepCurrent.rawValue
        }
    }

    // MARK: Measured typography helpers

    /// Measure the exact glyph height in dots of a single character (such as `'H'`) in `face`.
    public static func glyphInkHeightDots(character: Character, in face: FontFace) -> Int {
        guard let glyph = face.glyph(character), glyph.width > 0, glyph.height > 0 else { return 0 }
        var minY = glyph.height
        var maxY = -1
        for y in 0..<glyph.height {
            for x in 0..<glyph.width where glyph.ink(x, y) {
                if y < minY { minY = y }
                if y > maxY { maxY = y }
                break
            }
        }
        return maxY >= minY ? (maxY - minY + 1) : 0
    }

    /// Measure the exact rendered vertical dot span across all inked glyphs of a single line of `text`.
    public static func lineInkHeightDots(for line: String, in face: FontFace) -> Int {
        var minTop = Int.max
        var maxBottom = Int.min
        for ch in line where !ch.isWhitespace {
            guard let glyph = face.glyph(ch), glyph.width > 0, glyph.height > 0 else { continue }
            var firstRow = -1
            var lastRow = -1
            for y in 0..<glyph.height {
                var rowHasInk = false
                for x in 0..<glyph.width where glyph.ink(x, y) {
                    rowHasInk = true
                    break
                }
                if rowHasInk {
                    if firstRow == -1 { firstRow = y }
                    lastRow = y
                }
            }
            if firstRow >= 0 {
                minTop = min(minTop, glyph.yOffset + firstRow)
                maxBottom = max(maxBottom, glyph.yOffset + lastRow + 1)
            }
        }
        guard minTop < maxBottom else { return 0 }
        return maxBottom - minTop
    }

    /// Measure a resolved text layer using the exact face-selection and wrapping logic as `Renderer.drawText`.
    public static func measureText(_ element: Template.Element.Text, layerIndex: Int, role: String) -> TextMeasurement {
        let family = element.font ?? .sans
        let weight = element.weight ?? .bold
        let font = BitmapFont.named(family, weight)
        var face = font.face(atMost: element.size)
        var lines = Renderer.wrap(element.text, face: face, width: element.w)
        func fits(_ f: FontFace, _ ls: [String]) -> Bool {
            ls.count * f.lineHeight <= element.h && ls.allSatisfy { f.width(of: $0) <= element.w }
        }
        if element.fit == true {
            for candidate in font.faces.reversed() where candidate.pixelSize <= element.size {
                let ls = Renderer.wrap(element.text, face: candidate, width: element.w)
                face = candidate
                lines = ls
                if fits(candidate, ls) { break }
            }
        }
        let capDots = glyphInkHeightDots(character: "H", in: face)
        let inkDots = lines.map { lineInkHeightDots(for: $0, in: face) }.max() ?? 0
        return TextMeasurement(
            layerIndex: layerIndex,
            role: role,
            literalText: element.text,
            fontFamily: family,
            weight: weight,
            resolvedPixelSize: face.pixelSize,
            capHeightDots: capDots,
            inkHeightDots: inkDots,
            lineCount: lines.count,
            isClipped: !fits(face, lines)
        )
    }

    /// Measure every non-empty text and date layer in a template after field/date substitution.
    public static func measureAllText(in template: Template,
                                      record: [String: String] = [:],
                                      dateContext: LabelDateContext = .init(),
                                      bilingual: Bool = false) throws -> [TextMeasurement] {
        let filled = try template.filled(with: record, dateContext: dateContext)
        var nonDateOrdinal = 0
        var out: [TextMeasurement] = []
        for (idx, element) in filled.elements.enumerated() {
            guard case .text(let t) = element else { continue }
            guard !t.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let isDate: Bool
            if case .text(let raw) = template.elements[idx], raw.dateField != nil {
                isDate = true
            } else {
                isDate = false
            }
            let role: String
            if isDate {
                role = "Date"
            } else {
                nonDateOrdinal += 1
                if bilingual {
                    role = nonDateOrdinal == 1 ? "Language 1" : (nonDateOrdinal == 2 ? "Language 2" : "Text \(nonDateOrdinal)")
                } else {
                    role = nonDateOrdinal == 1 ? "Title" : (nonDateOrdinal == 2 ? "Subtitle" : "Text \(nonDateOrdinal)")
                }
            }
            out.append(measureText(t, layerIndex: idx, role: role))
        }
        return out
    }

    // MARK: Fact preservation verification

    /// Verify that `candidate` preserves every locked literal fact in `facts` with zero substitutions.
    public static func verifyPreservedFacts(in candidate: Template,
                                            against facts: LockedFacts,
                                            record: [String: String] = [:],
                                            dateContext: LabelDateContext = .init()) -> FactVerification {
        let rawTexts = candidate.elements.compactMap { el -> Template.Element.Text? in
            if case .text(let t) = el, t.dateField == nil { return t }
            return nil
        }
        let filledTexts = rawTexts.map { Template.fill($0.text, record) }

        let titleExpected = MonochromeMarks.translate(facts.title, font: .bold).cleanedText
        let subtitleExpected = MonochromeMarks.translate(facts.subtitle, font: .regular).cleanedText

        let titleOK: Bool = titleExpected.isEmpty
            || rawTexts.contains(where: { $0.text == titleExpected })
            || filledTexts.contains(where: { $0 == titleExpected })

        let subtitleOK: Bool = subtitleExpected.isEmpty
            || rawTexts.contains(where: { $0.text == subtitleExpected })
            || filledTexts.contains(where: { $0 == subtitleExpected })

        let dateOK: Bool
        if let expectedDate = facts.dateField {
            dateOK = candidate.elements.contains { el in
                if case .text(let t) = el { return t.dateField == expectedDate }
                return false
            }
        } else {
            dateOK = true
        }

        let qrOK: Bool
        if let expectedQR = facts.qrPayload, !expectedQR.isEmpty {
            let expectedBytes = Array(expectedQR.utf8)
            qrOK = candidate.elements.contains { el in
                guard case .qr(let q) = el else { return false }
                return Array(q.data.utf8) == expectedBytes || Array(Template.fill(q.data, record).utf8) == expectedBytes
            }
        } else {
            qrOK = true
        }

        let barcodeOK: Bool
        if let expectedBarcode = facts.barcodeData, !expectedBarcode.isEmpty {
            let expectedBytes = Array(expectedBarcode.utf8)
            barcodeOK = candidate.elements.contains { el in
                guard case .barcode(let b) = el else { return false }
                return Array(b.data.utf8) == expectedBytes || Array(Template.fill(b.data, record).utf8) == expectedBytes
            }
        } else {
            barcodeOK = true
        }

        let icons = candidate.elements.compactMap { el -> String? in
            if case .icon(let i) = el { return i.name }
            return nil
        }
        let iconOK: Bool
        if let expectedIcon = facts.iconName, !expectedIcon.isEmpty {
            iconOK = icons.contains(expectedIcon) || icons.contains { canonicalIcon($0) == canonicalIcon(expectedIcon) }
        } else {
            iconOK = true
        }

        var remainingMarks = icons
        var marksOK = true
        for mark in facts.translatedMarkIcons {
            if let idx = remainingMarks.firstIndex(of: mark) {
                remainingMarks.remove(at: idx)
            } else {
                marksOK = false
                break
            }
        }

        let candidateImages = candidate.elements.compactMap { el -> PackedBitmap? in
            if case .image(let img) = el { return img.bitmap }
            return nil
        }
        var remainingImages = candidateImages
        var imagesOK = true
        for expectedBitmap in facts.embeddedArtworks {
            if let idx = remainingImages.firstIndex(of: expectedBitmap) {
                remainingImages.remove(at: idx)
            } else {
                imagesOK = false
                break
            }
        }

        return FactVerification(
            titlePreserved: titleOK,
            subtitlePreserved: subtitleOK,
            datePreserved: dateOK,
            qrPreserved: qrOK,
            barcodePreserved: barcodeOK,
            artworkPreserved: iconOK && marksOK && imagesOK
        )
    }

    private static func canonicalIcon(_ name: String) -> String {
        guard let (set, canonical) = Icons.find(name) else { return name }
        return set.id == "home" ? "home:" + canonical : canonical
    }

    // MARK: 1. Alternatives for Describe a Label

    public static func forDescription(_ draft: DescriptionDraft,
                                      original: Template,
                                      profile: ProtocolProfile = .eSeries,
                                      dateContext: LabelDateContext = .init(),
                                      decoder: BarcodeDecoder? = nil) throws -> Comparison {
        let titleTr = MonochromeMarks.translate(draft.title, font: .bold)
        let subTr = MonochromeMarks.translate(draft.subtitle, font: .regular)
        let marks = titleTr.marks + subTr.marks
        let facts = LockedFacts(
            title: draft.title,
            subtitle: draft.subtitle,
            dateField: draft.dateField,
            qrPayload: draft.qr.isEmpty ? nil : draft.qr,
            barcodeData: nil,
            iconName: draft.icon,
            translatedMarkIcons: marks,
            embeddedArtworks: draft.embeddedArtwork.map { [$0.bitmap] } ?? []
        )

        var variants: [Variant] = []
        var unavailable: [UnavailablePreset] = []
        var seenBitmaps: [[UInt8]] = []

        // Always allow comparing against and keeping the existing open label when it has layers.
        if !original.elements.isEmpty {
            let existingRecord = TemplatePatch.resolvedRecord(for: original, values: [:], fallbackToSamples: true)
            if let keep = try? evaluateVariant(
                kind: .keepCurrent,
                title: Kind.keepCurrent.defaultTitle,
                summary: "Leave the open label unchanged (\(original.elements.count) layer\(original.elements.count == 1 ? "" : "s")).",
                changes: ["No changes applied"],
                template: original,
                baseline: original,
                facts: facts,
                record: existingRecord,
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                enforceFacts: false
            ) {
                variants.append(keep)
                seenBitmaps.append(keep.bitmap.data)
            }
        }

        // Baseline standard draft (exact DescriptionDraft.template output).
        let standardTemplate = try draft.template(on: original, profile: profile, dateContext: dateContext)
        let standardVariant = try evaluateVariant(
            kind: .balanced,
            title: Kind.balanced.defaultTitle,
            summary: draft.style.framed
                ? "Framed \(draft.style.centred ? "centred" : "left-aligned") Sans layout preserving every locked fact."
                : "Clean \(draft.style.centred ? "centred" : "left-aligned") Sans layout preserving every locked fact.",
            changes: describeDraftSummary(for: standardTemplate, kind: .balanced),
            template: standardTemplate,
            baseline: original.elements.isEmpty ? standardTemplate : original,
            facts: facts,
            record: [:],
            profile: profile,
            dateContext: dateContext,
            decoder: decoder,
            enforceFacts: true
        )
        variants.append(standardVariant)
        seenBitmaps.append(standardVariant.bitmap.data)

        let baselineForDiff = original.elements.isEmpty ? standardTemplate : original

        // Framed Centred variant
        if let framedTemplate = try? buildLayout(
            facts: facts,
            on: original,
            profile: profile,
            dateContext: dateContext,
            spec: .framedCentred,
            embeddedImage: draft.embeddedArtwork
        ) {
            if let v = try? evaluateVariant(
                kind: .framedCentred,
                title: Kind.framedCentred.defaultTitle,
                summary: "Rounded frame inside printable margins with centred typography.",
                changes: describeDiff(from: baselineForDiff, to: framedTemplate, extraNote: "Rounded printable-area frame, centred text"),
                template: framedTemplate,
                baseline: baselineForDiff,
                facts: facts,
                record: [:],
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                enforceFacts: true
            ), v.verification.allPreserved, !seenBitmaps.contains(v.bitmap.data) {
                variants.append(v)
                seenBitmaps.append(v.bitmap.data)
            }
        }

        // High-Contrast Inverted Header variant (Atkinson Hyperlegible Bold)
        if !titleTr.cleanedText.isEmpty,
           let contrastTemplate = try? buildLayout(
               facts: facts,
               on: original,
               profile: profile,
               dateContext: dateContext,
               spec: .highContrast,
               embeddedImage: draft.embeddedArtwork
           ) {
            if let v = try? evaluateVariant(
                kind: .highContrast,
                title: Kind.highContrast.defaultTitle,
                summary: "Inverted Hyperlegible header band for contrast; QR and artwork stay on clear paper.",
                changes: describeDiff(from: baselineForDiff, to: contrastTemplate, extraNote: "Atkinson Hyperlegible Bold on inverted header band"),
                template: contrastTemplate,
                baseline: baselineForDiff,
                facts: facts,
                record: [:],
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                enforceFacts: true
            ), v.verification.allPreserved, !seenBitmaps.contains(v.bitmap.data) {
                variants.append(v)
                seenBitmaps.append(v.bitmap.data)
            }
        }

        // Bilingual Pair variant (when both title and subtitle are present)
        if !titleTr.cleanedText.isEmpty && !subTr.cleanedText.isEmpty {
            switch buildBilingualLayout(facts: facts, on: original, profile: profile, dateContext: dateContext, embeddedImage: draft.embeddedArtwork) {
            case .success(let bilingualTemplate):
                if let v = try? evaluateVariant(
                    kind: .bilingualPair,
                    title: Kind.bilingualPair.defaultTitle,
                    summary: "Equal-weight bilingual pair in Atkinson Hyperlegible with 1-dot divider.",
                    changes: describeDiff(from: baselineForDiff, to: bilingualTemplate, extraNote: "Matched height and shared font size for both languages"),
                    template: bilingualTemplate,
                    baseline: baselineForDiff,
                    facts: facts,
                    record: [:],
                    profile: profile,
                    dateContext: dateContext,
                    decoder: decoder,
                    enforceFacts: true,
                    bilingual: true
                ), v.verification.allPreserved, !v.hasBlockingIssues, !seenBitmaps.contains(v.bitmap.data) {
                    variants.append(v)
                    seenBitmaps.append(v.bitmap.data)
                } else {
                    unavailable.append(.init(kind: .bilingualPair, title: Kind.bilingualPair.defaultTitle,
                                             reason: "Both lines could not fit cleanly at equal weight without clipping or scan warnings on \(original.lengthMM) mm."))
                }
            case .failure(let reason):
                unavailable.append(.init(kind: .bilingualPair, title: Kind.bilingualPair.defaultTitle, reason: reason.message))
            }
        }

        // Distance-based large-text presets (Arm's Length >= 32 px and Shelf Glance >= 48 px)
        if !titleTr.cleanedText.isEmpty {
            appendDistancePreset(
                kind: .distanceArmsLength,
                minimumTitlePX: 32,
                spec: .distanceArmsLength,
                facts: facts,
                original: original,
                baseline: baselineForDiff,
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                embeddedImage: draft.embeddedArtwork,
                variants: &variants,
                unavailable: &unavailable,
                seenBitmaps: &seenBitmaps
            )
            appendDistancePreset(
                kind: .distanceShelf,
                minimumTitlePX: 48,
                spec: .distanceShelf,
                facts: facts,
                original: original,
                baseline: baselineForDiff,
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                embeddedImage: draft.embeddedArtwork,
                variants: &variants,
                unavailable: &unavailable,
                seenBitmaps: &seenBitmaps
            )
        }

        return Comparison(
            lockedFacts: facts,
            variants: variants,
            unavailablePresets: unavailable,
            readDistanceDisclaimer: approximateReadDistanceDisclaimer
        )
    }

    // MARK: 2. Alternatives for Scoped Draft Edit

    public static func forScopedEdit(template: Template,
                                     selectedIndices: IndexSet,
                                     lockUnselectedPositions: Bool = true,
                                     record: [String: String] = [:],
                                     profile: ProtocolProfile = .eSeries,
                                     dateContext: LabelDateContext = .init(),
                                     decoder: BarcodeDecoder? = nil) throws -> Comparison {
        let previewRecord = TemplatePatch.resolvedRecord(for: template, values: record, fallbackToSamples: true)
        let extracted = extractTemplateFacts(from: template, record: previewRecord)
        let facts = extracted.facts

        var variants: [Variant] = []
        var unavailable: [UnavailablePreset] = []
        var seenBitmaps: [[UInt8]] = []

        // Always start with Keep Current (exact unchanged template).
        let keepCurrent = try evaluateVariant(
            kind: .keepCurrent,
            title: Kind.keepCurrent.defaultTitle,
            summary: "Keep the open design unchanged.",
            changes: ["No layers modified"],
            template: template,
            baseline: template,
            facts: facts,
            record: previewRecord,
            profile: profile,
            dateContext: dateContext,
            decoder: decoder,
            enforceFacts: true
        )
        variants.append(keepCurrent)
        seenBitmaps.append(keepCurrent.bitmap.data)

        let validSelection = Array(selectedIndices).filter { template.elements.indices.contains($0) }.sorted()
        let selectedTextIndices = validSelection.filter {
            if case .text(let t) = template.elements[$0], t.dateField == nil { return true }
            return false
        }
        let allNonDateTextIndices = template.elements.indices.filter {
            if case .text(let t) = template.elements[$0], t.dateField == nil { return true }
            return false
        }
        let shouldLockUnselected = lockUnselectedPositions && !validSelection.isEmpty && validSelection.count < template.elements.count

        if shouldLockUnselected {
            // Position-locked scoped alternatives: EVERY non-selected layer stays byte-for-byte identical.
            let textTargets = selectedTextIndices
            if !textTargets.isEmpty {
                // 1. Atkinson Hyperlegible (clear 0/O and 1/l/I) in place
                var hyper = template
                for idx in textTargets {
                    if case .text(var tx) = hyper.elements[idx] {
                        tx.font = .hyperlegible
                        tx.fit = true
                        hyper.elements[idx] = .text(tx)
                    }
                }
                appendScopedCandidate(
                    kind: .balanced,
                    title: "Hyperlegible In-Place",
                    summary: "Switch selected text to Atkinson Hyperlegible while keeping every other layer fixed.",
                    candidate: hyper, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )

                // 2. High-Contrast Inverted selected text in place
                var inverted = template
                for idx in textTargets {
                    if case .text(var tx) = inverted.elements[idx] {
                        tx.font = .hyperlegible
                        tx.weight = .bold
                        tx.invert = !(tx.invert == true)
                        tx.align = .center
                        tx.fit = true
                        inverted.elements[idx] = .text(tx)
                    }
                }
                appendScopedCandidate(
                    kind: .highContrast,
                    title: Kind.highContrast.defaultTitle,
                    summary: "Invert selected text with Hyperlegible Bold; unselected layers stay untouched.",
                    candidate: inverted, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )

                // 3. Bilingual Equal-Weight Pair if exactly 2 non-date text layers are selected
                if textTargets.count == 2 {
                    if let bilingual = try? buildScopedBilingualInPlace(template: template, pair: (textTargets[0], textTargets[1]), record: previewRecord) {
                        appendScopedCandidate(
                            kind: .bilingualPair,
                            title: Kind.bilingualPair.defaultTitle,
                            summary: "Lock both selected lines to one shared Hyperlegible size; unselected layers stay fixed.",
                            candidate: bilingual, baseline: template, facts: facts, record: previewRecord,
                            profile: profile, dateContext: dateContext, decoder: decoder,
                            bilingual: true, variants: &variants, seenBitmaps: &seenBitmaps
                        )
                    } else {
                        unavailable.append(.init(kind: .bilingualPair, title: Kind.bilingualPair.defaultTitle,
                                                 reason: "Selected text boxes cannot hold both lines at a shared unclipped size without moving other layers."))
                    }
                }

                // 4. Distance-based large-text presets inside the selected text layer(s)
                for (kind, targetPX) in [(Kind.distanceArmsLength, 32), (Kind.distanceShelf, 48)] {
                    var enlarged = template
                    var reachedTarget = false
                    var bestObservedPX = 0
                    for idx in textTargets {
                        if case .text(var tx) = enlarged.elements[idx] {
                            tx.font = .hyperlegible
                            tx.weight = .bold
                            tx.size = max(tx.size, kind == .distanceShelf ? 64 : 40)
                            tx.fit = true
                            enlarged.elements[idx] = .text(tx)
                            let resolved = Template.Element.Text(
                                x: tx.x, y: tx.y, w: tx.w, h: tx.h,
                                text: Template.fill(tx.text, previewRecord),
                                size: tx.size, weight: tx.weight, align: tx.align,
                                valign: tx.valign, fit: tx.fit, invert: tx.invert,
                                rotation: tx.rotation, dateField: tx.dateField, font: tx.font
                            )
                            let m = measureText(resolved, layerIndex: idx, role: "Title")
                            bestObservedPX = max(bestObservedPX, m.resolvedPixelSize)
                            if m.resolvedPixelSize >= targetPX && !m.isClipped {
                                reachedTarget = true
                            }
                        }
                    }
                    if reachedTarget {
                        appendScopedCandidate(
                            kind: kind,
                            title: kind.defaultTitle,
                            summary: "Larger Hyperlegible Bold text inside the selected box; unselected layers stay fixed.",
                            candidate: enlarged, baseline: template, facts: facts, record: previewRecord,
                            profile: profile, dateContext: dateContext, decoder: decoder,
                            variants: &variants, seenBitmaps: &seenBitmaps
                        )
                    } else {
                        unavailable.append(.init(
                            kind: kind,
                            title: kind.defaultTitle,
                            reason: "Selected text box fits up to \(bestObservedPX) px; unlock positions or enlarge the box to reach \(targetPX) px."
                        ))
                    }
                }
            } else {
                // Non-text layer selected while locking unselected positions: offer clean frame / printable-edge alignment alternatives.
                if let aligned = try? TemplatePatch.apply([.placeAtEdge(indices: validSelection, edge: .verticalCentre)],
                                                          to: template, record: previewRecord, profile: profile, dateContext: dateContext) {
                    appendScopedCandidate(
                        kind: .balanced,
                        title: "Centre Vertically",
                        summary: "Centre selected layer inside the printable band; unselected layers stay fixed.",
                        candidate: aligned.template, baseline: template, facts: facts, record: previewRecord,
                        profile: profile, dateContext: dateContext, decoder: decoder,
                        variants: &variants, seenBitmaps: &seenBitmaps
                    )
                }
                if let framed = try? TemplatePatch.apply([.setBorder(enabled: true, thickness: 2, inset: 1)],
                                                         to: template, record: previewRecord, profile: profile, dateContext: dateContext) {
                    appendScopedCandidate(
                        kind: .framedCentred,
                        title: Kind.framedCentred.defaultTitle,
                        summary: "Add a 2-dot printable-margin border while preserving every existing layer.",
                        candidate: framed.template, baseline: template, facts: facts, record: previewRecord,
                        profile: profile, dateContext: dateContext, decoder: decoder,
                        variants: &variants, seenBitmaps: &seenBitmaps
                    )
                }
            }
        } else if extracted.canReflowSafely {
            // Whole-label reflow preserving ALL locked raw facts (placeholders, date, QR, icon, embedded image) byte-for-byte.
            let rawFacts = extracted.rawFacts
            let embeddedImage = extracted.primaryImage

            // Balanced Sans
            if let balanced = try? buildLayout(
                facts: rawFacts, on: template, profile: profile, dateContext: dateContext,
                spec: .balanced, embeddedImage: embeddedImage, record: previewRecord
            ) {
                appendScopedCandidate(
                    kind: .balanced,
                    title: Kind.balanced.defaultTitle,
                    summary: "Balanced printable-area layout preserving all locked text, date, QR and artwork.",
                    candidate: balanced, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )
            }

            // Framed Centred
            if let framed = try? buildLayout(
                facts: rawFacts, on: template, profile: profile, dateContext: dateContext,
                spec: .framedCentred, embeddedImage: embeddedImage, record: previewRecord
            ) {
                appendScopedCandidate(
                    kind: .framedCentred,
                    title: Kind.framedCentred.defaultTitle,
                    summary: "Rounded printable-area frame with centred text; locked facts and artwork preserved.",
                    candidate: framed, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )
            }

            // High-Contrast Header
            if !rawFacts.title.isEmpty,
               let contrast = try? buildLayout(
                   facts: rawFacts, on: template, profile: profile, dateContext: dateContext,
                   spec: .highContrast, embeddedImage: embeddedImage, record: previewRecord
               ) {
                appendScopedCandidate(
                    kind: .highContrast,
                    title: Kind.highContrast.defaultTitle,
                    summary: "Inverted Hyperlegible header band; QR and artwork stay on clear paper.",
                    candidate: contrast, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )
            }

            // Bilingual Pair
            if !rawFacts.title.isEmpty && !rawFacts.subtitle.isEmpty {
                switch buildBilingualLayout(facts: rawFacts, on: template, profile: profile, dateContext: dateContext,
                                            embeddedImage: embeddedImage, record: previewRecord) {
                case .success(let bilingual):
                    appendScopedCandidate(
                        kind: .bilingualPair,
                        title: Kind.bilingualPair.defaultTitle,
                        summary: "Equal-weight bilingual pair in Atkinson Hyperlegible with 1-dot divider.",
                        candidate: bilingual, baseline: template, facts: facts, record: previewRecord,
                        profile: profile, dateContext: dateContext, decoder: decoder,
                        bilingual: true, variants: &variants, seenBitmaps: &seenBitmaps
                    )
                case .failure(let reason):
                    unavailable.append(.init(kind: .bilingualPair, title: Kind.bilingualPair.defaultTitle, reason: reason.message))
                }
            }

            // Distance presets
            if !rawFacts.title.isEmpty {
                appendDistancePreset(
                    kind: .distanceArmsLength, minimumTitlePX: 32, spec: .distanceArmsLength,
                    facts: rawFacts, verifyFacts: facts, original: template, baseline: template,
                    record: previewRecord, profile: profile, dateContext: dateContext, decoder: decoder,
                    embeddedImage: embeddedImage, variants: &variants, unavailable: &unavailable, seenBitmaps: &seenBitmaps
                )
                appendDistancePreset(
                    kind: .distanceShelf, minimumTitlePX: 48, spec: .distanceShelf,
                    facts: rawFacts, verifyFacts: facts, original: template, baseline: template,
                    record: previewRecord, profile: profile, dateContext: dateContext, decoder: decoder,
                    embeddedImage: embeddedImage, variants: &variants, unavailable: &unavailable, seenBitmaps: &seenBitmaps
                )
            }
        } else {
            // Complex multi-layer template (e.g. barcode + multiple images + >2 text layers):
            // Never drop any layer — vary typography and border non-destructively in place.
            if !allNonDateTextIndices.isEmpty {
                var hyper = template
                for idx in allNonDateTextIndices {
                    if case .text(var tx) = hyper.elements[idx] {
                        tx.font = .hyperlegible
                        tx.fit = true
                        hyper.elements[idx] = .text(tx)
                    }
                }
                appendScopedCandidate(
                    kind: .balanced,
                    title: "Hyperlegible Typography",
                    summary: "Switch text layers to Atkinson Hyperlegible while preserving all \(template.elements.count) layers.",
                    candidate: hyper, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )

                var highContrast = template
                if let primaryIdx = allNonDateTextIndices.first, case .text(var tx) = highContrast.elements[primaryIdx] {
                    tx.font = .hyperlegible
                    tx.weight = .bold
                    tx.invert = !(tx.invert == true)
                    tx.fit = true
                    highContrast.elements[primaryIdx] = .text(tx)
                }
                appendScopedCandidate(
                    kind: .highContrast,
                    title: Kind.highContrast.defaultTitle,
                    summary: "Emphasise primary text with inverted Hyperlegible Bold; all other layers preserved.",
                    candidate: highContrast, baseline: template, facts: facts, record: previewRecord,
                    profile: profile, dateContext: dateContext, decoder: decoder,
                    variants: &variants, seenBitmaps: &seenBitmaps
                )
            }
        }

        return Comparison(
            lockedFacts: facts,
            variants: variants,
            unavailablePresets: unavailable,
            readDistanceDisclaimer: approximateReadDistanceDisclaimer
        )
    }

    // MARK: Internal layout builders

    private enum LayoutSpec {
        case balanced
        case framedCentred
        case highContrast
        case distanceArmsLength
        case distanceShelf
    }

    private struct PresetUnavailableError: Error {
        let message: String
    }

    private static func buildLayout(facts: LockedFacts,
                                    on original: Template,
                                    profile: ProtocolProfile,
                                    dateContext: LabelDateContext,
                                    spec: LayoutSpec,
                                    embeddedImage: Template.Element.Image?,
                                    record: [String: String] = [:]) throws -> Template {
        let titleTr = MonochromeMarks.translate(Template.fill(facts.title, record), font: .bold)
        let subTr = MonochromeMarks.translate(Template.fill(facts.subtitle, record), font: .regular)
        let translatedMarks = facts.translatedMarkIcons.isEmpty ? (titleTr.marks + subTr.marks) : facts.translatedMarkIcons

        // Keep raw strings (including any {{field}} placeholders) when no emoji translation occurred.
        let rawTitle = titleTr.marks.isEmpty ? facts.title : titleTr.cleanedText
        let rawSubtitle = subTr.marks.isEmpty ? facts.subtitle : subTr.cleanedText
        let resolvedTitle = Template.fill(rawTitle, record)
        let resolvedSubtitle = Template.fill(rawSubtitle, record)
        let formattedDate = try facts.dateField?.value(in: dateContext)

        let edge = profile.edgeLoss
        let offsetY = (headDots - original.heightDots) / 2
        let top = max(0, edge.top - offsetY) + 1
        let bottom = original.heightDots - max(0, edge.bottom - (headDots - original.heightDots - offsetY)) - 1
        let left = edge.left + 1
        let right = original.widthDots - edge.right - 1

        var elements: [Template.Element] = []
        var x: Int
        var y: Int
        var w: Int
        var h: Int

        switch spec {
        case .framedCentred:
            let frame = Template.Element.Frame(
                x: left, y: top,
                w: max(Template.Element.Frame.minimumSide, right - left),
                h: max(Template.Element.Frame.minimumSide, bottom - top),
                style: .rounded,
                thickness: 2,
                followsLabel: true
            )
            elements.append(.frame(frame))
            let interior = frame.interior
            x = interior.x + 2
            y = interior.y + 1
            w = interior.w - 4
            h = interior.h - 2
        case .balanced, .highContrast:
            let inset = 2
            x = left + inset
            y = top + inset
            w = right - left - 2 * inset
            h = bottom - top - 2 * inset
        case .distanceArmsLength, .distanceShelf:
            // Maximise clear text height inside printable bounds without decorative frame waste.
            x = left + 1
            y = top
            w = right - left - 2
            h = bottom - top
        }

        guard w > 8, h > 8 else { throw LabelError.template("Choose a larger label for this layout.") }

        let hasText = !resolvedTitle.isEmpty || !resolvedSubtitle.isEmpty || facts.dateField != nil
        let fontFamily: FontFamily = (spec == .balanced) ? .sans : .hyperlegible
        let boldFont = BitmapFont.named(fontFamily, .bold)
        let regFont = BitmapFont.named(fontFamily, .regular)

        var textWords = [(resolvedTitle, boldFont), (resolvedSubtitle, regFont)].flatMap { text, font in
            text.split(separator: " ").map { font.faces[0].width(of: String($0)) }
        }
        if let formattedDate { textWords.append(regFont.faces[0].width(of: formattedDate)) }
        let textMinimum = textWords.max() ?? 0

        let iconGap = hasText ? 4 : 0
        let iconMinimum = facts.iconName == nil ? 0 : 24 + iconGap
        let artGap = (hasText || facts.iconName != nil) ? 4 : 0
        let artMinimum = embeddedImage.map { $0.bitmap.width + artGap } ?? 0
        let marksGap = 4
        let marksLeadGap = (hasText || facts.iconName != nil || embeddedImage != nil) ? 4 : 0
        let marksMinimum = translatedMarks.isEmpty ? 0 : MonochromeMarks.rowDimensions(count: translatedMarks.count, size: 16, spacing: marksGap).width + marksLeadGap

        // 1. Place locked QR with strict 4-module quiet zone (>= 2-dot modules)
        if let qrPayload = facts.qrPayload, !qrPayload.isEmpty {
            let resolvedQR = Template.fill(qrPayload, record)
            let code = try QRCode.encode(text: resolvedQR)
            let maxScale = min(h, w - textMinimum - iconMinimum - artMinimum - marksMinimum) / (code.size + 8)
            // For distance-shelf, use the smallest reliable 2-dot scale so the title gets maximum horizontal room.
            let scale: Int
            if spec == .distanceShelf, maxScale >= 2 {
                scale = 2
            } else {
                scale = maxScale
            }
            guard scale >= 2 else {
                throw LabelError.template("QR code needs at least 2-dot modules and a 4-module quiet zone.")
            }
            let reserve = (code.size + 8) * scale
            let qrX = !hasText && facts.iconName == nil && embeddedImage == nil && translatedMarks.isEmpty
                ? x + (w - reserve) / 2
                : x + w - reserve
            elements.append(.qr(.init(
                x: qrX + 4 * scale,
                y: y + (h - reserve) / 2 + 4 * scale,
                size: code.size * scale,
                data: qrPayload
            )))
            w -= reserve
        }

        // 2. Place locked embedded artwork at exact native 1:1 dots (never scaled)
        if let artwork = embeddedImage {
            guard artwork.bitmap.width <= w, artwork.bitmap.height <= h else {
                throw LabelError.template("Selected artwork (\(artwork.bitmap.width) × \(artwork.bitmap.height) dots) does not fit.")
            }
            let artX = (hasText || facts.iconName != nil || !translatedMarks.isEmpty) ? x : x + (w - artwork.bitmap.width) / 2
            let artY = y + (h - artwork.bitmap.height) / 2
            var placed = artwork
            placed.x = artX
            placed.y = artY
            placed.rotation = nil
            elements.append(.image(placed))
            if hasText || facts.iconName != nil || !translatedMarks.isEmpty {
                x += artwork.bitmap.width + artGap
                w -= artwork.bitmap.width + artGap
            }
        }

        // 3. Place locked catalogue icon at native stored size
        if let iconName = facts.iconName, !iconName.isEmpty {
            let resolvedIcon = Template.fill(iconName, record)
            guard let (set, canonical) = Icons.find(resolvedIcon), set.id != "brands" else {
                throw LabelError.template("Choose a household or Lucide icon.")
            }
            let maxCap: Int
            switch spec {
            case .distanceShelf: maxCap = 32
            case .distanceArmsLength: maxCap = 40
            default: maxCap = (hasText || facts.qrPayload != nil || embeddedImage != nil || !translatedMarks.isEmpty) ? 48 : 88
            }
            let limit = min(h, w - textMinimum - iconGap - marksMinimum, maxCap)
            guard let size = set.sizes.last(where: { $0 >= 24 && $0 <= limit }) else {
                throw LabelError.template("Icon needs at least 24 clear dots.")
            }
            let iconX = (hasText || !translatedMarks.isEmpty) ? x : x + (w - size) / 2
            let storedName = iconName.contains("{{") ? iconName : (set.id == "home" ? "home:" + canonical : canonical)
            elements.append(.icon(.init(x: iconX, y: y + (h - size) / 2, size: size, name: storedName)))
            x += size + iconGap
            w -= size + iconGap
        }

        // 4. Place translated emoji marks if present
        if !translatedMarks.isEmpty {
            let maxSize = hasText ? (spec == .distanceShelf ? 24 : 32) : 48
            let candidates = MonochromeMarks.allowedSizes.filter { $0 <= min(h, maxSize) }
            guard let markSize = candidates.last(where: { candidate in
                let rowW = MonochromeMarks.rowDimensions(count: translatedMarks.count, size: candidate, spacing: marksGap).width
                return rowW + (hasText ? 4 : 0) <= w - textMinimum
            }) else {
                throw LabelError.template("Translated marks need more room.")
            }
            let row = MonochromeMarks.rowDimensions(count: translatedMarks.count, size: markSize, spacing: marksGap)
            let markX = hasText ? x + w - row.width : x + (w - row.width) / 2
            let markY = y + (h - markSize) / 2
            elements.append(contentsOf: MonochromeMarks.rowElements(icons: translatedMarks, size: markSize, spacing: marksGap, x: markX, y: markY))
            if hasText { w -= row.width + 4 }
        }

        // 5. Place locked text & date layers according to layout spec
        if hasText {
            guard w > 8 else { throw LabelError.template("Not enough width remaining for text.") }
            let hasTitle = !resolvedTitle.isEmpty
            let hasSubtitle = !resolvedSubtitle.isEmpty
            let align: Template.HAlign
            switch spec {
            case .framedCentred, .highContrast: align = .center
            case .balanced, .distanceArmsLength, .distanceShelf: align = .left
            }
            let titleMaxSize: Int
            switch spec {
            case .distanceShelf, .highContrast: titleMaxSize = 64
            case .distanceArmsLength: titleMaxSize = 40
            case .balanced, .framedCentred: titleMaxSize = 48
            }
            let invertTitle = (spec == .highContrast)

            if hasTitle && hasSubtitle, let dateField = facts.dateField {
                let titleH: Int
                switch spec {
                case .distanceShelf: titleH = max(60, h * 2 / 3)
                case .distanceArmsLength: titleH = h * 3 / 5
                default: titleH = h * 5 / 9
                }
                let bottomY = y + titleH + (invertTitle ? 2 : 0)
                let bottomH = max(16, h - titleH - (invertTitle ? 2 : 0))
                elements.append(.text(.init(
                    x: x, y: y, w: w, h: titleH,
                    text: rawTitle, size: titleMaxSize, weight: .bold,
                    align: align, valign: .middle, fit: true,
                    invert: invertTitle ? true : nil, font: fontFamily
                )))
                let dateText = formattedDate ?? ""
                let dateFace = regFont.face(atMost: 16)
                let dateW = min(w / 2, dateFace.width(of: dateText) + 4)
                let subMinW = regFont.faces[0].width(of: resolvedSubtitle)
                if w - dateW - 6 >= max(24, min(subMinW, w / 2)) {
                    let subW = w - dateW - 6
                    elements.append(.text(.init(
                        x: x, y: bottomY, w: subW, h: bottomH,
                        text: rawSubtitle, size: 20, weight: .regular,
                        align: align == .center ? .left : align, valign: .middle, fit: true, font: fontFamily
                    )))
                    elements.append(.text(.init(
                        x: x + subW + 6, y: bottomY, w: dateW, h: bottomH,
                        text: "", size: 16, weight: .regular,
                        align: .right, valign: .middle, fit: true, dateField: dateField, font: fontFamily
                    )))
                } else {
                    let subH = bottomH / 2
                    elements.append(.text(.init(
                        x: x, y: bottomY, w: w, h: subH,
                        text: rawSubtitle, size: 16, weight: .regular,
                        align: align, valign: .middle, fit: true, font: fontFamily
                    )))
                    elements.append(.text(.init(
                        x: x, y: bottomY + subH, w: w, h: bottomH - subH,
                        text: "", size: 16, weight: .regular,
                        align: align, valign: .middle, fit: true, dateField: dateField, font: fontFamily
                    )))
                }
            } else if hasTitle && (hasSubtitle || facts.dateField != nil) {
                let titleH: Int
                switch spec {
                case .distanceShelf: titleH = min(h - 21, max(60, h * 2 / 3))
                case .distanceArmsLength: titleH = h * 3 / 5
                default: titleH = h * 3 / 5
                }
                let gap = invertTitle ? 2 : 0
                let bottomY = y + titleH + gap
                let bottomH = max(16, h - titleH - gap)
                elements.append(.text(.init(
                    x: x, y: y, w: w, h: titleH,
                    text: rawTitle, size: titleMaxSize, weight: .bold,
                    align: align, valign: .middle, fit: true,
                    invert: invertTitle ? true : nil, font: fontFamily
                )))
                if let dateField = facts.dateField {
                    elements.append(.text(.init(
                        x: x, y: bottomY, w: w, h: bottomH,
                        text: "", size: 20, weight: .regular,
                        align: align, valign: .middle, fit: true, dateField: dateField, font: fontFamily
                    )))
                } else {
                    elements.append(.text(.init(
                        x: x, y: bottomY, w: w, h: bottomH,
                        text: rawSubtitle, size: 24, weight: .regular,
                        align: align, valign: .middle, fit: true, font: fontFamily
                    )))
                }
            } else if hasTitle {
                elements.append(.text(.init(
                    x: x, y: y, w: w, h: h,
                    text: rawTitle, size: titleMaxSize, weight: .bold,
                    align: align, valign: .middle, fit: true,
                    invert: invertTitle ? true : nil, font: fontFamily
                )))
            } else if hasSubtitle {
                elements.append(.text(.init(
                    x: x, y: y, w: w, h: h,
                    text: rawSubtitle, size: 48, weight: .regular,
                    align: align, valign: .middle, fit: true, font: fontFamily
                )))
            } else if let dateField = facts.dateField {
                elements.append(.text(.init(
                    x: x, y: y, w: w, h: h,
                    text: "", size: 32, weight: .bold,
                    align: align, valign: .middle, fit: true, dateField: dateField, font: fontFamily
                )))
            }
        }

        var result = original
        result.elements = elements
        return result
    }

    /// Build an equal-hierarchy bilingual pair layout locking both lines to the largest shared
    /// Atkinson Hyperlegible size that fits without clipping, preserving locked date, QR and artwork.
    private static func buildBilingualLayout(facts: LockedFacts,
                                             on original: Template,
                                             profile: ProtocolProfile,
                                             dateContext: LabelDateContext,
                                             embeddedImage: Template.Element.Image?,
                                             record: [String: String] = [:]) -> Result<Template, PresetUnavailableError> {
        let titleTr = MonochromeMarks.translate(Template.fill(facts.title, record), font: .bold)
        let subTr = MonochromeMarks.translate(Template.fill(facts.subtitle, record), font: .regular)
        let translatedMarks = facts.translatedMarkIcons.isEmpty ? (titleTr.marks + subTr.marks) : facts.translatedMarkIcons
        let rawLine1 = titleTr.marks.isEmpty ? facts.title : titleTr.cleanedText
        let rawLine2 = subTr.marks.isEmpty ? facts.subtitle : subTr.cleanedText
        let resolvedLine1 = Template.fill(rawLine1, record)
        let resolvedLine2 = Template.fill(rawLine2, record)
        guard !resolvedLine1.isEmpty, !resolvedLine2.isEmpty else {
            return .failure(.init(message: "Bilingual Pair requires two text lines."))
        }

        let edge = profile.edgeLoss
        let offsetY = (headDots - original.heightDots) / 2
        let top = max(0, edge.top - offsetY) + 1
        let bottom = original.heightDots - max(0, edge.bottom - (headDots - original.heightDots - offsetY)) - 1
        let left = edge.left + 1
        let right = original.widthDots - edge.right - 1
        var x = left + 2
        let y = top + 1
        var w = right - left - 4
        let h = bottom - top - 2
        guard w > 24, h >= 36 else {
            return .failure(.init(message: "Label is too small for an equal-height bilingual pair."))
        }

        var elements: [Template.Element] = []
        let hyperBold = BitmapFont.named(.hyperlegible, .bold)
        let hyperReg = BitmapFont.named(.hyperlegible, .regular)
        let minTextW = max(
            resolvedLine1.split(separator: " ").map { hyperBold.faces[0].width(of: String($0)) }.max() ?? 0,
            resolvedLine2.split(separator: " ").map { hyperBold.faces[0].width(of: String($0)) }.max() ?? 0
        )

        let iconGap = 4
        let iconMin = facts.iconName == nil ? 0 : 24 + iconGap
        let artGap = 4
        let artMin = embeddedImage.map { $0.bitmap.width + artGap } ?? 0
        let marksGap = 4
        let marksMin = translatedMarks.isEmpty ? 0 : MonochromeMarks.rowDimensions(count: translatedMarks.count, size: 16, spacing: marksGap).width + 4

        // Reserve QR
        if let qrPayload = facts.qrPayload, !qrPayload.isEmpty {
            let resolvedQR = Template.fill(qrPayload, record)
            guard let code = try? QRCode.encode(text: resolvedQR) else {
                return .failure(.init(message: "QR payload could not be encoded."))
            }
            let scale = min(h, w - minTextW - iconMin - artMin - marksMin) / (code.size + 8)
            guard scale >= 2 else {
                return .failure(.init(message: "Not enough space beside the QR code for an equal-height bilingual pair on \(original.lengthMM) mm."))
            }
            let reserve = (code.size + 8) * scale
            let qrX = x + w - reserve
            elements.append(.qr(.init(x: qrX + 4 * scale, y: y + (h - reserve) / 2 + 4 * scale,
                                      size: code.size * scale, data: qrPayload)))
            w -= reserve
        }

        // Reserve embedded artwork
        if let artwork = embeddedImage {
            guard artwork.bitmap.width + artGap < w, artwork.bitmap.height <= h else {
                return .failure(.init(message: "Selected artwork leaves too little room for a bilingual pair."))
            }
            var placed = artwork
            placed.x = x
            placed.y = y + (h - artwork.bitmap.height) / 2
            placed.rotation = nil
            elements.append(.image(placed))
            x += artwork.bitmap.width + artGap
            w -= artwork.bitmap.width + artGap
        }

        // Reserve catalogue icon
        if let iconName = facts.iconName, !iconName.isEmpty {
            let resolvedIcon = Template.fill(iconName, record)
            guard let (set, canonical) = Icons.find(resolvedIcon), set.id != "brands",
                  let size = set.sizes.last(where: { $0 >= 24 && $0 <= min(h, w - minTextW - iconGap - marksMin, 40) }) else {
                return .failure(.init(message: "Icon leaves too little room for a bilingual pair."))
            }
            let storedName = iconName.contains("{{") ? iconName : (set.id == "home" ? "home:" + canonical : canonical)
            elements.append(.icon(.init(x: x, y: y + (h - size) / 2, size: size, name: storedName)))
            x += size + iconGap
            w -= size + iconGap
        }

        // Reserve translated marks
        if !translatedMarks.isEmpty {
            let candidates = MonochromeMarks.allowedSizes.filter { $0 <= min(h, 24) }
            guard let markSize = candidates.last(where: { candidate in
                MonochromeMarks.rowDimensions(count: translatedMarks.count, size: candidate, spacing: marksGap).width + 4 <= w - minTextW
            }) else {
                return .failure(.init(message: "Translated marks leave too little room for a bilingual pair."))
            }
            let row = MonochromeMarks.rowDimensions(count: translatedMarks.count, size: markSize, spacing: marksGap)
            elements.append(contentsOf: MonochromeMarks.rowElements(icons: translatedMarks, size: markSize, spacing: marksGap,
                                                                    x: x + w - row.width, y: y + (h - markSize) / 2))
            w -= row.width + 4
        }

        // Reserve date row if a locked date field is present
        var pairH = h
        if let dateField = facts.dateField {
            let dateH = 21
            guard pairH - dateH - 2 >= 34 else {
                return .failure(.init(message: "Label height is too tight for two equal bilingual rows plus a date."))
            }
            pairH -= (dateH + 2)
            elements.append(.text(.init(
                x: x, y: y + pairH + 2, w: w, h: dateH,
                text: "", size: 16, weight: .regular, align: .left, valign: .middle,
                fit: true, dateField: dateField, font: .hyperlegible
            )))
        }

        // Split remaining vertical space into two equal rows separated by a 1-dot divider.
        let dividerGap = 3
        let rowH = (pairH - dividerGap) / 2
        let dividerY = y + rowH + 1
        let row2Y = y + rowH + dividerGap

        // Compute the largest shared Hyperlegible face that fits BOTH lines without clipping.
        let fit1 = largestFittingFace(for: resolvedLine1, font: hyperBold, width: w, height: rowH)
        let fit2 = largestFittingFace(for: resolvedLine2, font: hyperReg, width: w, height: rowH)
        guard let face1 = fit1, let face2 = fit2 else {
            return .failure(.init(message: "Bilingual lines do not fit inside equal \(rowH)-dot rows on \(original.lengthMM) mm without clipping."))
        }
        let sharedSize = min(face1.pixelSize, face2.pixelSize)
        guard sharedSize >= 12 else {
            return .failure(.init(message: "Shared bilingual size falls below 12 px on \(original.lengthMM) mm."))
        }

        elements.append(.text(.init(
            x: x, y: y, w: w, h: rowH,
            text: rawLine1, size: sharedSize, weight: .bold,
            align: .left, valign: .middle, fit: false, font: .hyperlegible
        )))
        elements.append(.line(.init(x1: x, y1: dividerY, x2: x + w - 1, y2: dividerY, thickness: 1)))
        elements.append(.text(.init(
            x: x, y: row2Y, w: w, h: rowH,
            text: rawLine2, size: sharedSize, weight: .regular,
            align: .left, valign: .middle, fit: false, font: .hyperlegible
        )))

        var result = original
        result.elements = elements
        return .success(result)
    }

    private static func buildScopedBilingualInPlace(template: Template,
                                                    pair: (Int, Int),
                                                    record: [String: String]) throws -> Template? {
        guard case .text(var t1) = template.elements[pair.0],
              case .text(var t2) = template.elements[pair.1] else { return nil }
        let s1 = Template.fill(t1.text, record)
        let s2 = Template.fill(t2.text, record)
        guard let f1 = largestFittingFace(for: s1, font: BitmapFont.named(.hyperlegible, .bold), width: t1.w, height: t1.h),
              let f2 = largestFittingFace(for: s2, font: BitmapFont.named(.hyperlegible, .regular), width: t2.w, height: t2.h) else {
            return nil
        }
        let shared = min(f1.pixelSize, f2.pixelSize)
        t1.font = .hyperlegible; t1.weight = .bold; t1.size = shared; t1.fit = false
        t2.font = .hyperlegible; t2.weight = .regular; t2.size = shared; t2.fit = false
        var out = template
        out.elements[pair.0] = .text(t1)
        out.elements[pair.1] = .text(t2)
        return out
    }

    private static func largestFittingFace(for text: String, font: BitmapFont, width: Int, height: Int) -> FontFace? {
        for face in font.faces.reversed() {
            let lines = Renderer.wrap(text, face: face, width: width)
            if lines.count * face.lineHeight <= height && lines.allSatisfy({ face.width(of: $0) <= width }) {
                return face
            }
        }
        return nil
    }

    private static func appendDistancePreset(kind: Kind,
                                             minimumTitlePX: Int,
                                             spec: LayoutSpec,
                                             facts: LockedFacts,
                                             verifyFacts: LockedFacts? = nil,
                                             original: Template,
                                             baseline: Template,
                                             record: [String: String] = [:],
                                             profile: ProtocolProfile,
                                             dateContext: LabelDateContext,
                                             decoder: BarcodeDecoder?,
                                             embeddedImage: Template.Element.Image?,
                                             variants: inout [Variant],
                                             unavailable: inout [UnavailablePreset],
                                             seenBitmaps: inout [[UInt8]]) {
        do {
            let candidate = try buildLayout(
                facts: facts, on: original, profile: profile, dateContext: dateContext,
                spec: spec, embeddedImage: embeddedImage, record: record
            )
            let evaluated = try evaluateVariant(
                kind: kind,
                title: kind.defaultTitle,
                summary: kind == .distanceShelf
                    ? "Maximised Hyperlegible Bold text for shelf reading (approximate distance)."
                    : "Enlarged Hyperlegible Bold text for arm’s-length reading (approximate distance).",
                changes: describeDiff(from: baseline, to: candidate, extraNote: "Atkinson Hyperlegible Bold distance preset"),
                template: candidate,
                baseline: baseline,
                facts: verifyFacts ?? facts,
                record: record,
                profile: profile,
                dateContext: dateContext,
                decoder: decoder,
                enforceFacts: true
            )
            guard evaluated.verification.allPreserved else {
                unavailable.append(.init(kind: kind, title: kind.defaultTitle,
                                         reason: "Could not preserve all locked facts at this distance preset."))
                return
            }
            guard let primary = evaluated.primaryTextMeasurement else { return }
            guard !primary.isClipped && evaluated.renderWarnings.isEmpty else {
                unavailable.append(.init(kind: kind, title: kind.defaultTitle,
                                         reason: "Data overflows or clips at \(primary.resolvedPixelSize) px on \(original.lengthMM) mm."))
                return
            }
            guard primary.resolvedPixelSize >= minimumTitlePX else {
                unavailable.append(.init(
                    kind: kind,
                    title: kind.defaultTitle,
                    reason: "Needs at least \(minimumTitlePX) px title text; fits up to \(primary.resolvedPixelSize) px (\(primary.capHeightDots) dots cap) on \(original.lengthMM) mm."
                ))
                return
            }
            if let report = evaluated.scanReport, report.status == .fail {
                unavailable.append(.init(
                    kind: kind,
                    title: kind.defaultTitle,
                    reason: "Excluded because the code failed scan preflight at this text size."
                ))
                return
            }
            if !seenBitmaps.contains(evaluated.bitmap.data) {
                variants.append(evaluated)
                seenBitmaps.append(evaluated.bitmap.data)
            }
        } catch {
            unavailable.append(.init(kind: kind, title: kind.defaultTitle, reason: String(describing: error)))
        }
    }

    private static func appendScopedCandidate(kind: Kind,
                                              title: String,
                                              summary: String,
                                              candidate: Template,
                                              baseline: Template,
                                              facts: LockedFacts,
                                              record: [String: String],
                                              profile: ProtocolProfile,
                                              dateContext: LabelDateContext,
                                              decoder: BarcodeDecoder?,
                                              bilingual: Bool = false,
                                              variants: inout [Variant],
                                              seenBitmaps: inout [[UInt8]]) {
        guard let evaluated = try? evaluateVariant(
            kind: kind,
            title: title,
            summary: summary,
            changes: describeDiff(from: baseline, to: candidate, extraNote: nil),
            template: candidate,
            baseline: baseline,
            facts: facts,
            record: record,
            profile: profile,
            dateContext: dateContext,
            decoder: decoder,
            enforceFacts: true,
            bilingual: bilingual
        ) else { return }
        guard evaluated.verification.allPreserved else { return }
        guard !seenBitmaps.contains(evaluated.bitmap.data) else { return }
        variants.append(evaluated)
        seenBitmaps.append(evaluated.bitmap.data)
    }

    private static func evaluateVariant(kind: Kind,
                                        title: String,
                                        summary: String,
                                        changes: [String],
                                        template: Template,
                                        baseline: Template,
                                        facts: LockedFacts,
                                        record: [String: String],
                                        profile: ProtocolProfile,
                                        dateContext: LabelDateContext,
                                        decoder: BarcodeDecoder?,
                                        enforceFacts: Bool,
                                        bilingual: Bool = false) throws -> Variant {
        let filled = try template.filled(with: record, dateContext: dateContext)
        let rendered = try Renderer.renderResolved(filled)
        let layout = LabelLayout(labelLengthMM: filled.lengthMM, profile: profile)
        let printed = try layout.printedDots(for: rendered.bitmap)
        let measurements = try measureAllText(in: template, record: record, dateContext: dateContext, bilingual: bilingual)

        var renderWarnings: [String] = []
        for w in rendered.warnings + layout.warnings(for: rendered.bitmap) where !renderWarnings.contains(w) {
            renderWarnings.append(w)
        }
        let editor = TemplateEditor(template)
        for oobIdx in editor.outOfBounds(record: record) {
            let el = template.elements[oobIdx]
            if case .image = el { continue }
            let msg = "\(el.kindName) \(oobIdx + 1) runs off the label"
            if !renderWarnings.contains(msg) { renderWarnings.append(msg) }
        }

        let hasCodes = filled.elements.contains { el in
            switch el {
            case .qr, .barcode: return true
            default: return false
            }
        }
        let scanReport: ScanPreflight.Report?
        if hasCodes {
            scanReport = try? ScanPreflight.evaluate(filledTemplate: filled, printedDots: printed, layout: layout, decoder: decoder)
        } else {
            scanReport = nil
        }

        let verification = enforceFacts
            ? verifyPreservedFacts(in: template, against: facts, record: record, dateContext: dateContext)
            : FactVerification(titlePreserved: true, subtitlePreserved: true, datePreserved: true,
                               qrPreserved: true, barcodePreserved: true, artworkPreserved: true)

        return Variant(
            id: kind.rawValue,
            kind: kind,
            title: title,
            summary: summary,
            changesFromBaseline: changes,
            template: template,
            bitmap: rendered.bitmap,
            printed: printed,
            textMeasurements: measurements,
            renderWarnings: renderWarnings,
            scanReport: scanReport,
            verification: verification
        )
    }

    // MARK: Existing template extraction & change descriptions

    private struct ExtractedTemplate {
        let facts: LockedFacts
        let rawFacts: LockedFacts
        let primaryImage: Template.Element.Image?
        let canReflowSafely: Bool
    }

    private static func extractTemplateFacts(from template: Template, record: [String: String]) -> ExtractedTemplate {
        var textLayers: [(raw: Template.Element.Text, resolved: String)] = []
        var dateLayers: [LabelDateField] = []
        var qrLayers: [(raw: String, resolved: String)] = []
        var barcodeLayers: [(raw: String, resolved: String)] = []
        var iconLayers: [(raw: String, resolved: String)] = []
        var imageLayers: [Template.Element.Image] = []
        var otherGeometryCount = 0

        for element in template.elements {
            switch element {
            case .text(let t):
                if let df = t.dateField {
                    dateLayers.append(df)
                } else {
                    textLayers.append((t, Template.fill(t.text, record)))
                }
            case .qr(let q):
                qrLayers.append((q.data, Template.fill(q.data, record)))
            case .barcode(let b):
                barcodeLayers.append((b.data, Template.fill(b.data, record)))
            case .icon(let i):
                iconLayers.append((i.name, Template.fill(i.name, record)))
            case .image(let img):
                imageLayers.append(img)
            case .box, .frame, .line:
                otherGeometryCount += 1
            }
        }

        textLayers.sort { a, b in
            if abs(a.raw.y - b.raw.y) > 4 { return a.raw.y < b.raw.y }
            if a.raw.size != b.raw.size { return a.raw.size > b.raw.size }
            return a.raw.x < b.raw.x
        }

        let resolvedFacts = LockedFacts(
            title: textLayers.first?.resolved ?? "",
            subtitle: textLayers.count > 1 ? textLayers[1].resolved : "",
            dateField: dateLayers.first,
            qrPayload: qrLayers.first?.resolved,
            barcodeData: barcodeLayers.first?.resolved,
            iconName: iconLayers.first?.resolved,
            translatedMarkIcons: [],
            embeddedArtworks: imageLayers.map(\.bitmap)
        )
        let rawFacts = LockedFacts(
            title: textLayers.first?.raw.text ?? "",
            subtitle: textLayers.count > 1 ? textLayers[1].raw.text : "",
            dateField: dateLayers.first,
            qrPayload: qrLayers.first?.raw,
            barcodeData: barcodeLayers.first?.raw,
            iconName: iconLayers.first?.raw,
            translatedMarkIcons: [],
            embeddedArtworks: imageLayers.map(\.bitmap)
        )

        // Whole-label reflow is safe only when every locked layer is representable without dropping anything.
        let nonBrandIcon = iconLayers.first.map { Icons.find($0.resolved)?.0.id != "brands" } ?? true
        let canReflow = textLayers.count <= 2
            && dateLayers.count <= 1
            && qrLayers.count <= 1
            && barcodeLayers.isEmpty
            && iconLayers.count <= 1
            && imageLayers.count <= 1
            && nonBrandIcon
            && (!textLayers.isEmpty || !dateLayers.isEmpty || !qrLayers.isEmpty || !iconLayers.isEmpty || !imageLayers.isEmpty)

        return ExtractedTemplate(
            facts: resolvedFacts,
            rawFacts: rawFacts,
            primaryImage: imageLayers.first,
            canReflowSafely: canReflow
        )
    }

    private static func describeDraftSummary(for template: Template, kind: Kind) -> [String] {
        var notes: [String] = ["\(template.elements.count) editable layer\(template.elements.count == 1 ? "" : "s") on \(template.lengthMM) mm"]
        if template.elements.contains(where: { if case .frame = $0 { return true }; if case .box(let b) = $0 { return b.fill != true }; return false }) {
            notes.append("Framed inside printable margins")
        }
        return notes
    }

    private static func describeDiff(from baseline: Template, to candidate: Template, extraNote: String?) -> [String] {
        var out: [String] = []
        if let extraNote { out.append(extraNote) }
        if candidate.elements == baseline.elements {
            return ["No changes from current layout"]
        }
        let hasFrame = candidate.elements.contains { if case .frame = $0 { return true }; return false }
        let baseHasFrame = baseline.elements.contains { if case .frame = $0 { return true }; return false }
        if hasFrame && !baseHasFrame { out.append("Added rounded frame inside printable margins") }

        let baseTexts = baseline.elements.compactMap { el -> Template.Element.Text? in
            if case .text(let t) = el, t.dateField == nil { return t }
            return nil
        }
        let candTexts = candidate.elements.compactMap { el -> Template.Element.Text? in
            if case .text(let t) = el, t.dateField == nil { return t }
            return nil
        }
        if let bt = baseTexts.first, let ct = candTexts.first {
            let bFont = bt.font ?? .sans
            let cFont = ct.font ?? .sans
            if bFont != cFont { out.append("Typeface: \(bFont.title) → \(cFont.title)") }
            if (bt.invert == true) != (ct.invert == true) {
                out.append(ct.invert == true ? "Inverted primary text contrast" : "Standard black-on-paper text")
            }
            if (bt.align ?? .left) != (ct.align ?? .left) {
                out.append("Alignment: \((ct.align ?? .left).rawValue)")
            }
        }
        if out.isEmpty {
            out.append("Updated layout geometry while preserving locked facts")
        }
        return out
    }
}
