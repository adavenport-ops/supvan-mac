// 1-bit images and their placement on the 96-dot head.
// Row 0 of the image is head dot 0, column 0 prints first, LSB-first column
// bytes. Both references agree (marco308 render.to_raster, verified on an E11
// on 2026-10-01: not mirrored or flipped; khromov e11Raster / columnBytes).

import Foundation

public let headDots = 96
public let dotsPerMM = 8
public let bytesPerColumn = headDots / 8

/// Row-major 1-bit image: data[y * width + x] == 1 means ink.
public struct Bitmap: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height)
        self.width = width; self.height = height; self.data = data
    }

    public init(width: Int, height: Int, ink: (Int, Int) -> Bool) {
        var d = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height { for x in 0..<width where ink(x, y) { d[y * width + x] = 1 } }
        self.init(width: width, height: height, data: d)
    }

    public subscript(x: Int, y: Int) -> Bool { data[y * width + x] != 0 }

    /// Hard threshold, no resampling, no dithering. `luma` is 0 (black) ... 255
    /// (white); a pixel inks when it is mostly opaque and darker than `threshold`.
    public static func threshold(width: Int, height: Int, luma: [UInt8], alpha: [UInt8]? = nil, threshold: UInt8 = 144) -> Bitmap {
        var d = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) {
            if let a = alpha, a[i] < 128 { continue }
            if luma[i] < threshold { d[i] = 1 }
        }
        return Bitmap(width: width, height: height, data: d)
    }

    /// Place this image 1:1 on a canvas, centred both ways, cropping what does
    /// not fit. Never scales.
    public func centred(onWidth w: Int, height h: Int) -> Bitmap {
        let ox = (w - width) / 2, oy = (h - height) / 2
        var d = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h {
            let sy = y - oy
            guard sy >= 0 && sy < height else { continue }
            for x in 0..<w {
                let sx = x - ox
                if sx >= 0 && sx < width && data[sy * width + sx] != 0 { d[y * w + x] = 1 }
            }
        }
        return Bitmap(width: w, height: h, data: d)
    }

    /// Keep the centred `rows` rows (khromov cropRowsCentered / the apps' safeData).
    public func cropRowsCentred(_ rows: Int) -> Bitmap {
        guard height > rows else { return self }
        let off = (height - rows) / 2
        return Bitmap(width: width, height: rows, data: Array(data[(off * width)..<((off + rows) * width)]))
    }
}

/// A label ready for the head: 96 rows by `cols` columns.
public struct HeadRaster: Equatable, Sendable {
    public let cols: Int
    /// Row-major, 96 x cols.
    public let dots: [UInt8]

    /// Column-major, 12 bytes per column, row r in byte r/8 bit r%8.
    public var columnBytes: [UInt8] {
        var out = [UInt8](repeating: 0, count: cols * bytesPerColumn)
        for r in 0..<headDots {
            let mask = UInt8(1 << (r & 7)), byte = r >> 3
            for c in 0..<cols where dots[r * cols + c] != 0 {
                out[c * bytesPerColumn + byte] |= mask
            }
        }
        return out
    }

    /// Place a page on the head like G15Print.initImageData: keep the centred
    /// `inkRows` rows, centre them on the 96 dots, and drop `endTrim` columns
    /// at each end. G15 profile: inkRows 88, endTrim 16. E-series profile: 96, 0.
    public static func place(_ page: Bitmap, inkRows: Int, endTrim: Int) throws -> HeadRaster {
        let g = page.cropRowsCentred(min(inkRows, headDots))
        let cols = g.width - 2 * endTrim
        guard cols > 0 else { throw E11Error.emptyLabel }
        var out = [UInt8](repeating: 0, count: headDots * cols)
        let top = (headDots - g.height) >> 1
        for r in 0..<g.height {
            for c in 0..<cols where g.data[r * g.width + c + endTrim] != 0 {
                out[(top + r) * cols + c] = 1
            }
        }
        return HeadRaster(cols: cols, dots: out)
    }
}
