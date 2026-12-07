// Whole-batch numbered contact sheet proof (1-bit, Linux + macOS).
// Renders bounded pages (up to 24 labels per page) with index numbers,
// identifiers, quantities, cut/die-cut boundaries, tape totals and roll usage
// while keeping the full batch manifest so no label is ever silently omitted.

import Foundation
import SupvanCore

public enum BatchContactSheet {
    public static let defaultPageSize = 24
    public static let maxPageSize = 24

    public struct Entry: Equatable, Sendable {
        /// 1-based position in the whole batch.
        public let index: Int
        public let identifier: String
        public let page: Bitmap
        public let printed: Bitmap
        public let lengthMM: Int
        public let copies: Int
        public let warnings: [String]
        public let tape: TapeKind

        public init(index: Int,
                    identifier: String,
                    page: Bitmap,
                    printed: Bitmap,
                    lengthMM: Int,
                    copies: Int = 1,
                    warnings: [String] = [],
                    tape: TapeKind = .continuous) {
            self.index = index
            self.identifier = identifier
            self.page = page
            self.printed = printed
            self.lengthMM = lengthMM
            self.copies = max(1, copies)
            self.warnings = warnings
            self.tape = tape
        }
    }

    public struct ManifestRow: Equatable, Sendable, Identifiable {
        public var id: Int { index }
        public let index: Int
        public let identifier: String
        public let copies: Int
        public let lengthMM: Int
        public let tape: TapeKind
        public let warningCount: Int
        public let warnings: [String]
    }

    public struct Options: Equatable, Sendable {
        /// 1-based page number.
        public var page: Int
        /// Labels rendered per page (1...24).
        public var pageSize: Int
        /// Optional column override (1 or 2). Nil selects automatically.
        public var columns: Int?
        /// Preferred integer scale for PNG export; automatically reduced to fit `InkPreview.pixelBudget`.
        public var scale: Int
        /// Gap in mm between die-cut labels when estimating tape.
        public var gapMM: Int
        /// Remaining tracked roll amount (mm for continuous, labels for die-cut), if known.
        public var remainingRollAmount: Int?

        public init(page: Int = 1,
                    pageSize: Int = BatchContactSheet.defaultPageSize,
                    columns: Int? = nil,
                    scale: Int = 2,
                    gapMM: Int = 0,
                    remainingRollAmount: Int? = nil) {
            self.page = page
            self.pageSize = pageSize
            self.columns = columns
            self.scale = scale
            self.gapMM = gapMM
            self.remainingRollAmount = remainingRollAmount
        }
    }

    public struct Sheet: Equatable, Sendable {
        public let pageNumber: Int
        public let totalPages: Int
        public let pageSize: Int
        public let totalEntries: Int
        public let totalCopies: Int
        public let totalTapeMM: Int
        public let gapMM: Int
        public let tapeSummary: String
        public let remainingRollAmount: Int?
        public let rollUnit: String
        public let rollUsagePercent: Double?
        public let rollShortage: Int?
        /// 1-based inclusive range of batch entries rendered on this sheet.
        public let startIndex: Int
        public let endIndex: Int
        /// Entries rendered on this page.
        public let entries: [Entry]
        /// Every entry in the whole batch, in order (never truncated or omitted).
        public let manifest: [ManifestRow]
        /// 1-bit contact sheet at native 1-dot scale.
        public let bitmap: Bitmap
        /// Recommended PNG scale guaranteed to fit within `InkPreview.pixelBudget`.
        public let renderedScale: Int
        public let warnings: [String]

        public var renderedPixelWidth: Int { bitmap.width * renderedScale }
        public var renderedPixelHeight: Int { bitmap.height * renderedScale }
        public var renderedPixelCount: Int { renderedPixelWidth * renderedPixelHeight }

        public func pngData() -> Data {
            PNG.encode(bitmap, scale: renderedScale)
        }

        /// Full human-readable batch summary listing every identifier, quantity,
        /// tape total, roll usage (when known) and pagination state.
        public func textSummary() -> String {
            var lines: [String] = []
            lines.append("Batch contact sheet: page \(pageNumber) of \(totalPages) (showing labels #\(startIndex)-#\(endIndex) of \(totalEntries)).")
            var totals = "Whole batch: \(totalEntries) unique \(totalEntries == 1 ? "label" : "labels"), \(totalCopies) total \(totalCopies == 1 ? "copy" : "copies"), estimated tape \(totalTapeMM) mm (\(tapeSummary)"
            if gapMM > 0 { totals += ", \(gapMM) mm gap included" }
            totals += ")."
            lines.append(totals)
            if let remaining = remainingRollAmount {
                if let pct = rollUsagePercent {
                    lines.append("Tracked roll usage: \(String(format: "%.1f", pct))% of \(remaining) \(rollUnit) remaining.")
                } else {
                    lines.append("Tracked roll remaining: \(remaining) \(rollUnit).")
                }
                if let shortage = rollShortage {
                    lines.append("Warning: estimated roll shortage of \(shortage) \(rollUnit).")
                }
            }
            if totalPages > 1 {
                lines.append("Pagination: \(totalEntries) labels span \(totalPages) pages (\(pageSize) per page). Request page 1..\(totalPages) to inspect every label visually; no labels are omitted.")
            }
            for warning in warnings {
                lines.append("Warning: \(warning)")
            }
            lines.append("")
            lines.append("All labels in batch (\(totalEntries)):")
            for row in manifest {
                var item = "  #\(row.index) \(row.identifier)  x\(row.copies)  (\(row.lengthMM) mm)"
                if row.warningCount > 0 {
                    item += "  [\(row.warningCount) \(row.warningCount == 1 ? "warning" : "warnings")]"
                }
                lines.append(item)
                for w in row.warnings {
                    lines.append("    warning: \(w)")
                }
            }
            return lines.joined(separator: "\n")
        }
    }

    public static func render(_ entries: [Entry], options: Options = .init()) throws -> Sheet {
        guard !entries.isEmpty else {
            throw LabelError.template("No labels to include in the contact sheet.")
        }
        guard (1...maxPageSize).contains(options.pageSize) else {
            throw LabelError.template("Contact sheet page size must be between 1 and \(maxPageSize).")
        }
        let totalEntries = entries.count
        let totalPages = (totalEntries + options.pageSize - 1) / options.pageSize
        guard (1...totalPages).contains(options.page) else {
            throw LabelError.template("Contact sheet page \(options.page) is out of range (1 to \(totalPages)).")
        }

        let startOffset = (options.page - 1) * options.pageSize
        let endOffset = min(totalEntries, startOffset + options.pageSize)
        let pageEntries = Array(entries[startOffset..<endOffset])

        let normalized = entries.enumerated().map { offset, entry in
            ManifestRow(
                index: offset + 1,
                identifier: entry.identifier,
                copies: entry.copies,
                lengthMM: entry.lengthMM,
                tape: entry.tape,
                warningCount: entry.warnings.count,
                warnings: entry.warnings
            )
        }

        let gapMM = max(0, options.gapMM)
        let estimate = QueuePlan.estimate(entries.map { .init(lengthMM: $0.lengthMM, copies: $0.copies) }, gapMM: gapMM)
        let totalCopies = estimate.labels
        let totalTapeMM = estimate.tapeMM

        let tapeKinds = Set(entries.map(\.tape))
        let allDieCut = tapeKinds == [.dieCut]
        let tapeSummary: String
        if tapeKinds.count == 1, let single = tapeKinds.first {
            tapeSummary = single == .dieCut ? "die-cut tape" : "continuous tape"
        } else {
            tapeSummary = "mixed tape"
        }

        let rollUnit = allDieCut ? "labels" : "mm"
        let neededForRoll = allDieCut ? totalCopies : totalTapeMM
        let remaining = options.remainingRollAmount.map { max(0, $0) }
        let rollUsagePercent: Double? = remaining.flatMap { rem in
            guard rem > 0 else { return nil }
            return (Double(neededForRoll) / Double(rem)) * 100.0
        }
        let rollShortage: Int? = remaining.flatMap { rem in
            neededForRoll > rem ? neededForRoll - rem : nil
        }

        var sheetWarnings: [String] = []
        if let shortage = rollShortage {
            sheetWarnings.append("Estimated batch requires \(neededForRoll) \(rollUnit), exceeding tracked roll by \(shortage) \(rollUnit).")
        }
        let distinctLengths = Set(entries.map(\.lengthMM)).sorted()
        if distinctLengths.count > 1 {
            sheetWarnings.append("Batch mixes label lengths (\(distinctLengths.map { "\($0) mm" }.joined(separator: ", "))).")
        }

        let bitmap = drawSheet(
            pageEntries: pageEntries,
            startOffset: startOffset,
            pageNumber: options.page,
            totalPages: totalPages,
            totalEntries: totalEntries,
            totalCopies: totalCopies,
            totalTapeMM: totalTapeMM,
            gapMM: gapMM,
            rollUnit: rollUnit,
            remainingRoll: remaining,
            rollPercent: rollUsagePercent,
            preferredColumns: options.columns
        )

        var scale = max(1, options.scale)
        while scale > 1 && (bitmap.width * scale) * (bitmap.height * scale) > InkPreview.pixelBudget {
            scale -= 1
        }

        return Sheet(
            pageNumber: options.page,
            totalPages: totalPages,
            pageSize: options.pageSize,
            totalEntries: totalEntries,
            totalCopies: totalCopies,
            totalTapeMM: totalTapeMM,
            gapMM: gapMM,
            tapeSummary: tapeSummary,
            remainingRollAmount: remaining,
            rollUnit: rollUnit,
            rollUsagePercent: rollUsagePercent,
            rollShortage: rollShortage,
            startIndex: startOffset + 1,
            endIndex: endOffset,
            entries: pageEntries,
            manifest: normalized,
            bitmap: bitmap,
            renderedScale: scale,
            warnings: sheetWarnings
        )
    }

    // MARK: 1-bit contact sheet rendering

    private static func drawSheet(pageEntries: [Entry],
                                  startOffset: Int,
                                  pageNumber: Int,
                                  totalPages: Int,
                                  totalEntries: Int,
                                  totalCopies: Int,
                                  totalTapeMM: Int,
                                  gapMM: Int,
                                  rollUnit: String,
                                  remainingRoll: Int?,
                                  rollPercent: Double?,
                                  preferredColumns: Int?) -> Bitmap {
        let titleFace = BitmapFont.bold.face(atMost: 16)
        let captionFace = BitmapFont.regular.face(atMost: 12)
        let boldCaptionFace = BitmapFont.bold.face(atMost: 12)

        let maxLabelW = pageEntries.map { max($0.printed.width, 80) }.max() ?? 200
        let maxLabelH = pageEntries.map { max($0.printed.height, headDots) }.max() ?? headDots

        let autoColumns = (pageEntries.count > 8 && maxLabelW <= 480) ? 2 : 1
        let columns: Int
        if let preferredColumns {
            columns = max(1, min(2, preferredColumns))
        } else {
            columns = autoColumns
        }
        let rows = (pageEntries.count + columns - 1) / columns

        let outerMargin = 12
        let colGap = 16
        let framePad = 2
        let cellW = max(maxLabelW + framePad * 2, 260)
        let captionH = max(14, captionFace.lineHeight)
        let labelBoxH = maxLabelH + framePad * 2
        let rowSpacing = 10
        let cellH = captionH + 2 + labelBoxH + rowSpacing

        let headerH = titleFace.lineHeight + captionFace.lineHeight + 12
        let footerH = totalPages > 1 ? captionFace.lineHeight + 12 : 0

        let contentW = columns * cellW + max(0, columns - 1) * colGap
        let titleLine = "BATCH CONTACT SHEET · PAGE \(pageNumber)/\(totalPages) (#\(startOffset + 1)-#\(startOffset + pageEntries.count) OF \(totalEntries))"
        var subtitleLine = "\(totalCopies) \(totalCopies == 1 ? "LABEL" : "LABELS") · \(totalTapeMM) MM TAPE"
        if gapMM > 0 { subtitleLine += " (+\(gapMM) MM GAP)" }
        if let remainingRoll, let rollPercent {
            subtitleLine += " · \(String(format: "%.0f", rollPercent))% OF \(remainingRoll) \(rollUnit.uppercased()) ROLL"
        }
        let minHeaderW = max(titleFace.width(of: titleLine), captionFace.width(of: subtitleLine))
        let canvasW = max(contentW, minHeaderW) + outerMargin * 2
        let canvasH = outerMargin + headerH + rows * cellH + footerH + outerMargin

        var canvas = Canvas(width: canvasW, height: canvasH)

        // Header banner
        let headerY = outerMargin
        canvas.text(titleLine, face: titleFace, x: outerMargin, baseline: headerY + titleFace.ascent)
        canvas.text(subtitleLine, face: captionFace, x: outerMargin, baseline: headerY + titleFace.lineHeight + 2 + captionFace.ascent)
        let ruleY = headerY + headerH - 4
        canvas.fill(x: outerMargin, y: ruleY, w: canvasW - outerMargin * 2, h: 2)

        let gridTop = headerY + headerH
        for (localIndex, entry) in pageEntries.enumerated() {
            let globalIndex = startOffset + localIndex + 1
            let row = localIndex / columns
            let col = localIndex % columns
            let cellX = outerMargin + col * (cellW + colGap)
            let cellY = gridTop + row * cellH

            // Numbered caption: index, identifier, copies, length, warning indicator.
            let numTag = "#\(globalIndex)"
            let numAdvance = canvas.text(numTag, face: boldCaptionFace, x: cellX, baseline: cellY + boldCaptionFace.ascent)
            let suffix = " x\(entry.copies) (\(entry.lengthMM) mm)" + (entry.warnings.isEmpty ? "" : " [!]")
            let suffixWidth = captionFace.width(of: suffix)
            let availForID = max(24, cellW - numAdvance - 6 - suffixWidth)
            let clippedID = truncate(entry.identifier, face: captionFace, maxWidth: availForID)
            let idAdvance = canvas.text(clippedID, face: captionFace, x: cellX + numAdvance + 6, baseline: cellY + captionFace.ascent)
            canvas.text(suffix, face: captionFace, x: cellX + numAdvance + 6 + idAdvance, baseline: cellY + captionFace.ascent)

            // Label box + exact printed dots
            let boxY = cellY + captionH + 2
            let boxW = entry.printed.width + framePad * 2
            let boxH = entry.printed.height + framePad * 2
            if entry.tape == .dieCut {
                drawDieCutFrame(on: &canvas, x: cellX, y: boxY, w: boxW, h: boxH)
            } else {
                canvas.box(x: cellX, y: boxY, w: boxW, h: boxH, thickness: 1)
            }
            canvas.draw(entry.printed, x: cellX + framePad, y: boxY + framePad)

            // Dashed scissor cut-line separator below each label (except last row).
            if row + 1 < rows {
                let cutY = boxY + labelBoxH + rowSpacing / 2
                drawDashedRule(on: &canvas, x: cellX, y: cutY, width: boxW, dash: 5, gap: 4)
            }
        }

        if totalPages > 1 {
            let footerY = gridTop + rows * cellH + 2
            canvas.fill(x: outerMargin, y: footerY, w: canvasW - outerMargin * 2, h: 1)
            let footerText = "SHOWING #\(startOffset + 1)-#\(startOffset + pageEntries.count) OF \(totalEntries) · PAGE \(pageNumber) OF \(totalPages) (NO LABELS OMITTED)"
            canvas.text(footerText, face: boldCaptionFace, x: outerMargin, baseline: footerY + 4 + boldCaptionFace.ascent)
        }

        return canvas.bitmap
    }

    private static func truncate(_ text: String, face: FontFace, maxWidth: Int) -> String {
        guard face.width(of: text) > maxWidth else { return text }
        let ellipsis = "..."
        let ellipsisW = face.width(of: ellipsis)
        guard maxWidth > ellipsisW else { return "" }
        var out = ""
        var w = 0
        for ch in text {
            let adv = face.glyph(ch)?.advance ?? 0
            if w + adv + ellipsisW > maxWidth { break }
            out.append(ch)
            w += adv
        }
        return out + ellipsis
    }

    private static func drawDashedRule(on canvas: inout Canvas, x: Int, y: Int, width: Int, dash: Int, gap: Int) {
        var cursor = x
        let end = x + width
        while cursor < end {
            let len = min(dash, end - cursor)
            canvas.fill(x: cursor, y: y, w: len, h: 1)
            cursor += dash + gap
        }
    }

    /// Corner-notched frame to visually distinguish die-cut labels from continuous strips.
    private static func drawDieCutFrame(on canvas: inout Canvas, x: Int, y: Int, w: Int, h: Int) {
        let notch = min(4, w / 4, h / 4)
        guard notch >= 2 else {
            canvas.box(x: x, y: y, w: w, h: h, thickness: 1)
            return
        }
        // Top and bottom edges inset by corner notch.
        canvas.fill(x: x + notch, y: y, w: w - 2 * notch, h: 1)
        canvas.fill(x: x + notch, y: y + h - 1, w: w - 2 * notch, h: 1)
        // Left and right edges inset by corner notch.
        canvas.fill(x: x, y: y + notch, w: 1, h: h - 2 * notch)
        canvas.fill(x: x + w - 1, y: y + notch, w: 1, h: h - 2 * notch)
        // Diagonal 45-degree corner bevels.
        for i in 0...notch {
            canvas.set(x + notch - i, y + i)
            canvas.set(x + w - 1 - notch + i, y + i)
            canvas.set(x + notch - i, y + h - 1 - i)
            canvas.set(x + w - 1 - notch + i, y + h - 1 - i)
        }
    }
}
