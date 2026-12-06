// From an image to the page the driver prints: 1:1, centred on a canvas of
// the label's length by 96 dots. Never scales.

import Foundation

public struct LabelLayout: Sendable, Equatable {
    public var labelLengthMM: Int
    public var profile: ProtocolProfile

    public init(labelLengthMM: Int, profile: ProtocolProfile) {
        self.labelLengthMM = labelLengthMM
        self.profile = profile
    }

    public var canvasWidth: Int { labelLengthMM * dotsPerMM }

    /// Smallest whole-mm label that holds `width` dots.
    public static func lengthMM(forWidth width: Int) -> Int { (width + dotsPerMM - 1) / dotsPerMM }

    public func page(for image: Bitmap) -> Bitmap {
        image.centred(onWidth: canvasWidth, height: headDots)
    }

    /// What will not print, in words.
    public func warnings(for image: Bitmap) -> [String] {
        var w: [String] = []
        if image.width > canvasWidth {
            w.append("\(image.width) px wide: wider than the \(labelLengthMM) mm label (\(canvasWidth) dots), ends will be cropped")
        }
        // Warn only when ink actually lands where the head doesn't print, so a
        // full-width template with clean ends prints without noise.
        let e = profile.edgeLoss
        let left = (canvasWidth - image.width) / 2
        let top = (headDots - image.height) / 2
        let lostCol = { (x: Int) in left + x < e.left || left + x >= canvasWidth - e.right }
        let lostRow = { (y: Int) in top + y < e.top || top + y >= headDots - e.bottom }
        var inkInEnds = false, inkInRows = false
        for y in 0..<image.height {
            for x in 0..<image.width where image[x, y] {
                if lostCol(x) { inkInEnds = true }
                if lostRow(y) { inkInRows = true }
            }
            if inkInEnds && inkInRows { break }
        }
        if inkInEnds {
            if e.left == e.right {
                w.append("The first and last \(e.left) dot\(e.left == 1 ? "" : "s") of the label are not printed (\(profile.rawValue) profile); ink there is lost")
            } else {
                w.append("The first \(e.left) and last \(e.right) dot columns of the label do not print on the E11 (\(profile.rawValue) profile, ADR 0004); ink there is lost")
            }
        }
        if inkInRows {
            if e.top == e.bottom {
                w.append("\(profile.rawValue) profile prints only the middle \(profile.inkRows) of \(headDots) rows; ink outside them is lost")
            } else {
                var parts: [String] = []
                if e.top > 0 { parts.append("top \(e.top)") }
                if e.bottom > 0 { parts.append("bottom \(e.bottom)") }
                w.append("The \(parts.joined(separator: " and ")) rows do not print on the E11 (\(profile.rawValue) profile, ADR 0004); ink there is lost")
            }
        }
        return w
    }

    /// The dots that will actually print, for a true-size preview.
    public func printedDots(for image: Bitmap) throws -> Bitmap {
        let page = page(for: image)
        let g = try HeadRaster.place(page, inkRows: profile.inkRows, endTrim: profile.endTrimDots)
        var d = [UInt8](repeating: 0, count: canvasWidth * headDots)
        let start = profile == .g15 ? profile.endTrimDots : ESeriesEncoder.marginDots
        let skip = profile == .g15 ? 0 : ESeriesEncoder.marginDots
        for r in 0..<headDots {
            for c in skip..<(g.cols - skip) where g.dots[r * g.cols + c] != 0 {
                let x = (profile == .g15 ? start + c : c)
                if x < canvasWidth { d[r * canvasWidth + x] = 1 }
            }
        }
        return Bitmap(width: canvasWidth, height: headDots, data: d)
    }
}
