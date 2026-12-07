#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import SupvanLabels

/// One scanner page in display orientation. Only the overview is downsampled.
public struct FlatbedScanPage: Sendable {
    public let overview: CGImage
    private let original: CGImage
    public let index: Int
    public let count: Int
    public let dpi: Double?
    public var width: Int { original.width }
    public var height: Int { original.height }

    public init(url: URL, index: Int = 0) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw LocalCaptureError.unreadableSource(url.lastPathComponent)
        }
        let count = CGImageSourceGetCount(source)
        guard (0..<count).contains(index),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw LocalCaptureError.unreadableSource(url.lastPathComponent) }
        guard width <= 80_000_000 / height else { throw LocalCaptureError.oversizedSource(url.lastPathComponent) }

        func thumbnail(_ dimension: Int) -> CGImage? {
            CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: dimension,
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let image = orientation == 1
            ? CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
            : thumbnail(max(width, height))
        guard let image, let preview = thumbnail(min(1100, max(width, height))) else {
            throw LocalCaptureError.unreadableSource(url.lastPathComponent)
        }
        self.original = image
        self.overview = preview
        self.count = count
        self.index = index
        let x = properties[kCGImagePropertyDPIWidth] as? Double
        let y = properties[kCGImagePropertyDPIHeight] as? Double
        self.dpi = x.flatMap { value in
            guard value.isFinite, value >= 1, value <= 10000, let y, abs(value - y) < 1 else { return nil }
            return value
        }
    }

    public func strip(in region: NormalizedCropRect) throws -> CGImage {
        let pixels = region.clamped(minSize: 0.005).pixelRect(width: width, height: height)
        guard pixels.width <= 12_000_000 / max(1, pixels.height) else {
            throw LabelError.template("Select a smaller area around one strip.")
        }
        return try LocalCaptureAnalyzer.crop(original, to: region)
    }
}
#endif
