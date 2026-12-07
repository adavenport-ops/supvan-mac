// Apple Vision barcode decoder for exact 1-bit printer-dot bitmaps (macOS only).
// Decodes QR and Code 128 across all four 90-degree orientations without
// smoothing or resampling the 1-bit dot pattern.

#if canImport(Vision) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import SupvanCore
import Vision

public struct VisionDecodedBarcode: Equatable, Sendable {
    public enum Symbology: String, Equatable, Sendable {
        case qr
        case code128
    }

    public let symbology: Symbology
    public let payload: String
    /// Bounding box in the source bitmap's dot coordinates (top-left origin).
    public let x: Int
    public let y: Int
    public let width: Int
    public let height: Int

    public init(symbology: Symbology, payload: String, x: Int, y: Int, width: Int, height: Int) {
        self.symbology = symbology
        self.payload = payload
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

public enum VisionBarcodeScannerError: Error, CustomStringConvertible {
    case invalidBitmap

    public var description: String {
        switch self {
        case .invalidBitmap: return "Could not create a raster image from the rendered dots."
        }
    }
}

public enum VisionBarcodeScanner {
    /// Minimum pixel scale so small 203 dpi thermal dots are cleanly visible to Vision
    /// without anti-aliasing. Larger already-upscaled bitmaps (such as 4x bloom bitmaps)
    /// are passed at 1x.
    static func renderScale(for bitmap: Bitmap) -> Int {
        guard bitmap.width > 0, bitmap.height > 0 else { return 1 }
        if bitmap.height >= headDots * 3 { return 1 }
        var s = 4
        while s > 1 && (bitmap.width * s) * (bitmap.height * s) > 8_000_000 { s -= 1 }
        return s
    }

    /// Decode QR and Code 128 barcodes directly from `bitmap` (exact post-layout dots).
    /// Runs an upright pass and, when needed for vertical 1-D barcodes, a 90° rotated pass
    /// mapped back to the original coordinate space.
    public static func decode(_ bitmap: Bitmap) throws -> [VisionDecodedBarcode] {
        guard bitmap.width > 0, bitmap.height > 0 else { return [] }
        let scale = renderScale(for: bitmap)
        let cgImage = try makeGrayscaleCGImage(bitmap, scale: scale)

        var results = try runVision(on: cgImage, orientation: .up, sourceWidth: bitmap.width, sourceHeight: bitmap.height)
        // Vision sometimes misses vertical (90°/270°) Code 128 barcodes on wide, narrow
        // label strips (e.g. 400 x 96). Running a 90° orientation pass catches rotated
        // 1-D barcodes while keeping exact source-dot coordinates.
        let rotated = try runVision(on: cgImage, orientation: .right, sourceWidth: bitmap.width, sourceHeight: bitmap.height)
        for candidate in rotated where !results.contains(where: { isDuplicate($0, candidate) }) {
            results.append(candidate)
        }
        return results
    }

    private static func runVision(on cgImage: CGImage,
                                  orientation: CGImagePropertyOrientation,
                                  sourceWidth: Int,
                                  sourceHeight: Int) throws -> [VisionDecodedBarcode] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .code128]
        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        return observations.compactMap { observation -> VisionDecodedBarcode? in
            guard let payload = observation.payloadStringValue else { return nil }
            let symbology: VisionDecodedBarcode.Symbology
            switch observation.symbology {
            case .qr: symbology = .qr
            case .code128: symbology = .code128
            default: return nil
            }
            let rect = mapBoundingBox(observation.boundingBox, orientation: orientation,
                                      sourceWidth: sourceWidth, sourceHeight: sourceHeight)
            return VisionDecodedBarcode(symbology: symbology, payload: payload,
                                        x: rect.x, y: rect.y, width: rect.w, height: rect.h)
        }
    }

    /// Map Vision's normalized bottom-left bounding box back to top-left `bitmap` coordinates.
    private static func mapBoundingBox(_ box: CGRect,
                                       orientation: CGImagePropertyOrientation,
                                       sourceWidth: Int,
                                       sourceHeight: Int) -> (x: Int, y: Int, w: Int, h: Int) {
        let normX: CGFloat
        let normY: CGFloat
        let normW: CGFloat
        let normH: CGFloat
        switch orientation {
        case .up:
            normX = box.minX
            normY = 1.0 - box.maxY
            normW = box.width
            normH = box.height
        case .right:
            // Orientation .right rotates the image 90° clockwise before Vision sees it:
            // oriented top-left (ox, oy) = (1 - sy, sx), so source (sx, sy) = (oy, 1 - ox).
            let ox0 = box.minX, ox1 = box.maxX
            let oy0 = 1.0 - box.maxY, oy1 = 1.0 - box.minY
            normX = oy0
            normY = 1.0 - ox1
            normW = oy1 - oy0
            normH = ox1 - ox0
        default:
            normX = box.minX
            normY = 1.0 - box.maxY
            normW = box.width
            normH = box.height
        }
        let x = max(0, min(sourceWidth, Int((normX * CGFloat(sourceWidth)).rounded(.down))))
        let y = max(0, min(sourceHeight, Int((normY * CGFloat(sourceHeight)).rounded(.down))))
        let w = max(1, min(sourceWidth - x, Int((normW * CGFloat(sourceWidth)).rounded(.up))))
        let h = max(1, min(sourceHeight - y, Int((normH * CGFloat(sourceHeight)).rounded(.up))))
        return (x, y, w, h)
    }

    private static func isDuplicate(_ a: VisionDecodedBarcode, _ b: VisionDecodedBarcode) -> Bool {
        guard a.symbology == b.symbology, a.payload == b.payload else { return false }
        let overlapX = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
        let overlapY = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
        return overlapX > 0 && overlapY > 0
    }

    private static func makeGrayscaleCGImage(_ bitmap: Bitmap, scale: Int) throws -> CGImage {
        let s = max(1, scale)
        let w = bitmap.width * s
        let h = bitmap.height * s
        var bytes = [UInt8](repeating: 255, count: w * h)
        for y in 0..<bitmap.height {
            let srcRow = y * bitmap.width
            for x in 0..<bitmap.width where bitmap.data[srcRow + x] != 0 {
                let px0 = x * s
                let py0 = y * s
                for dy in 0..<s {
                    let row = (py0 + dy) * w + px0
                    for dx in 0..<s { bytes[row + dx] = 0 }
                }
            }
        }
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: w,
                  space: CGColorSpaceCreateDeviceGray(),
                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            throw VisionBarcodeScannerError.invalidBitmap
        }
        return image
    }
}
#endif
