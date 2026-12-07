// Explicit artwork preparation before a bitmap enters the 1:1 print path.

import Foundation
import SupvanCore

public enum ArtworkMode: String, CaseIterable, Sendable {
    case illustration, photo, silhouette
}

public enum ArtworkSilhouette {
    /// Extract a 1-bit silhouette outline from luminance samples in 0...255 using
    /// a clamped-border 3×3 Sobel gradient. A step edge of contrast Δ yields
    /// magnitude Δ; uniform areas produce zero ink for every threshold >= 1.
    public static func outline(_ samples: [Double], width: Int, height: Int, threshold: Double) -> [UInt8] {
        guard width > 0, height > 0, samples.count == width * height else { return [] }
        let cutoff = max(1.0, threshold)
        var dots = [UInt8](repeating: 0, count: samples.count)
        @inline(__always) func luma(_ x: Int, _ y: Int) -> Double {
            let cx = min(max(x, 0), width - 1)
            let cy = min(max(y, 0), height - 1)
            return samples[cy * width + cx]
        }
        for y in 0..<height {
            for x in 0..<width {
                let tl = luma(x - 1, y - 1), tc = luma(x, y - 1), tr = luma(x + 1, y - 1)
                let ml = luma(x - 1, y),                           mr = luma(x + 1, y)
                let bl = luma(x - 1, y + 1), bc = luma(x, y + 1), br = luma(x + 1, y + 1)
                let gx = -tl + tr - 2 * ml + 2 * mr - bl + br
                let gy = -tl - 2 * tc - tr + bl + 2 * bc + br
                let magnitude = (gx * gx + gy * gy).squareRoot() / 4.0
                if magnitude >= cutoff {
                    dots[y * width + x] = 1
                }
            }
        }
        return dots
    }
}

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import ImageIO

public enum ArtworkPreparationError: LocalizedError, CustomStringConvertible {
    case invalidHeight(Int)
    case tooWide
    case oversizedSource(URL)
    case unreadable(URL)

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .invalidHeight(let height): return "Artwork height \(height) must be 1 to \(headDots) dots"
        case .tooWide: return "Artwork will exceed 300 mm at this height. Choose a smaller height or crop the source."
        case .oversizedSource(let url): return "Artwork source is too large to decode: \(url.lastPathComponent)"
        case .unreadable(let url): return "Could not read artwork: \(url.lastPathComponent)"
        }
    }
}

public enum ArtworkPreparer {
    /// Convert an image to the requested height in printer dots. The width comes
    /// from the oriented image's aspect ratio. Transparency is white paper.
    public static func prepare(_ url: URL, heightDots: Int = 88, mode: ArtworkMode = .illustration,
                               threshold: UInt8 = 144) throws -> Bitmap {
        guard (1...headDots).contains(heightDots) else { throw ArtworkPreparationError.invalidHeight(heightDots) }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelsWide = properties[kCGImagePropertyPixelWidth] as? Int, pixelsWide > 0,
              let pixelsHigh = properties[kCGImagePropertyPixelHeight] as? Int, pixelsHigh > 0 else {
            throw ArtworkPreparationError.unreadable(url)
        }
        // Even a thumbnail decoder can need to expand a full source raster.
        guard max(pixelsWide, pixelsHigh) <= 32_768, pixelsWide <= 64 * 1024 * 1024 / pixelsHigh else {
            throw ArtworkPreparationError.oversizedSource(url)
        }
        // EXIF 5 through 8 transpose the axes. ImageIO applies the same transform below.
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let transpose = (5...8).contains(orientation)
        let ratio = transpose ? Double(pixelsHigh) / Double(pixelsWide) : Double(pixelsWide) / Double(pixelsHigh)
        let widthDots = max(1, Int((ratio * Double(heightDots)).rounded()))
        guard widthDots <= 300 * dotsPerMM else { throw ArtworkPreparationError.tooWide }

        // Decode no more than four samples across each destination dot on the
        // longer axis. Keep smaller originals at their original resolution.
        let maxPixelSize = min(max(pixelsWide, pixelsHigh), 4 * max(widthDots, heightDots))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { throw ArtworkPreparationError.unreadable(url) }
        return try prepare(cgImage: image, heightDots: heightDots, mode: mode, threshold: threshold)
    }

    /// Convert an already-oriented in-memory `CGImage` (for example a user-selected
    /// source crop or rendered PDF page) to printer dots at `heightDots` rows.
    /// Transparency composites onto white paper; original inputs are never modified.
    public static func prepare(cgImage image: CGImage, heightDots: Int = 88, mode: ArtworkMode = .illustration,
                               threshold: UInt8 = 144) throws -> Bitmap {
        guard (1...headDots).contains(heightDots) else { throw ArtworkPreparationError.invalidHeight(heightDots) }
        let pixelsWide = image.width
        let pixelsHigh = image.height
        guard pixelsWide > 0, pixelsHigh > 0 else {
            throw ArtworkPreparationError.unreadable(URL(fileURLWithPath: "captured-image"))
        }
        guard max(pixelsWide, pixelsHigh) <= 32_768, pixelsWide <= 64 * 1024 * 1024 / pixelsHigh else {
            throw ArtworkPreparationError.oversizedSource(URL(fileURLWithPath: "captured-image"))
        }
        let ratio = Double(pixelsWide) / Double(pixelsHigh)
        let widthDots = max(1, Int((ratio * Double(heightDots)).rounded()))
        guard widthDots <= 300 * dotsPerMM else { throw ArtworkPreparationError.tooWide }
        guard let samples = luminance(of: image) else {
            throw ArtworkPreparationError.unreadable(URL(fileURLWithPath: "captured-image"))
        }
        let luminance = areaAverage(samples, width: image.width, height: image.height, to: widthDots, heightDots)

        let dots: [UInt8]
        switch mode {
        case .illustration: dots = luminance.map { $0 < Double(threshold) ? 1 : 0 }
        case .photo: dots = diffuse(luminance, width: widthDots, height: heightDots, threshold: Double(max(1, threshold)))
        case .silhouette: dots = ArtworkSilhouette.outline(luminance, width: widthDots, height: heightDots, threshold: Double(max(1, threshold)))
        }
        return Bitmap(width: widthDots, height: heightDots, data: dots)
    }

    private static func luminance(of image: CGImage) -> [Int]? {
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let rect = CGRect(x: 0, y: 0, width: width, height: height)
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(rect)
            context.draw(image, in: rect)
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: rgba.count, by: 4).map { index in
            // Rec. 601 luma in thousandths, so an exact threshold stays exact.
            299 * Int(rgba[index]) + 587 * Int(rgba[index + 1]) + 114 * Int(rgba[index + 2])
        }
    }

    /// Average the fractional area covered by each destination dot before discarding any tones.
    private static func areaAverage(_ samples: [Int], width: Int, height: Int, to dotWidth: Int, _ dotHeight: Int) -> [Double] {
        // Work on a grid where a source pixel is dotWidth × dotHeight units
        // and an output dot is width × height units, making overlaps exact.
        let normalisation = Double(1000 * width * height)
        var result = [Double](repeating: 0, count: dotWidth * dotHeight)
        for y in 0..<dotHeight {
            let top = y * height, bottom = top + height
            let rows = (top / dotHeight)..<((bottom + dotHeight - 1) / dotHeight)
            for x in 0..<dotWidth {
                let left = x * width, right = left + width
                let columns = (left / dotWidth)..<((right + dotWidth - 1) / dotWidth)
                var total = 0
                for row in rows {
                    let vertical = min(bottom, (row + 1) * dotHeight) - max(top, row * dotHeight)
                    for col in columns {
                        let horizontal = min(right, (col + 1) * dotWidth) - max(left, col * dotWidth)
                        total += samples[row * width + col] * horizontal * vertical
                    }
                }
                result[y * dotWidth + x] = Double(total) / normalisation
            }
        }
        return result
    }

    /// Floyd–Steinberg error diffusion, alternating direction each row.
    private static func diffuse(_ samples: [Double], width: Int, height: Int, threshold: Double) -> [UInt8] {
        var dots = [UInt8](repeating: 0, count: samples.count)
        // One extra entry at either edge absorbs error falling off the bitmap.
        var current = [Double](repeating: 0, count: width + 2)
        var next = current
        for y in 0..<height {
            let forward = y.isMultiple(of: 2)
            let direction = forward ? 1 : -1
            let columns = stride(from: forward ? 0 : width - 1, through: forward ? width - 1 : 0, by: direction)
            for x in columns {
                let index = y * width + x, errorIndex = x + 1
                let value = samples[index] + current[errorIndex]
                let black = value < threshold
                dots[index] = black ? 1 : 0
                let error = (value - (black ? 0 : 255)) / 16
                current[errorIndex + direction] += 7 * error
                next[errorIndex - direction] += 3 * error
                next[errorIndex] += 5 * error
                next[errorIndex + direction] += error
            }
            current = next
            next = [Double](repeating: 0, count: width + 2)
        }
        return dots
    }
}
#endif
