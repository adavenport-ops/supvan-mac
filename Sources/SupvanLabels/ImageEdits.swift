// Opt-in edits on an imported label, applied to the 1-bit bitmap after the
// hard threshold (#26, ADR 0003). None changes a dot's value by interpolation:
// crop removes blank edges, invert flips every dot, dilate grows ink by one
// dot, and scale repeats each dot n x n. An import with no edits is the file,
// 1:1, as before.

import SupvanCore

public struct ImageEdits: Equatable, Codable, Sendable {
    /// Trim blank columns and rows at the edges.
    public var crop = false
    /// White ink on black.
    public var invert = false
    /// Grow ink by one dot (up, down, left, right): hairlines that would vanish on thermal paper.
    public var dilate = false
    /// Whole-number dot repeat, 1 to 4.
    public var scale = 1

    public init(crop: Bool = false, invert: Bool = false, dilate: Bool = false, scale: Int = 1) {
        self.crop = crop
        self.invert = invert
        self.dilate = dilate
        self.scale = scale
    }

    public var isIdentity: Bool { self == ImageEdits() }

    /// Order: crop, scale, dilate, invert. Cropping first means scale and
    /// invert act on the art, not on its blank margin.
    public func apply(_ b: Bitmap) -> Bitmap {
        var r = b
        if crop { r = ImageTools.cropToInk(r) }
        if scale > 1 { r = ImageTools.repeatDots(r, by: scale) }
        if dilate { r = ImageTools.dilate(r) }
        if invert { r = ImageTools.invert(r) }
        return r
    }
}

public enum ImageTools {
    /// Bounding box of the ink; nil for a blank bitmap.
    public static func inkBounds(_ b: Bitmap) -> (x: Int, y: Int, w: Int, h: Int)? {
        var minX = b.width, minY = b.height, maxX = -1, maxY = -1
        for y in 0..<b.height {
            for x in 0..<b.width where b.data[y * b.width + x] != 0 {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= 0 else { return nil }
        return (minX, minY, maxX - minX + 1, maxY - minY + 1)
    }

    /// The ink's bounding box, dots unchanged. A blank bitmap comes back as it was.
    public static func cropToInk(_ b: Bitmap) -> Bitmap {
        guard let r = inkBounds(b) else { return b }
        return Bitmap(width: r.w, height: r.h) { x, y in b[r.x + x, r.y + y] }
    }

    public static func invert(_ b: Bitmap) -> Bitmap {
        Bitmap(width: b.width, height: b.height, data: b.data.map { $0 == 0 ? 1 : 0 })
    }

    /// One dot of growth in the four axis directions.
    public static func dilate(_ b: Bitmap) -> Bitmap {
        Bitmap(width: b.width, height: b.height) { x, y in
            b[x, y] || (x > 0 && b[x - 1, y]) || (x + 1 < b.width && b[x + 1, y])
                || (y > 0 && b[x, y - 1]) || (y + 1 < b.height && b[x, y + 1])
        }
    }

    /// Each dot becomes an n x n block. Whole numbers only, never a fraction.
    public static func repeatDots(_ b: Bitmap, by n: Int) -> Bitmap {
        let n = max(1, min(4, n))
        return Bitmap(width: b.width * n, height: b.height * n) { x, y in b[x / n, y / n] }
    }

    /// The largest whole-number repeat that keeps `height` within `limit`
    /// dots (88 by default: the band every profile prints); 1 if none fits.
    public static func fitScale(height: Int, limit: Int = 88) -> Int {
        guard height > 0 else { return 1 }
        return max(1, min(4, limit / height))
    }
}
