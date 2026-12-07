// Native text to 1-bit artwork. CoreText shapes the text (joining, reordering,
// ligatures, font fallback per run); the shaped line is drawn once at its final
// size, one pixel per printer dot, and thresholded to a Bitmap. The Bitmap is
// then embedded in the template as an ordinary image layer, so every other
// consumer (CLI, MCP server, Linux builds, reprints) prints the same dots
// without needing CoreText or the font.
//
// What this is not: a promise that every language works, or that a given font
// is installed. The result reports which fonts CoreText actually used and
// whether any run fell back to the "LastResort" placeholder font, which means
// no installed font drew those characters. Rasterising at the final size with
// one hard threshold is not hinted bitmap type: thin strokes in complex scripts
// can break up below about 20 px, so judge the proof, and nothing here has been
// checked against a printed label.
//
// This file is the only place CoreText is used; SupvanCore and SupvanLabels stay
// Foundation-only and build on Linux.

#if canImport(CoreText) && canImport(CoreGraphics)
import CoreGraphics
import CoreText
import Foundation
import SupvanCore

public struct ShapedTextOptions: Sendable {
    public enum Alignment: String, CaseIterable, Sendable { case left, centre, right }

    /// Em size in dots (one pixel per dot at 203 dpi).
    public var pixelSize: Int
    public var bold: Bool
    /// An installed family name, or nil for the system font with its per-script fallback.
    public var family: String?
    /// BCP 47 hint ("ja", "zh-Hans", "zh-Hant", "ko") that selects regional glyph forms for shared Han characters.
    public var language: String?
    public var alignment: Alignment
    /// Coverage (0 to 255) at or above which a dot is ink. 128 is half coverage.
    public var threshold: UInt8
    public var maximumWidth: Int
    public var maximumHeight: Int

    public static let sizeRange = 8...96

    public init(pixelSize: Int = 32, bold: Bool = false, family: String? = nil, language: String? = nil,
                alignment: Alignment = .left, threshold: UInt8 = 128,
                maximumWidth: Int = 300 * dotsPerMM, maximumHeight: Int = headDots) {
        self.pixelSize = pixelSize; self.bold = bold; self.family = family; self.language = language
        self.alignment = alignment; self.threshold = threshold
        self.maximumWidth = maximumWidth; self.maximumHeight = maximumHeight
    }
}

public enum ShapedTextError: Error, Equatable, CustomStringConvertible {
    case empty
    case badSize(Int)
    case noInk
    case tooWide(width: Int, maximum: Int)
    case tooTall(height: Int, maximum: Int)
    case renderFailed

    public var description: String {
        switch self {
        case .empty: return "Enter some text."
        case .badSize(let s): return "Text size \(s) is outside \(ShapedTextOptions.sizeRange.lowerBound) to \(ShapedTextOptions.sizeRange.upperBound) dots."
        case .noInk: return "No installed font drew any of this text."
        case .tooWide(let w, let m): return "The artwork would be \(w) dots wide; the limit is \(m). Use a smaller size or shorter text."
        case .tooTall(let h, let m): return "The artwork would be \(h) dots tall; the limit is \(m). Use a smaller size or fewer lines."
        case .renderFailed: return "The text could not be drawn."
        }
    }
}

public struct ShapedTextArtwork: Sendable {
    /// The thresholded dots, cropped to the ink. 1 means ink.
    public let bitmap: Bitmap
    /// Distinct fonts CoreText used for the shaped runs, in order of first use (full names).
    public let fontNames: [String]
    /// Glyphs after shaping. Fewer than the characters means ligatures or combining marks were applied.
    public let glyphCount: Int
    public let characterCount: Int
    public let hasRightToLeftRuns: Bool
    /// True when at least one run fell back to the placeholder font: no installed font has those characters.
    public let hasUncoveredCharacters: Bool
    /// Things to tell the user.
    public let warnings: [String]
}

public enum ShapedText {
    /// Shape `text` and rasterise it. Throws instead of scaling when the result would exceed the limits,
    /// because the dots are meant to be exactly what prints.
    public static func render(_ text: String, options: ShapedTextOptions = .init()) throws -> ShapedTextArtwork {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ShapedTextError.empty }
        guard ShapedTextOptions.sizeRange.contains(options.pixelSize) else { throw ShapedTextError.badSize(options.pixelSize) }
        let size = CGFloat(options.pixelSize)

        let font = baseFont(options, size: size)
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        if let language = options.language, !language.isEmpty {
            attributes[NSAttributedString.Key(kCTLanguageAttributeName as String)] = language
        }

        let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        var lines: [(line: CTLine, ascent: CGFloat, descent: CGFloat, leading: CGFloat, width: CGFloat)] = []
        var fontNames: [String] = []
        var glyphs = 0, rtl = false, uncovered = false
        for row in rows {
            // An empty row still takes a line of height.
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: row.isEmpty ? " " : row, attributes: attributes))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
            lines.append((line, ascent, descent, leading, width))
            for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
                glyphs += CTRunGetGlyphCount(run)
                if CTRunGetStatus(run).contains(.rightToLeft) { rtl = true }
                let attrs = CTRunGetAttributes(run) as NSDictionary
                if let runFont = attrs[kCTFontAttributeName as String] {
                    let f = runFont as! CTFont
                    let ps = CTFontCopyPostScriptName(f) as String
                    if ps == "LastResort" { uncovered = true }
                    let full = CTFontCopyFullName(f) as String
                    if !fontNames.contains(full) { fontNames.append(full) }
                }
            }
        }

        // Layout: each line is as tall as its font box; the canvas is the widest line plus a pixel of slack each side.
        let pad = 2
        let heights = lines.map { Int(ceil($0.ascent + $0.descent + $0.leading)) }
        let canvasHeight = heights.reduce(0, +) + 2 * pad
        let canvasWidth = Int(ceil(lines.map(\.width).max() ?? 0)) + 2 * pad
        // Sanity bound before allocating; the exact limits are checked on the cropped ink below.
        guard canvasWidth <= options.maximumWidth + 2 * options.pixelSize else {
            throw ShapedTextError.tooWide(width: canvasWidth, maximum: options.maximumWidth)
        }
        guard canvasHeight <= options.maximumHeight + 2 * options.pixelSize else {
            throw ShapedTextError.tooTall(height: canvasHeight, maximum: options.maximumHeight)
        }

        guard let context = CGContext(data: nil, width: canvasWidth, height: canvasHeight, bitsPerComponent: 8, bytesPerRow: canvasWidth,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
            throw ShapedTextError.renderFailed
        }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: canvasWidth, height: canvasHeight))
        context.setFillColor(gray: 0, alpha: 1)
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(false)
        context.setAllowsFontSubpixelPositioning(false)
        context.setShouldSubpixelPositionFonts(false)
        context.setShouldSubpixelQuantizeFonts(false)

        var top = pad
        let flush: CGFloat = options.alignment == .left ? 0 : options.alignment == .centre ? 0.5 : 1
        for (i, l) in lines.enumerated() {
            let inner = CGFloat(canvasWidth - 2 * pad)
            let offset = CTLineGetPenOffsetForFlush(l.line, flush, Double(inner))
            // Core Graphics origin is bottom-left; the buffer's first row is the top.
            let baseline = CGFloat(canvasHeight) - CGFloat(top) - l.ascent
            context.textPosition = CGPoint(x: CGFloat(pad) + CGFloat(offset), y: baseline)
            CTLineDraw(l.line, context)
            top += heights[i]
        }

        guard let raw = context.data else { throw ShapedTextError.renderFailed }
        let buffer = raw.bindMemory(to: UInt8.self, capacity: canvasWidth * canvasHeight)
        // The buffer holds brightness (255 = paper); coverage is its complement.
        let minimumCoverage = max(1, Int(options.threshold))
        let ink = (0..<(canvasWidth * canvasHeight)).map { 255 - Int(buffer[$0]) >= minimumCoverage ? UInt8(1) : UInt8(0) }
        guard let cropped = crop(Bitmap(width: canvasWidth, height: canvasHeight, data: ink)) else { throw ShapedTextError.noInk }
        guard cropped.width <= options.maximumWidth else { throw ShapedTextError.tooWide(width: cropped.width, maximum: options.maximumWidth) }
        guard cropped.height <= options.maximumHeight else { throw ShapedTextError.tooTall(height: cropped.height, maximum: options.maximumHeight) }

        var warnings: [String] = []
        if uncovered { warnings.append("No installed font has some of these characters; they would print as placeholder boxes. Choose a font that covers them.") }
        if options.pixelSize < 16 { warnings.append("Below 16 dots, outlines rasterised this way can break up. Check the proof before printing.") }
        let characterCount = text.filter { !$0.isNewline }.count
        return ShapedTextArtwork(bitmap: cropped, fontNames: fontNames, glyphCount: glyphs, characterCount: characterCount,
                                 hasRightToLeftRuns: rtl, hasUncoveredCharacters: uncovered, warnings: warnings)
    }

    private static func baseFont(_ options: ShapedTextOptions, size: CGFloat) -> CTFont {
        var font: CTFont
        if let family = options.family, !family.isEmpty {
            font = CTFontCreateWithName(family as CFString, size, nil)
        } else {
            font = CTFontCreateUIFontForLanguage(.system, size, options.language as CFString?) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        }
        if options.bold, let bolded = CTFontCreateCopyWithSymbolicTraits(font, size, nil, .boldTrait, .boldTrait) { font = bolded }
        return font
    }

    /// Trim blank rows and columns. Nil when nothing is inked.
    private static func crop(_ b: Bitmap) -> Bitmap? {
        var minX = b.width, maxX = -1, minY = b.height, maxY = -1
        for y in 0..<b.height { for x in 0..<b.width where b.data[y * b.width + x] != 0 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        guard maxX >= 0 else { return nil }
        let w = maxX - minX + 1, h = maxY - minY + 1
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { out[y * w + x] = b.data[(minY + y) * b.width + minX + x] } }
        return Bitmap(width: w, height: h, data: out)
    }
}
#endif
