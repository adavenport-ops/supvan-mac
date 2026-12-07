// On-device photo reading for Describe a Label: printed text, object classes and codes become
// `LabelIdeaHints`. Runs locally with Apple Vision; the photo never leaves this Mac and the
// original file is never modified.

#if os(macOS) && canImport(Vision) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import SupvanLabels
import Vision

public enum PhotoLabelReader {
    /// Read a photo file. Large photos are downsampled for analysis by `LocalCaptureSource`.
    public static func hints(fromFile url: URL) throws -> LabelIdeaHints {
        let source = try LocalCaptureSource(url: url)
        return try hints(from: source.renderPage(index: 0))
    }

    public static func hints(from image: CGImage) throws -> LabelIdeaHints {
        let analysis = try LocalCaptureAnalyzer.analyze(image, usesLanguageCorrection: true)
        // The product or item name is usually the largest printed line.
        let lines = analysis.textBlocks
            .filter { $0.confidence >= 0.3 }
            .sorted { $0.boundingBox.height > $1.boundingBox.height }
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var unique: [String] = []
        for line in lines where !unique.contains(line) {
            unique.append(line)
        }
        return LabelIdeaHints(recognisedText: Array(unique.prefix(8)),
                              objects: classify(image),
                              codes: analysis.barcodes.map(\.payload))
    }

    /// Vision's built-in scene and object classes, most confident first.
    static func classify(_ image: CGImage) -> [String] {
        let request = VNClassifyImageRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations: [VNClassificationObservation] = request.results ?? []
        return observations
            .filter { $0.confidence >= 0.3 }
            .prefix(5)
            .map { $0.identifier.replacingOccurrences(of: "_", with: " ") }
    }
}
#endif
