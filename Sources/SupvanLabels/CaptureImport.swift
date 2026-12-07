// On-device capture & import models, TSV table parsing, label-sheet segmentation,
// and native editable template drafting. Pure Foundation + SupvanCore so Linux CI
// tests all parsing, segmentation and layout rules alongside macOS.

import Foundation
import SupvanCore

/// Normalized top-left rectangle in 0...1 coordinates over a source image or PDF page.
public struct NormalizedCropRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public static let full = NormalizedCropRect(x: 0, y: 0, width: 1, height: 1)

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var isFullImage: Bool {
        abs(x) < 0.001 && abs(y) < 0.001 && abs(width - 1) < 0.001 && abs(height - 1) < 0.001
    }

    /// Clamp into 0...1 with a minimum span so a crop never collapses to zero pixels.
    public func clamped(minSize: Double = 0.02) -> NormalizedCropRect {
        let clampedX = min(max(0, x), max(0, 1 - minSize))
        let clampedY = min(max(0, y), max(0, 1 - minSize))
        let clampedW = min(max(minSize, width), 1 - clampedX)
        let clampedH = min(max(minSize, height), 1 - clampedY)
        return NormalizedCropRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
    }

    /// Expand around this rectangle by normalized fractions of the image dimensions.
    public func expanded(byX padX: Double, byY padY: Double) -> NormalizedCropRect {
        let x0 = max(0, x - padX)
        let y0 = max(0, y - padY)
        let x1 = min(1, x + width + padX)
        let y1 = min(1, y + height + padY)
        return NormalizedCropRect(x: x0, y: y0, width: max(0.01, x1 - x0), height: max(0.01, y1 - y0))
    }

    /// Map a rectangle inside this crop back into the full source image's normalized space.
    public func projectFromSubrect(_ sub: NormalizedCropRect) -> NormalizedCropRect {
        NormalizedCropRect(
            x: x + sub.x * width,
            y: y + sub.y * height,
            width: sub.width * width,
            height: sub.height * height
        ).clamped(minSize: 0.001)
    }

    /// Integer top-left pixel bounds for an image of `pixelWidth × pixelHeight`.
    public func pixelRect(width pixelWidth: Int, height pixelHeight: Int) -> (x: Int, y: Int, width: Int, height: Int) {
        guard pixelWidth > 0, pixelHeight > 0 else { return (0, 0, 0, 0) }
        let c = clamped(minSize: 0.001)
        let px = max(0, min(pixelWidth - 1, Int((c.x * Double(pixelWidth)).rounded(.down))))
        let py = max(0, min(pixelHeight - 1, Int((c.y * Double(pixelHeight)).rounded(.down))))
        let pw = max(1, min(pixelWidth - px, Int((c.width * Double(pixelWidth)).rounded(.up))))
        let ph = max(1, min(pixelHeight - py, Int((c.height * Double(pixelHeight)).rounded(.up))))
        return (px, py, pw, ph)
    }
}

/// Native barcode target supported by the E11 renderer.
public enum CaptureBarcodeKind: String, CaseIterable, Codable, Equatable, Sendable {
    case none
    case qr
    case code128

    public var title: String {
        switch self {
        case .none: return "None"
        case .qr: return "QR Code"
        case .code128: return "Code 128"
        }
    }
}

/// A barcode decoded on-device from a captured photo, scan or PDF page.
/// `payload` is preserved verbatim without trimming or normalising.
public struct CapturedBarcode: Identifiable, Equatable, Sendable {
    public enum Symbology: Equatable, Hashable, Sendable {
        case qr
        case code128
        case other(String)

        public var displayName: String {
            switch self {
            case .qr: return "QR Code"
            case .code128: return "Code 128"
            case .other(let name): return name
            }
        }
    }

    public let id: UUID
    public let symbology: Symbology
    public let payload: String
    /// Bounding box in top-left normalized coordinates of the analysed crop.
    public let boundingBox: NormalizedCropRect
    /// Clockwise rotation (0, 90, 180 or 270 degrees) at which the symbol was decoded.
    public let rotationDegrees: Int

    public init(id: UUID = UUID(),
                symbology: Symbology,
                payload: String,
                boundingBox: NormalizedCropRect,
                rotationDegrees: Int = 0) {
        self.id = id
        self.symbology = symbology
        self.payload = payload
        self.boundingBox = boundingBox
        self.rotationDegrees = rotationDegrees
    }

    /// True when `payload` is valid printable ASCII for SupvanLabels' Code 128 encoder.
    public var supportsNativeCode128: Bool {
        (try? Code128.values(payload)) != nil
    }

    /// Preferred native barcode layer kind for re-encoding this payload crisply at 1:1 dots.
    public var recommendedNativeKind: CaptureBarcodeKind {
        switch symbology {
        case .qr:
            return .qr
        case .code128:
            return supportsNativeCode128 ? .code128 : .qr
        case .other:
            return supportsNativeCode128 ? .code128 : .qr
        }
    }
}

/// A line or block of OCR text recognised on-device, with confidence and alternates
/// so ambiguous readings are shown beside their source crop before staging.
public struct CapturedTextBlock: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let confidence: Float
    /// Bounding box in top-left normalized coordinates of the analysed crop.
    public let boundingBox: NormalizedCropRect
    /// Top OCR candidate strings in ranked order (includes `text` first).
    public let candidates: [String]

    public init(id: UUID = UUID(),
                text: String,
                confidence: Float,
                boundingBox: NormalizedCropRect,
                candidates: [String] = []) {
        self.id = id
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
        if candidates.isEmpty {
            self.candidates = text.isEmpty ? [] : [text]
        } else {
            self.candidates = candidates
        }
    }

    /// Alternate candidates that differ from the top reading.
    public var alternateCandidates: [String] {
        var seen = Set([text])
        var alternates: [String] = []
        for candidate in candidates where !candidate.isEmpty && seen.insert(candidate).inserted {
            alternates.append(candidate)
        }
        return alternates
    }

    /// Whether the text contains visually confusable characters (0/O, 1/l/I) in an
    /// identifier-like token (mixed digits and letters, or uppercase codes).
    public var containsConfusableCodeCharacters: Bool {
        let confusable = CharacterSet(charactersIn: "0O1lI")
        let tokens = text.split { $0.isWhitespace }
        return tokens.contains { token in
            let s = String(token)
            let hasDigit = s.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
            let hasLetter = s.unicodeScalars.contains { CharacterSet.letters.contains($0) }
            let hasConfusable = s.unicodeScalars.contains { confusable.contains($0) }
            return hasConfusable && ((hasDigit && hasLetter) || (hasDigit && s.count >= 4))
        }
    }

    /// True when the user should inspect the source crop beside this text before confirming.
    public var isAmbiguous: Bool {
        ambiguityReason != nil
    }

    public var ambiguityReason: String? {
        if confidence < 0.85 {
            let percent = max(0, min(100, Int((confidence * 100).rounded())))
            return "Low OCR confidence (\(percent)%) — check against crop"
        }
        if !alternateCandidates.isEmpty && confidence < 0.96 {
            return "Alternate OCR readings available — check against crop"
        }
        if containsConfusableCodeCharacters && confidence < 0.96 {
            return "Check similar characters (0/O, 1/l/I) against crop"
        }
        return nil
    }
}

/// Editable native label fields drafted from captured OCR/barcode input.
/// Nothing enters the queue or printer until the user explicitly confirms.
public struct CaptureLabelDraft: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    /// Exact barcode payload; preserved without trimming or normalising.
    public var barcodePayload: String
    public var barcodeKind: CaptureBarcodeKind
    /// Optional explicit label length in mm; nil calculates the tightest safe length.
    public var lengthMM: Int?
    public var framed: Bool
    public var typeface: FontFamily

    public init(title: String = "",
                subtitle: String = "",
                barcodePayload: String = "",
                barcodeKind: CaptureBarcodeKind = .none,
                lengthMM: Int? = nil,
                framed: Bool = false,
                typeface: FontFamily = .sans) {
        self.title = title
        self.subtitle = subtitle
        self.barcodePayload = barcodePayload
        self.barcodeKind = barcodeKind
        self.lengthMM = lengthMM
        self.framed = framed
        self.typeface = typeface
    }

    /// Build an initial editable draft from OCR blocks and decoded barcodes.
    /// Exact barcode payloads are preserved verbatim.
    public static func suggested(textBlocks: [CapturedTextBlock],
                                 barcodes: [CapturedBarcode]) -> CaptureLabelDraft {
        let primaryBarcode = barcodes.first
        let barcodePayload = primaryBarcode?.payload ?? ""
        let barcodeKind = primaryBarcode?.recommendedNativeKind ?? .none

        // Filter out OCR lines that just duplicate the exact decoded barcode payload.
        let cleanedLines: [String] = textBlocks
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { line in
                guard !line.isEmpty else { return false }
                if !barcodePayload.isEmpty && line == barcodePayload { return false }
                return true
            }

        let title = cleanedLines.first ?? ""
        let subtitle = cleanedLines.dropFirst().prefix(2).joined(separator: " · ")

        let preferHyperlegible = textBlocks.contains { $0.containsConfusableCodeCharacters }
        return CaptureLabelDraft(
            title: title,
            subtitle: subtitle,
            barcodePayload: barcodePayload,
            barcodeKind: barcodeKind,
            lengthMM: nil,
            framed: false,
            typeface: preferHyperlegible ? .hyperlegible : .sans
        )
    }

    public var hasContent: Bool {
        let hasTitle = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasSubtitle = !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasBarcode = barcodeKind != .none && !barcodePayload.isEmpty
        return hasTitle || hasSubtitle || hasBarcode
    }

    /// Build a native editable `Template` from the user's reviewed fields.
    /// Barcode payloads are passed verbatim to QR or Code 128 layers.
    public func buildTemplate(profile: ProtocolProfile = .eSeries) throws -> Template {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSubtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeBarcode: (kind: CaptureBarcodeKind, payload: String)? =
            (barcodeKind != .none && !barcodePayload.isEmpty) ? (barcodeKind, barcodePayload) : nil

        guard !cleanTitle.isEmpty || !cleanSubtitle.isEmpty || activeBarcode != nil else {
            throw LabelError.template("Enter label text or a barcode payload before staging.")
        }

        let loss = profile.edgeLoss
        let framePad = framed ? 3 : 0
        let topPad = max(4, loss.top + 2) + framePad
        let bottomPad = max(4, loss.bottom + 2) + framePad
        let sidePad = max(6, max(loss.left, loss.right) + 4) + framePad
        let usableH = max(24, headDots - topPad - bottomPad)

        let titleFont = BitmapFont.named(typeface, .bold)
        let subtitleFont = BitmapFont.named(typeface, .regular)

        var elements: [Template.Element] = []
        let resolvedLengthMM: Int

        switch activeBarcode?.kind ?? .none {
        case .qr:
            let payload = activeBarcode!.payload
            // Validate QR encoding up front so errors surface cleanly before staging.
            let qr = try QRCode.encode(text: payload, ecc: .medium)
            let qrSize = min(usableH, 80)
            let qrY = topPad + max(0, (usableH - qrSize) / 2)

            if cleanTitle.isEmpty && cleanSubtitle.isEmpty {
                let minDots = qrSize + 2 * sidePad
                let autoMM = min(Template.maximumLengthMM, max(20, (minDots + dotsPerMM - 1) / dotsPerMM))
                resolvedLengthMM = clampLength(lengthMM ?? autoMM)
                let canvasW = resolvedLengthMM * dotsPerMM
                let qrX = max(sidePad, (canvasW - qrSize) / 2)
                elements.append(.qr(.init(x: qrX, y: qrY, size: qrSize, data: payload, ecc: "M",
                                          includesQuietZone: qr.size + 8 <= qrSize)))
            } else {
                let gap = 8
                let textX = sidePad + qrSize + gap
                let textWidth = measuredTextBlockWidth(title: cleanTitle, subtitle: cleanSubtitle,
                                                       titleFont: titleFont, subtitleFont: subtitleFont,
                                                       usableH: usableH)
                let neededDots = textX + textWidth + sidePad
                let autoMM = min(Template.maximumLengthMM, max(35, (neededDots + dotsPerMM - 1) / dotsPerMM))
                resolvedLengthMM = clampLength(lengthMM ?? autoMM)
                let canvasW = resolvedLengthMM * dotsPerMM
                let textW = max(24, canvasW - textX - sidePad)

                elements.append(.qr(.init(x: sidePad, y: qrY, size: qrSize, data: payload, ecc: "M",
                                          includesQuietZone: qr.size + 8 <= qrSize)))
                elements.append(contentsOf: makeTextElements(
                    title: cleanTitle, subtitle: cleanSubtitle,
                    x: textX, y: topPad, width: textW, height: usableH,
                    titleFont: titleFont, subtitleFont: subtitleFont, align: .left
                ))
            }

        case .code128:
            let payload = activeBarcode!.payload
            // Verify exact payload is valid Code 128 ASCII and compute exact bar width.
            let cols2 = try Code128.columns(payload, moduleDots: 2, quietModules: 10)
            let moduleDots: Int
            let barWidth: Int
            if cols2.count + 2 * sidePad <= Template.maximumLengthMM * dotsPerMM {
                moduleDots = 2
                barWidth = cols2.count
            } else {
                let cols1 = try Code128.columns(payload, moduleDots: 1, quietModules: 10)
                guard cols1.count + 2 * sidePad <= Template.maximumLengthMM * dotsPerMM else {
                    throw LabelError.barcode("Code 128 payload is too wide for a \(Template.maximumLengthMM) mm label.")
                }
                moduleDots = 1
                barWidth = cols1.count
            }

            let hasText = !cleanTitle.isEmpty || !cleanSubtitle.isEmpty
            let heading = [cleanTitle, cleanSubtitle].filter { !$0.isEmpty }.joined(separator: " · ")
            let textW = hasText ? (titleFont.face(atMost: 24).width(of: heading) + 8) : 0
            let neededDots = max(barWidth, textW) + 2 * sidePad
            let autoMM = min(Template.maximumLengthMM, max(40, (neededDots + dotsPerMM - 1) / dotsPerMM))
            resolvedLengthMM = clampLength(lengthMM ?? autoMM)
            let canvasW = resolvedLengthMM * dotsPerMM
            let innerW = max(24, canvasW - 2 * sidePad)

            if hasText {
                let textH = min(28, max(18, usableH / 3))
                let barY = topPad + textH + 4
                let barH = max(24, usableH - textH - 4)
                elements.append(.text(.init(x: sidePad, y: topPad, w: innerW, h: textH, text: heading,
                                            size: 24, weight: .bold, align: .center, valign: .middle,
                                            fit: true, font: typeface)))
                elements.append(.barcode(.init(x: sidePad, y: barY, h: barH, data: payload,
                                               symbology: "code128", moduleDots: moduleDots, w: innerW)))
            } else {
                elements.append(.barcode(.init(x: sidePad, y: topPad, h: usableH, data: payload,
                                               symbology: "code128", moduleDots: moduleDots, w: innerW)))
            }

        case .none:
            let textWidth = measuredTextBlockWidth(title: cleanTitle, subtitle: cleanSubtitle,
                                                   titleFont: titleFont, subtitleFont: subtitleFont,
                                                   usableH: usableH)
            let neededDots = textWidth + 2 * sidePad + 8
            let autoMM = min(Template.maximumLengthMM, max(25, (neededDots + dotsPerMM - 1) / dotsPerMM))
            resolvedLengthMM = clampLength(lengthMM ?? autoMM)
            let canvasW = resolvedLengthMM * dotsPerMM
            let innerW = max(24, canvasW - 2 * sidePad)
            elements.append(contentsOf: makeTextElements(
                title: cleanTitle, subtitle: cleanSubtitle,
                x: sidePad, y: topPad, width: innerW, height: usableH,
                titleFont: titleFont, subtitleFont: subtitleFont, align: .center
            ))
        }

        if framed {
            let bx = max(2, loss.left + 1)
            let by = max(2, loss.top + 1)
            let bw = max(16, resolvedLengthMM * dotsPerMM - bx - max(2, loss.right + 1))
            let bh = max(16, headDots - by - max(2, loss.bottom + 1))
            elements.insert(.box(.init(x: bx, y: by, w: bw, h: bh, thickness: 2)), at: 0)
        }

        let nameSource = !cleanTitle.isEmpty ? cleanTitle : (activeBarcode?.payload ?? "Captured label")
        let labelName = String(nameSource.replacingOccurrences(of: "\n", with: " ").prefix(48))
        return Template(
            name: labelName,
            lengthMM: resolvedLengthMM,
            heightDots: headDots,
            elements: elements,
            summary: "Captured on-device",
            tape: "continuous"
        )
    }

    private func clampLength(_ mm: Int) -> Int {
        min(Template.maximumLengthMM, max(15, mm))
    }

    private func measuredTextBlockWidth(title: String, subtitle: String,
                                        titleFont: BitmapFont, subtitleFont: BitmapFont,
                                        usableH: Int) -> Int {
        let titleSize = subtitle.isEmpty ? min(44, usableH - 4) : min(34, (usableH * 55) / 100)
        let titleFace = titleFont.face(atMost: titleSize)
        let subFace = subtitleFont.face(atMost: min(22, max(14, (usableH * 35) / 100)))
        let tW = title.split(separator: "\n").map { titleFace.width(of: String($0)) }.max() ?? 0
        let sW = subtitle.split(separator: "\n").map { subFace.width(of: String($0)) }.max() ?? 0
        return max(tW, sW)
    }

    private func makeTextElements(title: String, subtitle: String,
                                  x: Int, y: Int, width: Int, height: Int,
                                  titleFont: BitmapFont, subtitleFont: BitmapFont,
                                  align: Template.HAlign) -> [Template.Element] {
        switch (!title.isEmpty, !subtitle.isEmpty) {
        case (true, true):
            let titleH = max(24, (height * 58) / 100)
            let gap = 4
            let subH = max(16, height - titleH - gap)
            return [
                .text(.init(x: x, y: y, w: width, h: titleH, text: title,
                            size: min(34, titleH), weight: .bold, align: align, valign: .bottom,
                            fit: true, font: typeface)),
                .text(.init(x: x, y: y + titleH + gap, w: width, h: subH, text: subtitle,
                            size: min(22, subH), weight: .regular, align: align, valign: .top,
                            fit: true, font: typeface)),
            ]
        case (true, false):
            return [
                .text(.init(x: x, y: y, w: width, h: height, text: title,
                            size: min(44, height), weight: .bold, align: align, valign: .middle,
                            fit: true, font: typeface)),
            ]
        case (false, true):
            return [
                .text(.init(x: x, y: y, w: width, h: height, text: subtitle,
                            size: min(32, height), weight: .regular, align: align, valign: .middle,
                            fit: true, font: typeface)),
            ]
        case (false, false):
            return []
        }
    }
}

// MARK: - TSV Table Capture (reuses SpreadsheetTable & SpreadsheetMapping)

public enum CapturedTableError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case empty
    case noTabDelimiter
    case noDataRows
    case malformed(String)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .empty:
            return "Paste table text copied from a spreadsheet or notes table."
        case .noTabDelimiter:
            return "No tab-separated columns were found. Copy cells from Numbers, Excel, Sheets or a table with tab delimiters."
        case .noDataRows:
            return "The pasted table has a header row but no data rows."
        case .malformed(let detail):
            return "The pasted table could not be parsed: \(detail)"
        }
    }
}

public struct DetectedTSVTable: Equatable, Sendable {
    public let columnCount: Int
    public let rowCount: Int
    public let headers: [String]
}

public enum CapturedTableParser {
    /// Parse tab-separated text copied from a table into a `SpreadsheetTable`
    /// so it plugs directly into `SpreadsheetMapping`, `LabelBatch`, and `BatchReviewModel`.
    public static func parseTSV(_ raw: String) throws -> SpreadsheetTable {
        var text = raw
        if text.first == "\u{FEFF}" { text.removeFirst() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw CapturedTableError.empty
        }
        guard text.contains("\t") else {
            throw CapturedTableError.noTabDelimiter
        }
        let parsed: [[String]]
        do {
            parsed = try CSVTable.parseRows(text, separator: "\t")
        } catch {
            throw CapturedTableError.malformed(String(describing: error))
        }
        // Drop rows that are completely blank across all cells.
        let nonBlank = parsed.filter { row in
            row.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        guard let header = nonBlank.first else {
            throw CapturedTableError.empty
        }
        guard header.count >= 2 || nonBlank.dropFirst().contains(where: { $0.count >= 2 }) else {
            throw CapturedTableError.noTabDelimiter
        }
        let dataRows = Array(nonBlank.dropFirst())
        guard !dataRows.isEmpty else {
            throw CapturedTableError.noDataRows
        }
        do {
            return try SpreadsheetTable(parsedRows: [header] + dataRows)
        } catch {
            throw CapturedTableError.malformed(String(describing: error))
        }
    }

    /// Lightweight check for whether clipboard text is a valid multi-column TSV table.
    public static func detectTSV(_ raw: String) -> DetectedTSVTable? {
        guard let table = try? parseTSV(raw), table.columns.count >= 2, table.rowCount >= 1 else {
            return nil
        }
        return DetectedTSVTable(
            columnCount: table.columns.count,
            rowCount: table.rowCount,
            headers: table.columns.map(\.header)
        )
    }

    /// Build a single-column `SpreadsheetTable` from reviewed OCR text lines so
    /// handwritten or printed lists reuse the exact same `BatchReviewModel` row review.
    public static func tableFromLines(_ lines: [String], columnHeader: String = "Text") throws -> SpreadsheetTable {
        let cleaned = lines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            throw CapturedTableError.noDataRows
        }
        let header = columnHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Text" : columnHeader
        let rows: [[String]] = [[header]] + cleaned.map { [$0] }
        do {
            return try SpreadsheetTable(parsedRows: rows)
        } catch {
            throw CapturedTableError.malformed(String(describing: error))
        }
    }
}

// MARK: - Label Sheet & PDF Page Segmentation

public struct LabelSheetSegment: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let index: Int
    public let pageIndex: Int
    public let title: String
    public let crop: NormalizedCropRect

    public init(index: Int, pageIndex: Int = 0, title: String? = nil, crop: NormalizedCropRect) {
        self.index = index
        self.pageIndex = pageIndex
        self.id = "p\(pageIndex)-s\(index)"
        self.title = title ?? "Region \(index)"
        self.crop = crop
    }
}

public enum LabelSheetSegmenter {
    /// Partition a page into a uniform rows × columns label sheet grid.
    public static func gridSegments(rows: Int,
                                    columns: Int,
                                    marginX: Double = 0.0,
                                    marginY: Double = 0.0,
                                    gutterX: Double = 0.0,
                                    gutterY: Double = 0.0,
                                    pageIndex: Int = 0) -> [LabelSheetSegment] {
        let rCount = max(1, min(20, rows))
        let cCount = max(1, min(10, columns))
        let mx = min(0.3, max(0, marginX))
        let my = min(0.3, max(0, marginY))
        let gx = min(0.1, max(0, gutterX))
        let gy = min(0.1, max(0, gutterY))
        let totalW = max(0.05, 1.0 - 2 * mx - gx * Double(cCount - 1))
        let totalH = max(0.05, 1.0 - 2 * my - gy * Double(rCount - 1))
        let cellW = totalW / Double(cCount)
        let cellH = totalH / Double(rCount)

        var segments: [LabelSheetSegment] = []
        var idx = 1
        for r in 0..<rCount {
            for c in 0..<cCount {
                let x = mx + Double(c) * (cellW + gx)
                let y = my + Double(r) * (cellH + gy)
                let crop = NormalizedCropRect(x: x, y: y, width: cellW, height: cellH).clamped()
                segments.append(LabelSheetSegment(index: idx, pageIndex: pageIndex,
                                                  title: "Cell R\(r + 1)C\(c + 1)", crop: crop))
                idx += 1
            }
        }
        return segments
    }

    /// Detect distinct printed/drawn label islands on a white/light page or scan using
    /// a downsampled luminance grid (0 = black ink, 255 = white paper).
    /// Dilates ink by `mergeRadius` cells so words/barcodes within the same label stay
    /// grouped while whitespace gutters separate distinct labels on the sheet.
    public static func detectInkRegions(luminance: [UInt8],
                                        width: Int,
                                        height: Int,
                                        threshold: UInt8 = 230,
                                        mergeRadius: Int = 3,
                                        minAreaFraction: Double = 0.008,
                                        maxRegions: Int = 40,
                                        pageIndex: Int = 0) -> [LabelSheetSegment] {
        guard width > 0, height > 0, luminance.count == width * height else { return [] }
        let radius = max(0, min(12, mergeRadius))

        // 1. Threshold into binary mask.
        var ink = [Bool](repeating: false, count: width * height)
        var anyInk = false
        for i in 0..<luminance.count where luminance[i] < threshold {
            ink[i] = true
            anyInk = true
        }
        guard anyInk else { return [] }

        // 2. Separable box dilation so text lines and barcodes inside one sticker merge.
        var dilatedX = [Bool](repeating: false, count: width * height)
        if radius == 0 {
            dilatedX = ink
        } else {
            for y in 0..<height {
                let rowStart = y * width
                var run = 0
                for x in 0..<min(width, radius + 1) where ink[rowStart + x] { run += 1 }
                for x in 0..<width {
                    if run > 0 { dilatedX[rowStart + x] = true }
                    let leaving = x - radius
                    if leaving >= 0 && ink[rowStart + leaving] { run -= 1 }
                    let entering = x + radius + 1
                    if entering < width && ink[rowStart + entering] { run += 1 }
                }
            }
        }
        var mask = [Bool](repeating: false, count: width * height)
        if radius == 0 {
            mask = dilatedX
        } else {
            for x in 0..<width {
                var run = 0
                for y in 0..<min(height, radius + 1) where dilatedX[y * width + x] { run += 1 }
                for y in 0..<height {
                    if run > 0 { mask[y * width + x] = true }
                    let leaving = y - radius
                    if leaving >= 0 && dilatedX[leaving * width + x] { run -= 1 }
                    let entering = y + radius + 1
                    if entering < height && dilatedX[entering * width + x] { run += 1 }
                }
            }
        }

        // 3. Connected-component flood fill (4-connected) tracking exact un-dilated ink bounds.
        var visited = [Bool](repeating: false, count: width * height)
        var boxes: [(minX: Int, minY: Int, maxX: Int, maxY: Int)] = []
        var stack: [Int] = []
        let minPixels = max(4, Int((Double(width * height) * minAreaFraction).rounded()))

        for start in 0..<mask.count where mask[start] && !visited[start] {
            visited[start] = true
            stack.removeAll(keepingCapacity: true)
            stack.append(start)

            var minX = width, minY = height, maxX = -1, maxY = -1
            var inkCount = 0

            while let idx = stack.popLast() {
                let cx = idx % width
                let cy = idx / width
                if ink[idx] {
                    inkCount += 1
                    if cx < minX { minX = cx }
                    if cx > maxX { maxX = cx }
                    if cy < minY { minY = cy }
                    if cy > maxY { maxY = cy }
                }
                if cx > 0 {
                    let n = idx - 1
                    if mask[n] && !visited[n] { visited[n] = true; stack.append(n) }
                }
                if cx + 1 < width {
                    let n = idx + 1
                    if mask[n] && !visited[n] { visited[n] = true; stack.append(n) }
                }
                if cy > 0 {
                    let n = idx - width
                    if mask[n] && !visited[n] { visited[n] = true; stack.append(n) }
                }
                if cy + 1 < height {
                    let n = idx + width
                    if mask[n] && !visited[n] { visited[n] = true; stack.append(n) }
                }
            }

            guard inkCount > 0, maxX >= minX, maxY >= minY else { continue }
            let boxArea = (maxX - minX + 1) * (maxY - minY + 1)
            if boxArea >= minPixels {
                boxes.append((minX, minY, maxX, maxY))
            }
        }

        // 4. Sort in reading order (row bands top-to-bottom, then left-to-right).
        let rowTolerance = max(4, height / 25)
        boxes.sort { a, b in
            if abs(a.minY - b.minY) > rowTolerance { return a.minY < b.minY }
            return a.minX < b.minX
        }

        let padX = 2.0 / Double(width)
        let padY = 2.0 / Double(height)
        return boxes.prefix(maxRegions).enumerated().map { offset, box in
            let rect = NormalizedCropRect(
                x: Double(box.minX) / Double(width),
                y: Double(box.minY) / Double(height),
                width: Double(box.maxX - box.minX + 1) / Double(width),
                height: Double(box.maxY - box.minY + 1) / Double(height)
            ).expanded(byX: padX, byY: padY)
            return LabelSheetSegment(index: offset + 1, pageIndex: pageIndex,
                                     title: "Label \(offset + 1)", crop: rect)
        }
    }
}
