// PNG (or any ImageIO format) to a 1-bit Bitmap at native pixel size: no
// scaling, no smoothing, no dithering, one hard threshold.

#if canImport(ImageIO) && canImport(CoreGraphics)
import CoreGraphics
import SupvanCore
import Foundation
import ImageIO

public struct LoadedLabel: Sendable {
    public let url: URL
    public let bitmap: Bitmap
    public let warnings: [String]
}

public enum ImageLoaderError: Error, CustomStringConvertible {
    case unreadable(URL)
    case exceedsSize(URL, width: Int, height: Int)
    public var description: String {
        switch self {
        case .unreadable(let u): return "Could not read \(u.lastPathComponent)"
        case .exceedsSize(let u, let width, let height):
            return "\(u.lastPathComponent) exceeds the maximum image size of \(width) × \(height) pixels"
        }
    }
}

public enum ImageLoader {
    public static let imageExtensions: Set<String> = ["png", "bmp", "gif", "tif", "tiff"]

    public static func load(_ url: URL, threshold: UInt8 = 144, maximumSize: (width: Int, height: Int)? = nil) throws -> LoadedLabel {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw ImageLoaderError.unreadable(url) }
        if let maximumSize {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
                  let width = properties[kCGImagePropertyPixelWidth as String] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight as String] as? Int,
                  width > 0, height > 0 else { throw ImageLoaderError.unreadable(url) }
            if width > maximumSize.width || height > maximumSize.height {
                throw ImageLoaderError.exceedsSize(url, width: maximumSize.width, height: maximumSize.height)
            }
        }
        guard let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { throw ImageLoaderError.unreadable(url) }
        let w = img.width, h = img.height
        if let maximumSize, w > maximumSize.width || h > maximumSize.height {
            throw ImageLoaderError.exceedsSize(url, width: maximumSize.width, height: maximumSize.height)
        }
        guard w > 0, h > 0, w <= Int.max / 4 / h else { throw ImageLoaderError.unreadable(url) }
        let pixels = w * h
        var rgba = [UInt8](repeating: 0, count: pixels * 4)
        let ok = rgba.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .none
            ctx.setShouldAntialias(false)
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)) // same size: no resampling
            return true
        }
        guard ok else { throw ImageLoaderError.unreadable(url) }
        var luma = [UInt8](repeating: 255, count: pixels)
        var alpha = [UInt8](repeating: 0, count: pixels)
        for i in 0..<pixels {
            let a = rgba[i * 4 + 3]
            alpha[i] = a
            guard a > 0 else { continue }
            // Un-premultiply, then Rec. 601 luma.
            let r = Double(rgba[i * 4]) * 255 / Double(a), g = Double(rgba[i * 4 + 1]) * 255 / Double(a), b = Double(rgba[i * 4 + 2]) * 255 / Double(a)
            luma[i] = UInt8(max(0, min(255, (0.299 * r + 0.587 * g + 0.114 * b).rounded())))
        }
        let bitmap = Bitmap.threshold(width: w, height: h, luma: luma, alpha: alpha, threshold: threshold)
        return LoadedLabel(url: url, bitmap: bitmap, warnings: warnings(for: bitmap))
    }

    public static func warnings(for b: Bitmap) -> [String] {
        var w: [String] = []
        if b.height > headDots { w.append("\(b.height) px tall: taller than the 96-dot head, rows will be cropped") }
        else if b.height != 88 && b.height != 96 { w.append("\(b.height) px tall: not the native 88 or 96 dots") }
        return w
    }

    /// Image files in a folder, sorted by name like Finder.
    public static func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}
#endif
