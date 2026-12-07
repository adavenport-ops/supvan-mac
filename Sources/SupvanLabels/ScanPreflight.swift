// Scanability preflight for QR codes and Code 128 barcodes on exact rendered
// printer dots. Pure Swift (Linux + macOS); macOS callers pass VisionBarcodeScanner
// to verify raw and simulated-bloom decoding against the post-layout bitmap.

import Foundation
import SupvanCore

/// Decodes barcodes from a 1-bit printer-dot bitmap. Implementations live on
/// platforms with a barcode engine (Apple Vision on macOS).
public protocol BarcodeDecoder: Sendable {
    var engineName: String { get }
    func decode(_ bitmap: Bitmap) throws -> [ScanPreflight.DecodedCode]
}

public struct ClosureBarcodeDecoder: BarcodeDecoder {
    public let engineName: String
    private let handler: @Sendable (Bitmap) throws -> [ScanPreflight.DecodedCode]

    public init(engineName: String, handler: @escaping @Sendable (Bitmap) throws -> [ScanPreflight.DecodedCode]) {
        self.engineName = engineName
        self.handler = handler
    }

    public func decode(_ bitmap: Bitmap) throws -> [ScanPreflight.DecodedCode] {
        try handler(bitmap)
    }
}

public enum ScanPreflight {
    public static let qrQuietZoneModules = 4
    public static let code128QuietZoneModules = 10
    public static let defaultBloomScale = 5
    public static let defaultBloomRadiusPixels = 2

    public enum CodeKind: String, Codable, Equatable, Sendable {
        case qr
        case code128

        public var displayName: String {
            switch self {
            case .qr: return "QR"
            case .code128: return "Code 128"
            }
        }
    }

    public enum Severity: String, Codable, Equatable, Sendable, Comparable {
        case pass
        case warning
        case fail

        private var rank: Int {
            switch self {
            case .pass: return 0
            case .warning: return 1
            case .fail: return 2
            }
        }

        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rank < rhs.rank }
    }

    public enum Side: String, Codable, Equatable, Sendable, CaseIterable {
        case top, bottom, left, right
    }

    public struct SideMeasurements: Equatable, Sendable {
        public let top: Int
        public let bottom: Int
        public let left: Int
        public let right: Int

        public init(top: Int, bottom: Int, left: Int, right: Int) {
            self.top = top
            self.bottom = bottom
            self.left = left
            self.right = right
        }

        public subscript(side: Side) -> Int {
            switch side {
            case .top: return top
            case .bottom: return bottom
            case .left: return left
            case .right: return right
            }
        }
    }

    public struct OptionalSideMeasurements: Equatable, Sendable {
        public let top: Int?
        public let bottom: Int?
        public let left: Int?
        public let right: Int?

        public init(top: Int?, bottom: Int?, left: Int?, right: Int?) {
            self.top = top
            self.bottom = bottom
            self.left = left
            self.right = right
        }

        public subscript(side: Side) -> Int? {
            switch side {
            case .top: return top
            case .bottom: return bottom
            case .left: return left
            case .right: return right
            }
        }
    }

    public struct QuietZone: Equatable, Sendable {
        public let requiredModules: Int
        public let requiredDots: Int
        public let checkedSides: [Side]
        /// Clear dots between the code's dark modules/bars and the label canvas edge.
        public let edgeClearance: SideMeasurements
        /// Distance in dots to the nearest other inked dot within `requiredDots`, or nil when clear.
        public let inkClearance: OptionalSideMeasurements

        public var intrudingSides: [(side: Side, dots: Int)] {
            checkedSides.compactMap { side in
                guard let dots = inkClearance[side], dots < requiredDots else { return nil }
                return (side, dots)
            }
        }

        public var edgeShortfallSides: [(side: Side, dots: Int)] {
            checkedSides.compactMap { side in
                let dots = edgeClearance[side]
                return dots < requiredDots ? (side, dots) : nil
            }
        }

        public var hasInkIntrusion: Bool { !intrudingSides.isEmpty }
        public var hasEdgeShortfall: Bool { !edgeShortfallSides.isEmpty }

        public var minimumInkClearance: Int? {
            intrudingSides.map(\.dots).min()
        }

        public var minimumEdgeClearance: Int {
            checkedSides.map { edgeClearance[$0] }.min() ?? 0
        }
    }

    public struct DecodedCode: Equatable, Sendable {
        public let kind: CodeKind
        public let payload: String
        /// Bounding box in the decoded bitmap's dot coordinates (top-left origin), when reported.
        public let boundingBox: DotRect?

        public init(kind: CodeKind, payload: String, boundingBox: DotRect? = nil) {
            self.kind = kind
            self.payload = payload
            self.boundingBox = boundingBox
        }
    }

    public struct DecodeEvidence: Equatable, Sendable {
        public let engine: String
        public let rawDecoded: [DecodedCode]
        public let bloomDecoded: [DecodedCode]
        public let bloomScale: Int
        public let bloomRadiusPixels: Int
        public let error: String?

        public init(engine: String, rawDecoded: [DecodedCode], bloomDecoded: [DecodedCode],
                    bloomScale: Int = ScanPreflight.defaultBloomScale,
                    bloomRadiusPixels: Int = ScanPreflight.defaultBloomRadiusPixels,
                    error: String? = nil) {
            self.engine = engine
            self.rawDecoded = rawDecoded
            self.bloomDecoded = bloomDecoded
            self.bloomScale = bloomScale
            self.bloomRadiusPixels = bloomRadiusPixels
            self.error = error
        }
    }

    public struct ExpectedCode: Equatable, Sendable {
        public let elementIndex: Int
        public let kind: CodeKind
        public let payload: String
        public let rotation: Template.Element.Rotation
        public let moduleDots: Int
        public let moduleCount: Int
        public let qrVersion: Int?
        public let qrEcc: String?
        /// Exact dark-module/bar footprint in `printedDots` coordinates.
        public let inkRect: DotRect
        public let clippedByCanvas: Bool
        public let clippedByEdgeLoss: Bool
        public let overlappedByOtherInk: Bool
        public let quietZone: QuietZone
    }

    public struct Finding: Equatable, Sendable, Identifiable {
        public let id: String
        public let elementIndex: Int?
        public let kind: CodeKind?
        public let severity: Severity
        public let title: String
        public let detail: String
        public let guidance: String?
        public let expectedPayload: String?
        public let rawDecodedPayload: String?
        public let bloomDecodedPayload: String?
        public let moduleDots: Int?
        public let rotation: Template.Element.Rotation?
        public let quietZone: QuietZone?
    }

    public struct Report: Equatable, Sendable {
        public let profile: ProtocolProfile
        public let labelLengthMM: Int
        public let status: Severity
        public let expectedCodes: [ExpectedCode]
        public let findings: [Finding]
        public let evidence: DecodeEvidence?
        public let limitations: [String]

        public var hasCodes: Bool {
            !expectedCodes.isEmpty
                || !(evidence?.rawDecoded.isEmpty ?? true)
                || !(evidence?.bloomDecoded.isEmpty ?? true)
        }

        public var warnings: [String] {
            findings.filter { $0.severity != .pass }.map { finding in
                let prefix = finding.severity == .fail ? "Scan preflight error" : "Scan preflight warning"
                let base = "\(prefix) (\(finding.title)): \(finding.detail)"
                if let guidance = finding.guidance, !guidance.isEmpty {
                    return "\(base) — \(guidance)"
                }
                return base
            }
        }

        public var summary: String {
            guard hasCodes else { return "No QR codes or Code 128 barcodes detected on this label." }
            let total = max(expectedCodes.count, evidence?.rawDecoded.count ?? 0)
            let codeWord = total == 1 ? "code" : "codes"
            switch status {
            case .pass:
                if let engine = evidence?.engine {
                    return "Pass: \(total) \(codeWord) verified with \(engine) (raw and simulated thermal bloom)."
                }
                return "Pass (geometry only): \(total) \(codeWord) checked."
            case .warning:
                let count = findings.filter { $0.severity == .warning }.count
                return "Caution: \(total) \(codeWord) checked with \(count) \(count == 1 ? "warning" : "warnings")."
            case .fail:
                let count = findings.filter { $0.severity == .fail }.count
                return "Fail: \(count) scanability \(count == 1 ? "issue" : "issues") across \(total) \(codeWord)."
            }
        }
    }

    // MARK: Thermal bloom simulation

    /// Upscale `bitmap` by `scale` (nearest-neighbour) and dilate every inked dot
    /// by `radiusPixels` on all sides. At `scale = 5, radiusPixels = 2` (0.4 dot per
    /// side = 0.8 dot total thermal spread), 1-dot white gaps collapse to 20% width
    /// (1% area in 2-D QR grids) while 2-dot white gaps retain 60% width across all
    /// four rotations.
    public static func bloom(_ bitmap: Bitmap, scale: Int = defaultBloomScale, radiusPixels: Int = defaultBloomRadiusPixels) -> Bitmap {
        let s = max(1, scale)
        let r = max(0, radiusPixels)
        guard bitmap.width > 0, bitmap.height > 0 else { return bitmap }
        let outW = bitmap.width * s
        let outH = bitmap.height * s
        guard r > 0 else { return upscale(bitmap, scale: s) }

        // Separable 1-D dilation in source-expanded pixel coordinates: O(outW * outH).
        // Step 1: horizontal dilation per source row (height = bitmap.height, width = outW).
        var horiz = [UInt8](repeating: 0, count: bitmap.height * outW)
        for sy in 0..<bitmap.height {
            let srcRow = sy * bitmap.width
            let dstRow = sy * outW
            for sx in 0..<bitmap.width where bitmap.data[srcRow + sx] != 0 {
                let x0 = max(0, sx * s - r)
                let x1 = min(outW, (sx + 1) * s + r)
                for px in x0..<x1 { horiz[dstRow + px] = 1 }
            }
        }

        // Step 2: vertical dilation from source rows into outH rows.
        var out = [UInt8](repeating: 0, count: outW * outH)
        for py in 0..<outH {
            let yStart = max(0, (py - r) / s)
            let yEnd = min(bitmap.height - 1, (py + r) / s)
            let dstRow = py * outW
            for sy in yStart...yEnd {
                let srcRow = sy * outW
                for px in 0..<outW where horiz[srcRow + px] != 0 {
                    out[dstRow + px] = 1
                }
            }
        }
        return Bitmap(width: outW, height: outH, data: out)
    }

    public static func upscale(_ bitmap: Bitmap, scale: Int) -> Bitmap {
        let s = max(1, scale)
        guard s > 1, bitmap.width > 0, bitmap.height > 0 else { return bitmap }
        let outW = bitmap.width * s
        let outH = bitmap.height * s
        var out = [UInt8](repeating: 0, count: outW * outH)
        for y in 0..<outH {
            let sy = y / s
            let srcRow = sy * bitmap.width
            let dstRow = y * outW
            for x in 0..<outW {
                out[dstRow + x] = bitmap.data[srcRow + x / s]
            }
        }
        return Bitmap(width: outW, height: outH, data: out)
    }

    // MARK: Evaluation (template + rendered printer dots)

    public static func evaluate(template: Template,
                                record: [String: String] = [:],
                                dateContext: LabelDateContext = .init(),
                                profile: ProtocolProfile = .eSeries,
                                decoder: BarcodeDecoder? = nil,
                                redacted: Bool = false) throws -> Report {
        let filled = try template.filled(with: record, dateContext: dateContext)
        let rendered = try Renderer.renderResolved(filled, redactWarnings: redacted)
        let layout = LabelLayout(labelLengthMM: filled.lengthMM, profile: profile)
        let printed = try layout.printedDots(for: rendered.bitmap)
        return try evaluate(filledTemplate: filled, printedDots: printed, layout: layout, decoder: decoder, redacted: redacted)
    }

    /// Evaluate an already-rendered `printedDots` bitmap when the template is known.
    public static func evaluate(filledTemplate: Template,
                                printedDots: Bitmap,
                                layout: LabelLayout,
                                decoder: BarcodeDecoder? = nil,
                                redacted: Bool = false) throws -> Report {
        let expected = try extractExpectedCodes(from: filledTemplate, printedDots: printedDots, layout: layout)
        let (evidence, limitations) = runDecoder(decoder, on: printedDots, hasTemplate: true)
        var findings: [Finding] = []
        var matchedRawIndices: Set<Int> = []

        for code in expected {
            let rawMatch = matchDecoded(for: code, in: evidence?.rawDecoded ?? [], excluding: matchedRawIndices)
            if let idx = rawMatch.index { matchedRawIndices.insert(idx) }
            let bloomMatch = matchDecoded(for: code, in: evidence?.bloomDecoded ?? [], excluding: [])
            findings.append(buildFinding(for: code, rawMatch: rawMatch.code, bloomMatch: bloomMatch.code, evidence: evidence, redacted: redacted))
        }

        // Report any additional codes decoded from embedded image layers.
        if let evidence {
            for (idx, decoded) in evidence.rawDecoded.enumerated() where !matchedRawIndices.contains(idx) {
                let bloomSurvived = evidence.bloomDecoded.contains { $0.kind == decoded.kind && $0.payload == decoded.payload }
                let severity: Severity = bloomSurvived ? .pass : .warning
                let detail: String
                if redacted {
                    detail = bloomSurvived
                        ? "Decoded from artwork (raw and bloom; payload redacted)."
                        : "Decoded raw from artwork (payload redacted), but failed simulated thermal bloom."
                } else {
                    detail = bloomSurvived
                        ? "Decoded from artwork (raw and bloom): \"\(decoded.payload)\"."
                        : "Decoded raw from artwork (\"\(decoded.payload)\"), but failed simulated thermal bloom."
                }
                findings.append(Finding(
                    id: "artwork-\(idx)-\(decoded.kind.rawValue)",
                    elementIndex: nil,
                    kind: decoded.kind,
                    severity: severity,
                    title: "\(decoded.kind.displayName) in artwork",
                    detail: detail,
                    guidance: bloomSurvived ? nil : "Use native QR/Barcode layers or larger modules so thermal spread cannot close narrow gaps.",
                    expectedPayload: nil,
                    rawDecodedPayload: redacted ? nil : decoded.payload,
                    bloomDecodedPayload: redacted ? nil : (bloomSurvived ? decoded.payload : nil),
                    moduleDots: nil,
                    rotation: nil,
                    quietZone: nil
                ))
            }
        }

        let overall = findings.map(\.severity).max() ?? .pass
        let exposedExpected = redacted ? expected.map(redactExpectedCode) : expected
        let exposedEvidence = redacted ? evidence.map(redactEvidence) : evidence
        return Report(profile: layout.profile, labelLengthMM: layout.labelLengthMM, status: overall,
                      expectedCodes: exposedExpected, findings: findings, evidence: exposedEvidence, limitations: limitations)
    }

    /// Evaluate a raw `printedDots` bitmap without template metadata (imported images, queue items).
    public static func evaluate(printedDots: Bitmap,
                                lengthMM: Int,
                                profile: ProtocolProfile = .eSeries,
                                decoder: BarcodeDecoder? = nil,
                                redacted: Bool = false) -> Report {
        let (evidence, limitations) = runDecoder(decoder, on: printedDots, hasTemplate: false)
        var findings: [Finding] = []
        if let evidence {
            for (idx, decoded) in evidence.rawDecoded.enumerated() {
                let bloomSurvived = evidence.bloomDecoded.contains { $0.kind == decoded.kind && $0.payload == decoded.payload }
                let detail: String
                if redacted {
                    detail = bloomSurvived
                        ? "Decoded raw and after simulated thermal bloom (payload redacted)."
                        : "Decoded raw (payload redacted), but did not survive simulated thermal bloom."
                } else {
                    detail = bloomSurvived
                        ? "Decoded raw and after simulated thermal bloom: \"\(decoded.payload)\"."
                        : "Decoded raw (\"\(decoded.payload)\"), but did not survive simulated thermal bloom."
                }
                findings.append(Finding(
                    id: "bitmap-\(idx)-\(decoded.kind.rawValue)",
                    elementIndex: nil,
                    kind: decoded.kind,
                    severity: bloomSurvived ? .pass : .warning,
                    title: "\(decoded.kind.displayName) #\(idx + 1)",
                    detail: detail,
                    guidance: bloomSurvived ? nil : "Enlarge the code or lower burn density; thin 1-dot modules can plug shut on thermal paper.",
                    expectedPayload: nil,
                    rawDecodedPayload: redacted ? nil : decoded.payload,
                    bloomDecodedPayload: redacted ? nil : (bloomSurvived ? decoded.payload : nil),
                    moduleDots: nil,
                    rotation: nil,
                    quietZone: nil
                ))
            }
            if let error = evidence.error {
                findings.append(Finding(
                    id: "decoder-error",
                    elementIndex: nil,
                    kind: nil,
                    severity: .warning,
                    title: "Barcode decoder error",
                    detail: redacted ? "Barcode decoder error (details redacted)." : error,
                    guidance: nil,
                    expectedPayload: nil,
                    rawDecodedPayload: nil,
                    bloomDecodedPayload: nil,
                    moduleDots: nil,
                    rotation: nil,
                    quietZone: nil
                ))
            }
        }
        let overall = findings.map(\.severity).max() ?? .pass
        let exposedEvidence = redacted ? evidence.map(redactEvidence) : evidence
        return Report(profile: profile, labelLengthMM: lengthMM, status: overall,
                      expectedCodes: [], findings: findings, evidence: exposedEvidence, limitations: limitations)
    }

    private static func redactExpectedCode(_ code: ExpectedCode) -> ExpectedCode {
        ExpectedCode(
            elementIndex: code.elementIndex,
            kind: code.kind,
            payload: "[redacted]",
            rotation: code.rotation,
            moduleDots: code.moduleDots,
            moduleCount: code.moduleCount,
            qrVersion: code.qrVersion,
            qrEcc: code.qrEcc,
            inkRect: code.inkRect,
            clippedByCanvas: code.clippedByCanvas,
            clippedByEdgeLoss: code.clippedByEdgeLoss,
            overlappedByOtherInk: code.overlappedByOtherInk,
            quietZone: code.quietZone
        )
    }

    private static func redactEvidence(_ evidence: DecodeEvidence) -> DecodeEvidence {
        DecodeEvidence(
            engine: evidence.engine,
            rawDecoded: evidence.rawDecoded.map { DecodedCode(kind: $0.kind, payload: "[redacted]", boundingBox: $0.boundingBox) },
            bloomDecoded: evidence.bloomDecoded.map { DecodedCode(kind: $0.kind, payload: "[redacted]", boundingBox: $0.boundingBox) },
            bloomScale: evidence.bloomScale,
            bloomRadiusPixels: evidence.bloomRadiusPixels,
            error: evidence.error == nil ? nil : "redacted"
        )
    }

    // MARK: Internals

    private static func runDecoder(_ decoder: BarcodeDecoder?, on printedDots: Bitmap, hasTemplate: Bool) -> (DecodeEvidence?, [String]) {
        var limitations: [String] = []
        if !hasTemplate {
            limitations.append("No template metadata: quiet-zone geometry and expected-payload matching apply to template QR/Barcode layers only.")
        }
        guard let decoder else {
            limitations.append("On-device barcode decoding (Apple Vision) is unavailable on this platform; only rendered dot geometry, module width, edge clipping, and quiet zones were checked.")
            return (nil, limitations)
        }
        let bloomScale = defaultBloomScale
        let bloomRadius = defaultBloomRadiusPixels
        let bloomBitmap = bloom(printedDots, scale: bloomScale, radiusPixels: bloomRadius)
        do {
            let rawDecoded = try decoder.decode(printedDots)
            let bloomRaw = try decoder.decode(bloomBitmap)
            // Map bloom bounding boxes back into printer-dot coordinates.
            let bloomDecoded = bloomRaw.map { code -> DecodedCode in
                let scaledRect = code.boundingBox.map { rect in
                    DotRect(x: rect.x / bloomScale, y: rect.y / bloomScale,
                            w: max(1, (rect.w + bloomScale - 1) / bloomScale),
                            h: max(1, (rect.h + bloomScale - 1) / bloomScale))
                }
                return DecodedCode(kind: code.kind, payload: code.payload, boundingBox: scaledRect)
            }
            limitations.append("Simulated thermal bloom dilates inked dots by 0.4 dot per side (0.8-dot total spread); physical tape reflectivity, burn density, and scanner optics still affect real-world reads.")
            limitations.append("Vision checks QR and Code 128 on the exact post-layout printed dots; other symbologies are not decoded.")
            return (DecodeEvidence(engine: decoder.engineName, rawDecoded: rawDecoded, bloomDecoded: bloomDecoded,
                                   bloomScale: bloomScale, bloomRadiusPixels: bloomRadius, error: nil), limitations)
        } catch {
            limitations.append("Vision decode returned an error: \(error.localizedDescription)")
            return (DecodeEvidence(engine: decoder.engineName, rawDecoded: [], bloomDecoded: [],
                                   bloomScale: bloomScale, bloomRadiusPixels: bloomRadius, error: error.localizedDescription), limitations)
        }
    }

    private static func extractExpectedCodes(from filled: Template, printedDots: Bitmap, layout: LabelLayout) throws -> [ExpectedCode] {
        let ox = (layout.canvasWidth - filled.widthDots) / 2
        let oy = (headDots - filled.heightDots) / 2
        let canvasBounds = DotRect(x: 0, y: 0, w: layout.canvasWidth, h: headDots)
        let loss = layout.profile.edgeLoss
        let printableBounds = DotRect(x: loss.left, y: loss.top,
                                      w: max(0, layout.canvasWidth - loss.left - loss.right),
                                      h: max(0, headDots - loss.top - loss.bottom))
        var result: [ExpectedCode] = []

        for (index, element) in filled.elements.enumerated() {
            switch element {
            case .qr(let q):
                let eccLetter = (q.ecc ?? "M").uppercased()
                guard let ecc = QRCode.Ecc(letter: eccLetter) else {
                    throw LabelError.barcode("QR \(index + 1): ecc is L, M, Q or H")
                }
                let code = try QRCode.encode(text: q.data, ecc: ecc)
                let m = q.moduleDots(for: code.size)
                guard m >= 1 else {
                    throw LabelError.barcode("QR \(index + 1) needs at least \(code.size + (q.includesQuietZone == true ? 8 : 0)) dots; it has \(q.size)")
                }
                let off = (q.size - m * code.size) / 2
                let unrotatedInk = DotRect(x: q.x + off, y: q.y + off, w: code.size * m, h: code.size * m)
                let rotation = q.rotation ?? .upright
                let transform = ElementTransform(frame: DotRect(x: q.x, y: q.y, w: q.size, h: q.size), rotation: rotation)
                let labelInk = transform.apply(to: unrotatedInk)
                let inkRect = DotRect(x: labelInk.x + ox, y: labelInk.y + oy, w: labelInk.w, h: labelInk.h)

                let clippedCanvas = !canvasBounds.contains(inkRect)
                let clippedEdgeLoss = !clippedCanvas && !printableBounds.contains(inkRect)
                let isolated = try renderIsolated(element: .qr(q), template: filled, layout: layout)
                let overlapped = hasUnexpectedInk(in: inkRect, printedDots: printedDots, isolated: isolated, printableBounds: printableBounds)
                let quietZone = measureQuietZone(inkRect: inkRect,
                                                 requiredModules: qrQuietZoneModules,
                                                 moduleDots: m,
                                                 checkedSides: Side.allCases,
                                                 includeCorners: true,
                                                 in: printedDots)
                result.append(ExpectedCode(
                    elementIndex: index,
                    kind: .qr,
                    payload: q.data,
                    rotation: rotation,
                    moduleDots: m,
                    moduleCount: code.size,
                    qrVersion: code.version,
                    qrEcc: eccLetter,
                    inkRect: inkRect,
                    clippedByCanvas: clippedCanvas,
                    clippedByEdgeLoss: clippedEdgeLoss,
                    overlappedByOtherInk: overlapped,
                    quietZone: quietZone
                ))

            case .barcode(let b):
                let sym = (b.symbology ?? "code128").lowercased()
                guard sym == "code128" else { continue }
                let m = max(1, b.moduleDots ?? 2)
                let symbol = try Code128.symbol(b.data, moduleDots: m)
                let x0 = b.symbolStart(symbol.width)
                let barsWidth = symbol.width - 2 * code128QuietZoneModules * m
                let unrotatedInk = DotRect(x: x0 + code128QuietZoneModules * m, y: b.y, w: barsWidth, h: b.h)
                let rotation = b.rotation ?? .upright
                let transform = ElementTransform(frame: b.frame(symbolWidth: symbol.width), rotation: rotation)
                let labelInk = transform.apply(to: unrotatedInk)
                let inkRect = DotRect(x: labelInk.x + ox, y: labelInk.y + oy, w: labelInk.w, h: labelInk.h)

                let clippedCanvas = !canvasBounds.contains(inkRect)
                let clippedEdgeLoss = !clippedCanvas && !printableBounds.contains(inkRect)
                let isolated = try renderIsolated(element: .barcode(b), template: filled, layout: layout)
                let overlapped = hasUnexpectedInk(in: inkRect, printedDots: printedDots, isolated: isolated, printableBounds: printableBounds)
                let checkedSides: [Side] = (rotation == .clockwise || rotation == .counterclockwise)
                    ? [.top, .bottom]
                    : [.left, .right]
                let quietZone = measureQuietZone(inkRect: inkRect,
                                                 requiredModules: code128QuietZoneModules,
                                                 moduleDots: m,
                                                 checkedSides: checkedSides,
                                                 includeCorners: false,
                                                 in: printedDots)
                result.append(ExpectedCode(
                    elementIndex: index,
                    kind: .code128,
                    payload: b.data,
                    rotation: rotation,
                    moduleDots: m,
                    moduleCount: barsWidth / m,
                    qrVersion: nil,
                    qrEcc: nil,
                    inkRect: inkRect,
                    clippedByCanvas: clippedCanvas,
                    clippedByEdgeLoss: clippedEdgeLoss,
                    overlappedByOtherInk: overlapped,
                    quietZone: quietZone
                ))

            default:
                continue
            }
        }
        return result
    }

    private static func renderIsolated(element: Template.Element, template: Template, layout: LabelLayout) throws -> Bitmap {
        var single = template
        single.elements = [element]
        let rendered = try Renderer.render(single)
        return try layout.printedDots(for: rendered.bitmap)
    }

    private static func hasUnexpectedInk(in inkRect: DotRect, printedDots: Bitmap, isolated: Bitmap, printableBounds: DotRect) -> Bool {
        let x0 = max(printableBounds.x, max(0, inkRect.x))
        let y0 = max(printableBounds.y, max(0, inkRect.y))
        let x1 = min(printableBounds.right, min(printedDots.width, inkRect.right))
        let y1 = min(printableBounds.bottom, min(printedDots.height, inkRect.bottom))
        guard x0 < x1, y0 < y1 else { return false }
        for y in y0..<y1 {
            for x in x0..<x1 {
                if printedDots[x, y] != isolated[x, y] { return true }
            }
        }
        return false
    }

    private static func measureQuietZone(inkRect: DotRect,
                                         requiredModules: Int,
                                         moduleDots: Int,
                                         checkedSides: [Side],
                                         includeCorners: Bool,
                                         in bitmap: Bitmap) -> QuietZone {
        let requiredDots = requiredModules * moduleDots
        let edge = SideMeasurements(
            top: max(0, inkRect.y),
            bottom: max(0, bitmap.height - inkRect.bottom),
            left: max(0, inkRect.x),
            right: max(0, bitmap.width - inkRect.right)
        )

        func clearance(on side: Side) -> Int? {
            guard requiredDots > 0 else { return nil }
            for d in 0..<requiredDots {
                let cornerPad = includeCorners ? d : 0
                switch side {
                case .top:
                    let y = inkRect.y - 1 - d
                    guard y >= 0, y < bitmap.height else { return nil }
                    let x0 = max(0, inkRect.x - cornerPad)
                    let x1 = min(bitmap.width, inkRect.right + cornerPad)
                    if x0 < x1 {
                        for x in x0..<x1 where bitmap[x, y] { return d }
                    }
                case .bottom:
                    let y = inkRect.bottom + d
                    guard y >= 0, y < bitmap.height else { return nil }
                    let x0 = max(0, inkRect.x - cornerPad)
                    let x1 = min(bitmap.width, inkRect.right + cornerPad)
                    if x0 < x1 {
                        for x in x0..<x1 where bitmap[x, y] { return d }
                    }
                case .left:
                    let x = inkRect.x - 1 - d
                    guard x >= 0, x < bitmap.width else { return nil }
                    let y0 = max(0, inkRect.y - cornerPad)
                    let y1 = min(bitmap.height, inkRect.bottom + cornerPad)
                    if y0 < y1 {
                        for y in y0..<y1 where bitmap[x, y] { return d }
                    }
                case .right:
                    let x = inkRect.right + d
                    guard x >= 0, x < bitmap.width else { return nil }
                    let y0 = max(0, inkRect.y - cornerPad)
                    let y1 = min(bitmap.height, inkRect.bottom + cornerPad)
                    if y0 < y1 {
                        for y in y0..<y1 where bitmap[x, y] { return d }
                    }
                }
            }
            return nil
        }

        let ink = OptionalSideMeasurements(
            top: clearance(on: .top),
            bottom: clearance(on: .bottom),
            left: clearance(on: .left),
            right: clearance(on: .right)
        )
        return QuietZone(requiredModules: requiredModules, requiredDots: requiredDots,
                         checkedSides: checkedSides, edgeClearance: edge, inkClearance: ink)
    }

    private static func matchDecoded(for expected: ExpectedCode,
                                     in decoded: [DecodedCode],
                                     excluding used: Set<Int>) -> (index: Int?, code: DecodedCode?) {
        // First preference: same kind AND exact payload, closest bounding box.
        let exactMatches = decoded.enumerated().filter { !used.contains($0.offset) && $0.element.kind == expected.kind && $0.element.payload == expected.payload }
        if let best = exactMatches.min(by: { distance($0.element.boundingBox, expected.inkRect) < distance($1.element.boundingBox, expected.inkRect) }) {
            return (best.offset, best.element)
        }
        // Fallback: same kind overlapping expected inkRect (catches payload mismatch).
        let overlapping = decoded.enumerated().filter { idx, item in
            guard !used.contains(idx), item.kind == expected.kind, let box = item.boundingBox else { return false }
            return intersects(box, expected.inkRect)
        }
        if let best = overlapping.min(by: { distance($0.element.boundingBox, expected.inkRect) < distance($1.element.boundingBox, expected.inkRect) }) {
            return (best.offset, best.element)
        }
        return (nil, nil)
    }

    private static func intersects(_ a: DotRect, _ b: DotRect) -> Bool {
        a.x < b.right && a.right > b.x && a.y < b.bottom && a.bottom > b.y
    }

    private static func distance(_ a: DotRect?, _ b: DotRect) -> Int {
        guard let a else { return Int.max / 2 }
        let ax = a.x + a.w / 2, ay = a.y + a.h / 2
        let bx = b.x + b.w / 2, by = b.y + b.h / 2
        return abs(ax - bx) + abs(ay - by)
    }

    private static func buildFinding(for code: ExpectedCode,
                                     rawMatch: DecodedCode?,
                                     bloomMatch: DecodedCode?,
                                     evidence: DecodeEvidence?,
                                     redacted: Bool = false) -> Finding {
        let label = "\(code.kind.displayName) \(code.elementIndex + 1)"
        var issues: [(severity: Severity, detail: String, guidance: String?)] = []

        if code.clippedByCanvas {
            issues.append((.fail,
                           "Runs past the label edge and loses bars/modules.",
                           "Move the code inward, enlarge the label length, or shorten its data."))
        } else if code.clippedByEdgeLoss {
            issues.append((.fail,
                           "Falls into the unprintable edge band of this printer profile.",
                           "Move the code inward so all bars/modules sit inside the printable area."))
        }

        if code.overlappedByOtherInk {
            issues.append((.fail,
                           "Another layer draws ink inside the code footprint.",
                           "Move overlapping text, boxes, or icons away from the code."))
        }

        if code.quietZone.hasInkIntrusion {
            let worst = code.quietZone.intrudingSides.min { $0.dots < $1.dots }!
            let sideList = code.quietZone.intrudingSides.map { "\($0.side.rawValue) (\($0.dots) dots)" }.joined(separator: ", ")
            let severeThreshold = code.kind == .qr ? (2 * code.moduleDots) : (5 * code.moduleDots)
            let sev: Severity = worst.dots < severeThreshold ? .fail : .warning
            issues.append((sev,
                           "Nearby ink intrudes into the \(code.quietZone.requiredModules)-module (\(code.quietZone.requiredDots)-dot) quiet zone: \(sideList).",
                           "Leave at least \(code.quietZone.requiredDots) blank dots (\(code.quietZone.requiredModules) modules) clear around the code."))
        }

        if code.quietZone.hasEdgeShortfall {
            let sideList = code.quietZone.edgeShortfallSides.map { "\($0.side.rawValue) (\($0.dots) dots)" }.joined(separator: ", ")
            let severeEdge = code.kind == .code128 && code.quietZone.minimumEdgeClearance < 5 * code.moduleDots
            issues.append((severeEdge ? .fail : .warning,
                           "Quiet zone is narrower than \(code.quietZone.requiredModules) modules (\(code.quietZone.requiredDots) dots) at the label edge: \(sideList).",
                           "Add margin around the code so dark surfaces or cuts do not block scanning."))
        }

        if let evidence, evidence.error == nil {
            if let raw = rawMatch {
                if raw.payload != code.payload {
                    issues.append((.fail,
                                   redacted
                                       ? "Vision decoded payload did not match expected payload (redacted)."
                                       : "Vision decoded \"\(raw.payload)\" instead of expected \"\(code.payload)\".",
                                   "Inspect the rendered dots for clipping or overlapping ink."))
                } else if bloomMatch == nil || bloomMatch?.payload != code.payload {
                    if code.moduleDots < 2 {
                        let guidance = code.kind == .qr
                            ? "Shorten the data, enlarge the QR box, or use ECC L so modules are at least 2 dots."
                            : "Increase moduleDots to at least 2 or shorten the barcode payload."
                        issues.append((.fail,
                                       "1-dot \(code.kind.displayName) modules failed simulated thermal bloom decode.",
                                       guidance))
                    } else {
                        issues.append((.warning,
                                       "Decoded raw, but failed simulated 1-dot thermal bloom decode.",
                                       "Enlarge modules or use a lower burn density."))
                    }
                }
            } else {
                let guidance = code.kind == .qr
                    ? "Check quiet zones, edge clipping, and module size (at least 2 dots per module recommended)."
                    : "Check 10-module quiet zones on both ends, bar height, and edge clipping."
                issues.append((.fail,
                               "Vision could not decode the rendered \(code.kind.displayName) dots.",
                               guidance))
            }
        }

        if code.moduleDots < 2 {
            // If bloom failure didn't already emit a 1-dot failure, flag 1-dot modules clearly.
            let alreadyFlagged1Dot = issues.contains { $0.detail.contains("1-dot") }
            if !alreadyFlagged1Dot {
                let guidance = code.kind == .qr
                    ? "Shorten the data, enlarge the QR, or use ECC L to reach at least 2-dot modules."
                    : "Set moduleDots to 2 or wider for reliable thermal printing."
                issues.append((.warning,
                               "1-dot modules are high-risk at 203 dpi thermal resolution.",
                               guidance))
            }
        }

        let severity = issues.map(\.severity).max() ?? .pass
        let detail: String
        let guidance: String?
        if issues.isEmpty {
            let rotNote = code.rotation == .upright ? "" : ", rotated \(code.rotation.rawValue)°"
            if let engine = evidence?.engine, evidence?.error == nil {
                detail = redacted
                    ? "\(code.moduleDots)-dot modules\(rotNote); \(engine) decoded payload (redacted) raw and under simulated thermal bloom."
                    : "\(code.moduleDots)-dot modules\(rotNote); \(engine) decoded \"\(code.payload)\" raw and under simulated thermal bloom."
            } else {
                detail = "\(code.moduleDots)-dot modules\(rotNote); geometry and \(code.quietZone.requiredModules)-module quiet zones are clear."
            }
            guidance = nil
        } else {
            detail = issues.map(\.detail).joined(separator: " ")
            guidance = issues.compactMap(\.guidance).first
        }

        return Finding(
            id: "element-\(code.elementIndex)-\(code.kind.rawValue)",
            elementIndex: code.elementIndex,
            kind: code.kind,
            severity: severity,
            title: label,
            detail: detail,
            guidance: guidance,
            expectedPayload: redacted ? nil : code.payload,
            rawDecodedPayload: redacted ? nil : rawMatch?.payload,
            bloomDecodedPayload: redacted ? nil : bloomMatch?.payload,
            moduleDots: code.moduleDots,
            rotation: code.rotation,
            quietZone: code.quietZone
        )
    }
}
