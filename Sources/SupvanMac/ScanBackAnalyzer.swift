// macOS on-device Vision and Core Image Scan Back analyser.
// Strictly local file/CGImage input: requires no camera permission, no background
// permission, and never communicates with printer hardware.

#if canImport(Vision) && canImport(CoreImage) && canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import SupvanCore
import SupvanLabels
import Vision

public enum ScanBackAnalyzerError: Error, LocalizedError, Equatable {
    case unreadablePhoto(String)
    case unreadableReference(String)
    case invalidQuad
    case rectificationFailed

    public var errorDescription: String? {
        switch self {
        case .unreadablePhoto(let name):
            return "Could not read photo \"\(name)\". Choose a local PNG, JPEG, HEIC, or TIFF image."
        case .unreadableReference(let detail):
            return "Could not load reference target: \(detail)"
        case .invalidQuad:
            return "The four reference corners must form a non-overlapping convex quadrilateral inside the photo."
        case .rectificationFailed:
            return "Could not perspective-correct the selected photo region."
        }
    }
}

public struct ScanBackRunResult: Sendable {
    public let analysis: ScanBackAnalysis
    /// Effective quadrilateral used for rectification (detected or manual), in normalized top-left coordinates.
    public let appliedQuad: ScanBackQuad?
    /// Perspective-corrected image of the printed strip for visual side-by-side comparison.
    public let rectifiedImage: CGImage?
    /// Original photo dimensions (after EXIF orientation).
    public let photoWidth: Int
    public let photoHeight: Int
}

public enum ScanBackAnalyzer {
    public static let rectificationScale = 4
    public static let maxPhotoDimension = 3200

    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    /// Loads a local photo file applying EXIF orientation and capping huge camera dimensions
    /// to keep analysis responsive. Uses ImageIO only; no camera or Photos library access.
    public static func loadPhoto(from url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            throw ScanBackAnalyzerError.unreadablePhoto(url.lastPathComponent)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPhotoDimension,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
           thumb.width > 0, thumb.height > 0 {
            return thumb
        }
        guard let full = CGImageSourceCreateImageAtIndex(source, 0, nil),
              full.width > 0, full.height > 0 else {
            throw ScanBackAnalyzerError.unreadablePhoto(url.lastPathComponent)
        }
        return full
    }

    /// Loads an exported Scan Back target JSON, a saved Designer template JSON, or an exported reference PNG.
    public static func loadReferenceTarget(from url: URL, profile: ProtocolProfile = .eSeries) throws -> ScanBackTarget {
        let ext = url.pathExtension.lowercased()
        if ext == "json" {
            struct Header: Decodable { let schema: String? }
            let limit = 32 * 1024 * 1024
            do {
                let file = url.resolvingSymlinksInPath()
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, (info.fileSize ?? 0) <= limit else {
                    throw LabelError.template("Choose a reference file of 32 MB or less.")
                }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw LabelError.template("The reference exceeds 32 MB.") }
                if try JSONDecoder().decode(Header.self, from: data).schema != nil {
                    return try ScanBackTarget.decodeJSON(data)
                }
                let template = try Template.decode(data)
                let record = (template.sample ?? [:]).merging(template.savedValues ?? [:]) { _, saved in saved }
                return try ScanBackTarget.fromTemplate(template, record: record, profile: profile)
            } catch {
                throw ScanBackAnalyzerError.unreadableReference(String(describing: error))
            }
        }

        if ImageLoader.imageExtensions.contains(ext) {
            do {
                let loaded = try ImageLoader.load(url, threshold: 144, maximumSize: (2400, headDots))
                let decoded = (try? VisionBarcodeScanner.decode(loaded.bitmap)) ?? []
                let expected = decoded.enumerated().map { idx, item in
                    ScanBackTarget.ExpectedCode(
                        id: "ref-\(idx)-\(item.symbology.rawValue)",
                        kind: item.symbology == .qr ? .qr : .code128,
                        payload: item.payload,
                        moduleDots: nil,
                        region: DotRect(x: item.x, y: item.y, w: item.width, h: item.height)
                    )
                }
                let name = url.deletingPathExtension().lastPathComponent
                return ScanBackTarget.fromBitmap(loaded.bitmap, name: name, profile: profile, expectedCodes: expected, kind: .importedReference)
            } catch {
                throw ScanBackAnalyzerError.unreadableReference(String(describing: error))
            }
        }

        throw ScanBackAnalyzerError.unreadableReference("Unsupported reference file type \"\(ext)\". Choose a .json target/template or a reference .png.")
    }

    /// Runs the full local Scan Back pipeline on a photo file URL.
    public static func analyze(photoURL: URL,
                               target: ScanBackTarget,
                               manualQuad: ScanBackQuad? = nil) throws -> ScanBackRunResult {
        let cgImage = try loadPhoto(from: photoURL)
        return try analyze(photo: cgImage, target: target, manualQuad: manualQuad)
    }

    /// Runs the full local Scan Back pipeline on an already-loaded `CGImage`.
    /// When `manualQuad` is supplied, skips automatic rectangle detection and rectifies using the exact user corners.
    public static func analyze(photo: CGImage,
                               target: ScanBackTarget,
                               manualQuad: ScanBackQuad? = nil) throws -> ScanBackRunResult {
        let photoW = photo.width
        let photoH = photo.height
        let refBitmap = target.bitmap

        // Decode barcodes from the original photo as a supplement so angled or wide-margin photos
        // still report decoded payloads / mismatches even if coarse cropping misses an edge.
        let photoCodes = (try? detectBarcodes(in: photo, targetWidth: photoW, targetHeight: photoH)) ?? []

        if let manualQuad {
            guard manualQuad.isValid else { throw ScanBackAnalyzerError.invalidQuad }
            let clamped = manualQuad.clamped()
            guard let (rectifiedCG, grayscale) = rectify(photo: photo, quad: clamped,
                                                         targetWidthDots: target.widthDots,
                                                         targetHeightDots: target.heightDots,
                                                         scale: rectificationScale) else {
                throw ScanBackAnalyzerError.rectificationFailed
            }
            let rectifiedCodes = (try? detectBarcodes(in: rectifiedCG, targetWidth: target.widthDots, targetHeight: target.heightDots)) ?? []
            let combinedCodes = mergeDecodedCodes(primary: rectifiedCodes, fallback: photoCodes)
            let analysis = ScanBackEvaluator.evaluate(
                target: target,
                rectified: grayscale,
                alignmentMode: .manualCorners,
                quad: clamped,
                decodedCodes: combinedCodes,
                decoderEngine: "Apple Vision"
            )
            return ScanBackRunResult(analysis: analysis, appliedQuad: clamped, rectifiedImage: rectifiedCG,
                                     photoWidth: photoW, photoHeight: photoH)
        }

        // Automatic mode: detect candidate quadrilaterals via Apple Vision, then test upright & 180° orientations
        // plus a full-frame fallback (for tightly cropped photos) and select the highest-scoring reference match.
        let candidates = detectCandidateQuads(in: photo, expectedAspectRatio: target.aspectRatio)

        var bestQuad: ScanBackQuad?
        var bestRectifiedCG: CGImage?
        var bestGrayscale: ScanBackGrayscale?
        var bestScore = -1.0

        func consider(_ quad: ScanBackQuad) {
            guard quad.isValid else { return }
            guard let (rectCG, gray) = rectify(photo: photo, quad: quad,
                                               targetWidthDots: target.widthDots,
                                               targetHeightDots: target.heightDots,
                                               scale: rectificationScale) else { return }
            let score = ScanBackEvaluator.orientationScore(rectified: gray, reference: refBitmap)
            if score > bestScore {
                bestScore = score
                bestQuad = quad
                bestRectifiedCG = rectCG
                bestGrayscale = gray
            }
        }

        for candidate in candidates.prefix(4) {
            consider(candidate)
            consider(candidate.rotated180)
        }

        // Also test full-frame when no detected rectangle already gave a strong match
        // (handles tightly cropped photos or direct scans where strip edges touch image borders).
        if bestScore < 0.45 {
            let photoAspect = Double(photoW) / Double(max(1, photoH))
            let ratioDiff = max(photoAspect / max(0.1, target.aspectRatio), target.aspectRatio / max(0.1, photoAspect))
            if ratioDiff <= 1.6 {
                consider(.fullImage)
                consider(ScanBackQuad.fullImage.rotated180)
            }
        }

        var detectedMode = ScanBackAlignmentMode.automaticRectangle
        if target.kind != .guidedReferenceStrip, bestScore < 0.45,
           let textQuad = PrintedTextAlignment.candidate(photo: photo, reference: refBitmap) {
            let rectangleScore = bestScore
            consider(textQuad)
            if bestScore > rectangleScore { detectedMode = .printedText }
        }

        // For the Guided Reference Strip, project the four detected interior fiducials back to
        // original photo space and re-rectify once cleanly from the source photo so outer staircase
        // edges are never clipped by slightly tight Vision rectangle bounds.
        if target.kind == .guidedReferenceStrip,
           let coarseQuad = bestQuad,
           let coarseGray = bestGrayscale,
           let refinedQuad = ScanBackEvaluator.refineGuidedQuad(coarseQuad: coarseQuad, coarseRectified: coarseGray),
           let (refinedCG, refinedGray) = rectify(photo: photo, quad: refinedQuad.clamped(),
                                                  targetWidthDots: target.widthDots,
                                                  targetHeightDots: target.heightDots,
                                                  scale: rectificationScale) {
            bestQuad = refinedQuad.clamped()
            bestRectifiedCG = refinedCG
            bestGrayscale = refinedGray
        }

        let rectifiedCodes: [ScanPreflight.DecodedCode]
        if let bestRectifiedCG {
            rectifiedCodes = (try? detectBarcodes(in: bestRectifiedCG, targetWidth: target.widthDots, targetHeight: target.heightDots)) ?? []
        } else {
            rectifiedCodes = []
        }
        let combinedCodes = mergeDecodedCodes(primary: rectifiedCodes, fallback: photoCodes)

        let analysis = ScanBackEvaluator.evaluate(
            target: target,
            rectified: bestGrayscale,
            alignmentMode: bestQuad != nil ? detectedMode : .missingReference,
            quad: bestQuad,
            decodedCodes: combinedCodes,
            decoderEngine: "Apple Vision"
        )
        return ScanBackRunResult(
            analysis: analysis,
            appliedQuad: bestQuad,
            rectifiedImage: bestRectifiedCG,
            photoWidth: photoW,
            photoHeight: photoH
        )
    }

    // MARK: - Vision Rectangle Detection

    public static func detectCandidateQuads(in photo: CGImage, expectedAspectRatio: Double) -> [ScanBackQuad] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 10
        request.minimumConfidence = 0.30
        request.minimumSize = 0.08
        request.quadratureTolerance = 40.0

        // Vision aspectRatio is always shorterSide / longerSide in (0, 1].
        let shortOverLong = expectedAspectRatio >= 1.0 ? (1.0 / expectedAspectRatio) : expectedAspectRatio
        request.minimumAspectRatio = Float(max(0.05, min(0.95, shortOverLong * 0.45)))
        request.maximumAspectRatio = Float(max(0.10, min(1.0, shortOverLong * 2.0)))

        let handler = VNImageRequestHandler(cgImage: photo, orientation: .up, options: [:])
        guard (try? handler.perform([request])) != nil,
              let observations = request.results, !observations.isEmpty else {
            return []
        }

        let imgW = photo.width
        let imgH = photo.height
        let wantHorizontalLongAxis = expectedAspectRatio >= 1.0

        let scored: [(quad: ScanBackQuad, rank: Double)] = observations.compactMap { obs in
            // Convert Vision bottom-left normalized coords -> top-left normalized coords.
            let pts = [
                ScanBackPoint(x: Double(obs.topLeft.x), y: 1.0 - Double(obs.topLeft.y)),
                ScanBackPoint(x: Double(obs.topRight.x), y: 1.0 - Double(obs.topRight.y)),
                ScanBackPoint(x: Double(obs.bottomRight.x), y: 1.0 - Double(obs.bottomRight.y)),
                ScanBackPoint(x: Double(obs.bottomLeft.x), y: 1.0 - Double(obs.bottomLeft.y)),
            ]
            guard let ordered = normalizeCornerOrder(pts, imageWidth: imgW, imageHeight: imgH, longAxisHorizontal: wantHorizontalLongAxis),
                  ordered.isValid else {
                return nil
            }
            let aspect = ordered.pixelAspectRatio(imageWidth: imgW, imageHeight: imgH)
            let aspectRatioError = abs(log(max(0.05, aspect) / max(0.05, expectedAspectRatio)))
            let area = abs(ordered.signedArea)
            // Prefer closer aspect ratio, larger strip area, and higher Vision confidence.
            let rank = Double(obs.confidence) * 0.5 + min(1.0, area * 2.5) * 0.3 - aspectRatioError * 0.6
            return (ordered, rank)
        }

        return scored.sorted { $0.rank > $1.rank }.map(\.quad)
    }

    /// Orders four polygon corners clockwise in top-left image coordinates so that edge 0->1 is the
    /// long axis (when `longAxisHorizontal` is true) and starts near the upper-left corner.
    private static func normalizeCornerOrder(_ raw: [ScanBackPoint],
                                             imageWidth: Int,
                                             imageHeight: Int,
                                             longAxisHorizontal: Bool) -> ScanBackQuad? {
        guard raw.count == 4 else { return nil }
        let w = Double(max(1, imageWidth))
        let h = Double(max(1, imageHeight))

        // Sort clockwise around centroid in pixel space.
        let cx = raw.map { $0.x * w }.reduce(0, +) / 4.0
        let cy = raw.map { $0.y * h }.reduce(0, +) / 4.0
        let cw = raw.sorted { a, b in
            let angA = atan2(a.y * h - cy, a.x * w - cx)
            let angB = atan2(b.y * h - cy, b.x * w - cx)
            return angA < angB
        }

        func pxDist(_ a: ScanBackPoint, _ b: ScanBackPoint) -> Double {
            let dx = (b.x - a.x) * w
            let dy = (b.y - a.y) * h
            return (dx * dx + dy * dy).squareRoot()
        }

        let len01 = 0.5 * (pxDist(cw[0], cw[1]) + pxDist(cw[2], cw[3]))
        let len12 = 0.5 * (pxDist(cw[1], cw[2]) + pxDist(cw[3], cw[0]))

        var ring = cw
        if (longAxisHorizontal && len12 > len01) || (!longAxisHorizontal && len01 > len12) {
            ring = [cw[1], cw[2], cw[3], cw[0]]
        }

        // Choose between the two orientations along that axis so `topLeft` is closer to top-left of image.
        let optA = ScanBackQuad(topLeft: ring[0], topRight: ring[1], bottomRight: ring[2], bottomLeft: ring[3])
        let optB = optA.rotated180
        let scoreA = optA.topLeft.x + optA.topLeft.y
        let scoreB = optB.topLeft.x + optB.topLeft.y
        return scoreA <= scoreB ? optA : optB
    }

    // MARK: - Core Image Perspective Rectification

    public static func rectify(photo: CGImage,
                               quad: ScanBackQuad,
                               targetWidthDots: Int,
                               targetHeightDots: Int,
                               scale: Int = rectificationScale) -> (CGImage, ScanBackGrayscale)? {
        guard targetWidthDots > 0, targetHeightDots > 0, quad.isValid else { return nil }
        let outW = targetWidthDots * max(1, scale)
        let outH = targetHeightDots * max(1, scale)
        let imgW = CGFloat(photo.width)
        let imgH = CGFloat(photo.height)

        func ciPoint(_ p: ScanBackPoint) -> CIVector {
            CIVector(x: CGFloat(p.x) * imgW, y: CGFloat(1.0 - p.y) * imgH)
        }

        let ciInput = CIImage(cgImage: photo)
        guard let filter = CIFilter(name: "CIPerspectiveCorrection") else { return nil }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(ciPoint(quad.topLeft), forKey: "inputTopLeft")
        filter.setValue(ciPoint(quad.topRight), forKey: "inputTopRight")
        filter.setValue(ciPoint(quad.bottomRight), forKey: "inputBottomRight")
        filter.setValue(ciPoint(quad.bottomLeft), forKey: "inputBottomLeft")

        guard let corrected = filter.outputImage else { return nil }
        let extent = corrected.extent
        guard extent.width > 1, extent.height > 1 else { return nil }

        // Translate to origin and scale cleanly to exact targetWidthDots * scale × targetHeightDots * scale.
        let tx = -extent.origin.x
        let ty = -extent.origin.y
        let sx = CGFloat(outW) / extent.width
        let sy = CGFloat(outH) / extent.height
        let normalized = corrected
            .transformed(by: CGAffineTransform(translationX: tx, y: ty))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))

        let outputRect = CGRect(x: 0, y: 0, width: outW, height: outH)
        guard let cgRectified = ciContext.createCGImage(normalized, from: outputRect) else { return nil }

        // Render into a contiguous 8-bit grayscale buffer for deterministic analysis.
        var grayBytes = [UInt8](repeating: 255, count: outW * outH)
        let ok = grayBytes.withUnsafeMutableBytes { ptr -> Bool in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: outW,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cgRectified, in: outputRect)
            return true
        }
        guard ok else { return nil }

        return (cgRectified, ScanBackGrayscale(width: outW, height: outH, pixels: grayBytes))
    }

    // MARK: - Vision Barcode Decoding on Photos

    private static func detectBarcodes(in image: CGImage,
                                       targetWidth: Int,
                                       targetHeight: Int) throws -> [ScanPreflight.DecodedCode] {
        var found = try runBarcodePass(on: image, orientation: .up, targetWidth: targetWidth, targetHeight: targetHeight)
        let rotated = try runBarcodePass(on: image, orientation: .right, targetWidth: targetWidth, targetHeight: targetHeight)
        for code in rotated where !found.contains(where: { $0.kind == code.kind && $0.payload == code.payload }) {
            found.append(code)
        }
        return found
    }

    private static func runBarcodePass(on image: CGImage,
                                       orientation: CGImagePropertyOrientation,
                                       targetWidth: Int,
                                       targetHeight: Int) throws -> [ScanPreflight.DecodedCode] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .code128]
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation, options: [:])
        try handler.perform([request])
        let observations = request.results ?? []
        return observations.compactMap { obs -> ScanPreflight.DecodedCode? in
            guard let payload = obs.payloadStringValue else { return nil }
            let kind: ScanPreflight.CodeKind
            switch obs.symbology {
            case .qr: kind = .qr
            case .code128: kind = .code128
            default: return nil
            }
            let box = obs.boundingBox
            let rect: DotRect
            if orientation == .right {
                let ox0 = box.minX, ox1 = box.maxX
                let oy0 = 1.0 - box.maxY, oy1 = 1.0 - box.minY
                rect = DotRect(
                    x: max(0, Int((oy0 * CGFloat(targetWidth)).rounded(.down))),
                    y: max(0, Int(((1.0 - ox1) * CGFloat(targetHeight)).rounded(.down))),
                    w: max(1, Int(((oy1 - oy0) * CGFloat(targetWidth)).rounded(.up))),
                    h: max(1, Int(((ox1 - ox0) * CGFloat(targetHeight)).rounded(.up)))
                )
            } else {
                rect = DotRect(
                    x: max(0, Int((box.minX * CGFloat(targetWidth)).rounded(.down))),
                    y: max(0, Int(((1.0 - box.maxY) * CGFloat(targetHeight)).rounded(.down))),
                    w: max(1, Int((box.width * CGFloat(targetWidth)).rounded(.up))),
                    h: max(1, Int((box.height * CGFloat(targetHeight)).rounded(.up)))
                )
            }
            return ScanPreflight.DecodedCode(kind: kind, payload: payload, boundingBox: rect)
        }
    }

    private static func mergeDecodedCodes(primary: [ScanPreflight.DecodedCode],
                                          fallback: [ScanPreflight.DecodedCode]) -> [ScanPreflight.DecodedCode] {
        var merged = primary
        for item in fallback where !merged.contains(where: { $0.kind == item.kind && $0.payload == item.payload }) {
            merged.append(item)
        }
        return merged
    }
}
#endif
