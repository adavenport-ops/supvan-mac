// First-hardware-test pattern. Reading it:
// - Border on every edge of the 96-dot band: a missing edge means clipping at that end.
// - Dashed rows at dots 4 and 91 mark the vendor 88-dot band; if only those
//   survive, the head (or profile) is clipping to 88.
// - Grid every 5 mm, ticks every 1 mm along the top: measure scale.
// - Solid diamond on the centre point: measure centring across the tape.
// - Solid wedge in the top-left (first column out, row 0): it must come out at
//   the leading end, on the same side as on screen. Anywhere else = mirrored or flipped.

import Foundation

public enum TestPattern {
    public static func borderAndGrid(lengthMM: Int = 50) -> Bitmap {
        let w = lengthMM * dotsPerMM, h = headDots
        return Bitmap(width: w, height: h) { x, y in
            if x == 0 || x == w - 1 || y == 0 || y == h - 1 { return true }
            if (y == 4 || y == 91) && (x / 4) % 2 == 0 { return true }
            if x % 40 == 0 || (y % 40 == 0 && y > 0) { return true }
            if x % 8 == 0 && y < 3 { return true }
            if x < 24 && y < 24 && x + y < 24 { return true }
            let cx = w / 2, cy = h / 2
            if abs(x - cx) + abs(y - cy) <= 5 { return true } // solid diamond on the centre point
            return false
        }
    }
}
