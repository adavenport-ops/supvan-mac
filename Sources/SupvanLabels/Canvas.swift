// A mutable 1-bit drawing surface. Everything is in whole dots; nothing is
// anti-aliased, resampled or dithered.

import SupvanCore

public struct Canvas: Sendable {
    public let width: Int
    public let height: Int
    public private(set) var data: [UInt8]

    // Rotation maps paint operations directly into the label's dot buffer.
    // The untouched dots and paper-coloured writes keep their usual layer semantics.
    var transform: ElementTransform?

    public init(width: Int, height: Int) {
        self.width = max(0, width); self.height = max(0, height)
        data = [UInt8](repeating: 0, count: self.width * self.height)
    }

    public var bitmap: Bitmap { Bitmap(width: width, height: height, data: data) }

    var bounds: DotRect { DotRect(x: 0, y: 0, w: width, h: height) }

    func mapped(_ rect: DotRect) -> DotRect { transform?.apply(to: rect) ?? rect }

    @inline(__always) public mutating func set(_ x: Int, _ y: Int, _ ink: Bool = true) {
        let dot = mapped(DotRect(x: x, y: y, w: 1, h: 1))
        guard bounds.contains(dot.x, dot.y) else { return }
        data[dot.y * width + dot.x] = ink ? 1 : 0
    }

    public subscript(x: Int, y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height && data[y * width + x] != 0 }

    public mutating func fill(x: Int, y: Int, w: Int, h: Int, ink: Bool = true) {
        guard w > 0, h > 0 else { return }
        let rect = mapped(DotRect(x: x, y: y, w: w, h: h))
        let x0 = max(0, rect.x), y0 = max(0, rect.y), x1 = min(width, rect.right), y1 = min(height, rect.bottom)
        guard x0 < x1, y0 < y1 else { return }
        for yy in y0..<y1 { for xx in x0..<x1 { data[yy * width + xx] = ink ? 1 : 0 } }
    }

    public mutating func invert(x: Int, y: Int, w: Int, h: Int) {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
        guard x0 < x1, y0 < y1 else { return }
        for yy in y0..<y1 { for xx in x0..<x1 { data[yy * width + xx] ^= 1 } }
    }

    /// Rectangle outline `t` dots thick, drawn inside the bounds.
    public mutating func box(x: Int, y: Int, w: Int, h: Int, thickness t: Int) {
        fill(x: x, y: y, w: w, h: t); fill(x: x, y: y + h - t, w: w, h: t)
        fill(x: x, y: y, w: t, h: h); fill(x: x + w - t, y: y, w: t, h: h)
    }

    /// Straight line with a square pen `t` dots wide (Bresenham).
    public mutating func line(x0: Int, y0: Int, x1: Int, y1: Int, thickness t: Int) {
        let dx = abs(x1 - x0), dy = abs(y1 - y0)
        let pad = (t - 1) / 2
        if dx == 0, dy == 0 {
            fill(x: x0 - pad, y: y0 - pad, w: t, h: t)
            return
        }

        // Bresenham's minor coordinate after each step on the major axis.
        // Compute the first visible step directly to clip very long lines.
        let horizontal = dx >= dy
        let major = max(dx, dy), minor = min(dx, dy)
        let start = horizontal ? x0 : y0
        let sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1
        let direction = horizontal ? sx : sy
        let clip = transform?.sourceRect(for: bounds) ?? bounds
        let low = (horizontal ? clip.x : clip.y) + pad - t + 1
        let high = (horizontal ? clip.right : clip.bottom) + pad - 1
        let first = max(0, direction > 0 ? low - start : start - high)
        let last = min(major, direction > 0 ? high - start : start - low)
        guard first <= last else { return }

        for step in first...last {
            let cross = Int((UInt64(step) * UInt64(minor) + UInt64(major / 2)) / UInt64(major))
            let x = x0 + sx * (horizontal ? step : cross)
            let y = y0 + sy * (horizontal ? cross : step)
            fill(x: x - pad, y: y - pad, w: t, h: t)
        }
    }

    /// Paste a bitmap; ink only (paper leaves what is underneath).
    public mutating func draw(_ b: Bitmap, x: Int, y: Int, scale: Int = 1) {
        let s = max(1, scale)
        for yy in 0..<b.height { for xx in 0..<b.width where b[xx, yy] { fill(x: x + xx * s, y: y + yy * s, w: s, h: s) } }
    }

    /// One line of text with its baseline at `baseline`. Returns the advance.
    @discardableResult
    public mutating func text(_ s: String, face: FontFace, x: Int, baseline: Int) -> Int {
        text(s, face: face, x: x, baseline: baseline, ink: true, clip: nil)
    }

    @discardableResult
    mutating func text(_ s: String, face: FontFace, x: Int, baseline: Int, ink: Bool, clip: DotRect?) -> Int {
        var pen = x
        for c in s {
            guard let g = face.glyph(c) else { continue }
            for gy in 0..<g.height {
                for gx in 0..<g.width where g.ink(gx, gy) {
                    let dotX = pen + g.xOffset + gx
                    let dotY = baseline + g.yOffset + gy
                    if clip?.contains(dotX, dotY) ?? true { set(dotX, dotY, ink) }
                }
            }
            pen += g.advance
        }
        return pen - x
    }
}
