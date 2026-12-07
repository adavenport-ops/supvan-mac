// On-device Vision OCR, rotated barcode decoding, PDF page rendering, source
// cropping, and label-sheet segmentation (macOS only).
// Runs strictly locally with Apple Vision, ImageIO, CoreGraphics and PDFKit;
// photos and scans never leave this Mac and original files are never modified.

#if os(macOS) && canImport(Vision) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import SupvanCore
import SupvanLabels
import Vision

public enum LocalCaptureError: Error, LocalizedError, CustomStringConvertible {
    case unsupportedFile(URL)
    case unreadableSource(String)
    case oversizedSource(String)
    case invalidPage(Int, count: Int)
    case cropFailed

    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case .unsupportedFile(let url):
            return "Unsupported capture file: \(url.lastPathComponent). Choose a PNG, JPEG, HEIC, TIFF, BMP, GIF or PDF."
        case .unreadableSource(let name):
            return "Could not read \(name)."
        case .oversizedSource(let name):
            return "\(name) is too large to analyse safely on-device."
        case .invalidPage(let index, let count):
            return "Page \(index + 1) is outside this \(count)-page PDF."
        case .cropFailed:
            return "Could not crop the selected region."
        }
    }
}

/// An immutable local capture source (image file, PDF document, or in-memory image).
/// Original files on disk are read-only and never overwritten.
public struct LocalCaptureSource: @unchecked Sendable {
    public enum Kind: Sendable {
        case imageFile(URL)
        case pdfFile(URL)
        case memoryImage(String)
    }

    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif"
    ]
    public static let supportedExtensions: Set<String> = supportedImageExtensions.union(["pdf"])

    public let kind: Kind
    public let displayName: String
    public let pageCount: Int
    private let inMemoryImage: CGImage?
    private let pdfDocument: PDFDocument?

    /// Maximum pixels on the longer side when loading for Vision/preview so huge scans
    /// stay responsive without exhausting memory.
    public static let maxAnalysisDimension = 2400

    public init(url: URL) throws {
        let standardised = url.standardizedFileURL
        let ext = standardised.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw LocalCaptureError.unsupportedFile(standardised)
        }
        self.displayName = standardised.lastPathComponent
        if ext == "pdf" {
            guard let doc = PDFDocument(url: standardised), doc.pageCount > 0 else {
                throw LocalCaptureError.unreadableSource(standardised.lastPathComponent)
            }
            self.kind = .pdfFile(standardised)
            self.pageCount = doc.pageCount
            self.pdfDocument = doc
            self.inMemoryImage = nil
        } else {
            // Validate image dimensions up front without caching full uncompressed pixels.
            guard let source = CGImageSourceCreateWithURL(standardised as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
                throw LocalCaptureError.unreadableSource(standardised.lastPathComponent)
            }
            guard max(width, height) <= 32_768, width <= 64 * 1024 * 1024 / height else {
                throw LocalCaptureError.oversizedSource(standardised.lastPathComponent)
            }
            self.kind = .imageFile(standardised)
            self.pageCount = 1
            self.pdfDocument = nil
            self.inMemoryImage = nil
        }
    }

    public init(cgImage: CGImage, displayName: String = "Captured Image") throws {
        guard cgImage.width > 0, cgImage.height > 0 else {
            throw LocalCaptureError.unreadableSource(displayName)
        }
        guard max(cgImage.width, cgImage.height) <= 32_768,
              cgImage.width <= 64 * 1024 * 1024 / cgImage.height else {
            throw LocalCaptureError.oversizedSource(displayName)
        }
        self.kind = .memoryImage(displayName)
        self.displayName = displayName
        self.pageCount = 1
        self.pdfDocument = nil
        self.inMemoryImage = cgImage
    }

    public init(imageData: Data, displayName: String = "Pasted Image") throws {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
            throw LocalCaptureError.unreadableSource(displayName)
        }
        guard max(width, height) <= 32_768, width <= 64 * 1024 * 1024 / height else {
            throw LocalCaptureError.oversizedSource(displayName)
        }
        let maxPixel = min(max(width, height), Self.maxAnalysisDimension)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw LocalCaptureError.unreadableSource(displayName)
        }
        try self.init(cgImage: image, displayName: displayName)
    }

    public var sourceURL: URL? {
        switch kind {
        case .imageFile(let url), .pdfFile(let url): return url
        case .memoryImage: return nil
        }
    }

    public var isPDF: Bool {
        if case .pdfFile = kind { return true }
        return false
    }

    /// Render the requested 0-based page into an oriented, opaque-white-background `CGImage`.
    public func renderPage(index: Int = 0, dpi: CGFloat = 203.0) throws -> CGImage {
        guard index >= 0, index < pageCount else {
            throw LocalCaptureError.invalidPage(index, count: pageCount)
        }
        switch kind {
        case .memoryImage:
            guard let img = inMemoryImage else { throw LocalCaptureError.unreadableSource(displayName) }
            return img

        case .imageFile(let url):
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, width > 0,
                  let height = props[kCGImagePropertyPixelHeight] as? Int, height > 0 else {
                throw LocalCaptureError.unreadableSource(displayName)
            }
            let maxPixel = min(max(width, height), Self.maxAnalysisDimension)
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixel,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
                throw LocalCaptureError.unreadableSource(displayName)
            }
            return image

        case .pdfFile:
            guard let doc = pdfDocument, let page = doc.page(at: index) else {
                throw LocalCaptureError.invalidPage(index, count: pageCount)
            }
            let mediaBounds = page.bounds(for: .cropBox)
            guard mediaBounds.width > 0, mediaBounds.height > 0 else {
                throw LocalCaptureError.unreadableSource(displayName)
            }
            let scaleFromDPI = max(1.0, dpi / 72.0)
            let maxSide = max(mediaBounds.width, mediaBounds.height)
            let cappedScale = min(scaleFromDPI, CGFloat(Self.maxAnalysisDimension) / maxSide)
            let pixelW = max(1, Int((mediaBounds.width * cappedScale).rounded()))
            let pixelH = max(1, Int((mediaBounds.height * cappedScale).rounded()))

            guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(
                    data: nil,
                    width: pixelW,
                    height: pixelH,
                    bitsPerComponent: 8,
                    bytesPerRow: pixelW * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw LocalCaptureError.unreadableSource(displayName)
            }
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
            context.saveGState()
            context.scaleBy(x: CGFloat(pixelW) / mediaBounds.width, y: CGFloat(pixelH) / mediaBounds.height)
            context.translateBy(x: -mediaBounds.origin.x, y: -mediaBounds.origin.y)
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
            guard let rendered = context.makeImage() else {
                throw LocalCaptureError.unreadableSource(displayName)
            }
            return rendered
        }
    }
}

/// Complete on-device analysis result for a user-selected crop of a captured image or PDF page.
public struct LocalCaptureAnalysis: @unchecked Sendable {
    public let crop: NormalizedCropRect
    public let croppedImage: CGImage
    public let textBlocks: [CapturedTextBlock]
    public let barcodes: [CapturedBarcode]
    /// Source crop thumbnails keyed by `CapturedTextBlock.id`, shown next to ambiguous text.
    public let textBlockCrops: [UUID: CGImage]
    public let suggestedDraft: CaptureLabelDraft

    public init(crop: NormalizedCropRect,
                croppedImage: CGImage,
                textBlocks: [CapturedTextBlock],
                barcodes: [CapturedBarcode],
                textBlockCrops: [UUID: CGImage],
                suggestedDraft: CaptureLabelDraft) {
        self.crop = crop
        self.croppedImage = croppedImage
        self.textBlocks = textBlocks
        self.barcodes = barcodes
        self.textBlockCrops = textBlockCrops
        self.suggestedDraft = suggestedDraft
    }
}

public enum LocalCaptureSheetMode: Equatable, Sendable {
    case automatic
    case grid(rows: Int, columns: Int)
}

public enum LocalCaptureAnalyzer {
    /// Crop `image` using top-left normalized coordinates without altering the original image.
    public static func crop(_ image: CGImage, to normalized: NormalizedCropRect) throws -> CGImage {
        let clamped = normalized.clamped(minSize: 0.005)
        if clamped.isFullImage { return image }
        let px = clamped.pixelRect(width: image.width, height: image.height)
        let cgRect = CGRect(x: px.x, y: px.y, width: px.width, height: px.height)
        guard let cropped = image.cropping(to: cgRect) else {
            throw LocalCaptureError.cropFailed
        }
        return cropped
    }

    /// Extract a padded source crop around a detected text block so the user can visually
    /// compare the real photo/scan pixels beside an editable OCR text field.
    public static func sourceCrop(for region: NormalizedCropRect,
                                  in image: CGImage,
                                  paddingFraction: Double = 0.018) -> CGImage? {
        let expanded = region.expanded(byX: paddingFraction, byY: paddingFraction * 1.4)
        return try? crop(image, to: expanded)
    }

    /// Run on-device Vision OCR and multi-orientation barcode detection over `crop` inside `image`.
    /// Never makes network requests and never mutates the original image.
    public static func analyze(_ image: CGImage,
                               crop cropRect: NormalizedCropRect = .full,
                               usesLanguageCorrection: Bool = false) throws -> LocalCaptureAnalysis {
        let clampedCrop = cropRect.clamped()
        let working = try crop(image, to: clampedCrop)

        let textBlocks = try recognizeText(in: working, usesLanguageCorrection: usesLanguageCorrection)
        let barcodes = try detectBarcodes(in: working)

        var blockCrops: [UUID: CGImage] = [:]
        for block in textBlocks {
            if let snippet = sourceCrop(for: block.boundingBox, in: working) {
                blockCrops[block.id] = snippet
            }
        }

        let draft = CaptureLabelDraft.suggested(textBlocks: textBlocks, barcodes: barcodes)
        return LocalCaptureAnalysis(
            crop: clampedCrop,
            croppedImage: working,
            textBlocks: textBlocks,
            barcodes: barcodes,
            textBlockCrops: blockCrops,
            suggestedDraft: draft
        )
    }

    /// Segment a multi-label scan or PDF page into selectable crop regions.
    public static func segmentSheet(_ image: CGImage,
                                    pageIndex: Int = 0,
                                    mode: LocalCaptureSheetMode = .automatic) -> [LabelSheetSegment] {
        switch mode {
        case .grid(let rows, let columns):
            return LabelSheetSegmenter.gridSegments(rows: rows, columns: columns, pageIndex: pageIndex)
        case .automatic:
            let maxGrid = 220
            let scale = min(1.0, Double(maxGrid) / Double(max(1, max(image.width, image.height))))
            let gw = max(8, Int((Double(image.width) * scale).rounded()))
            let gh = max(8, Int((Double(image.height) * scale).rounded()))
            guard let luma = downsampledLuminance(of: image, width: gw, height: gh) else { return [] }
            let mergeRadius = max(2, min(6, min(gw, gh) / 40))
            return LabelSheetSegmenter.detectInkRegions(
                luminance: luma,
                width: gw,
                height: gh,
                threshold: 230,
                mergeRadius: mergeRadius,
                minAreaFraction: 0.008,
                pageIndex: pageIndex
            )
        }
    }

    // MARK: - On-Device Vision OCR

    private static func recognizeText(in image: CGImage,
                                      usesLanguageCorrection: Bool) throws -> [CapturedTextBlock] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = usesLanguageCorrection
        // Keep everything strictly on-device; Vision's VNRecognizeTextRequest runs locally.
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []

        var blocks: [CapturedTextBlock] = observations.compactMap { observation in
            let top = observation.topCandidates(3)
            guard let best = top.first else { return nil }
            let text = best.string
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let box = topLeftNormalized(observation.boundingBox, orientation: .up)
            return CapturedTextBlock(
                text: text,
                confidence: best.confidence,
                boundingBox: box,
                candidates: top.map(\.string)
            )
        }

        // Reading order: top-to-bottom bands, then left-to-right.
        blocks.sort { a, b in
            if abs(a.boundingBox.y - b.boundingBox.y) > 0.03 {
                return a.boundingBox.y < b.boundingBox.y
            }
            return a.boundingBox.x < b.boundingBox.x
        }
        return blocks
    }

    // MARK: - On-Device Multi-Orientation Barcode Detection

    private static let barcodeSymbologies: [VNBarcodeSymbology] = [
        .qr, .code128, .ean13, .ean8, .upce, .code39, .pdf417, .dataMatrix
    ]

    private static func detectBarcodes(in image: CGImage) throws -> [CapturedBarcode] {
        // Scan upright plus 90°, 180°, and 270° rotated passes so sideways or upside-down
        // Code 128 and QR codes in camera photos and scans decode reliably.
        let passes: [(orientation: CGImagePropertyOrientation, degrees: Int)] = [
            (.up, 0),
            (.right, 90),
            (.down, 180),
            (.left, 270),
        ]

        var collected: [CapturedBarcode] = []
        for pass in passes {
            let found = try runBarcodePass(on: image, orientation: pass.orientation, degrees: pass.degrees)
            for candidate in found {
                if !collected.contains(where: { isDuplicateBarcode($0, candidate) }) {
                    collected.append(candidate)
                }
            }
        }
        return collected
    }

    private static func runBarcodePass(on image: CGImage,
                                       orientation: CGImagePropertyOrientation,
                                       degrees: Int) throws -> [CapturedBarcode] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = barcodeSymbologies
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []

        return observations.compactMap { observation in
            guard let payload = observation.payloadStringValue, !payload.isEmpty else { return nil }
            let symbology: CapturedBarcode.Symbology
            switch observation.symbology {
            case .qr: symbology = .qr
            case .code128: symbology = .code128
            default: symbology = .other(observation.symbology.rawValue.replacingOccurrences(of: "VNBarcodeSymbology", with: ""))
            }
            let box = topLeftNormalized(observation.boundingBox, orientation: orientation)
            return CapturedBarcode(
                symbology: symbology,
                payload: payload,
                boundingBox: box,
                rotationDegrees: degrees
            )
        }
    }

    /// Map Vision's bottom-left normalized box from an oriented pass back to top-left
    /// normalized coordinates of the upright `image`.
    static func topLeftNormalized(_ box: CGRect,
                                  orientation: CGImagePropertyOrientation) -> NormalizedCropRect {
        // Vision returns bottom-left normalized coordinates in the oriented image space.
        // Convert to oriented top-left (ox0..ox1, oy0..oy1) first.
        let ox0 = Double(box.minX)
        let ox1 = Double(box.maxX)
        let oy0 = 1.0 - Double(box.maxY)
        let oy1 = 1.0 - Double(box.minY)

        let sx0, sy0, sx1, sy1: Double
        switch orientation {
        case .up:
            sx0 = ox0; sy0 = oy0; sx1 = ox1; sy1 = oy1
        case .right:
            // .right rotates source 90° clockwise before Vision: (ox, oy) = (1 - sy, sx)
            // Inverse: (sx, sy) = (oy, 1 - ox).
            sx0 = oy0; sx1 = oy1
            sy0 = 1.0 - ox1; sy1 = 1.0 - ox0
        case .down:
            // .down rotates source 180°: (ox, oy) = (1 - sx, 1 - sy).
            sx0 = 1.0 - ox1; sx1 = 1.0 - ox0
            sy0 = 1.0 - oy1; sy1 = 1.0 - oy0
        case .left:
            // .left rotates source 270° clockwise (90° CCW): (ox, oy) = (sy, 1 - sx)
            // Inverse: (sx, sy) = (1 - oy, ox).
            sx0 = 1.0 - oy1; sx1 = 1.0 - oy0
            sy0 = ox0; sy1 = ox1
        default:
            sx0 = ox0; sy0 = oy0; sx1 = ox1; sy1 = oy1
        }

        return NormalizedCropRect(
            x: sx0,
            y: sy0,
            width: max(0.005, sx1 - sx0),
            height: max(0.005, sy1 - sy0)
        ).clamped(minSize: 0.005)
    }

    private static func isDuplicateBarcode(_ a: CapturedBarcode, _ b: CapturedBarcode) -> Bool {
        guard a.symbology == b.symbology, a.payload == b.payload else { return false }
        let overlapX = min(a.boundingBox.x + a.boundingBox.width, b.boundingBox.x + b.boundingBox.width)
            - max(a.boundingBox.x, b.boundingBox.x)
        let overlapY = min(a.boundingBox.y + a.boundingBox.height, b.boundingBox.y + b.boundingBox.height)
            - max(a.boundingBox.y, b.boundingBox.y)
        return overlapX > 0 && overlapY > 0
    }

    private static func downsampledLuminance(of image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        let drawn = rgba.withUnsafeMutableBytes { buffer -> Bool in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(
                    data: buffer.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return false }
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return stride(from: 0, to: rgba.count, by: 4).map { idx in
            let luma = (299 * Int(rgba[idx]) + 587 * Int(rgba[idx + 1]) + 114 * Int(rgba[idx + 2])) / 1000
            return UInt8(clamping: luma)
        }
    }
}
#endif
