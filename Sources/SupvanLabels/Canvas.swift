// A mutable 1-bit drawing surface. Everything is in whole dots; nothing is
// anti-aliased, resampled or dithered.

import SupvanCore

public struct Canvas: Sendable {
    public let width: Int
    public let height: Int
    public private(set) var data: [UInt8]

    public init(width: Int, height: Int) {
        self.width = max(0, width); self.height = max(0, height)
        data = [UInt8](repeating: 0, count: self.width * self.height)
    }

    public var bitmap: Bitmap { Bitmap(width: width, height: height, data: data) }

    @inline(__always) public mutating func set(_ x: Int, _ y: Int, _ ink: Bool = true) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        data[y * width + x] = ink ? 1 : 0
    }

    public subscript(x: Int, y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height && data[y * width + x] != 0 }

    public mutating func fill(x: Int, y: Int, w: Int, h: Int, ink: Bool = true) {
        let x0 = max(0, x), y0 = max(0, y), x1 = min(width, x + w), y1 = min(height, y + h)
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
        var x = x0, y = y0
        let dx = abs(x1 - x0), dy = -abs(y1 - y0), sx = x0 < x1 ? 1 : -1, sy = y0 < y1 ? 1 : -1
        var err = dx + dy
        let o = (t - 1) / 2
        while true {
            fill(x: x - o, y: y - o, w: t, h: t)
            if x == x1 && y == y1 { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x += sx }
            if e2 <= dx { err += dx; y += sy }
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
        var pen = x
        for c in s {
            guard let g = face.glyph(c) else { continue }
            for gy in 0..<g.height { for gx in 0..<g.width where g.ink(gx, gy) { set(pen + g.xOffset + gx, baseline + g.yOffset + gy) } }
            pen += g.advance
        }
        return pen - x
    }
}
