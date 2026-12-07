// Local Scan Back models, deterministic 55 mm Guided Reference Strip, pure-Swift
// rectified-image optical evaluator, and privacy-safe portable per-unit report.
// Pure Foundation + SupvanCore so all geometry, target generation, scoring, and
// report redaction build and test cleanly on Linux and macOS.

import Foundation
import SupvanCore

// MARK: - Normalized Geometry

/// A point in normalized top-left image coordinates: `(0, 0)` is top-left, `(1, 1)` is bottom-right.
public struct ScanBackPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func clamped() -> ScanBackPoint {
        ScanBackPoint(x: min(1.0, max(0.0, x)), y: min(1.0, max(0.0, y)))
    }
}

/// Four ordered corners identifying the printed reference region inside a photo.
/// Uses top-left normalized image coordinates (`0...1`).
public struct ScanBackQuad: Codable, Equatable, Hashable, Sendable {
    public var topLeft: ScanBackPoint
    public var topRight: ScanBackPoint
    public var bottomRight: ScanBackPoint
    public var bottomLeft: ScanBackPoint

    public init(topLeft: ScanBackPoint, topRight: ScanBackPoint, bottomRight: ScanBackPoint, bottomLeft: ScanBackPoint) {
        self.topLeft = topLeft
        self.topRight = topRight
        self.bottomRight = bottomRight
        self.bottomLeft = bottomLeft
    }

    /// Sensible default quad for manual corner placement.
    public static func defaultInset(_ insetX: Double = 0.08, _ insetY: Double = 0.25) -> ScanBackQuad {
        let ix = min(0.4, max(0.01, insetX))
        let iy = min(0.4, max(0.01, insetY))
        return ScanBackQuad(
            topLeft: ScanBackPoint(x: ix, y: iy),
            topRight: ScanBackPoint(x: 1.0 - ix, y: iy),
            bottomRight: ScanBackPoint(x: 1.0 - ix, y: 1.0 - iy),
            bottomLeft: ScanBackPoint(x: ix, y: 1.0 - iy)
        )
    }

    /// The exact full-frame quadrilateral `(0,0) -> (1,1)`.
    public static let fullImage = ScanBackQuad(
        topLeft: ScanBackPoint(x: 0, y: 0),
        topRight: ScanBackPoint(x: 1, y: 0),
        bottomRight: ScanBackPoint(x: 1, y: 1),
        bottomLeft: ScanBackPoint(x: 0, y: 1)
    )

    public var corners: [ScanBackPoint] { [topLeft, topRight, bottomRight, bottomLeft] }

    /// Returns the quad rotated 180° (swapping opposite corners).
    public var rotated180: ScanBackQuad {
        ScanBackQuad(topLeft: bottomRight, topRight: bottomLeft, bottomRight: topLeft, bottomLeft: topRight)
    }

    public func clamped() -> ScanBackQuad {
        ScanBackQuad(
            topLeft: topLeft.clamped(),
            topRight: topRight.clamped(),
            bottomRight: bottomRight.clamped(),
            bottomLeft: bottomLeft.clamped()
        )
    }

    /// Signed polygon area in normalized top-left coordinates (positive for clockwise TL->TR->BR->BL).
    public var signedArea: Double {
        let pts = corners
        var sum = 0.0
        for i in 0..<4 {
            let a = pts[i]
            let b = pts[(i + 1) % 4]
            sum += (a.x * b.y - b.x * a.y)
        }
        return 0.5 * sum
    }

    /// True when all coordinates are finite, within bounds, convex, and cover a non-trivial area.
    public var isValid: Bool {
        for p in corners {
            guard p.x.isFinite, p.y.isFinite, p.x >= -0.05, p.x <= 1.05, p.y >= -0.05, p.y <= 1.05 else {
                return false
            }
        }
        guard abs(signedArea) >= 0.002 else { return false }
        let pts = corners
        var sign: Double = 0
        for i in 0..<4 {
            let a = pts[i]
            let b = pts[(i + 1) % 4]
            let c = pts[(i + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            if abs(cross) < 1e-6 { return false }
            if sign == 0 {
                sign = cross > 0 ? 1 : -1
            } else if (cross > 0 ? 1 : -1) != sign {
                return false
            }
        }
        return true
    }

    /// Aspect ratio (width / height) in pixel coordinates for an image of `(width, height)`.
    public func pixelAspectRatio(imageWidth: Int, imageHeight: Int) -> Double {
        let w = Double(max(1, imageWidth))
        let h = Double(max(1, imageHeight))
        func dist(_ a: ScanBackPoint, _ b: ScanBackPoint) -> Double {
            let dx = (b.x - a.x) * w
            let dy = (b.y - a.y) * h
            return (dx * dx + dy * dy).squareRoot()
        }
        let avgW = 0.5 * (dist(topLeft, topRight) + dist(bottomLeft, bottomRight))
        let avgH = 0.5 * (dist(topLeft, bottomLeft) + dist(topRight, bottomRight))
        return avgH > 1e-6 ? (avgW / avgH) : 0
    }
}

// MARK: - Reference Targets & Guided Calibration Strip

/// Portable specification of what was supposed to print so a local photo can be compared against it.
public struct ScanBackTarget: Codable, Equatable, Sendable {
    public static let schemaVersion = "supvan-scanback-target/v1"

    public enum Kind: String, Codable, Equatable, Sendable {
        case guidedReferenceStrip
        case designerLabel
        case importedReference

        public var title: String {
            switch self {
            case .guidedReferenceStrip: return "Guided Reference Strip"
            case .designerLabel: return "Designer Label"
            case .importedReference: return "Exported Reference Target"
            }
        }
    }

    public struct CodeRegion: Codable, Equatable, Sendable {
        public var x: Int
        public var y: Int
        public var w: Int
        public var h: Int

        public init(x: Int, y: Int, w: Int, h: Int) {
            self.x = x; self.y = y; self.w = w; self.h = h
        }

        public init(_ rect: DotRect) {
            self.x = rect.x; self.y = rect.y; self.w = rect.w; self.h = rect.h
        }

        public var dotRect: DotRect { DotRect(x: x, y: y, w: w, h: h) }
    }

    public struct ExpectedCode: Codable, Equatable, Sendable, Identifiable {
        public var id: String
        public var kind: ScanPreflight.CodeKind
        public var payload: String
        public var moduleDots: Int?
        public var region: CodeRegion?

        public init(id: String, kind: ScanPreflight.CodeKind, payload: String, moduleDots: Int? = nil, region: DotRect? = nil) {
            self.id = id
            self.kind = kind
            self.payload = payload
            self.moduleDots = moduleDots
            self.region = region.map(CodeRegion.init)
        }
    }

    public var schema: String
    public var kind: Kind
    public var name: String
    public var lengthMM: Int
    public var profile: ProtocolProfile
    public var dots: PackedBitmap
    public var expectedCodes: [ExpectedCode]

    public init(kind: Kind,
                name: String,
                lengthMM: Int,
                profile: ProtocolProfile = .eSeries,
                dots: PackedBitmap,
                expectedCodes: [ExpectedCode] = []) {
        self.schema = Self.schemaVersion
        self.kind = kind
        self.name = name
        self.lengthMM = lengthMM
        self.profile = profile
        self.dots = dots
        self.expectedCodes = expectedCodes
    }

    public var bitmap: Bitmap {
        dots.bitmap ?? Bitmap(width: max(1, dots.width), height: max(1, dots.height),
                             data: [UInt8](repeating: 0, count: max(1, dots.width) * max(1, dots.height)))
    }
    public var widthDots: Int { dots.width }
    public var heightDots: Int { dots.height }
    public var aspectRatio: Double { Double(max(1, widthDots)) / Double(max(1, heightDots)) }

    /// Build a Scan Back target from any Designer template and record using exact post-layout printed dots.
    public static func fromTemplate(_ template: Template,
                                    record: [String: String] = [:],
                                    dateContext: LabelDateContext = .init(),
                                    profile: ProtocolProfile = .eSeries) throws -> ScanBackTarget {
        let filled = try template.filled(with: record, dateContext: dateContext)
        let rendered = try Renderer.renderResolved(filled)
        let layout = LabelLayout(labelLengthMM: filled.lengthMM, profile: profile)
        let printed = try layout.printedDots(for: rendered.bitmap)
        let preflight = try ScanPreflight.evaluate(filledTemplate: filled, printedDots: printed, layout: layout, decoder: nil)
        let expected = preflight.expectedCodes.enumerated().map { idx, code in
            ExpectedCode(
                id: "expected-\(idx)-\(code.kind.rawValue)",
                kind: code.kind,
                payload: code.payload,
                moduleDots: code.moduleDots,
                region: code.inkRect
            )
        }
        return ScanBackTarget(
            kind: .designerLabel,
            name: filled.name.isEmpty ? "Designer Label" : filled.name,
            lengthMM: filled.lengthMM,
            profile: profile,
            dots: PackedBitmap(printed),
            expectedCodes: expected
        )
    }

    public static func fromBitmap(_ bitmap: Bitmap,
                                  name: String,
                                  profile: ProtocolProfile = .eSeries,
                                  expectedCodes: [ExpectedCode] = [],
                                  kind: Kind = .importedReference) -> ScanBackTarget {
        ScanBackTarget(
            kind: kind,
            name: name.isEmpty ? "Reference Target" : name,
            lengthMM: LabelLayout.lengthMM(forWidth: bitmap.width),
            profile: profile,
            dots: PackedBitmap(bitmap),
            expectedCodes: expectedCodes
        )
    }

    public func encodeJSON() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public static func decodeJSON(_ data: Data) throws -> ScanBackTarget {
        let decoded = try JSONDecoder().decode(ScanBackTarget.self, from: data)
        guard decoded.schema == schemaVersion else {
            throw LabelError.template("This Scan Back reference version is unsupported.")
        }
        guard (1...Template.maximumLengthMM * dotsPerMM).contains(decoded.dots.width),
              (1...headDots).contains(decoded.dots.height),
              decoded.lengthMM == LabelLayout.lengthMM(forWidth: decoded.dots.width) else {
            throw LabelError.template("The reference dimensions do not fit a supported label.")
        }
        guard decoded.dots.decodedPackedBytes != nil else {
            throw LabelError.template("Scan Back target bitmap data is corrupt or empty.")
        }
        if decoded.kind == .guidedReferenceStrip {
            let guided = ScanBackReference.GuidedStrip.target(profile: decoded.profile)
            guard decoded.dots == guided.dots, decoded.expectedCodes == guided.expectedCodes else {
                throw LabelError.template("This reference differs from the built-in guided strip. Choose the built-in strip or import ordinary artwork as a reference image.")
            }
        }
        return decoded
    }
}

/// Deterministic 55 mm × 96 dot Guided Reference Strip designed for local Scan Back measurement:
/// - Four 8-step 1-dot edge staircases (top, bottom, leading/left, trailing/right) for dot-exact clipping checks
/// - Four interior fiducial targets well inside both e-series and g15 printable bands
/// - Dedicated solid ink patch, clean paper patch, 1-dot & 2-dot resolution bars, and a 20 mm physical scale bar
/// - Two synthetic QR codes (3-dot primary + 2-dot micro-QR) with full 4-module quiet zones and zero private data
public enum ScanBackReference {
    public enum GuidedStrip {
        public static let name = "Scan Back Reference Strip (55 mm)"
        public static let lengthMM = 55
        public static let widthDots = lengthMM * dotsPerMM   // 440
        public static let heightDots = headDots              // 96
        public static let staircaseSteps = 8

        public static let primaryQRPayload = "SUPVAN-REF-V1:55MM"
        public static let secondaryQRPayload = "SV-2DOT"

        public struct Fiducial: Equatable, Sendable {
            public let id: String
            public let rect: DotRect
            public var centerX: Double { Double(rect.x) + Double(rect.w) * 0.5 }
            public var centerY: Double { Double(rect.y) + Double(rect.h) * 0.5 }
        }

        /// Four interior registration squares inside the safe printable core (clear of both e-series and g15 clipping).
        public static let fiducials: [Fiducial] = [
            Fiducial(id: "topLeft", rect: DotRect(x: 18, y: 12, w: 10, h: 10)),
            Fiducial(id: "topRight", rect: DotRect(x: 412, y: 12, w: 8, h: 8)),
            Fiducial(id: "bottomRight", rect: DotRect(x: 412, y: 76, w: 8, h: 8)),
            Fiducial(id: "bottomLeft", rect: DotRect(x: 18, y: 76, w: 8, h: 8)),
        ]

        public static let solidInkPatch = DotRect(x: 40, y: 28, w: 24, h: 24)
        public static let cleanPaperPatch = DotRect(x: 72, y: 28, w: 24, h: 24)
        public static let linePair1DotPatch = DotRect(x: 104, y: 28, w: 24, h: 24)
        public static let linePair2DotPatch = DotRect(x: 136, y: 28, w: 32, h: 24)
        public static let scaleBar20mm = DotRect(x: 40, y: 66, w: 161, h: 8)
        public static let primaryQRRect = DotRect(x: 224, y: 16, w: 63, h: 63)     // 21 * 3
        public static let secondaryQRRect = DotRect(x: 324, y: 27, w: 42, h: 42)   // 21 * 2

        /// Row `step` (0 = topmost edge, 7 = 8th row inward), isolated horizontally to avoid vertical crosstalk.
        public static func topStaircaseRect(step: Int) -> DotRect {
            DotRect(x: 36 + step * 16, y: step, w: 12, h: 1)
        }

        /// Row `95 - step` (0 = bottommost edge, 7 = 8th row upward).
        public static func bottomStaircaseRect(step: Int) -> DotRect {
            DotRect(x: 36 + step * 16, y: heightDots - 1 - step, w: 12, h: 1)
        }

        /// Column `step` (0 = leading edge, 7 = 8th column inward).
        public static func leftStaircaseRect(step: Int) -> DotRect {
            DotRect(x: step, y: 12 + step * 9, w: 1, h: 7)
        }

        /// Column `439 - step` (0 = trailing edge, 7 = 8th column inward).
        public static func rightStaircaseRect(step: Int) -> DotRect {
            DotRect(x: widthDots - 1 - step, y: 12 + step * 9, w: 1, h: 7)
        }

        /// Deterministic 1-bit bitmap of the 55 mm Guided Reference Strip.
        public static func bitmap() -> Bitmap {
            var canvas = Canvas(width: widthDots, height: heightDots)

            // 1. Edge staircases on all four sides (steps 0...7).
            for step in 0..<staircaseSteps {
                fill(topStaircaseRect(step: step), on: &canvas)
                fill(bottomStaircaseRect(step: step), on: &canvas)
                fill(leftStaircaseRect(step: step), on: &canvas)
                fill(rightStaircaseRect(step: step), on: &canvas)
            }

            // 2. Interior fiducials (asymmetric top-left 10x10 square; wide clean white moat around all four).
            for fiducial in fiducials {
                fill(fiducial.rect, on: &canvas)
            }

            // 3. Solid ink patch (clean paper patch intentionally stays blank).
            fill(solidInkPatch, on: &canvas)

            // 4. Resolution / sharpness line-pair bars (1-dot and 2-dot vertical pitch).
            for y in linePair1DotPatch.y..<linePair1DotPatch.bottom {
                for x in linePair1DotPatch.x..<linePair1DotPatch.right where (x - linePair1DotPatch.x) % 2 == 0 {
                    canvas.set(x, y, true)
                }
            }
            for y in linePair2DotPatch.y..<linePair2DotPatch.bottom {
                for x in linePair2DotPatch.x..<linePair2DotPatch.right where ((x - linePair2DotPatch.x) / 2) % 2 == 0 {
                    canvas.set(x, y, true)
                }
            }

            // 5. 20 mm physical scale bar (160 dots from x = 40 to x = 200) with 5 mm ticks.
            let barBaseY = scaleBar20mm.bottom - 1
            for x in scaleBar20mm.x..<scaleBar20mm.right {
                canvas.set(x, barBaseY, true)
            }
            for tickMM in stride(from: 0, through: 20, by: 5) {
                let tx = scaleBar20mm.x + tickMM * dotsPerMM
                let tickH = (tickMM == 0 || tickMM == 20) ? scaleBar20mm.h : 5
                for dy in 0..<tickH {
                    canvas.set(tx, barBaseY - dy, true)
                }
            }

            // 6. Primary 3-dot QR ("SUPVAN-REF-V1:55MM") and secondary 2-dot QR ("SV-2DOT").
            if let qr1 = try? QRCode.encode(text: primaryQRPayload, ecc: .medium) {
                drawQR(qr1, at: primaryQRRect, moduleDots: 3, on: &canvas)
            }
            if let qr2 = try? QRCode.encode(text: secondaryQRPayload, ecc: .medium) {
                drawQR(qr2, at: secondaryQRRect, moduleDots: 2, on: &canvas)
            }

            return canvas.bitmap
        }

        public static func target(profile: ProtocolProfile = .eSeries) -> ScanBackTarget {
            let bm = bitmap()
            return ScanBackTarget(
                kind: .guidedReferenceStrip,
                name: name,
                lengthMM: lengthMM,
                profile: profile,
                dots: PackedBitmap(bm),
                expectedCodes: [
                    ScanBackTarget.ExpectedCode(
                        id: "guided-primary-qr",
                        kind: .qr,
                        payload: primaryQRPayload,
                        moduleDots: 3,
                        region: primaryQRRect
                    ),
                    ScanBackTarget.ExpectedCode(
                        id: "guided-secondary-qr",
                        kind: .qr,
                        payload: secondaryQRPayload,
                        moduleDots: 2,
                        region: secondaryQRRect
                    ),
                ]
            )
        }

        private static func fill(_ rect: DotRect, on canvas: inout Canvas) {
            for y in rect.y..<rect.bottom {
                for x in rect.x..<rect.right {
                    canvas.set(x, y, true)
                }
            }
        }

        private static func drawQR(_ qr: QRCode, at rect: DotRect, moduleDots: Int, on canvas: inout Canvas) {
            let m = max(1, moduleDots)
            let drawW = qr.size * m
            let drawH = qr.size * m
            let ox = rect.x + (rect.w - drawW) / 2
            let oy = rect.y + (rect.h - drawH) / 2
            for my in 0..<qr.size {
                for mx in 0..<qr.size where qr.module(mx, my) {
                    for dy in 0..<m {
                        for dx in 0..<m {
                            canvas.set(ox + mx * m + dx, oy + my * m + dy, true)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Rectified Grayscale Input & Optical Evaluator

/// 8-bit grayscale image (`0` = black ink, `255` = white paper) representing a perspective-rectified
/// photo sampled at `scale` pixels per printer dot (`width == target.widthDots * scale`).
public struct ScanBackGrayscale: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        self.width = max(0, width)
        self.height = max(0, height)
        if pixels.count == self.width * self.height {
            self.pixels = pixels
        } else {
            self.pixels = [UInt8](repeating: 255, count: self.width * self.height)
        }
    }

    @inline(__always)
    public func luma(x: Int, y: Int) -> Double {
        let cx = min(max(0, x), width - 1)
        let cy = min(max(0, y), height - 1)
        return Double(pixels[cy * width + cx]) / 255.0
    }
}

// MARK: - Analysis Results (Strictly Separating Measured vs Suggested)

public enum ScanBackConfidence: String, Codable, Equatable, Sendable, Comparable {
    case unavailable
    case low
    case medium
    case high

    private var rank: Int {
        switch self {
        case .unavailable: return 0
        case .low: return 1
        case .medium: return 2
        case .high: return 3
        }
    }

    public static func < (lhs: ScanBackConfidence, rhs: ScanBackConfidence) -> Bool { lhs.rank < rhs.rank }

    public var title: String {
        switch self {
        case .unavailable: return "Unavailable"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        }
    }
}

public enum ScanBackAlignmentMode: String, Codable, Equatable, Sendable {
    case automaticRectangle
    case printedText
    case manualCorners
    case missingReference

    public var title: String {
        switch self {
        case .automaticRectangle: return "Automatic reference detection"
        case .printedText: return "Matched printed words"
        case .manualCorners: return "Manual corner correction"
        case .missingReference: return "Reference not found"
        }
    }
}

public struct ScanBackEdgeSideResult: Codable, Equatable, Sendable {
    /// Measured missing outer dots (`0` = no clipping observed), or `nil` when unmeasurable.
    public let missingDots: Int?
    public let confidence: ScanBackConfidence
    public let note: String

    public init(missingDots: Int?, confidence: ScanBackConfidence, note: String) {
        self.missingDots = missingDots
        self.confidence = confidence
        self.note = note
    }
}

public struct ScanBackMeasuredEdgeClipping: Codable, Equatable, Sendable {
    public let top: ScanBackEdgeSideResult
    public let bottom: ScanBackEdgeSideResult
    public let left: ScanBackEdgeSideResult
    public let right: ScanBackEdgeSideResult

    public init(top: ScanBackEdgeSideResult, bottom: ScanBackEdgeSideResult, left: ScanBackEdgeSideResult, right: ScanBackEdgeSideResult) {
        self.top = top
        self.bottom = bottom
        self.left = left
        self.right = right
    }

    /// Populated only when all four edges were measured with at least medium confidence.
    public var measuredEdgeLoss: EdgeLoss? {
        guard top.confidence >= .medium, bottom.confidence >= .medium,
              left.confidence >= .medium, right.confidence >= .medium,
              let t = top.missingDots, let b = bottom.missingDots,
              let l = left.missingDots, let r = right.missingDots else {
            return nil
        }
        return EdgeLoss(top: t, bottom: b, left: l, right: r)
    }

    public static func unavailable(_ reason: String) -> ScanBackMeasuredEdgeClipping {
        let side = ScanBackEdgeSideResult(missingDots: nil, confidence: .unavailable, note: reason)
        return ScanBackMeasuredEdgeClipping(top: side, bottom: side, left: side, right: side)
    }
}

public struct ScanBackMeasuredContrast: Codable, Equatable, Sendable {
    public enum Classification: String, Codable, Equatable, Sendable {
        case strong
        case moderate
        case faint
        case blurry
        case unreadable

        public var title: String {
            switch self {
            case .strong: return "Strong contrast & crisp edges"
            case .moderate: return "Moderate contrast"
            case .faint: return "Low contrast / faint print"
            case .blurry: return "Soft focus / motion blur detected"
            case .unreadable: return "Contrast too low to measure reliably"
            }
        }
    }

    /// Normalized mean paper luminance (0...1).
    public let paperLuminance: Double
    /// Normalized mean ink luminance (0...1).
    public let inkLuminance: Double
    /// `paperLuminance - inkLuminance` (0...1).
    public let contrastDelta: Double
    /// WCAG-style luminance ratio `(paper + 0.05) / (ink + 0.05)`.
    public let contrastRatio: Double
    /// Normalized edge sharpness score (0...1).
    public let sharpnessScore: Double
    /// Measured modulation on 1-dot pitch bars (Guided Reference Strip only).
    public let linePair1DotModulation: Double?
    /// Measured modulation on 2-dot pitch bars (Guided Reference Strip only).
    public let linePair2DotModulation: Double?
    public let blurDetected: Bool
    public let classification: Classification

    public init(paperLuminance: Double,
                inkLuminance: Double,
                contrastDelta: Double,
                contrastRatio: Double,
                sharpnessScore: Double,
                linePair1DotModulation: Double?,
                linePair2DotModulation: Double?,
                blurDetected: Bool,
                classification: Classification) {
        self.paperLuminance = paperLuminance
        self.inkLuminance = inkLuminance
        self.contrastDelta = contrastDelta
        self.contrastRatio = contrastRatio
        self.sharpnessScore = sharpnessScore
        self.linePair1DotModulation = linePair1DotModulation
        self.linePair2DotModulation = linePair2DotModulation
        self.blurDetected = blurDetected
        self.classification = classification
    }
}

public struct ScanBackCodeComparison: Codable, Equatable, Sendable, Identifiable {
    public enum Outcome: String, Codable, Equatable, Sendable {
        case matched
        case payloadMismatch
        case notDecoded
        case unexpectedExtra

        public var title: String {
            switch self {
            case .matched: return "Matched"
            case .payloadMismatch: return "Payload mismatch"
            case .notDecoded: return "Not decoded"
            case .unexpectedExtra: return "Unexpected code decoded"
            }
        }
    }

    public let id: String
    public let kind: ScanPreflight.CodeKind
    public let expectedPayload: String?
    public let decodedPayload: String?
    public let outcome: Outcome
    public let detail: String

    public init(id: String, kind: ScanPreflight.CodeKind, expectedPayload: String?, decodedPayload: String?, outcome: Outcome, detail: String) {
        self.id = id
        self.kind = kind
        self.expectedPayload = expectedPayload
        self.decodedPayload = decodedPayload
        self.outcome = outcome
        self.detail = detail
    }
}

public struct ScanBackMeasuredMetrics: Codable, Equatable, Sendable {
    public let alignmentMode: ScanBackAlignmentMode
    public let alignmentConfidence: ScanBackConfidence
    public let referenceFound: Bool
    public var alignmentSummary: String {
        if referenceFound { return "Reference aligned" }
        if alignmentMode == .printedText { return "Text matched · dots unconfirmed" }
        return "Reference missing"
    }
    /// Normalized correlation / agreement between the rectified photo and the expected target bitmap (0...1).
    public let referenceMatchScore: Double
    public let fiducialsDetected: Int?
    public let fiducialsExpected: Int?
    /// Residual alignment shift applied during evaluation, in printer dots.
    public let residualShiftDotsX: Double
    public let residualShiftDotsY: Double
    public let detectedQuad: ScanBackQuad?
    public let edgeClipping: ScanBackMeasuredEdgeClipping
    public let contrast: ScanBackMeasuredContrast?
    public let codeComparisons: [ScanBackCodeComparison]
    public let overallConfidence: ScanBackConfidence

    public init(alignmentMode: ScanBackAlignmentMode,
                alignmentConfidence: ScanBackConfidence,
                referenceFound: Bool,
                referenceMatchScore: Double,
                fiducialsDetected: Int?,
                fiducialsExpected: Int?,
                residualShiftDotsX: Double,
                residualShiftDotsY: Double,
                detectedQuad: ScanBackQuad?,
                edgeClipping: ScanBackMeasuredEdgeClipping,
                contrast: ScanBackMeasuredContrast?,
                codeComparisons: [ScanBackCodeComparison],
                overallConfidence: ScanBackConfidence) {
        self.alignmentMode = alignmentMode
        self.alignmentConfidence = alignmentConfidence
        self.referenceFound = referenceFound
        self.referenceMatchScore = referenceMatchScore
        self.fiducialsDetected = fiducialsDetected
        self.fiducialsExpected = fiducialsExpected
        self.residualShiftDotsX = residualShiftDotsX
        self.residualShiftDotsY = residualShiftDotsY
        self.detectedQuad = detectedQuad
        self.edgeClipping = edgeClipping
        self.contrast = contrast
        self.codeComparisons = codeComparisons
        self.overallConfidence = overallConfidence
    }
}

/// Strictly advisory guidance derived from measured Scan Back data. Never written automatically to hardware.
public struct ScanBackSuggestion: Codable, Equatable, Sendable, Identifiable {
    public enum Category: String, Codable, Equatable, Sendable {
        case density
        case alignment
        case edgeMargin
        case barcode
        case photoCapture
    }

    public let id: String
    public let category: Category
    public let title: String
    public let detail: String
    /// Always `false`: Scan Back never writes an uncalibrated density or setting to printer hardware.
    public let appliedToHardware: Bool

    public init(id: String, category: Category, title: String, detail: String) {
        self.id = id
        self.category = category
        self.title = title
        self.detail = detail
        self.appliedToHardware = false
    }
}

public struct ScanBackAnalysis: Codable, Equatable, Sendable {
    public let targetKind: ScanBackTarget.Kind
    public let targetName: String
    public let targetLengthMM: Int
    public let profile: ProtocolProfile
    public let measured: ScanBackMeasuredMetrics
    public let suggestions: [ScanBackSuggestion]
    public let limits: [String]
    public let summary: String

    public init(targetKind: ScanBackTarget.Kind,
                targetName: String,
                targetLengthMM: Int,
                profile: ProtocolProfile,
                measured: ScanBackMeasuredMetrics,
                suggestions: [ScanBackSuggestion],
                limits: [String],
                summary: String) {
        self.targetKind = targetKind
        self.targetName = targetName
        self.targetLengthMM = targetLengthMM
        self.profile = profile
        self.measured = measured
        self.suggestions = suggestions
        self.limits = limits
        self.summary = summary
    }

    public var hasCodeMismatch: Bool {
        measured.codeComparisons.contains { $0.outcome == .payloadMismatch }
    }

    public var hasMissingCodes: Bool {
        measured.codeComparisons.contains { $0.outcome == .notDecoded }
    }
}

// MARK: - Pure-Swift Optical Evaluator

public enum ScanBackEvaluator {
    /// Evaluates a perspective-rectified grayscale image against `target` and decoded barcodes.
    /// When `rectified` is `nil` (for example, automatic detection could not locate any strip),
    /// returns a clean missing-reference result without fabricating clipping or contrast numbers.
    public static func evaluate(target: ScanBackTarget,
                                rectified: ScanBackGrayscale?,
                                alignmentMode: ScanBackAlignmentMode,
                                quad: ScanBackQuad?,
                                decodedCodes: [ScanPreflight.DecodedCode],
                                decoderEngine: String?) -> ScanBackAnalysis {
        let codeComparisons = compareCodes(expected: target.expectedCodes, decoded: decodedCodes)

        guard let rectified, rectified.width >= target.widthDots, rectified.height >= target.heightDots else {
            return missingReferenceAnalysis(
                target: target,
                alignmentMode: .missingReference,
                quad: quad,
                codeComparisons: codeComparisons,
                decoderEngine: decoderEngine,
                reason: "No printed reference strip could be isolated in the photo."
            )
        }

        let scaleX = Double(rectified.width) / Double(max(1, target.widthDots))
        let scaleY = Double(rectified.height) / Double(max(1, target.heightDots))
        let refBitmap = target.bitmap

        if target.kind == .guidedReferenceStrip {
            // Lock onto the four interior fiducials (when visible) so slight Vision corner jitter
            // or unprinted tape-edge margins snap to sub-dot accuracy before measuring edge staircases.
            let locked = lockGuidedStripToFiducials(rectified: rectified, scaleX: scaleX, scaleY: scaleY)
            let evalImage = locked ?? rectified
            let evalScaleX = Double(evalImage.width) / Double(max(1, target.widthDots))
            let evalScaleY = Double(evalImage.height) / Double(max(1, target.heightDots))
            let (shiftX, shiftY, rawMatch) = refineAlignment(
                rectified: evalImage, reference: refBitmap,
                scaleX: evalScaleX, scaleY: evalScaleY,
                searchRadiusDots: locked != nil ? 1 : 2
            )
            return evaluateGuidedStrip(
                target: target,
                rectified: evalImage,
                scaleX: evalScaleX,
                scaleY: evalScaleY,
                shiftX: shiftX,
                shiftY: shiftY,
                matchScore: rawMatch,
                alignmentMode: alignmentMode,
                quad: quad,
                codeComparisons: codeComparisons,
                decoderEngine: decoderEngine
            )
        } else {
            // Find small residual shift (in printer dots) by maximizing ink-vs-paper separation on the interior.
            let (shiftX, shiftY, rawMatch) = refineAlignment(rectified: rectified, reference: refBitmap, scaleX: scaleX, scaleY: scaleY)
            return evaluateGeneralTarget(
                target: target,
                rectified: rectified,
                scaleX: scaleX,
                scaleY: scaleY,
                shiftX: shiftX,
                shiftY: shiftY,
                matchScore: rawMatch,
                alignmentMode: alignmentMode,
                quad: quad,
                codeComparisons: codeComparisons,
                decoderEngine: decoderEngine
            )
        }
    }

    /// Lightweight agreement score (0...1) used by the macOS analyser to compare upright vs 180° orientation.
    public static func orientationScore(rectified: ScanBackGrayscale, reference: Bitmap) -> Double {
        guard rectified.width >= reference.width, rectified.height >= reference.height else { return 0 }
        let scaleX = Double(rectified.width) / Double(max(1, reference.width))
        let scaleY = Double(rectified.height) / Double(max(1, reference.height))
        let (_, _, score) = refineAlignment(rectified: rectified, reference: reference, scaleX: scaleX, scaleY: scaleY, searchRadiusDots: 1)
        return score
    }

    /// Detects the four interior fiducials of the Guided Reference Strip inside `coarseRectified`,
    /// projects them back through `coarseQuad` into original photo coordinates, and extrapolates
    /// the exact outer `(0,0) -> (440,96)` strip quadrilateral in original photo space.
    /// Recovers exact outer staircase edges even when Vision's initial rectangle was slightly tight or loose.
    public static func refineGuidedQuad(coarseQuad: ScanBackQuad,
                                        coarseRectified: ScanBackGrayscale) -> ScanBackQuad? {
        guard coarseQuad.isValid, coarseRectified.width > 0, coarseRectified.height > 0 else { return nil }
        let scaleX = Double(coarseRectified.width) / Double(ScanBackReference.GuidedStrip.widthDots)
        let scaleY = Double(coarseRectified.height) / Double(ScanBackReference.GuidedStrip.heightDots)
        guard let fiducials = detectGuidedFiducialCenters(in: coarseRectified, scaleX: scaleX, scaleY: scaleY) else {
            return nil
        }

        // Map unit rectified space [0,1]x[0,1] -> coarseQuad photo space.
        guard let unitToPhoto = solveHomography([
            (0.0, 0.0, coarseQuad.topLeft.x, coarseQuad.topLeft.y),
            (1.0, 0.0, coarseQuad.topRight.x, coarseQuad.topRight.y),
            (1.0, 1.0, coarseQuad.bottomRight.x, coarseQuad.bottomRight.y),
            (0.0, 1.0, coarseQuad.bottomLeft.x, coarseQuad.bottomLeft.y),
        ]) else { return nil }

        var dotToPhotoPoints: [(srcX: Double, srcY: Double, dstX: Double, dstY: Double)] = []
        for f in fiducials {
            let rx = f.dstX / Double(coarseRectified.width)
            let ry = f.dstY / Double(coarseRectified.height)
            guard let photoPt = applyHomography(unitToPhoto, x: rx, y: ry) else { return nil }
            dotToPhotoPoints.append((f.srcX, f.srcY, photoPt.x, photoPt.y))
        }

        guard let dotToPhoto = solveHomography(dotToPhotoPoints),
              let tl = applyHomography(dotToPhoto, x: 0, y: 0),
              let tr = applyHomography(dotToPhoto, x: Double(ScanBackReference.GuidedStrip.widthDots), y: 0),
              let br = applyHomography(dotToPhoto, x: Double(ScanBackReference.GuidedStrip.widthDots), y: Double(ScanBackReference.GuidedStrip.heightDots)),
              let bl = applyHomography(dotToPhoto, x: 0, y: Double(ScanBackReference.GuidedStrip.heightDots)) else {
            return nil
        }

        let refined = ScanBackQuad(topLeft: tl, topRight: tr, bottomRight: br, bottomLeft: bl)
        return refined.isValid ? refined : nil
    }

    // MARK: Guided Strip Evaluation

    private static func evaluateGuidedStrip(target: ScanBackTarget,
                                            rectified: ScanBackGrayscale,
                                            scaleX: Double,
                                            scaleY: Double,
                                            shiftX: Double,
                                            shiftY: Double,
                                            matchScore: Double,
                                            alignmentMode: ScanBackAlignmentMode,
                                            quad: ScanBackQuad?,
                                            codeComparisons: [ScanBackCodeComparison],
                                            decoderEngine: String?) -> ScanBackAnalysis {
        // 1. Sample dedicated ink and clean paper swatches (eroded interior avoids boundary bleed).
        let inkInterior = DotRect(
            x: ScanBackReference.GuidedStrip.solidInkPatch.x + 4,
            y: ScanBackReference.GuidedStrip.solidInkPatch.y + 4,
            w: ScanBackReference.GuidedStrip.solidInkPatch.w - 8,
            h: ScanBackReference.GuidedStrip.solidInkPatch.h - 8
        )
        let paperInterior = DotRect(
            x: ScanBackReference.GuidedStrip.cleanPaperPatch.x + 4,
            y: ScanBackReference.GuidedStrip.cleanPaperPatch.y + 4,
            w: ScanBackReference.GuidedStrip.cleanPaperPatch.w - 8,
            h: ScanBackReference.GuidedStrip.cleanPaperPatch.h - 8
        )

        let inkLuma = meanLuma(in: inkInterior, rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
        let paperLuma = meanLuma(in: paperInterior, rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
        let contrastDelta = max(0.0, paperLuma - inkLuma)
        let contrastRatio = (max(paperLuma, inkLuma) + 0.05) / (min(paperLuma, inkLuma) + 0.05)

        // 2. Check the four interior registration fiducials.
        var fiducialsFound = 0
        for fid in ScanBackReference.GuidedStrip.fiducials {
            let core = DotRect(x: fid.rect.x + 1, y: fid.rect.y + 1, w: max(1, fid.rect.w - 2), h: max(1, fid.rect.h - 2))
            let fidLuma = meanLuma(in: core, rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
            // Surround ring 3 dots outside fiducial.
            let ringRect = DotRect(x: max(0, fid.rect.x - 4), y: max(0, fid.rect.y - 4),
                                   w: min(target.widthDots - max(0, fid.rect.x - 4), fid.rect.w + 8),
                                   h: min(target.heightDots - max(0, fid.rect.y - 4), fid.rect.h + 8))
            let ringLuma = ringPaperLuma(outer: ringRect, exclude: fid.rect, rectified: rectified,
                                         scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
            if ringLuma - fidLuma >= max(0.12, contrastDelta * 0.35) {
                fiducialsFound += 1
            }
        }

        // 3. Measure 1-dot and 2-dot line-pair modulation & overall sharpness.
        let mtf1 = measureVerticalBarModulation(in: ScanBackReference.GuidedStrip.linePair1DotPatch,
                                                periodDots: 2,
                                                baselineDelta: contrastDelta,
                                                rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
        let mtf2 = measureVerticalBarModulation(in: ScanBackReference.GuidedStrip.linePair2DotPatch,
                                                periodDots: 4,
                                                baselineDelta: contrastDelta,
                                                rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY)
        let edgeGrad = measureEdgeSharpness(rectified: rectified, reference: target.bitmap,
                                            scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
                                            baselineDelta: contrastDelta)
        let sharpness = min(1.0, max(0.0, 0.45 * mtf2 + 0.25 * mtf1 + 0.30 * edgeGrad))
        let blurDetected = contrastDelta >= 0.14 && (sharpness < 0.42 || mtf2 < 0.32)

        // Determine if reference target is actually present.
        let referenceFound = (fiducialsFound >= 3 && matchScore >= 0.30 && contrastDelta >= 0.10)
            || (fiducialsFound >= 2 && matchScore >= 0.42 && contrastDelta >= 0.12)
        if !referenceFound {
            return missingReferenceAnalysis(
                target: target,
                alignmentMode: alignmentMode == .manualCorners ? .manualCorners : .missingReference,
                quad: quad,
                codeComparisons: codeComparisons,
                decoderEngine: decoderEngine,
                reason: "The guided reference fiducials and contrast patches did not match the imported photo (matched \(fiducialsFound)/4 fiducials, score \(formatPercent(matchScore))).",
                matchScore: matchScore,
                fiducialsDetected: fiducialsFound,
                fiducialsExpected: 4
            )
        }

        let contrastClass = classifyContrast(delta: contrastDelta, blurDetected: blurDetected)
        let contrast = ScanBackMeasuredContrast(
            paperLuminance: paperLuma,
            inkLuminance: inkLuma,
            contrastDelta: contrastDelta,
            contrastRatio: contrastRatio,
            sharpnessScore: sharpness,
            linePair1DotModulation: mtf1,
            linePair2DotModulation: mtf2,
            blurDetected: blurDetected,
            classification: contrastClass
        )

        // 4. Alignment confidence based on fiducials, match score, residual shift, and blur.
        let shiftMag = (shiftX * shiftX + shiftY * shiftY).squareRoot()
        let alignmentConfidence: ScanBackConfidence
        if fiducialsFound == 4 && matchScore >= 0.58 && shiftMag <= 1.5 && !blurDetected {
            alignmentConfidence = .high
        } else if fiducialsFound >= 3 && matchScore >= 0.38 {
            alignmentConfidence = blurDetected ? .low : .medium
        } else {
            alignmentConfidence = .low
        }

        // 5. Measure each of the 4 edge staircases (0...7 dots).
        let clippingConfidence: ScanBackConfidence = blurDetected ? min(alignmentConfidence, .low) : alignmentConfidence
        let topResult = measureStaircase(
            sideName: "Top",
            steps: (0..<ScanBackReference.GuidedStrip.staircaseSteps).map { ScanBackReference.GuidedStrip.topStaircaseRect(step: $0) },
            isHorizontalEdge: true,
            paperLuma: paperLuma, inkLuma: inkLuma,
            rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
            confidence: clippingConfidence
        )
        let bottomResult = measureStaircase(
            sideName: "Bottom",
            steps: (0..<ScanBackReference.GuidedStrip.staircaseSteps).map { ScanBackReference.GuidedStrip.bottomStaircaseRect(step: $0) },
            isHorizontalEdge: true,
            paperLuma: paperLuma, inkLuma: inkLuma,
            rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
            confidence: clippingConfidence
        )
        let leftResult = measureStaircase(
            sideName: "Leading (left)",
            steps: (0..<ScanBackReference.GuidedStrip.staircaseSteps).map { ScanBackReference.GuidedStrip.leftStaircaseRect(step: $0) },
            isHorizontalEdge: false,
            paperLuma: paperLuma, inkLuma: inkLuma,
            rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
            confidence: clippingConfidence
        )
        let rightResult = measureStaircase(
            sideName: "Trailing (right)",
            steps: (0..<ScanBackReference.GuidedStrip.staircaseSteps).map { ScanBackReference.GuidedStrip.rightStaircaseRect(step: $0) },
            isHorizontalEdge: false,
            paperLuma: paperLuma, inkLuma: inkLuma,
            rectified: rectified, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
            confidence: clippingConfidence
        )
        let edgeClipping = ScanBackMeasuredEdgeClipping(top: topResult, bottom: bottomResult, left: leftResult, right: rightResult)

        let overallConfidence: ScanBackConfidence
        if blurDetected || contrastClass == .unreadable {
            overallConfidence = .low
        } else if alignmentConfidence == .high && contrastDelta >= 0.28 {
            overallConfidence = .high
        } else {
            overallConfidence = min(alignmentConfidence, .medium)
        }

        let measured = ScanBackMeasuredMetrics(
            alignmentMode: alignmentMode,
            alignmentConfidence: alignmentConfidence,
            referenceFound: true,
            referenceMatchScore: matchScore,
            fiducialsDetected: fiducialsFound,
            fiducialsExpected: 4,
            residualShiftDotsX: shiftX,
            residualShiftDotsY: shiftY,
            detectedQuad: quad,
            edgeClipping: edgeClipping,
            contrast: contrast,
            codeComparisons: codeComparisons,
            overallConfidence: overallConfidence
        )

        let suggestions = buildSuggestions(measured: measured, target: target)
        let limits = buildLimits(measured: measured, target: target, decoderEngine: decoderEngine)
        let summary = buildSummary(measured: measured, target: target)

        return ScanBackAnalysis(
            targetKind: target.kind,
            targetName: target.name,
            targetLengthMM: target.lengthMM,
            profile: target.profile,
            measured: measured,
            suggestions: suggestions,
            limits: limits,
            summary: summary
        )
    }

    // MARK: General Design / Exported Reference Target Evaluation

    private static func evaluateGeneralTarget(target: ScanBackTarget,
                                              rectified: ScanBackGrayscale,
                                              scaleX: Double,
                                              scaleY: Double,
                                              shiftX: Double,
                                              shiftY: Double,
                                              matchScore: Double,
                                              alignmentMode: ScanBackAlignmentMode,
                                              quad: ScanBackQuad?,
                                              codeComparisons: [ScanBackCodeComparison],
                                              decoderEngine: String?) -> ScanBackAnalysis {
        let ref = target.bitmap
        let (paperLuma, inkLuma, inkSampleCount) = sampleInteriorInkAndPaper(
            rectified: rectified, reference: ref, scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY
        )
        let contrastDelta = max(0.0, paperLuma - inkLuma)
        let contrastRatio = (max(paperLuma, inkLuma) + 0.05) / (min(paperLuma, inkLuma) + 0.05)
        let sharpness = measureEdgeSharpness(rectified: rectified, reference: ref,
                                             scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
                                             baselineDelta: contrastDelta)
        let blurDetected = contrastDelta >= 0.14 && sharpness < 0.36

        let anyCodeDecoded = codeComparisons.contains { $0.outcome == .matched || $0.outcome == .payloadMismatch }
        let referenceFound = (matchScore >= 0.30 && contrastDelta >= 0.10 && inkSampleCount >= 20)
            || (anyCodeDecoded && matchScore >= 0.22 && contrastDelta >= 0.10)

        if !referenceFound {
            let matchedWords = alignmentMode == .printedText
            let detail = matchedWords
                ? "The printed words line up, but the individual dots do not match closely enough to measure. Lay the label flat and photograph it straight on."
                : "The photo did not align with the selected reference design (agreement \(formatPercent(matchScore))). Use manual corner handles to frame the printed strip."
            return missingReferenceAnalysis(
                target: target,
                alignmentMode: alignmentMode == .automaticRectangle ? .missingReference : alignmentMode,
                quad: quad,
                codeComparisons: codeComparisons,
                decoderEngine: decoderEngine,
                reason: detail,
                matchScore: matchScore
            )
        }

        let contrastClass = classifyContrast(delta: contrastDelta, blurDetected: blurDetected)
        let contrast = ScanBackMeasuredContrast(
            paperLuminance: paperLuma,
            inkLuminance: inkLuma,
            contrastDelta: contrastDelta,
            contrastRatio: contrastRatio,
            sharpnessScore: sharpness,
            linePair1DotModulation: nil,
            linePair2DotModulation: nil,
            blurDetected: blurDetected,
            classification: contrastClass
        )

        let alignmentConfidence: ScanBackConfidence
        if matchScore >= 0.56 && !blurDetected {
            alignmentConfidence = .high
        } else if matchScore >= 0.35 {
            alignmentConfidence = blurDetected ? .low : .medium
        } else {
            alignmentConfidence = .low
        }

        let clippingConfidence: ScanBackConfidence = blurDetected ? .low : min(alignmentConfidence, .medium)
        let edgeClipping = measureDesignEdgeClipping(
            reference: ref, rectified: rectified,
            scaleX: scaleX, scaleY: scaleY, shiftX: shiftX, shiftY: shiftY,
            paperLuma: paperLuma, inkLuma: inkLuma, confidence: clippingConfidence
        )

        let overallConfidence: ScanBackConfidence
        if blurDetected || contrastClass == .unreadable {
            overallConfidence = .low
        } else if alignmentConfidence == .high && contrastDelta >= 0.28 {
            overallConfidence = .high
        } else {
            overallConfidence = min(alignmentConfidence, .medium)
        }

        let measured = ScanBackMeasuredMetrics(
            alignmentMode: alignmentMode,
            alignmentConfidence: alignmentConfidence,
            referenceFound: true,
            referenceMatchScore: matchScore,
            fiducialsDetected: nil,
            fiducialsExpected: nil,
            residualShiftDotsX: shiftX,
            residualShiftDotsY: shiftY,
            detectedQuad: quad,
            edgeClipping: edgeClipping,
            contrast: contrast,
            codeComparisons: codeComparisons,
            overallConfidence: overallConfidence
        )

        let suggestions = buildSuggestions(measured: measured, target: target)
        let limits = buildLimits(measured: measured, target: target, decoderEngine: decoderEngine)
        let summary = buildSummary(measured: measured, target: target)

        return ScanBackAnalysis(
            targetKind: target.kind,
            targetName: target.name,
            targetLengthMM: target.lengthMM,
            profile: target.profile,
            measured: measured,
            suggestions: suggestions,
            limits: limits,
            summary: summary
        )
    }

    // MARK: Missing Reference Builder

    private static func missingReferenceAnalysis(target: ScanBackTarget,
                                                 alignmentMode: ScanBackAlignmentMode,
                                                 quad: ScanBackQuad?,
                                                 codeComparisons: [ScanBackCodeComparison],
                                                 decoderEngine: String?,
                                                 reason: String,
                                                 matchScore: Double = 0,
                                                 fiducialsDetected: Int? = nil,
                                                 fiducialsExpected: Int? = nil) -> ScanBackAnalysis {
        let edgeClipping = ScanBackMeasuredEdgeClipping.unavailable("Reference not aligned.")
        let measured = ScanBackMeasuredMetrics(
            alignmentMode: alignmentMode,
            alignmentConfidence: .unavailable,
            referenceFound: false,
            referenceMatchScore: matchScore,
            fiducialsDetected: fiducialsDetected,
            fiducialsExpected: fiducialsExpected,
            residualShiftDotsX: 0,
            residualShiftDotsY: 0,
            detectedQuad: quad,
            edgeClipping: edgeClipping,
            contrast: nil,
            codeComparisons: codeComparisons,
            overallConfidence: .unavailable
        )
        var suggestions: [ScanBackSuggestion] = [
            ScanBackSuggestion(
                id: "manual-corners",
                category: .alignment,
                title: "Set the four corners manually",
                detail: "Switch to Manual Corners and drag TL, TR, BR, and BL onto the four corners of the printed strip, or retake the photo on a contrasting flat background."
            ),
        ]
        if target.kind != .guidedReferenceStrip {
            suggestions.append(ScanBackSuggestion(
                id: "use-guided-strip",
                category: .photoCapture,
                title: "Use the Guided Reference Strip for edge calibration",
                detail: "Stage and print the 55 mm Guided Reference Strip for unambiguous fiducials, edge staircases, and contrast patches."
            ))
        }
        var limits = [
            reason,
            "No clipping or contrast numbers were estimated because the reference target could not be locked.",
            "Scan Back never changes printer density, stock presets, or hardware settings automatically.",
        ]
        if let decoderEngine {
            limits.append("Barcode verification used \(decoderEngine) on the imported photo.")
        }
        return ScanBackAnalysis(
            targetKind: target.kind,
            targetName: target.name,
            targetLengthMM: target.lengthMM,
            profile: target.profile,
            measured: measured,
            suggestions: suggestions,
            limits: limits,
            summary: "Reference not found: \(reason)"
        )
    }

    // MARK: Optical Helpers

    /// Detects the four isolated interior fiducial centres in pixel coordinates of `rectified`.
    private static func detectGuidedFiducialCenters(in rectified: ScanBackGrayscale,
                                                    scaleX: Double,
                                                    scaleY: Double) -> [(srcX: Double, srcY: Double, dstX: Double, dstY: Double)]? {
        let searchBoxes: [(fiducial: ScanBackReference.GuidedStrip.Fiducial, box: DotRect)] = [
            (ScanBackReference.GuidedStrip.fiducials[0], DotRect(x: 9, y: 8, w: 28, h: 26)),
            (ScanBackReference.GuidedStrip.fiducials[1], DotRect(x: 395, y: 8, w: 34, h: 26)),
            (ScanBackReference.GuidedStrip.fiducials[2], DotRect(x: 395, y: 62, w: 34, h: 26)),
            (ScanBackReference.GuidedStrip.fiducials[3], DotRect(x: 9, y: 62, w: 28, h: 26)),
        ]

        var correspondences: [(srcX: Double, srcY: Double, dstX: Double, dstY: Double)] = []
        for entry in searchBoxes {
            let px0 = max(0, Int((Double(entry.box.x) * scaleX).rounded(.down)))
            let py0 = max(0, Int((Double(entry.box.y) * scaleY).rounded(.down)))
            let px1 = min(rectified.width, Int((Double(entry.box.right) * scaleX).rounded(.up)))
            let py1 = min(rectified.height, Int((Double(entry.box.bottom) * scaleY).rounded(.up)))
            guard px1 > px0 + 4, py1 > py0 + 4 else { return nil }

            var minL = 1.0
            var maxL = 0.0
            for py in py0..<py1 {
                for px in px0..<px1 {
                    let l = rectified.luma(x: px, y: py)
                    if l < minL { minL = l }
                    if l > maxL { maxL = l }
                }
            }
            let localDelta = maxL - minL
            guard localDelta >= 0.14 else { return nil }
            let threshold = minL + localDelta * 0.45

            var sumW = 0.0
            var sumX = 0.0
            var sumY = 0.0
            var count = 0
            for py in py0..<py1 {
                for px in px0..<px1 {
                    let l = rectified.luma(x: px, y: py)
                    if l < threshold {
                        let w = max(0.01, maxL - l)
                        sumW += w
                        sumX += (Double(px) + 0.5) * w
                        sumY += (Double(py) + 0.5) * w
                        count += 1
                    }
                }
            }
            let expectedArea = Double(entry.fiducial.rect.w * entry.fiducial.rect.h) * scaleX * scaleY
            guard count >= Int(expectedArea * 0.30), count <= Int(expectedArea * 3.0), sumW > 0 else { return nil }

            let measuredX = sumX / sumW
            let measuredY = sumY / sumW
            correspondences.append((entry.fiducial.centerX, entry.fiducial.centerY, measuredX, measuredY))
        }
        return correspondences
    }

    private static func applyHomography(_ h: [Double], x: Double, y: Double) -> ScanBackPoint? {
        let denom = h[6] * x + h[7] * y + 1.0
        guard abs(denom) > 1e-8 else { return nil }
        let px = (h[0] * x + h[1] * y + h[2]) / denom
        let py = (h[3] * x + h[4] * y + h[5]) / denom
        guard px.isFinite, py.isFinite else { return nil }
        return ScanBackPoint(x: px, y: py)
    }

    /// Detects the four isolated interior fiducials of the Guided Reference Strip and resamples
    /// `rectified` via an exact planar homography so every dot coordinate aligns to sub-dot precision.
    private static func lockGuidedStripToFiducials(rectified: ScanBackGrayscale,
                                                   scaleX: Double,
                                                   scaleY: Double) -> ScanBackGrayscale? {
        guard let correspondences = detectGuidedFiducialCenters(in: rectified, scaleX: scaleX, scaleY: scaleY),
              let h = solveHomography(correspondences) else { return nil }

        let outW = rectified.width
        let outH = rectified.height
        let outScaleX = Double(outW) / Double(ScanBackReference.GuidedStrip.widthDots)
        let outScaleY = Double(outH) / Double(ScanBackReference.GuidedStrip.heightDots)

        // Estimate paper luminance from the clean paper swatch mapped through H for out-of-bounds clamping.
        var outPixels = [UInt8](repeating: 245, count: outW * outH)
        for oy in 0..<outH {
            let dotY = (Double(oy) + 0.5) / outScaleY
            let rowBase = oy * outW
            for ox in 0..<outW {
                let dotX = (Double(ox) + 0.5) / outScaleX
                let denom = h[6] * dotX + h[7] * dotY + 1.0
                guard abs(denom) > 1e-8 else { continue }
                let rawU = (h[0] * dotX + h[1] * dotY + h[2]) / denom - 0.5
                let rawV = (h[3] * dotX + h[4] * dotY + h[5]) / denom - 0.5
                guard rawU >= -1.5, rawV >= -1.5,
                      rawU <= Double(rectified.width) + 0.5,
                      rawV <= Double(rectified.height) + 0.5 else {
                    continue
                }
                let u = min(Double(rectified.width - 1), max(0.0, rawU))
                let v = min(Double(rectified.height - 1), max(0.0, rawV))
                let x0 = Int(u.rounded(.down))
                let y0 = Int(v.rounded(.down))
                let x1 = min(rectified.width - 1, x0 + 1)
                let y1 = min(rectified.height - 1, y0 + 1)
                let fx = u - Double(x0)
                let fy = v - Double(y0)
                let p00 = Double(rectified.pixels[y0 * rectified.width + x0])
                let p10 = Double(rectified.pixels[y0 * rectified.width + x1])
                let p01 = Double(rectified.pixels[y1 * rectified.width + x0])
                let p11 = Double(rectified.pixels[y1 * rectified.width + x1])
                let top = p00 + (p10 - p00) * fx
                let bottom = p01 + (p11 - p01) * fx
                let val = top + (bottom - top) * fy
                outPixels[rowBase + ox] = UInt8(min(255, max(0, Int(val.rounded()))))
            }
        }
        return ScanBackGrayscale(width: outW, height: outH, pixels: outPixels)
    }

    /// Solves the 8-parameter planar homography `H` (`h[8] = 1`) from four point correspondences
    /// using Gaussian elimination with partial pivoting.
    private static func solveHomography(_ pts: [(srcX: Double, srcY: Double, dstX: Double, dstY: Double)]) -> [Double]? {
        guard pts.count == 4 else { return nil }
        var a = Array(repeating: Array(repeating: 0.0, count: 9), count: 8)
        for i in 0..<4 {
            let x = pts[i].srcX, y = pts[i].srcY
            let u = pts[i].dstX, v = pts[i].dstY
            let r0 = i * 2
            a[r0] = [x, y, 1, 0, 0, 0, -u * x, -u * y, u]
            a[r0 + 1] = [0, 0, 0, x, y, 1, -v * x, -v * y, v]
        }
        for col in 0..<8 {
            var pivot = col
            var maxVal = abs(a[col][col])
            for row in (col + 1)..<8 {
                let v = abs(a[row][col])
                if v > maxVal { maxVal = v; pivot = row }
            }
            guard maxVal > 1e-10 else { return nil }
            if pivot != col { a.swapAt(col, pivot) }
            let div = a[col][col]
            for j in col..<9 { a[col][j] /= div }
            for row in 0..<8 where row != col {
                let factor = a[row][col]
                guard abs(factor) > 1e-14 else { continue }
                for j in col..<9 { a[row][j] -= factor * a[col][j] }
            }
        }
        let result = (0..<8).map { a[$0][8] }
        return result.allSatisfy(\.isFinite) ? result : nil
    }

    private static func refineAlignment(rectified: ScanBackGrayscale,
                                        reference: Bitmap,
                                        scaleX: Double,
                                        scaleY: Double,
                                        searchRadiusDots: Int = 2) -> (dx: Double, dy: Double, score: Double) {
        // Precompute interior sample coordinates (skip outermost 8 dots where edge clipping may happen).
        let minX = min(8, reference.width / 8)
        let maxX = max(minX + 1, reference.width - minX)
        let minY = min(8, reference.height / 8)
        let maxY = max(minY + 1, reference.height - minY)
        let stepX = max(1, (maxX - minX) / 110)
        let stepY = max(1, (maxY - minY) / 36)

        var inkCoords: [(Int, Int)] = []
        var paperCoords: [(Int, Int)] = []
        for y in stride(from: minY, to: maxY, by: stepY) {
            for x in stride(from: minX, to: maxX, by: stepX) {
                if reference[x, y] {
                    inkCoords.append((x, y))
                } else {
                    paperCoords.append((x, y))
                }
            }
        }
        guard !inkCoords.isEmpty, !paperCoords.isEmpty else { return (0, 0, 0) }

        func scoreFor(dx: Double, dy: Double) -> Double {
            var sumInk = 0.0, sumPaper = 0.0
            for (x, y) in inkCoords {
                let px = Int(((Double(x) + 0.5 + dx) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + dy) * scaleY).rounded(.down))
                sumInk += rectified.luma(x: px, y: py)
            }
            for (x, y) in paperCoords {
                let px = Int(((Double(x) + 0.5 + dx) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + dy) * scaleY).rounded(.down))
                sumPaper += rectified.luma(x: px, y: py)
            }
            let meanInk = sumInk / Double(inkCoords.count)
            let meanPaper = sumPaper / Double(paperCoords.count)
            let delta = meanPaper - meanInk
            guard delta > 0.03 else { return 0 }
            let threshold = 0.5 * (meanInk + meanPaper)

            var inkCorrect = 0
            for (x, y) in inkCoords {
                let px = Int(((Double(x) + 0.5 + dx) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + dy) * scaleY).rounded(.down))
                if rectified.luma(x: px, y: py) < threshold { inkCorrect += 1 }
            }
            var paperCorrect = 0
            for (x, y) in paperCoords {
                let px = Int(((Double(x) + 0.5 + dx) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + dy) * scaleY).rounded(.down))
                if rectified.luma(x: px, y: py) >= threshold { paperCorrect += 1 }
            }
            let balAcc = 0.5 * (Double(inkCorrect) / Double(inkCoords.count) + Double(paperCorrect) / Double(paperCoords.count))
            // Balanced accuracy mapped from [0.5, 1.0] -> [0.0, 1.0], weighted softly by contrast presence.
            let normAcc = max(0.0, (balAcc - 0.5) * 2.0)
            let contrastWeight = min(1.0, delta / 0.25)
            return normAcc * (0.35 + 0.65 * contrastWeight)
        }

        var bestDX = 0.0
        var bestDY = 0.0
        var bestScore = scoreFor(dx: 0, dy: 0)

        for dy in -searchRadiusDots...searchRadiusDots {
            for dx in -searchRadiusDots...searchRadiusDots where !(dx == 0 && dy == 0) {
                let s = scoreFor(dx: Double(dx), dy: Double(dy))
                // Require a meaningful margin over (0, 0) to avoid chasing noise.
                if s > bestScore + 0.015 {
                    bestScore = s
                    bestDX = Double(dx)
                    bestDY = Double(dy)
                }
            }
        }
        return (bestDX, bestDY, bestScore)
    }

    private static func meanLuma(in rect: DotRect,
                                 rectified: ScanBackGrayscale,
                                 scaleX: Double,
                                 scaleY: Double,
                                 shiftX: Double,
                                 shiftY: Double) -> Double {
        let px0 = max(0, Int(((Double(rect.x) + shiftX) * scaleX).rounded(.down)))
        let py0 = max(0, Int(((Double(rect.y) + shiftY) * scaleY).rounded(.down)))
        let px1 = min(rectified.width, max(px0 + 1, Int(((Double(rect.right) + shiftX) * scaleX).rounded(.up))))
        let py1 = min(rectified.height, max(py0 + 1, Int(((Double(rect.bottom) + shiftY) * scaleY).rounded(.up))))
        var sum = 0.0
        var count = 0
        for py in py0..<py1 {
            for px in px0..<px1 {
                sum += rectified.luma(x: px, y: py)
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 1.0
    }

    private static func ringPaperLuma(outer: DotRect,
                                      exclude: DotRect,
                                      rectified: ScanBackGrayscale,
                                      scaleX: Double,
                                      scaleY: Double,
                                      shiftX: Double,
                                      shiftY: Double) -> Double {
        let pad = DotRect(x: exclude.x - 1, y: exclude.y - 1, w: exclude.w + 2, h: exclude.h + 2)
        var sum = 0.0
        var count = 0
        for y in outer.y..<outer.bottom {
            for x in outer.x..<outer.right {
                if x >= pad.x && x < pad.right && y >= pad.y && y < pad.bottom { continue }
                let px = Int(((Double(x) + 0.5 + shiftX) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                sum += rectified.luma(x: px, y: py)
                count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 1.0
    }

    private static func measureVerticalBarModulation(in rect: DotRect,
                                                     periodDots: Int,
                                                     baselineDelta: Double,
                                                     rectified: ScanBackGrayscale,
                                                     scaleX: Double,
                                                     scaleY: Double,
                                                     shiftX: Double,
                                                     shiftY: Double) -> Double {
        guard baselineDelta > 0.05 else { return 0 }
        let half = max(1, periodDots / 2)
        let y0 = rect.y + 3
        let y1 = max(y0 + 1, rect.bottom - 3)
        var darkSum = 0.0, darkN = 0
        var lightSum = 0.0, lightN = 0
        for x in (rect.x + 1)..<(rect.right - 1) {
            let phase = ((x - rect.x) / half) % 2
            var colSum = 0.0
            for y in y0..<y1 {
                let px = Int(((Double(x) + 0.5 + shiftX) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                colSum += rectified.luma(x: px, y: py)
            }
            let colMean = colSum / Double(y1 - y0)
            if phase == 0 {
                darkSum += colMean; darkN += 1
            } else {
                lightSum += colMean; lightN += 1
            }
        }
        guard darkN > 0, lightN > 0 else { return 0 }
        let modulation = (lightSum / Double(lightN)) - (darkSum / Double(darkN))
        return min(1.0, max(0.0, modulation / baselineDelta))
    }

    /// Measures transition steepness across known ink/paper boundaries of `reference`.
    private static func measureEdgeSharpness(rectified: ScanBackGrayscale,
                                             reference: Bitmap,
                                             scaleX: Double,
                                             scaleY: Double,
                                             shiftX: Double,
                                             shiftY: Double,
                                             baselineDelta: Double) -> Double {
        guard baselineDelta > 0.05 else { return 0 }
        let minX = min(10, reference.width / 8)
        let maxX = max(minX + 2, reference.width - minX)
        let minY = min(10, reference.height / 8)
        let maxY = max(minY + 2, reference.height - minY)

        var gradSum = 0.0
        var gradCount = 0
        for y in stride(from: minY, to: maxY, by: 2) {
            for x in stride(from: minX, to: maxX - 1, by: 2) {
                if reference[x, y] != reference[x + 1, y] {
                    // Boundary lies near `(x + 1 + shiftX) * scaleX`.
                    let edgePX = Int(((Double(x + 1) + shiftX) * scaleX).rounded())
                    let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                    // Compare 1 pixel on each side of the boundary (at 4x oversampling, crisp edges drop in 1-2 px;
                    // Gaussian blur sigma >= 2.5 spreads the transition across 6+ px).
                    let leftLuma = rectified.luma(x: edgePX - 1, y: py)
                    let rightLuma = rectified.luma(x: edgePX + 1, y: py)
                    gradSum += abs(rightLuma - leftLuma) / baselineDelta
                    gradCount += 1
                }
            }
        }
        guard gradCount > 0 else { return 0 }
        return min(1.0, max(0.0, gradSum / Double(gradCount)))
    }

    private static func measureStaircase(sideName: String,
                                         steps: [DotRect],
                                         isHorizontalEdge: Bool,
                                         paperLuma: Double,
                                         inkLuma: Double,
                                         rectified: ScanBackGrayscale,
                                         scaleX: Double,
                                         scaleY: Double,
                                         shiftX: Double,
                                         shiftY: Double,
                                         confidence: ScanBackConfidence) -> ScanBackEdgeSideResult {
        let delta = paperLuma - inkLuma
        guard delta >= 0.10 else {
            return ScanBackEdgeSideResult(missingDots: nil, confidence: .unavailable, note: "Contrast too low to read \(sideName.lowercased()) staircase.")
        }

        // Compare each 1-dot step bar against BOTH the clean paper swatch AND the blank paper
        // immediately flanking it on the same row/column. Sampling the interior core of the 1-dot
        // cell avoids bilinear desk-edge bleed at rows 0/95 and cols 0/439, while same-edge flanking
        // contrast prevents any dark desk border from being mistaken for printed ink.
        func sampleCore(_ rect: DotRect) -> Double {
            let insetX = isHorizontalEdge ? 0.5 : 0.2
            let insetY = isHorizontalEdge ? 0.2 : 0.5
            let x0 = Double(rect.x) + insetX + shiftX
            let x1 = Double(rect.right) - insetX + shiftX
            let y0 = Double(rect.y) + insetY + shiftY
            let y1 = Double(rect.bottom) - insetY + shiftY
            let px0 = max(0, min(rectified.width - 1, Int((x0 * scaleX).rounded(.down))))
            let px1 = max(px0 + 1, min(rectified.width, Int((x1 * scaleX).rounded(.up))))
            let py0 = max(0, min(rectified.height - 1, Int((y0 * scaleY).rounded(.down))))
            let py1 = max(py0 + 1, min(rectified.height, Int((y1 * scaleY).rounded(.up))))
            var sum = 0.0
            var count = 0
            for py in py0..<py1 {
                for px in px0..<px1 {
                    sum += rectified.luma(x: px, y: py)
                    count += 1
                }
            }
            return count > 0 ? sum / Double(count) : 1.0
        }

        var present: [Bool] = []
        for rect in steps {
            let stepLuma = sampleCore(rect)
            let flankA: DotRect
            let flankB: DotRect
            if isHorizontalEdge {
                flankA = DotRect(x: rect.x - 3, y: rect.y, w: 2, h: rect.h)
                flankB = DotRect(x: rect.right + 1, y: rect.y, w: 2, h: rect.h)
            } else {
                flankA = DotRect(x: rect.x, y: rect.y - 2, w: rect.w, h: 2)
                flankB = DotRect(x: rect.x, y: rect.bottom, w: rect.w, h: 2)
            }
            let localBg = 0.5 * (sampleCore(flankA) + sampleCore(flankB))
            let globalDrop = (paperLuma - stepLuma) / delta
            let localDrop = (localBg - stepLuma) / delta
            present.append(globalDrop >= 0.30 && localDrop >= 0.25)
        }

        if let firstPresent = present.firstIndex(of: true) {
            let note: String
            if firstPresent == 0 {
                note = "\(sideName): 0 dots missing (edge step 0 visible)."
            } else {
                note = "\(sideName): \(firstPresent) \(firstPresent == 1 ? "dot" : "dots") missing (first visible step at dot \(firstPresent))."
            }
            return ScanBackEdgeSideResult(missingDots: firstPresent, confidence: confidence, note: note)
        } else {
            return ScanBackEdgeSideResult(
                missingDots: steps.count,
                confidence: min(confidence, .medium),
                note: "\(sideName): all \(steps.count) outer staircase steps missing (≥ \(steps.count) dots clipped)."
            )
        }
    }

    private static func sampleInteriorInkAndPaper(rectified: ScanBackGrayscale,
                                                  reference: Bitmap,
                                                  scaleX: Double,
                                                  scaleY: Double,
                                                  shiftX: Double,
                                                  shiftY: Double) -> (paper: Double, ink: Double, inkSamples: Int) {
        var inkSum = 0.0, inkN = 0
        var paperSum = 0.0, paperN = 0
        let minX = min(4, reference.width / 8)
        let maxX = max(minX + 1, reference.width - minX)
        let minY = min(4, reference.height / 8)
        let maxY = max(minY + 1, reference.height - minY)

        for y in minY..<maxY {
            for x in minX..<maxX {
                let isInk = reference[x, y]
                // Require 4-neighbours to agree so we sample pure interior ink/paper away from blur transitions.
                let sameNeighbors = reference[x - 1, y] == isInk && reference[x + 1, y] == isInk
                    && reference[x, y - 1] == isInk && reference[x, y + 1] == isInk
                guard sameNeighbors else { continue }
                let px = Int(((Double(x) + 0.5 + shiftX) * scaleX).rounded(.down))
                let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                let l = rectified.luma(x: px, y: py)
                if isInk {
                    inkSum += l; inkN += 1
                } else {
                    paperSum += l; paperN += 1
                }
            }
        }
        // Fallback without erosion for thin-stroke designs.
        if inkN < 16 {
            inkSum = 0; inkN = 0
            for y in minY..<maxY {
                for x in minX..<maxX where reference[x, y] {
                    let px = Int(((Double(x) + 0.5 + shiftX) * scaleX).rounded(.down))
                    let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                    inkSum += rectified.luma(x: px, y: py); inkN += 1
                }
            }
        }
        let paper = paperN > 0 ? paperSum / Double(paperN) : 0.9
        let ink = inkN > 0 ? inkSum / Double(inkN) : paper
        return (paper, ink, inkN)
    }

    private static func measureDesignEdgeClipping(reference: Bitmap,
                                                  rectified: ScanBackGrayscale,
                                                  scaleX: Double,
                                                  scaleY: Double,
                                                  shiftX: Double,
                                                  shiftY: Double,
                                                  paperLuma: Double,
                                                  inkLuma: Double,
                                                  confidence: ScanBackConfidence) -> ScanBackMeasuredEdgeClipping {
        let delta = paperLuma - inkLuma
        guard delta >= 0.10 else {
            return .unavailable("Contrast too low to inspect edge dots.")
        }

        func probeBand(sideName: String, maxDepth: Int, inkDotsAt: (Int) -> [(Int, Int)]) -> ScanBackEdgeSideResult {
            var checkedAny = false
            var missingLeading = 0
            for depth in 0..<maxDepth {
                let coords = inkDotsAt(depth)
                guard !coords.isEmpty else { continue }
                checkedAny = true
                var sum = 0.0
                for (x, y) in coords {
                    let px = Int(((Double(x) + 0.5 + shiftX) * scaleX).rounded(.down))
                    let py = Int(((Double(y) + 0.5 + shiftY) * scaleY).rounded(.down))
                    sum += rectified.luma(x: px, y: py)
                }
                let mean = sum / Double(coords.count)
                let drop = (paperLuma - mean) / delta
                if drop >= 0.28 {
                    let note = missingLeading == 0
                        ? "\(sideName): outer inked dots at depth \(depth) visible."
                        : "\(sideName): \(missingLeading) inked outer \(missingLeading == 1 ? "line" : "lines") missing before depth \(depth)."
                    return ScanBackEdgeSideResult(missingDots: missingLeading, confidence: confidence, note: note)
                } else {
                    missingLeading = depth + 1
                }
            }
            if !checkedAny {
                return ScanBackEdgeSideResult(
                    missingDots: nil,
                    confidence: .unavailable,
                    note: "\(sideName): no reference ink in the outer \(maxDepth) dots (use the Guided Reference Strip to measure this edge)."
                )
            }
            return ScanBackEdgeSideResult(
                missingDots: missingLeading,
                confidence: min(confidence, .low),
                note: "\(sideName): inked outer dots within \(maxDepth) dots did not appear clearly."
            )
        }

        let w = reference.width, h = reference.height
        let top = probeBand(sideName: "Top", maxDepth: min(8, h / 4)) { d in
            (0..<w).compactMap { reference[$0, d] ? ($0, d) : nil }
        }
        let bottom = probeBand(sideName: "Bottom", maxDepth: min(8, h / 4)) { d in
            let y = h - 1 - d
            return (0..<w).compactMap { reference[$0, y] ? ($0, y) : nil }
        }
        let left = probeBand(sideName: "Leading (left)", maxDepth: min(8, w / 4)) { d in
            (0..<h).compactMap { reference[d, $0] ? (d, $0) : nil }
        }
        let right = probeBand(sideName: "Trailing (right)", maxDepth: min(8, w / 4)) { d in
            let x = w - 1 - d
            return (0..<h).compactMap { reference[x, $0] ? (x, $0) : nil }
        }
        return ScanBackMeasuredEdgeClipping(top: top, bottom: bottom, left: left, right: right)
    }

    private static func classifyContrast(delta: Double, blurDetected: Bool) -> ScanBackMeasuredContrast.Classification {
        if delta < 0.14 { return .unreadable }
        if blurDetected { return .blurry }
        if delta >= 0.48 { return .strong }
        if delta >= 0.28 { return .moderate }
        return .faint
    }

    private static func compareCodes(expected: [ScanBackTarget.ExpectedCode],
                                     decoded: [ScanPreflight.DecodedCode]) -> [ScanBackCodeComparison] {
        var usedDecoded: Set<Int> = []
        var comparisons: [ScanBackCodeComparison] = []

        // Pass 1: exact kind + payload match.
        var matchedByExpectedIndex: [Int: Int] = [:]
        for (ei, exp) in expected.enumerated() {
            if let di = decoded.indices.first(where: { !usedDecoded.contains($0) && decoded[$0].kind == exp.kind && decoded[$0].payload == exp.payload }) {
                matchedByExpectedIndex[ei] = di
                usedDecoded.insert(di)
            }
        }

        // Pass 2: remaining expected codes try closest/same-kind unmatched decoded code (flags payload mismatch!).
        for (ei, exp) in expected.enumerated() {
            if let di = matchedByExpectedIndex[ei] {
                let dec = decoded[di]
                comparisons.append(ScanBackCodeComparison(
                    id: exp.id,
                    kind: exp.kind,
                    expectedPayload: exp.payload,
                    decodedPayload: dec.payload,
                    outcome: .matched,
                    detail: "Decoded \(exp.kind.displayName) matches expected payload."
                ))
            } else if let di = decoded.indices.first(where: { !usedDecoded.contains($0) && decoded[$0].kind == exp.kind }) {
                usedDecoded.insert(di)
                let dec = decoded[di]
                comparisons.append(ScanBackCodeComparison(
                    id: exp.id,
                    kind: exp.kind,
                    expectedPayload: exp.payload,
                    decodedPayload: dec.payload,
                    outcome: .payloadMismatch,
                    detail: "Decoded \(exp.kind.displayName) payload \"\(dec.payload)\" does not match expected \"\(exp.payload)\"."
                ))
            } else {
                comparisons.append(ScanBackCodeComparison(
                    id: exp.id,
                    kind: exp.kind,
                    expectedPayload: exp.payload,
                    decodedPayload: nil,
                    outcome: .notDecoded,
                    detail: "Expected \(exp.kind.displayName) payload \"\(exp.payload)\" was not decoded from the photo."
                ))
            }
        }

        // Pass 3: any extra unexpected codes decoded in the photo.
        for (di, dec) in decoded.enumerated() where !usedDecoded.contains(di) {
            comparisons.append(ScanBackCodeComparison(
                id: "extra-\(di)-\(dec.kind.rawValue)",
                kind: dec.kind,
                expectedPayload: nil,
                decodedPayload: dec.payload,
                outcome: .unexpectedExtra,
                detail: "Decoded additional \(dec.kind.displayName) payload \"\(dec.payload)\" not present in the selected reference target."
            ))
        }

        return comparisons
    }

    // MARK: Advisory Suggestions (Never Applied to Hardware)

    private static func buildSuggestions(measured: ScanBackMeasuredMetrics, target: ScanBackTarget) -> [ScanBackSuggestion] {
        var list: [ScanBackSuggestion] = []

        if let contrast = measured.contrast {
            switch contrast.classification {
            case .blurry:
                list.append(ScanBackSuggestion(
                    id: "retake-sharp",
                    category: .photoCapture,
                    title: "Retake a sharper, flatter photo before adjusting density",
                    detail: "Measured sharpness is low (\(formatPercent(contrast.sharpnessScore))). Focus blur lowers optical contrast; do not adjust burn density from a blurry photo."
                ))
            case .faint, .unreadable:
                list.append(ScanBackSuggestion(
                    id: "density-increase-trial",
                    category: .density,
                    title: "Suggested trial: test +1 density step manually",
                    detail: "Measured contrast delta is \(formatPercent(contrast.contrastDelta)) under this photo's lighting. If the physical label also looks faint to the eye, try increasing density by 1 step in Print Settings and re-checking. Nothing was written to the printer."
                ))
            case .moderate:
                list.append(ScanBackSuggestion(
                    id: "density-keep-or-check",
                    category: .density,
                    title: "Suggested check: verify contrast under even lighting",
                    detail: "Measured contrast delta is \(formatPercent(contrast.contrastDelta)). Glare on glossy or clear tape can reduce photo contrast; inspect the physical strip before changing density. Nothing was written to the printer."
                ))
            case .strong:
                if let mtf1 = contrast.linePair1DotModulation, mtf1 < 0.25, let mtf2 = contrast.linePair2DotModulation, mtf2 >= 0.55 {
                    list.append(ScanBackSuggestion(
                        id: "density-bloom-check",
                        category: .density,
                        title: "Suggested check: 1-dot bars show spread",
                        detail: "Solid contrast is strong (\(formatPercent(contrast.contrastDelta))), while 1-dot bars show lower modulation (\(formatPercent(mtf1))). If fine QR modules look heavy on the physical strip, test −1 density step manually. Nothing was written to the printer."
                    ))
                }
            }
        }

        if let loss = measured.edgeClipping.measuredEdgeLoss {
            let profileLoss = target.profile.edgeLoss
            if loss != profileLoss {
                list.append(ScanBackSuggestion(
                    id: "edge-loss-differs",
                    category: .edgeMargin,
                    title: "Measured edge clipping differs from \(target.profile.rawValue) baseline",
                    detail: "Measured missing dots: top \(loss.top), bottom \(loss.bottom), left \(loss.left), right \(loss.right) (profile baseline: top \(profileLoss.top), bottom \(profileLoss.bottom), left \(profileLoss.left), right \(profileLoss.right)). Keep important artwork clear of clipped rows/columns and attach the portable report if comparing units."
                ))
            }
        }

        if measured.codeComparisons.contains(where: { $0.outcome == .payloadMismatch }) {
            list.append(ScanBackSuggestion(
                id: "qr-mismatch",
                category: .barcode,
                title: "Confirm the photo matches the selected target",
                detail: "A decoded barcode/QR payload did not match the selected reference design. Check that you selected the matching exported reference or printed the latest revision."
            ))
        } else if measured.codeComparisons.contains(where: { $0.outcome == .notDecoded }) {
            list.append(ScanBackSuggestion(
                id: "qr-undecoded",
                category: .barcode,
                title: "Barcode/QR did not decode in the photo",
                detail: "Retry with a flat, well-lit close-up without specular glare, or check whether the printed code has 2-dot or larger modules and clear quiet zones."
            ))
        }

        if measured.alignmentConfidence == .low {
            list.append(ScanBackSuggestion(
                id: "refine-manual-corners",
                category: .alignment,
                title: "Refine the four reference corners manually",
                detail: "Alignment confidence is low. Drag the TL/TR/BR/BL handles tightly onto the printed strip corners to improve dot registration."
            ))
        }

        return list
    }

    private static func buildLimits(measured: ScanBackMeasuredMetrics, target: ScanBackTarget, decoderEngine: String?) -> [String] {
        var limits: [String] = [
            "Measured contrast and sharpness depend on camera focus, ambient lighting, white balance, and glare on glossy or clear tape; they are optical photo measurements, not a calibrated densitometer.",
            "Suggested density or margin notes are advisory only — Scan Back never writes an uncalibrated density or alignment change to printer hardware or stock presets.",
        ]
        if target.kind == .guidedReferenceStrip {
            limits.append("Edge staircase measurements are accurate only to the quality of perspective corner placement (typically ±1 dot on a sharp, flat photo). Confirm physical 20 mm scale with a real ruler.")
        } else {
            limits.append("General label designs only measure edge clipping where reference ink sits in the outer 8 dots. Use the Guided Reference Strip to measure all four edges and 1-dot/2-dot line resolution.")
        }
        if let decoderEngine {
            limits.append("Barcode verification uses \(decoderEngine) on the imported photo (QR and Code 128 only).")
        } else {
            limits.append("On-device barcode decoding (Apple Vision) was not run in this environment.")
        }
        if measured.contrast?.blurDetected == true {
            limits.append("Soft focus or motion blur was detected in the photo; edge-clipping and fine-line readings have reduced confidence.")
        }
        return limits
    }

    private static func buildSummary(measured: ScanBackMeasuredMetrics, target: ScanBackTarget) -> String {
        var parts: [String] = []
        if measured.codeComparisons.contains(where: { $0.outcome == .payloadMismatch }) {
            parts.append("QR/barcode payload mismatch")
        } else if measured.codeComparisons.contains(where: { $0.outcome == .notDecoded }) {
            parts.append("Expected code not decoded")
        } else if !measured.codeComparisons.isEmpty {
            let matched = measured.codeComparisons.filter { $0.outcome == .matched }.count
            parts.append("\(matched) \(matched == 1 ? "code" : "codes") verified")
        }
        if let loss = measured.edgeClipping.measuredEdgeLoss {
            parts.append("clipping T\(loss.top)/B\(loss.bottom)/L\(loss.left)/R\(loss.right) dots")
        }
        if let contrast = measured.contrast {
            parts.append("contrast \(formatPercent(contrast.contrastDelta)) (\(contrast.classification.rawValue))")
        }
        parts.append("confidence: \(measured.overallConfidence.title.lowercased())")
        return parts.joined(separator: " · ")
    }
}

// MARK: - Portable Per-Unit Test Report (No Private IDs)

/// Sanitised, shareable per-unit test report. Excludes Bluetooth peripheral UUIDs,
/// roll chip UUIDs, local file paths, usernames, hostnames, and non-synthetic label payloads.
public struct ScanBackUnitReport: Codable, Equatable, Sendable {
    public static let schemaVersion = "supvan-scanback-report/v1"

    public struct PrinterSummary: Codable, Equatable, Sendable {
        public let model: String
        public let firmware: String
        public let reportedDPI: String
        public let profile: String
        public let tapeSummary: String
        public let operatorNotedDensity: Int?
        public let simulatedPrinter: Bool

        public init(model: String?,
                    firmware: Int?,
                    reportedDotsPerMM: Double?,
                    profile: ProtocolProfile,
                    tapeKind: TapeKind?,
                    tapeWidthMM: Int?,
                    tapeLengthMM: Int?,
                    operatorNotedDensity: Int? = nil,
                    simulatedPrinter: Bool = false) {
            self.model = ScanBackUnitReport.scrubPrivateIdentifiers(model ?? "Not connected")
            self.firmware = firmware.map(String.init) ?? "Unknown"
            self.reportedDPI = reportedDotsPerMM.map { "\(formatFixed($0, decimals: 2)) dots/mm" } ?? "Unknown"
            self.profile = profile.rawValue
            if let tapeKind {
                if let w = tapeWidthMM {
                    if tapeKind == .dieCut, let l = tapeLengthMM, l > 0 {
                        self.tapeSummary = "\(w) × \(l) mm die-cut"
                    } else {
                        self.tapeSummary = "\(w) mm \(tapeKind == .dieCut ? "die-cut" : "continuous")"
                    }
                } else {
                    self.tapeSummary = tapeKind == .dieCut ? "Die-cut" : "Continuous"
                }
            } else {
                self.tapeSummary = "Unknown"
            }
            self.operatorNotedDensity = operatorNotedDensity.map { min(max($0, 1), 19) }
            self.simulatedPrinter = simulatedPrinter
        }
    }

    public struct RedactedCodeResult: Codable, Equatable, Sendable {
        public let kind: ScanPreflight.CodeKind
        public let outcome: ScanBackCodeComparison.Outcome
        public let payloadNote: String
    }

    public let schema: String
    public let generatedDateISO: String
    public let printer: PrinterSummary
    public let targetKind: ScanBackTarget.Kind
    public let targetLengthMM: Int
    public let measuredAlignmentMode: ScanBackAlignmentMode
    public let measuredAlignmentConfidence: ScanBackConfidence
    public let measuredOverallConfidence: ScanBackConfidence
    public let measuredReferenceFound: Bool
    public let measuredReferenceMatchScore: Double
    public let measuredEdgeClipping: ScanBackMeasuredEdgeClipping
    public let measuredContrast: ScanBackMeasuredContrast?
    public let measuredCodes: [RedactedCodeResult]
    public let suggestions: [ScanBackSuggestion]
    public let hardwareSettingsModified: Bool
    public let limits: [String]

    public init(analysis: ScanBackAnalysis,
                printer: PrinterSummary,
                generatedDateISO: String) {
        self.schema = Self.schemaVersion
        self.generatedDateISO = generatedDateISO
        self.printer = printer
        self.targetKind = analysis.targetKind
        self.targetLengthMM = analysis.targetLengthMM
        self.measuredAlignmentMode = analysis.measured.alignmentMode
        self.measuredAlignmentConfidence = analysis.measured.alignmentConfidence
        self.measuredOverallConfidence = analysis.measured.overallConfidence
        self.measuredReferenceFound = analysis.measured.referenceFound
        self.measuredReferenceMatchScore = analysis.measured.referenceMatchScore
        self.measuredEdgeClipping = analysis.measured.edgeClipping
        self.measuredContrast = analysis.measured.contrast
        self.measuredCodes = analysis.measured.codeComparisons.map { comp in
            let isSynthetic = analysis.targetKind == .guidedReferenceStrip
                && (comp.expectedPayload == ScanBackReference.GuidedStrip.primaryQRPayload
                    || comp.expectedPayload == ScanBackReference.GuidedStrip.secondaryQRPayload)
                && (comp.decodedPayload == nil
                    || comp.decodedPayload == ScanBackReference.GuidedStrip.primaryQRPayload
                    || comp.decodedPayload == ScanBackReference.GuidedStrip.secondaryQRPayload)
            let note: String
            if isSynthetic {
                switch comp.outcome {
                case .matched:
                    note = "Synthetic target payload matched (\(comp.expectedPayload ?? ""))."
                case .payloadMismatch:
                    note = "Synthetic target payload mismatch (expected \(comp.expectedPayload ?? ""), decoded length \(comp.decodedPayload?.count ?? 0) chars)."
                case .notDecoded:
                    note = "Synthetic target payload not decoded (\(comp.expectedPayload ?? ""))."
                case .unexpectedExtra:
                    note = "Unexpected code decoded (payload redacted, \(comp.decodedPayload?.count ?? 0) chars)."
                }
            } else {
                switch comp.outcome {
                case .matched:
                    note = "Payload matched (redacted, \(comp.expectedPayload?.count ?? 0) chars)."
                case .payloadMismatch:
                    note = "Payload mismatch (expected \(comp.expectedPayload?.count ?? 0) chars, decoded \(comp.decodedPayload?.count ?? 0) chars; values redacted)."
                case .notDecoded:
                    note = "Expected code not decoded (payload redacted, \(comp.expectedPayload?.count ?? 0) chars)."
                case .unexpectedExtra:
                    note = "Unexpected code decoded (payload redacted, \(comp.decodedPayload?.count ?? 0) chars)."
                }
            }
            return RedactedCodeResult(kind: comp.kind, outcome: comp.outcome, payloadNote: note)
        }
        // Scrub any user payload strings out of suggestions as well when target is not the synthetic strip.
        self.suggestions = analysis.suggestions.map { s in
            ScanBackSuggestion(
                id: s.id,
                category: s.category,
                title: s.title,
                detail: Self.scrubPrivateIdentifiers(s.detail)
            )
        }
        self.hardwareSettingsModified = false
        self.limits = analysis.limits
    }

    public func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    public func markdown() -> String {
        var lines: [String] = []
        lines.append("# Supvan Print — Portable Scan Back Unit Report")
        lines.append("")
        lines.append("- **Schema:** `\(schema)`")
        lines.append("- **Date:** \(generatedDateISO)")
        lines.append("- **Hardware modified:** No (read-only optical check)")
        lines.append("")
        lines.append("## Unit Summary (No Private Identifiers)")
        lines.append("")
        lines.append("- **Model:** \(printer.model)\(printer.simulatedPrinter ? " (Simulated)" : "")")
        lines.append("- **Firmware:** \(printer.firmware)")
        lines.append("- **Reported DPI:** \(printer.reportedDPI)")
        lines.append("- **Print profile:** \(printer.profile)")
        lines.append("- **Tape:** \(printer.tapeSummary)")
        if let d = printer.operatorNotedDensity {
            lines.append("- **Operator-noted print density:** \(d)")
        }
        lines.append("- **Target:** \(targetKind.title) (\(targetLengthMM) mm)")
        lines.append("")
        lines.append("## Measured Results")
        lines.append("")
        lines.append("- **Reference found:** \(measuredReferenceFound ? "Yes" : "No")")
        lines.append("- **Alignment:** \(measuredAlignmentMode.title) (confidence: \(measuredAlignmentConfidence.title), match: \(formatPercent(measuredReferenceMatchScore)))")
        lines.append("- **Overall confidence:** \(measuredOverallConfidence.title)")
        lines.append("- **Edge clipping (measured):**")
        lines.append("  - \(measuredEdgeClipping.top.note)")
        lines.append("  - \(measuredEdgeClipping.bottom.note)")
        lines.append("  - \(measuredEdgeClipping.left.note)")
        lines.append("  - \(measuredEdgeClipping.right.note)")
        if let c = measuredContrast {
            lines.append("- **Contrast & sharpness (measured):** \(c.classification.title) — delta \(formatPercent(c.contrastDelta)), ratio \(formatFixed(c.contrastRatio, decimals: 2)):1, sharpness \(formatPercent(c.sharpnessScore))\(c.blurDetected ? " (blur detected)" : "")")
            if let m1 = c.linePair1DotModulation, let m2 = c.linePair2DotModulation {
                lines.append("  - Line-pair modulation: 1-dot \(formatPercent(m1)), 2-dot \(formatPercent(m2))")
            }
        } else {
            lines.append("- **Contrast & sharpness (measured):** Unavailable")
        }
        if measuredCodes.isEmpty {
            lines.append("- **Barcodes / QR (measured):** None expected or decoded")
        } else {
            lines.append("- **Barcodes / QR (measured):**")
            for code in measuredCodes {
                lines.append("  - \(code.kind.displayName): **\(code.outcome.title)** — \(code.payloadNote)")
            }
        }
        lines.append("")
        lines.append("## Suggested Next Steps (Advisory Only — Not Written to Hardware)")
        lines.append("")
        if suggestions.isEmpty {
            lines.append("- No adjustments suggested.")
        } else {
            for s in suggestions {
                lines.append("- **\(s.title):** \(s.detail)")
            }
        }
        lines.append("")
        lines.append("## Limits & Conditions")
        lines.append("")
        for limit in limits {
            lines.append("- \(limit)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Strips UUIDs, 14-hex chip tags, MAC addresses, and local home paths if any ever reach a report string.
    public static func scrubPrivateIdentifiers(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns: [(String, String)] = [
            // Standard UUIDs
            (#"[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}"#, "[redacted-id]"),
            // MAC-like hex pairs
            (#"\b([0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}\b"#, "[redacted-mac]"),
            // Long hex roll/chip tags (12+ hex chars)
            (#"\b[0-9A-Fa-f]{12,}\b"#, "[redacted-tag]"),
            // macOS/Linux user home paths
            (#"/(Users|home)/[^\s\"',;)]+"#, "[redacted-path]"),
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
            }
        }
        return text
    }
}

// MARK: - Locale-Independent Pure-Swift Number Formatting (Linux + macOS safe)

func formatPercent(_ value: Double) -> String {
    let clamped = min(1.0, max(0.0, value.isFinite ? value : 0.0))
    let pct = Int((clamped * 100.0).rounded())
    return "\(pct)%"
}

func formatFixed(_ value: Double, decimals: Int) -> String {
    let safe = value.isFinite ? value : 0.0
    let negative = safe < 0
    let factor = (0..<max(0, decimals)).reduce(1.0) { acc, _ in acc * 10.0 }
    let scaled = Int((abs(safe) * factor).rounded())
    let intFactor = Int(factor)
    let whole = scaled / intFactor
    let frac = scaled % intFactor
    if decimals <= 0 { return "\(negative ? "-" : "")\(whole)" }
    var fracStr = String(frac)
    while fracStr.count < decimals { fracStr = "0" + fracStr }
    return "\(negative ? "-" : "")\(whole).\(fracStr)"
}
