#if canImport(Vision) && canImport(CoreGraphics)
import CoreGraphics
import Foundation
import SupvanCore
import SupvanLabels
import Vision
import simd

/// Paper edges can sit outside the artwork after a hand cut. Shared words offer a
/// second estimate of its position. Only the independent dot comparison accepts it.
enum PrintedTextAlignment {
    struct Word {
        let text: String
        let left: CGPoint
        let right: CGPoint
    }

    static func candidate(photo: CGImage, reference: Bitmap) -> ScanBackQuad? {
        guard let expected = try? VisionBarcodeScanner.makeGrayscaleCGImage(reference, scale: VisionBarcodeScanner.renderScale(for: reference)),
              let sourceWords = try? words(in: expected), sourceWords.count >= 3,
              let photoWords = try? words(in: photo) else { return nil }
        return quad(source: sourceWords, photo: photoWords)
    }

    private static func words(in image: CGImage) throws -> [Word] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.minimumTextHeight = 0.007
        try VNImageRequestHandler(cgImage: image).perform([request])
        var words: [Word] = []
        for line in request.results ?? [] {
            guard let reading = line.topCandidates(1).first else { continue }
            reading.string.enumerateSubstrings(in: reading.string.startIndex..., options: .byWords) { word, range, _, _ in
                guard let word, word.count >= 2, let box = try? reading.boundingBox(for: range) else { return }
                words.append(Word(text: word.lowercased(),
                                  left: CGPoint(x: box.bottomLeft.x, y: 1 - box.bottomLeft.y),
                                  right: CGPoint(x: box.bottomRight.x, y: 1 - box.bottomRight.y)))
            }
        }
        return words
    }

    /// Estimate an affine transform from unique word baselines on distinct lines.
    /// Matching repeated words by reading order would put the wrong copy in register.
    static func quad(source: [Word], photo: [Word]) -> ScanBackQuad? {
        let expected = Dictionary(grouping: source, by: \.text)
        let observed = Dictionary(grouping: photo, by: \.text)
        let pairs = source.compactMap { word -> (Word, Word)? in
            guard expected[word.text]?.count == 1, let matches = observed[word.text],
                  matches.count == 1 else { return nil }
            return (word, matches[0])
        }
        guard pairs.count >= 3 else { return nil }
        let rows = pairs.map { $0.0.left.y }
        guard (rows.max() ?? 0) - (rows.min() ?? 0) > 0.12 else { return nil }

        var gram = simd_double3x3(0)
        var targetsX = SIMD3<Double>.zero
        var targetsY = SIMD3<Double>.zero
        for (source, photo) in pairs {
            for (point, match) in [(source.left, photo.left), (source.right, photo.right)] {
                let row = SIMD3(Double(point.x), Double(point.y), 1)
                gram += simd_double3x3(columns: (row * row.x, row * row.y, row))
                targetsX += row * Double(match.x)
                targetsY += row * Double(match.y)
            }
        }
        guard gram.determinant > 1e-8 else { return nil }
        let x = gram.inverse * targetsX, y = gram.inverse * targetsY
        func corner(_ u: Double, _ v: Double) -> ScanBackPoint {
            let at = SIMD3(u, v, 1)
            return .init(x: simd_dot(at, x), y: simd_dot(at, y))
        }
        let quad = ScanBackQuad(topLeft: corner(0, 0), topRight: corner(1, 0),
                                bottomRight: corner(1, 1), bottomLeft: corner(0, 1))
        guard quad.isValid, quad.signedArea > 0 else { return nil }
        let height = hypot(quad.bottomLeft.x - quad.topLeft.x, quad.bottomLeft.y - quad.topLeft.y)
        let tolerance = max(0.003, 0.08 * height)
        for (source, photo) in pairs {
            for (point, match) in [(source.left, photo.left), (source.right, photo.right)] {
                let projected = corner(point.x, point.y)
                guard hypot(projected.x - match.x, projected.y - match.y) <= tolerance else { return nil }
            }
        }
        return quad
    }
}
#endif
