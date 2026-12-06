// On-screen look of a label, for previews only. Never on the print path.
//
// A 1-bit label zoomed with hard squares shows every stair step, which reads
// as grain on screen although the tape looks smooth: the dots are 0.125 mm
// and the head's heat rounds them. `smooth` draws the same dots at `scale`
// pixels per dot with each edge traced through the midpoints between dots
// (bilinear sample, cut at one half). The result is still pure black and
// white, keeps 1-dot lines 1 dot wide, and adds or removes no dot centre.

import Foundation
import SupvanCore

public enum InkPreview {
    /// Largest output, in pixels, before `scale` is reduced to fit.
    public static let pixelBudget = 8_000_000

    /// The scale `smooth` will use for `wanted` pixels per dot on `b`.
    public static func scale(for b: Bitmap, wanted: Int) -> Int {
        var s = max(1, wanted)
        while s > 1 && b.width * s * b.height * s > pixelBudget { s -= 1 }
        return s
    }

    /// `b` drawn at `scale` pixels per dot with smoothed edges.
    public static func smooth(_ b: Bitmap, scale: Int) -> Bitmap {
        let s = max(1, scale)
        guard s > 1, b.width > 0, b.height > 0 else { return b }
        let w = b.width * s, h = b.height * s
        var out = [UInt8](repeating: 0, count: w * h)
        // Sample positions repeat every `s` pixels; precompute the source index
        // and weight for one period.
        var i0 = [Int](repeating: 0, count: s), f = [Double](repeating: 0, count: s)
        for k in 0..<s {
            let p = (Double(k) + 0.5) / Double(s) - 0.5
            let fl = p.rounded(.down)
            i0[k] = Int(fl); f[k] = p - fl
        }
        @inline(__always) func at(_ x: Int, _ y: Int) -> Double {
            x < 0 || y < 0 || x >= b.width || y >= b.height ? 0 : Double(b.data[y * b.width + x])
        }
        for y in 0..<h {
            let sy = y / s + i0[y % s], fy = f[y % s]
            for x in 0..<w {
                let sx = x / s + i0[x % s], fx = f[x % s]
                let a = at(sx, sy), c = at(sx + 1, sy), d = at(sx, sy + 1), e = at(sx + 1, sy + 1)
                if a == c && c == d && d == e { if a != 0 { out[y * w + x] = 1 }; continue }
                let v = (a * (1 - fx) + c * fx) * (1 - fy) + (d * (1 - fx) + e * fx) * fy
                if v >= 0.5 { out[y * w + x] = 1 }
            }
        }
        return Bitmap(width: w, height: h, data: out)
    }
}
