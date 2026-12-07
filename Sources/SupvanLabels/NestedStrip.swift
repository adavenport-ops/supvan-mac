// Opt-in physical nested strip layouts (single-row cut strips and two-up rows)
// for continuous thermal tape on the 96-dot E11 head. Pure Foundation + SupvanCore
// so every geometry, refusal, rotation, quiet-zone and raster invariant is tested
// identically on macOS and Linux.
//
// Invariants:
// - Never scales or resamples bitmaps or photos to force a fit (1:1 native dots only).
// - Preserves QR (4-module) and Code 128 (10-module) quiet zones and verifies decode
//   when a BarcodeDecoder is provided.
// - Enforces continuous tape (refuses die-cut stock because pre-cut gaps prevent
//   continuous cut strips and two-up rows).
// - Places every label dot, cut mark and accessible feed-direction marker strictly
//   inside the active ProtocolProfile's printable edgeLoss bounds.

import Foundation
import SupvanCore

public enum NestedStrip {
    /// Minimum blank dot clearance on each side of a 1-dot cut mark (0.375 mm at 8 dots/mm).
    public static let minimumCutClearanceDots = 3
    /// Default blank dot clearance on each side of a 1-dot cut mark (0.5 mm -> 9-dot channel).
    public static let defaultCutClearanceDots = 4
    /// Smallest practical lane height in dots (2 mm).
    public static let minimumLaneHeightDots = 16
    /// Bounded continuous strip lengths in millimetres.
    public static let stripLengthRange = 20...300
    public static let defaultMaxStripLengthMM = 200
    /// Width of the accessible printable feed-direction marker tab in dots (4.5 mm).
    public static let feedMarkerWidthDots = 36
    /// Blank safety buffer between `edgeLoss.left` and the leading feed marker.
    public static let feedMarkerLeadGapDots = 2

    public enum Mode: String, CaseIterable, Codable, Equatable, Sendable, Identifiable {
        case twoUp
        case singleRow

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .twoUp: return "Two-up rows"
            case .singleRow: return "Single-row strip"
            }
        }
    }

    public enum ContentKind: String, Codable, Equatable, Sendable {
        /// Designed text, icon or template label. Blank outer paper outside ink and
        /// protected barcode quiet zones may be trimmed when `allowsTrimBlankMargin` is true.
        case general
        /// Imported photo or raster image. Never scaled and never trimmed beyond its bitmap bounds.
        case photo
        /// Label carrying a QR code or Code 128 barcode. Quiet zones are strictly protected.
        case barcode
    }

    public enum Rotation: Int, Codable, Equatable, Sendable {
        case upright = 0
        case clockwise90 = 90
    }

    public enum Lane: String, Codable, Equatable, Sendable {
        case full
        case top
        case bottom

        public var title: String {
            switch self {
            case .full: return "Full width"
            case .top: return "Top lane"
            case .bottom: return "Bottom lane"
            }
        }
    }

    /// Declares a QR or Code 128 symbol inside an input item so its quiet zone is
    /// never trimmed, obscured by cut marks, clipped by edgeLoss, or broken on decode.
    public struct BarcodeRequirement: Equatable, Sendable {
        public let kind: ScanPreflight.CodeKind
        public let payload: String
        /// Bounding box of the dark modules/bars in the item's source bitmap coordinates.
        public let symbolRect: DotRect
        public let moduleDots: Int
        public let quietZoneDots: Int
        public let checkedSides: [ScanPreflight.Side]

        public init(kind: ScanPreflight.CodeKind,
                    payload: String,
                    symbolRect: DotRect,
                    moduleDots: Int = 1,
                    quietZoneDots: Int? = nil,
                    checkedSides: [ScanPreflight.Side]? = nil) {
            let m = max(1, moduleDots)
            self.kind = kind
            self.payload = payload
            self.symbolRect = symbolRect
            self.moduleDots = m
            let defaultModules = kind == .qr ? ScanPreflight.qrQuietZoneModules : ScanPreflight.code128QuietZoneModules
            self.quietZoneDots = max(1, quietZoneDots ?? (defaultModules * m))
            self.checkedSides = checkedSides ?? (kind == .qr ? ScanPreflight.Side.allCases : [.left, .right])
        }
    }

    public struct Item: Equatable, Sendable, Identifiable {
        public let id: String
        public let name: String
        public let bitmap: Bitmap
        public let copies: Int
        /// Exact normal separate print length in millimetres (for honest tape comparison).
        public let separateLengthMM: Int
        public let requiredTape: TapeKind?
        public let contentKind: ContentKind
        public let barcodes: [BarcodeRequirement]
        /// Allows trimming purely blank outer paper (never ink, never barcode quiet zones,
        /// and always ignored for `.photo` content).
        public let allowsTrimBlankMargin: Bool
        public let allowsRotation: Bool
        public let restriction: RefusalReason?

        public init(id: String = UUID().uuidString,
                    name: String,
                    bitmap: Bitmap,
                    copies: Int = 1,
                    separateLengthMM: Int? = nil,
                    requiredTape: TapeKind? = nil,
                    contentKind: ContentKind = .general,
                    barcodes: [BarcodeRequirement] = [],
                    allowsTrimBlankMargin: Bool? = nil,
                    allowsRotation: Bool = true, restriction: RefusalReason? = nil) {
            self.id = id
            self.name = name
            self.bitmap = bitmap
            self.copies = max(1, copies)
            self.separateLengthMM = max(1, separateLengthMM ?? LabelLayout.lengthMM(forWidth: max(1, bitmap.width)))
            self.requiredTape = requiredTape
            let resolvedKind: ContentKind = (!barcodes.isEmpty && contentKind == .general) ? .barcode : contentKind
            self.contentKind = resolvedKind
            self.barcodes = barcodes
            if resolvedKind == .photo {
                self.allowsTrimBlankMargin = false
            } else {
                self.allowsTrimBlankMargin = allowsTrimBlankMargin ?? true
            }
            self.restriction = restriction
            self.allowsRotation = allowsRotation
        }

        /// Render a Template v1 layout and extract exact QR / Code 128 quiet-zone requirements.
        public static func fromTemplate(_ template: Template,
                                        record: [String: String] = [:],
                                        id: String = UUID().uuidString,
                                        name: String? = nil,
                                        copies: Int = 1,
                                        dateContext: LabelDateContext = .init(),
                                        allowsTrimBlankMargin: Bool = true,
                                        allowsRotation: Bool = true) throws -> Item {
            let filled = try template.filled(with: record, dateContext: dateContext)
            let rendered = try Renderer.render(filled)
            var requirements: [BarcodeRequirement] = []
            for element in filled.elements {
                switch element {
                case .qr(let q):
                    guard let ecc = QRCode.Ecc(letter: q.ecc ?? "M"),
                          let code = try? QRCode.encode(text: q.data, ecc: ecc) else { continue }
                    let m = q.moduleDots(for: code.size)
                    guard m >= 1 else { continue }
                    let symbolSide = m * code.size
                    let off = (q.size - symbolSide) / 2
                    let localRect = DotRect(x: q.x + off, y: q.y + off, w: symbolSide, h: symbolSide)
                    let mappedRect: DotRect
                    if let rot = q.rotation, rot != .upright {
                        mappedRect = ElementTransform(frame: DotRect(x: q.x, y: q.y, w: q.size, h: q.size), rotation: rot).apply(to: localRect)
                    } else {
                        mappedRect = localRect
                    }
                    requirements.append(BarcodeRequirement(
                        kind: .qr,
                        payload: q.data,
                        symbolRect: mappedRect,
                        moduleDots: m
                    ))
                case .barcode(let b):
                    guard (b.symbology ?? "code128").lowercased() == "code128",
                          let symbol = try? Code128.symbol(b.data, moduleDots: b.moduleDots ?? 2) else { continue }
                    let m = symbol.moduleDots
                    let x0 = b.symbolStart(symbol.width)
                    let qz = ScanPreflight.code128QuietZoneModules * m
                    let darkW = max(1, symbol.width - 2 * qz)
                    let localRect = DotRect(x: x0 + qz, y: b.y, w: darkW, h: b.h)
                    let rotation = b.rotation ?? .upright
                    let mappedRect: DotRect
                    let sides: [ScanPreflight.Side]
                    if rotation != .upright {
                        mappedRect = ElementTransform(frame: b.frame(symbolWidth: symbol.width), rotation: rotation).apply(to: localRect)
                        sides = (rotation == .clockwise || rotation == .counterclockwise) ? [.top, .bottom] : [.left, .right]
                    } else {
                        mappedRect = localRect
                        sides = [.left, .right]
                    }
                    requirements.append(BarcodeRequirement(
                        kind: .code128,
                        payload: b.data,
                        symbolRect: mappedRect,
                        moduleDots: m,
                        checkedSides: sides
                    ))
                default:
                    break
                }
            }
            return Item(
                id: id,
                name: name ?? template.name,
                bitmap: rendered.bitmap,
                copies: copies,
                separateLengthMM: template.lengthMM,
                requiredTape: template.tapeHint,
                contentKind: requirements.isEmpty ? .general : .barcode,
                barcodes: requirements,
                allowsTrimBlankMargin: allowsTrimBlankMargin,
                allowsRotation: allowsRotation,
                restriction: try template.expiryReminder(record: record, dateContext: dateContext) == nil ? nil : .expiryReminder
            )
        }
    }

    public struct Options: Equatable, Sendable {
        public var mode: Mode
        public var profile: ProtocolProfile
        public var activeTape: TapeKind
        public var gapMM: Int
        public var cutClearanceDots: Int
        public var allowRotation: Bool
        public var includeFeedMarkers: Bool
        public var maxStripLengthMM: Int
        public var remainingRollMM: Int?

        public init(mode: Mode = .twoUp,
                    profile: ProtocolProfile = .eSeries,
                    activeTape: TapeKind = .continuous,
                    gapMM: Int = 0,
                    cutClearanceDots: Int = NestedStrip.defaultCutClearanceDots,
                    allowRotation: Bool = false,
                    includeFeedMarkers: Bool = true,
                    maxStripLengthMM: Int = NestedStrip.defaultMaxStripLengthMM,
                    remainingRollMM: Int? = nil) {
            self.mode = mode
            self.profile = profile
            self.activeTape = activeTape
            self.gapMM = max(0, gapMM)
            self.cutClearanceDots = cutClearanceDots
            self.allowRotation = allowRotation
            self.includeFeedMarkers = includeFeedMarkers
            self.maxStripLengthMM = maxStripLengthMM
            self.remainingRollMM = remainingRollMM.map { max(0, $0) }
        }
    }

    public struct Geometry: Equatable, Sendable {
        public let mode: Mode
        public let profile: ProtocolProfile
        public let edgeLoss: EdgeLoss
        public let printableTop: Int
        public let printableBottom: Int
        public let printableHeight: Int
        public let cutClearanceDots: Int
        public let cutChannelDots: Int
        public let laneCount: Int
        public let maxLaneHeight: Int
        public let topLaneY: Int
        public let horizontalCutY: Int?
        public let bottomLaneY: Int?
        public let feedMarkerRect: DotRect?
        public let leadingCutX: Int
        public let firstColumnX: Int
        public let maxStripWidthDots: Int
        public let maxSlotWidthDots: Int

        public init(options: Options) {
            let loss = options.profile.edgeLoss
            self.mode = options.mode
            self.profile = options.profile
            self.edgeLoss = loss
            self.printableTop = loss.top
            self.printableBottom = headDots - loss.bottom
            self.printableHeight = max(0, printableBottom - printableTop)
            self.cutClearanceDots = options.cutClearanceDots
            self.cutChannelDots = max(0, options.cutClearanceDots) * 2 + 1

            switch options.mode {
            case .twoUp:
                self.laneCount = 2
                let laneH = (printableHeight - cutChannelDots) / 2
                self.maxLaneHeight = laneH
                self.topLaneY = printableTop
                self.horizontalCutY = printableTop + max(0, laneH) + max(0, options.cutClearanceDots)
                self.bottomLaneY = (horizontalCutY ?? printableTop) + 1 + max(0, options.cutClearanceDots)
            case .singleRow:
                self.laneCount = 1
                self.maxLaneHeight = printableHeight
                self.topLaneY = printableTop
                self.horizontalCutY = nil
                self.bottomLaneY = nil
            }

            if options.includeFeedMarkers {
                let fx = loss.left + NestedStrip.feedMarkerLeadGapDots
                let fw = NestedStrip.feedMarkerWidthDots
                self.feedMarkerRect = DotRect(x: fx, y: printableTop, w: fw, h: printableHeight)
                self.leadingCutX = fx + fw + max(0, options.cutClearanceDots)
            } else {
                self.feedMarkerRect = nil
                self.leadingCutX = loss.left
            }
            self.firstColumnX = leadingCutX + 1 + max(0, options.cutClearanceDots)
            self.maxStripWidthDots = options.maxStripLengthMM * dotsPerMM
            self.maxSlotWidthDots = max(0, maxStripWidthDots - loss.right - 1 - max(0, options.cutClearanceDots) - firstColumnX)
        }
    }

    public enum RefusalReason: Error, Equatable, Sendable {
        case dieCutTapeNotSupported(detail: String)
        case insufficientCutClearance(requestedDots: Int, minimumDots: Int, resultingLaneHeight: Int)
        case invalidStripLength(requestedMM: Int, validRange: ClosedRange<Int>)
        case emptyBitmap
        case privateLabel
        case pendingCopyReview
        case expiryReminder
        case tooTallForTwoUp(itemWidth: Int, itemHeight: Int, maxLaneHeight: Int, wouldFitRotated: Bool, contentKind: ContentKind)
        case tooTallForHead(itemWidth: Int, itemHeight: Int, printableHeight: Int, contentKind: ContentKind)
        case exceedsMaxStripLength(requiredMM: Int, maxStripLengthMM: Int)
        case qrQuietZoneCompromised(payload: String, detail: String)
        case qrDecodeFailed(payload: String, detail: String)

        public var message: String {
            switch self {
            case .dieCutTapeNotSupported(let detail):
                return detail
            case .insufficientCutClearance(let requested, let minimum, let laneHeight):
                if requested < minimum {
                    return "Cut clearance of \(requested) dots is below the \(minimum)-dot minimum required for safe cutting."
                }
                return "Cut clearance of \(requested) dots leaves only \(laneHeight) dots per lane (minimum \(NestedStrip.minimumLaneHeightDots) dots)."
            case .invalidStripLength(let requested, let range):
                return "Maximum strip length \(requested) mm is outside the allowed \(range.lowerBound)–\(range.upperBound) mm range."
            case .privateLabel:
                return "Print this private label individually to keep its artwork in this session."
            case .pendingCopyReview:
                return "Review the usable copies in Queue before packing this label."
            case .expiryReminder:
                return "Print this label separately to keep its expiry reminder."
            case .emptyBitmap:
                return "Label contains no printable dots."
            case .tooTallForTwoUp(let w, let h, let maxH, let wouldFitRotated, let kind):
                let noScale = kind == .photo
                    ? "Photos are never scaled to fit a nested strip."
                    : "Native dots are never scaled to fit."
                let hint = wouldFitRotated
                    ? " Enable 90° rotation or switch to Single-row strip."
                    : " Switch to Single-row strip or print separately."
                return "Native dots (\(w) × \(h)) exceed the \(maxH)-dot two-up lane height after edge loss and cut clearance. \(noScale)\(hint)"
            case .tooTallForHead(let w, let h, let printableH, let kind):
                let noScale = kind == .photo ? "Photos are never scaled to fit." : "Native dots are never scaled to fit."
                return "Native dots (\(w) × \(h)) exceed the \(printableH)-dot printable head height after edge loss. \(noScale)"
            case .exceedsMaxStripLength(let requiredMM, let maxMM):
                return "Requires \(requiredMM) mm with edge loss, feed marker and cut clearances, exceeding the \(maxMM) mm strip limit."
            case .qrQuietZoneCompromised(let payload, let detail):
                return "Barcode/QR \"\(payload.prefix(32))\" cannot keep its required quiet zone: \(detail)"
            case .qrDecodeFailed(let payload, let detail):
                return "Barcode/QR \"\(payload.prefix(32))\" did not decode cleanly on the emitted strip: \(detail)"
            }
        }
    }

    public struct Refusal: Equatable, Sendable, Identifiable {
        public let id: String
        public let itemID: String?
        public let itemName: String
        public let reason: RefusalReason

        public var message: String { reason.message }

        public init(id: String, itemID: String?, itemName: String, reason: RefusalReason) {
            self.id = id
            self.itemID = itemID
            self.itemName = itemName
            self.reason = reason
        }
    }

    public struct Placement: Equatable, Sendable, Identifiable {
        public let id: String
        public let itemID: String
        public let itemName: String
        public let copyIndex: Int
        public let totalCopies: Int
        public let stripIndex: Int
        public let columnIndex: Int
        public let lane: Lane
        public let rotation: Rotation
        /// Exact placed bitmap coordinates on the 96-dot strip bitmap.
        public let rect: DotRect
        public let sourceWidth: Int
        public let sourceHeight: Int
        public let verifiedBarcodes: [String]
    }

    public struct CutGuide: Equatable, Sendable, Identifiable {
        public enum Axis: String, Codable, Equatable, Sendable {
            case lengthwise
            case crossCut
        }

        public let id: String
        public let axis: Axis
        /// `y` coordinate for `.lengthwise`, `x` coordinate for `.crossCut`.
        public let coordinate: Int
        public let start: Int
        public let end: Int
        public let description: String
    }

    public struct EmittedStrip: Equatable, Sendable, Identifiable {
        public var id: Int { index }
        public let index: Int
        public let name: String
        public let lengthMM: Int
        /// Exact 96-dot-high strip bitmap ready for `LabelLayout` and `QueueStore`.
        public let bitmap: Bitmap
        /// Exact dots that reach tape after `profile.edgeLoss`.
        public let printedDots: Bitmap
        public let layoutWarnings: [String]
        public let placements: [Placement]
        public let cutGuides: [CutGuide]
        public let feedMarkerRect: DotRect?
        public let requiredTape: TapeKind
        public let cutAndMarkerOverheadDots: Int

        public var labelBatchLabel: LabelBatch.Label {
            LabelBatch.Label(name: name, bitmap: bitmap, warnings: layoutWarnings, copies: 1)
        }
    }

    public struct Comparison: Equatable, Sendable {
        public let placedLabels: Int
        public let refusedLabels: Int
        public let separateJobCount: Int
        public let stripJobCount: Int
        /// Exact separate-print tape (mm) via `QueuePlan.estimate` for placed labels.
        public let separateTapeMM: Int
        /// Exact nested-strip tape (mm) via `QueuePlan.estimate` for emitted strips.
        public let stripTapeMM: Int
        /// Positive means strip uses less raster tape; negative means cut/marker overhead exceeds separate raster length.
        public let savedTapeMM: Int
        public let savedPercent: Double
        /// Horizontal unprintable end dots (`edgeLoss.left + edgeLoss.right`) across all separate jobs vs emitted strips.
        public let separateEdgeLossHorizontalDots: Int
        public let stripEdgeLossHorizontalDots: Int
        /// Vertical unprintable rows (`edgeLoss.top + edgeLoss.bottom`) on the active profile.
        public let edgeLossVerticalDots: Int
        /// Total horizontal dots occupied by feed-direction markers and cut channels across emitted strips.
        public let cutAndMarkerOverheadDots: Int
        public let fewerPrintStarts: Int
        public let remainingRollMM: Int?
        public let rollShortageMM: Int?
        public let honestNotice: String?
    }

    public struct Plan: Equatable, Sendable {
        public let options: Options
        public let geometry: Geometry
        public let strips: [EmittedStrip]
        public let refusals: [Refusal]
        public let dieCutRestriction: String?
        public let comparison: Comparison
        public let cutOrientationSummary: String
        public let feedDirectionSummary: String
        public let accessibilitySummary: String

        public var canStage: Bool { dieCutRestriction == nil && !strips.isEmpty }
        public var allPlaced: Bool { canStage && refusals.isEmpty }
    }

    // MARK: Primary Entry Point

    public static func plan(_ items: [Item],
                            options: Options = .init(),
                            decoder: (any BarcodeDecoder)? = nil) -> Plan {
        let geometry = Geometry(options: options)

        // 1. Validate global strip constraints (die-cut, strip length, cut clearance).
        if options.activeTape == .dieCut {
            let detail = "Physical nested strips require continuous tape. Die-cut stock has pre-cut label boundaries and gaps that cannot be split into continuous cut strips or two-up rows. Print separately on die-cut stock, or switch to continuous tape."
            return emptyPlan(options: options, geometry: geometry, items: items, dieCutRestriction: detail, refusals: [
                Refusal(id: "tape-die-cut", itemID: nil, itemName: "Selected tape", reason: .dieCutTapeNotSupported(detail: detail)),
            ])
        }

        if let dieCutItem = items.first(where: { $0.requiredTape == .dieCut }) {
            let detail = "“\(dieCutItem.name)” requires die-cut tape. Physical nested strips only support continuous tape because die-cut rolls have fixed pre-cut boundaries and gaps."
            return emptyPlan(options: options, geometry: geometry, items: items, dieCutRestriction: detail, refusals: [
                Refusal(id: "item-die-cut-\(dieCutItem.id)", itemID: dieCutItem.id, itemName: dieCutItem.name, reason: .dieCutTapeNotSupported(detail: detail)),
            ])
        }

        if !stripLengthRange.contains(options.maxStripLengthMM) {
            return emptyPlan(options: options, geometry: geometry, items: items, dieCutRestriction: nil, refusals: [
                Refusal(id: "strip-length", itemID: nil, itemName: "Strip length",
                        reason: .invalidStripLength(requestedMM: options.maxStripLengthMM, validRange: stripLengthRange)),
            ])
        }

        if options.cutClearanceDots < minimumCutClearanceDots || geometry.maxLaneHeight < minimumLaneHeightDots {
            return emptyPlan(options: options, geometry: geometry, items: items, dieCutRestriction: nil, refusals: [
                Refusal(id: "cut-clearance", itemID: nil, itemName: "Cut clearance",
                        reason: .insufficientCutClearance(requestedDots: options.cutClearanceDots,
                                                          minimumDots: minimumCutClearanceDots,
                                                          resultingLaneHeight: geometry.maxLaneHeight)),
            ])
        }

        // 2. Prepare each item at exact 1:1 native dots (with optional 90° dot rotation).
        var refusals: [Refusal] = []
        var preparedByID: [PreparedItem] = []

        for item in items {
            switch prepareItem(item, geometry: geometry, options: options) {
            case .success(let prepared):
                preparedByID.append(prepared)
            case .failure(let reason):
                refusals.append(Refusal(id: "refuse-\(item.id)", itemID: item.id, itemName: item.name, reason: reason))
            }
        }

        // 3. Emit strips and verify barcode quiet zones + decoding on the post-edge-loss raster.
        // If any placed item fails quiet-zone or decode verification, refuse it cleanly and repack
        // so emitted strips never contain a broken QR or barcode.
        var activePrepared = preparedByID
        var strips: [EmittedStrip] = []

        for _ in 0..<(preparedByID.count + 1) {
            if activePrepared.isEmpty {
                strips = []
                break
            }
            let built = buildStrips(from: activePrepared, geometry: geometry, options: options)
            let verification = verifyBarcodes(in: built, prepared: activePrepared, geometry: geometry, decoder: decoder)
            if verification.failedItems.isEmpty {
                strips = verification.verifiedStrips
                break
            }
            var failedIDs = Set<String>()
            for failure in verification.failedItems {
                if failedIDs.insert(failure.itemID).inserted {
                    refusals.append(Refusal(id: "barcode-\(failure.itemID)", itemID: failure.itemID, itemName: failure.itemName, reason: failure.reason))
                }
            }
            activePrepared.removeAll { failedIDs.contains($0.item.id) }
        }

        let comparison = buildComparison(items: items, placedPrepared: activePrepared, strips: strips, geometry: geometry, options: options)
        let cutOrientation = buildCutOrientationSummary(options: options, geometry: geometry, strips: strips)
        let feedSummary = buildFeedDirectionSummary(options: options, geometry: geometry)
        let accessibility = buildAccessibilitySummary(options: options, geometry: geometry, strips: strips, refusals: refusals, comparison: comparison, cutOrientation: cutOrientation, feedSummary: feedSummary)

        return Plan(
            options: options,
            geometry: geometry,
            strips: strips,
            refusals: refusals,
            dieCutRestriction: nil,
            comparison: comparison,
            cutOrientationSummary: cutOrientation,
            feedDirectionSummary: feedSummary,
            accessibilitySummary: accessibility
        )
    }

    // MARK: Exact 1:1 Dot Helpers

    /// Exact 90° clockwise 1:1 dot rotation: source `(x, y)` in `w × h` moves to `(h - 1 - y, x)` in `h × w`.
    public static func rotateClockwise90(_ bitmap: Bitmap) -> Bitmap {
        Bitmap(width: bitmap.height, height: bitmap.width) { nx, ny in
            bitmap[ny, bitmap.height - 1 - nx]
        }
    }

    static func rotateClockwise90(_ rect: DotRect, inSize size: (width: Int, height: Int)) -> DotRect {
        DotRect(x: size.height - (rect.y + rect.h), y: rect.x, w: rect.h, h: rect.w)
    }

    static func rotateClockwise90(_ side: ScanPreflight.Side) -> ScanPreflight.Side {
        switch side {
        case .top: return .right
        case .right: return .bottom
        case .bottom: return .left
        case .left: return .top
        }
    }

    /// Build a `BarcodeRequirement` from a decoded barcode observation (e.g. Apple Vision),
    /// snapping the bounding box to the exact dark ink dots inside `bitmap`.
    public static func barcodeRequirement(from code: ScanPreflight.DecodedCode,
                                          in bitmap: Bitmap) -> BarcodeRequirement? {
        guard bitmap.width > 0, bitmap.height > 0, let box = code.boundingBox else { return nil }
        let x0 = max(0, min(bitmap.width - 1, box.x))
        let y0 = max(0, min(bitmap.height - 1, box.y))
        let x1 = max(x0 + 1, min(bitmap.width, box.x + box.w))
        let y1 = max(y0 + 1, min(bitmap.height, box.y + box.h))
        var minX = x1, minY = y1, maxX = -1, maxY = -1
        for y in y0..<y1 {
            for x in x0..<x1 where bitmap[x, y] {
                minX = min(minX, x); maxX = max(maxX, x)
                minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        var refined = (maxX >= minX && maxY >= minY)
            ? DotRect(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1)
            : DotRect(x: x0, y: y0, w: x1 - x0, h: y1 - y0)

        // Barcode detectors (such as Apple Vision) can return a bounding box inset by 1–2 dots
        // inside a QR finder pattern or outer bar. Expand outward into contiguous dark dots
        // (stopping immediately at the blank quiet zone) to snap to exact module bounds.
        let maxExpand = 4
        var steps = 0
        var expanded = true
        while expanded && steps < maxExpand {
            expanded = false
            if refined.x > 0 && (refined.y..<refined.bottom).contains(where: { bitmap[refined.x - 1, $0] }) {
                refined = DotRect(x: refined.x - 1, y: refined.y, w: refined.w + 1, h: refined.h)
                expanded = true
            }
            if refined.right < bitmap.width && (refined.y..<refined.bottom).contains(where: { bitmap[refined.right, $0] }) {
                refined = DotRect(x: refined.x, y: refined.y, w: refined.w + 1, h: refined.h)
                expanded = true
            }
            if refined.y > 0 && (refined.x..<refined.right).contains(where: { bitmap[$0, refined.y - 1] }) {
                refined = DotRect(x: refined.x, y: refined.y - 1, w: refined.w, h: refined.h + 1)
                expanded = true
            }
            if refined.bottom < bitmap.height && (refined.x..<refined.right).contains(where: { bitmap[$0, refined.bottom] }) {
                refined = DotRect(x: refined.x, y: refined.y, w: refined.w, h: refined.h + 1)
                expanded = true
            }
            steps += 1
        }

        switch code.kind {
        case .qr:
            let minModules = (try? QRCode.encode(text: code.payload, ecc: .low).size) ?? 21
            let moduleDots = max(1, min(refined.w, refined.h) / max(21, minModules))
            return BarcodeRequirement(
                kind: .qr,
                payload: code.payload,
                symbolRect: refined,
                moduleDots: moduleDots
            )
        case .code128:
            let estimatedModules = (try? Code128.symbol(code.payload, moduleDots: 1))
                .map { max(1, $0.width - 2 * ScanPreflight.code128QuietZoneModules) } ?? 35
            let horizontal = refined.w >= refined.h
            let majorSpan = horizontal ? refined.w : refined.h
            let moduleDots = max(1, majorSpan / max(1, estimatedModules))
            let sides: [ScanPreflight.Side] = horizontal ? [.left, .right] : [.top, .bottom]
            return BarcodeRequirement(
                kind: .code128,
                payload: code.payload,
                symbolRect: refined,
                moduleDots: moduleDots,
                checkedSides: sides
            )
        }
    }

    /// Build a compact 1:1 micro-label bitmap (for two-up resistor/drawer/herb tags or tests).
    /// Never scales; optional QR includes its full 4-module quiet zone.
    public static func microLabelBitmap(text: String,
                                        heightDots: Int = 38,
                                        minWidthDots: Int = 112,
                                        qrPayload: String? = nil,
                                        framed: Bool = false) throws -> Bitmap {
        let clampedH = max(minimumLaneHeightDots, min(headDots, heightDots))
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedQR = qrPayload?.trimmingCharacters(in: .whitespacesAndNewlines)

        var qrCode: QRCode?
        var qrModuleDots = 1
        var qrBoxSide = 0
        if let trimmedQR, !trimmedQR.isEmpty {
            let code = try QRCode.encode(text: trimmedQR, ecc: .low)
            let needed = code.size + ScanPreflight.qrQuietZoneModules * 2
            guard needed <= clampedH else {
                throw LabelError.barcode("QR code (\(needed) dots with quiet zone) does not fit inside \(clampedH) dots.")
            }
            qrCode = code
            qrModuleDots = max(1, clampedH / needed)
            qrBoxSide = (code.size + ScanPreflight.qrQuietZoneModules * 2) * qrModuleDots
        }

        let font = BitmapFont.bold
        let padY = framed ? 4 : 2
        let textAvailH = max(8, clampedH - padY * 2)
        let face = font.faces.reversed().first { $0.lineHeight <= textAvailH } ?? font.faces[0]
        let textW = trimmedText.isEmpty ? 0 : face.width(of: trimmedText)
        let leftPad = framed ? 5 : 3
        let rightPad = framed ? 5 : 3
        let qrGap = (qrCode != nil && textW > 0) ? 4 : 0
        let contentW = leftPad + qrBoxSide + qrGap + textW + rightPad
        let width = max(minWidthDots, contentW)

        var canvas = Canvas(width: width, height: clampedH)
        if framed {
            canvas.box(x: 0, y: 0, w: width, h: clampedH, thickness: 1)
        }
        var cursorX = leftPad
        if let code = qrCode {
            let quiet = ScanPreflight.qrQuietZoneModules * qrModuleDots
            let qrTop = (clampedH - qrBoxSide) / 2
            let symX = cursorX + quiet
            let symY = qrTop + quiet
            for y in 0..<code.size {
                for x in 0..<code.size where code.module(x, y) {
                    canvas.fill(x: symX + x * qrModuleDots, y: symY + y * qrModuleDots, w: qrModuleDots, h: qrModuleDots)
                }
            }
            cursorX += qrBoxSide + qrGap
        }
        if !trimmedText.isEmpty {
            let textAreaW = max(1, width - cursorX - rightPad)
            let tx = qrCode == nil ? cursorX + max(0, (textAreaW - textW) / 2) : cursorX
            let baseline = (clampedH - face.lineHeight) / 2 + face.ascent
            canvas.text(trimmedText, face: face, x: tx, baseline: baseline)
        }
        return canvas.bitmap
    }

    // MARK: Preparation

    private struct PreparedItem {
        let item: Item
        let bitmap: Bitmap
        let rotation: Rotation
        let barcodes: [BarcodeRequirement]
    }

    private struct ExpandedSlot {
        let prepared: PreparedItem
        let copyIndex: Int
        let totalCopies: Int
    }

    private struct Column {
        let top: ExpandedSlot
        let bottom: ExpandedSlot?
        var width: Int { max(top.prepared.bitmap.width, bottom?.prepared.bitmap.width ?? 0) }
    }

    private static func prepareItem(_ item: Item,
                                    geometry: Geometry,
                                    options: Options) -> Result<PreparedItem, RefusalReason> {
        if let restriction = item.restriction { return .failure(restriction) }
        guard item.bitmap.width > 0, item.bitmap.height > 0,
              let ink = ImageTools.inkBounds(item.bitmap) else {
            return .failure(.emptyBitmap)
        }

        // Preserve full bitmap for photos or when trimming is disabled.
        // For designed canvases with blank outer paper, trim only blank rows/columns outside
        // both ink and every barcode's required quiet-zone halo.
        let effectiveBitmap: Bitmap
        let effectiveBarcodes: [BarcodeRequirement]

        if item.contentKind != .photo && item.allowsTrimBlankMargin {
            var keep = DotRect(x: ink.x, y: ink.y, w: ink.w, h: ink.h)
            for barcode in item.barcodes {
                let lq = barcode.checkedSides.contains(.left) ? barcode.quietZoneDots : 0
                let rq = barcode.checkedSides.contains(.right) ? barcode.quietZoneDots : 0
                let tq = barcode.checkedSides.contains(.top) ? barcode.quietZoneDots : 0
                let bq = barcode.checkedSides.contains(.bottom) ? barcode.quietZoneDots : 0
                let rx0 = max(0, barcode.symbolRect.x - lq)
                let ry0 = max(0, barcode.symbolRect.y - tq)
                let rx1 = min(item.bitmap.width, barcode.symbolRect.right + rq)
                let ry1 = min(item.bitmap.height, barcode.symbolRect.bottom + bq)
                if rx1 > rx0 && ry1 > ry0 {
                    keep = keep.union(DotRect(x: rx0, y: ry0, w: rx1 - rx0, h: ry1 - ry0))
                }
            }
            effectiveBitmap = crop(item.bitmap, to: keep)
            effectiveBarcodes = item.barcodes.map { b in
                BarcodeRequirement(
                    kind: b.kind,
                    payload: b.payload,
                    symbolRect: DotRect(x: b.symbolRect.x - keep.x, y: b.symbolRect.y - keep.y, w: b.symbolRect.w, h: b.symbolRect.h),
                    moduleDots: b.moduleDots,
                    quietZoneDots: b.quietZoneDots,
                    checkedSides: b.checkedSides
                )
            }
        } else {
            effectiveBitmap = item.bitmap
            effectiveBarcodes = item.barcodes
        }

        let uprightFitsH = effectiveBitmap.height <= geometry.maxLaneHeight
        let uprightFitsW = effectiveBitmap.width <= geometry.maxSlotWidthDots

        if uprightFitsH && uprightFitsW {
            return .success(PreparedItem(item: item, bitmap: effectiveBitmap, rotation: .upright, barcodes: effectiveBarcodes))
        }

        let rotatedFitsH = effectiveBitmap.width <= geometry.maxLaneHeight
        let rotatedFitsW = effectiveBitmap.height <= geometry.maxSlotWidthDots

        if options.allowRotation && item.allowsRotation && rotatedFitsH && rotatedFitsW {
            let rotatedBitmap = rotateClockwise90(effectiveBitmap)
            let srcSize = (width: effectiveBitmap.width, height: effectiveBitmap.height)
            let rotatedBarcodes = effectiveBarcodes.map { b in
                BarcodeRequirement(
                    kind: b.kind,
                    payload: b.payload,
                    symbolRect: rotateClockwise90(b.symbolRect, inSize: srcSize),
                    moduleDots: b.moduleDots,
                    quietZoneDots: b.quietZoneDots,
                    checkedSides: b.checkedSides.map(rotateClockwise90)
                )
            }
            return .success(PreparedItem(item: item, bitmap: rotatedBitmap, rotation: .clockwise90, barcodes: rotatedBarcodes))
        }

        if !uprightFitsH {
            if options.mode == .twoUp {
                return .failure(.tooTallForTwoUp(
                    itemWidth: effectiveBitmap.width,
                    itemHeight: effectiveBitmap.height,
                    maxLaneHeight: geometry.maxLaneHeight,
                    wouldFitRotated: item.allowsRotation && rotatedFitsH && rotatedFitsW,
                    contentKind: item.contentKind
                ))
            }
            return .failure(.tooTallForHead(
                itemWidth: effectiveBitmap.width,
                itemHeight: effectiveBitmap.height,
                printableHeight: geometry.printableHeight,
                contentKind: item.contentKind
            ))
        }

        let minCanvasWidth = geometry.firstColumnX + effectiveBitmap.width + geometry.cutClearanceDots + 1 + geometry.edgeLoss.right
        let requiredMM = LabelLayout.lengthMM(forWidth: minCanvasWidth)
        return .failure(.exceedsMaxStripLength(requiredMM: requiredMM, maxStripLengthMM: options.maxStripLengthMM))
    }

    private static func crop(_ bitmap: Bitmap, to rect: DotRect) -> Bitmap {
        Bitmap(width: rect.w, height: rect.h) { x, y in
            bitmap[rect.x + x, rect.y + y]
        }
    }

    // MARK: Column Packing & Emitted Raster

    private static func buildStrips(from prepared: [PreparedItem],
                                    geometry: Geometry,
                                    options: Options) -> [EmittedStrip] {
        var slots: [ExpandedSlot] = []
        for p in prepared {
            for copy in 1...p.item.copies {
                slots.append(ExpandedSlot(prepared: p, copyIndex: copy, totalCopies: p.item.copies))
            }
        }
        guard !slots.isEmpty else { return [] }

        var columns: [Column] = []
        if options.mode == .twoUp {
            var idx = 0
            while idx < slots.count {
                let top = slots[idx]
                let bottom = (idx + 1 < slots.count) ? slots[idx + 1] : nil
                columns.append(Column(top: top, bottom: bottom))
                idx += 2
            }
        } else {
            columns = slots.map { Column(top: $0, bottom: nil) }
        }

        // Partition columns into bounded strips <= options.maxStripLengthMM.
        var stripColumns: [[Column]] = []
        var current: [Column] = []
        var cursorX = geometry.firstColumnX

        for col in columns {
            let nextEnd = (current.isEmpty ? geometry.firstColumnX : cursorX + geometry.cutChannelDots) + col.width
            let minCanvasW = nextEnd + geometry.cutClearanceDots + 1 + geometry.edgeLoss.right
            let candidateMM = LabelLayout.lengthMM(forWidth: minCanvasW)
            if !current.isEmpty && candidateMM > options.maxStripLengthMM {
                stripColumns.append(current)
                current = [col]
                cursorX = geometry.firstColumnX + col.width
            } else {
                cursorX = nextEnd
                current.append(col)
            }
        }
        if !current.isEmpty { stripColumns.append(current) }

        let totalStrips = stripColumns.count
        return stripColumns.enumerated().map { offset, cols in
            renderStrip(
                index: offset + 1,
                totalStrips: totalStrips,
                columns: cols,
                geometry: geometry,
                options: options
            )
        }
    }

    private static func renderStrip(index: Int,
                                    totalStrips: Int,
                                    columns: [Column],
                                    geometry: Geometry,
                                    options: Options) -> EmittedStrip {
        var colXs: [Int] = []
        var cursorX = geometry.firstColumnX
        for (i, col) in columns.enumerated() {
            if i > 0 { cursorX += geometry.cutChannelDots }
            colXs.append(cursorX)
            cursorX += col.width
        }
        let trailingCutX = cursorX + geometry.cutClearanceDots
        let minCanvasWidth = trailingCutX + 1 + geometry.edgeLoss.right
        let lengthMM = LabelLayout.lengthMM(forWidth: minCanvasWidth)
        let canvasWidth = lengthMM * dotsPerMM

        var canvas = Canvas(width: canvasWidth, height: headDots)
        var cutGuides: [CutGuide] = []
        var placements: [Placement] = []

        // 1. Accessible printable feed-direction marker tab (strictly inside printable bounds).
        if let feedRect = geometry.feedMarkerRect {
            drawFeedDirectionMarker(on: &canvas, rect: feedRect, geometry: geometry)
        }

        // 2. Leading vertical cut guide (separates feed tab or leading edge from Column 1).
        drawVerticalCutLine(on: &canvas, x: geometry.leadingCutX, geometry: geometry)
        cutGuides.append(CutGuide(
            id: "strip-\(index)-cut-lead",
            axis: .crossCut,
            coordinate: geometry.leadingCutX,
            start: geometry.printableTop,
            end: geometry.printableBottom - 1,
            description: options.includeFeedMarkers
                ? "Trim off leading feed-direction tab at \(mmText(dots: geometry.leadingCutX))"
                : "Leading edge cut guide at \(mmText(dots: geometry.leadingCutX))"
        ))

        // 3. Place each column's labels 1:1 and draw vertical cross-cut guides after each column.
        for (colOffset, col) in columns.enumerated() {
            let colX = colXs[colOffset]
            let colNumber = colOffset + 1

            let topSlot = col.top
            let topY: Int
            let topLane: Lane
            if options.mode == .twoUp {
                topLane = .top
                topY = geometry.topLaneY + (geometry.maxLaneHeight - topSlot.prepared.bitmap.height) / 2
            } else {
                topLane = .full
                topY = geometry.printableTop + (geometry.printableHeight - topSlot.prepared.bitmap.height) / 2
            }
            canvas.draw(topSlot.prepared.bitmap, x: colX, y: topY)
            placements.append(Placement(
                id: "s\(index)-c\(colNumber)-\(topLane.rawValue)-\(topSlot.prepared.item.id)-\(topSlot.copyIndex)",
                itemID: topSlot.prepared.item.id,
                itemName: topSlot.prepared.item.name,
                copyIndex: topSlot.copyIndex,
                totalCopies: topSlot.totalCopies,
                stripIndex: index,
                columnIndex: colNumber,
                lane: topLane,
                rotation: topSlot.prepared.rotation,
                rect: DotRect(x: colX, y: topY, w: topSlot.prepared.bitmap.width, h: topSlot.prepared.bitmap.height),
                sourceWidth: topSlot.prepared.item.bitmap.width,
                sourceHeight: topSlot.prepared.item.bitmap.height,
                verifiedBarcodes: topSlot.prepared.barcodes.map(\.payload)
            ))

            if let bottomSlot = col.bottom, let bottomLaneY = geometry.bottomLaneY {
                let bottomY = bottomLaneY + (geometry.maxLaneHeight - bottomSlot.prepared.bitmap.height) / 2
                canvas.draw(bottomSlot.prepared.bitmap, x: colX, y: bottomY)
                placements.append(Placement(
                    id: "s\(index)-c\(colNumber)-bottom-\(bottomSlot.prepared.item.id)-\(bottomSlot.copyIndex)",
                    itemID: bottomSlot.prepared.item.id,
                    itemName: bottomSlot.prepared.item.name,
                    copyIndex: bottomSlot.copyIndex,
                    totalCopies: bottomSlot.totalCopies,
                    stripIndex: index,
                    columnIndex: colNumber,
                    lane: .bottom,
                    rotation: bottomSlot.prepared.rotation,
                    rect: DotRect(x: colX, y: bottomY, w: bottomSlot.prepared.bitmap.width, h: bottomSlot.prepared.bitmap.height),
                    sourceWidth: bottomSlot.prepared.item.bitmap.width,
                    sourceHeight: bottomSlot.prepared.item.bitmap.height,
                    verifiedBarcodes: bottomSlot.prepared.barcodes.map(\.payload)
                ))
            }

            let cutX = colX + col.width + geometry.cutClearanceDots
            drawVerticalCutLine(on: &canvas, x: cutX, geometry: geometry)
            cutGuides.append(CutGuide(
                id: "strip-\(index)-cut-col-\(colNumber)",
                axis: .crossCut,
                coordinate: cutX,
                start: geometry.printableTop,
                end: geometry.printableBottom - 1,
                description: colOffset + 1 == columns.count
                    ? "Trailing cross-cut after column \(colNumber) at \(mmText(dots: cutX))"
                    : "Cross-cut between column \(colNumber) and column \(colNumber + 1) at \(mmText(dots: cutX))"
            ))
        }

        // 4. Horizontal centre lengthwise slit guide for two-up strips (distinct dot-dash pattern).
        if options.mode == .twoUp, let cutY = geometry.horizontalCutY {
            drawHorizontalCutLine(on: &canvas, y: cutY, startX: geometry.leadingCutX, endX: trailingCutX)
            // Emphasise column intersections with crisp 3-dot crosshairs along the centre slit.
            for guide in cutGuides where guide.axis == .crossCut {
                for dy in -1...1 {
                    canvas.set(guide.coordinate, cutY + dy)
                }
                for dx in -1...1 {
                    let cx = guide.coordinate + dx
                    if cx >= geometry.leadingCutX && cx <= trailingCutX {
                        canvas.set(cx, cutY)
                    }
                }
            }
            cutGuides.insert(CutGuide(
                id: "strip-\(index)-cut-lengthwise",
                axis: .lengthwise,
                coordinate: cutY,
                start: geometry.leadingCutX,
                end: trailingCutX,
                description: "Lengthwise centre slit separating Top and Bottom lanes at row \(cutY) (\(mmText(dots: cutY)) from top)"
            ), at: 0)
        }

        let bitmap = canvas.bitmap
        let layout = LabelLayout(labelLengthMM: lengthMM, profile: options.profile)
        let printed = (try? layout.printedDots(for: bitmap)) ?? bitmap
        let warnings = layout.warnings(for: bitmap)

        let placedCount = placements.count
        let modeTag = options.mode == .twoUp ? "2-up" : "1-row"
        let stripName = totalStrips > 1
            ? "Nested strip \(index)/\(totalStrips) (\(modeTag) · \(placedCount) \(placedCount == 1 ? "label" : "labels"))"
            : "Nested strip (\(modeTag) · \(placedCount) \(placedCount == 1 ? "label" : "labels"))"

        let totalContentWidth = columns.reduce(0) { $0 + $1.width }
        let overheadDots = max(0, canvasWidth - totalContentWidth - geometry.edgeLoss.left - geometry.edgeLoss.right)

        return EmittedStrip(
            index: index,
            name: stripName,
            lengthMM: lengthMM,
            bitmap: bitmap,
            printedDots: printed,
            layoutWarnings: warnings,
            placements: placements,
            cutGuides: cutGuides,
            feedMarkerRect: geometry.feedMarkerRect,
            requiredTape: .continuous,
            cutAndMarkerOverheadDots: overheadDots
        )
    }

    /// Accessible, colour-independent feed-direction header block inside printable bounds:
    /// - Asymmetric solid TOP-corner triangle + "TOP" text (unambiguous top vs bottom edge)
    /// - Bold left-pointing arrow `←` toward `x = 0` (the end exiting the printer first)
    /// - Bold "FEED" text + "2-UP" / scissor-entry notch on two-up strips
    private static func drawFeedDirectionMarker(on canvas: inout Canvas, rect: DotRect, geometry: Geometry) {
        let x0 = rect.x
        let top = rect.y
        let bottom = rect.bottom
        let smallBold = BitmapFont.bold.face(atMost: 12)

        // Asymmetric solid corner triangle at top-left so TOP vs BOTTOM is unmistakable visually and by corner trim.
        let tri = 9
        for dy in 0..<tri {
            let run = tri - dy
            canvas.fill(x: x0, y: top + 1 + dy, w: run, h: 1)
        }
        // "TOP" beside the corner triangle.
        canvas.text("TOP", face: smallBold, x: x0 + tri + 2, baseline: top + 2 + smallBold.ascent)

        // Bold left-pointing feed arrow centred vertically in the middle band.
        let arrowCY = top + rect.h / 2 - 4
        let tipX = x0 + 2
        // Filled arrowhead pointing left (`<`)
        for dx in 0..<10 {
            let halfH = min(8, dx)
            canvas.fill(x: tipX + dx, y: arrowCY - halfH, w: 1, h: halfH * 2 + 1)
        }
        // Solid shaft extending right, leaving clear margin before the two-up scissor notch.
        canvas.fill(x: tipX + 10, y: arrowCY - 2, w: max(8, rect.w - 20), h: 5)

        // "FEED" caption below the arrow, strictly inside printable bottom.
        let feedW = smallBold.width(of: "FEED")
        let feedX = x0 + max(0, (rect.w - feedW) / 2)
        let feedTop = min(bottom - smallBold.lineHeight - 2, arrowCY + 12)
        canvas.text("FEED", face: smallBold, x: feedX, baseline: feedTop + smallBold.ascent)

        // In two-up mode, add a scissor-entry chevron pointing right at the centre lengthwise cut row.
        if let cutY = geometry.horizontalCutY {
            let notchRight = rect.right - 1
            for step in 0..<4 {
                canvas.set(notchRight - step, cutY - step)
                canvas.set(notchRight - step, cutY + step)
            }
            // Bottom alignment bar (short horizontal rule, visually distinct from the solid TOP triangle).
            canvas.fill(x: x0, y: bottom - 3, w: 10, h: 2)
        }
    }

    /// Vertical cross-cut guide: 5-dot dashes, 3-dot gaps, with 4-dot solid edge ticks at top and bottom.
    private static func drawVerticalCutLine(on canvas: inout Canvas, x: Int, geometry: Geometry) {
        let top = geometry.printableTop
        let bottom = geometry.printableBottom
        guard bottom > top else { return }

        // Solid edge ticks at both printable ends for easy scissors/blade registration.
        let tick = min(4, (bottom - top) / 4)
        canvas.fill(x: x, y: top, w: 1, h: tick)
        canvas.fill(x: x, y: bottom - tick, w: 1, h: tick)

        // Dashed vertical body.
        var y = top + tick + 3
        let limit = bottom - tick - 2
        while y < limit {
            let len = min(5, limit - y)
            canvas.fill(x: x, y: y, w: 1, h: len)
            y += 8
        }
    }

    /// Horizontal lengthwise slit guide: 2-dot dashes, 2-dot gaps (distinct from vertical 5/3 cross-cuts).
    private static func drawHorizontalCutLine(on canvas: inout Canvas, y: Int, startX: Int, endX: Int) {
        var x = startX
        while x <= endX {
            let len = min(2, endX - x + 1)
            canvas.fill(x: x, y: y, w: len, h: 1)
            x += 4
        }
    }

    // MARK: Barcode Quiet-Zone & Decode Verification

    private struct BarcodeFailure {
        let itemID: String
        let itemName: String
        let reason: RefusalReason
    }

    private static func verifyBarcodes(in strips: [EmittedStrip],
                                       prepared: [PreparedItem],
                                       geometry: Geometry,
                                       decoder: (any BarcodeDecoder)?) -> (verifiedStrips: [EmittedStrip], failedItems: [BarcodeFailure]) {
        let byID = Dictionary(uniqueKeysWithValues: prepared.map { ($0.item.id, $0) })
        var failures: [BarcodeFailure] = []

        for strip in strips {
            let printed = strip.printedDots
            let edge = geometry.edgeLoss
            let crossCuts = strip.cutGuides.filter { $0.axis == .crossCut }.map(\.coordinate).sorted()

            for placement in strip.placements {
                guard let prep = byID[placement.itemID], !prep.barcodes.isEmpty else { continue }

                // 1. Check strict quiet-zone clearance on the post-edge-loss strip raster.
                var itemFailed = false
                for barcode in prep.barcodes {
                    let placedRect = DotRect(
                        x: placement.rect.x + barcode.symbolRect.x,
                        y: placement.rect.y + barcode.symbolRect.y,
                        w: barcode.symbolRect.w,
                        h: barcode.symbolRect.h
                    )
                    if let qzProblem = quietZoneProblem(for: barcode, placedRect: placedRect, on: printed, edgeLoss: edge) {
                        failures.append(BarcodeFailure(
                            itemID: placement.itemID,
                            itemName: placement.itemName,
                            reason: .qrQuietZoneCompromised(payload: barcode.payload, detail: qzProblem)
                        ))
                        itemFailed = true
                        break
                    }
                }
                if itemFailed { continue }

                // 2. If a decoder is provided (Apple Vision on macOS, or synthetic decoder in unit tests),
                // verify every barcode decodes from the exact physical cut-out bounded by the cut marks.
                if let decoder {
                    let leftCut = crossCuts.last { $0 < placement.rect.x } ?? (edge.left - 1)
                    let rightCut = crossCuts.first { $0 >= placement.rect.right } ?? (printed.width - edge.right)
                    let cutX0 = max(edge.left, leftCut + 1)
                    let cutX1 = min(printed.width - edge.right, rightCut)
                    let cutY0: Int
                    let cutY1: Int
                    switch placement.lane {
                    case .full:
                        cutY0 = geometry.printableTop
                        cutY1 = geometry.printableBottom
                    case .top:
                        cutY0 = geometry.printableTop
                        cutY1 = geometry.horizontalCutY ?? geometry.printableBottom
                    case .bottom:
                        cutY0 = (geometry.horizontalCutY ?? geometry.printableTop) + 1
                        cutY1 = geometry.printableBottom
                    }
                    guard cutX1 > cutX0, cutY1 > cutY0 else {
                        failures.append(BarcodeFailure(
                            itemID: placement.itemID,
                            itemName: placement.itemName,
                            reason: .qrDecodeFailed(payload: prep.barcodes[0].payload, detail: "Cut-out region is empty.")
                        ))
                        continue
                    }
                    let cutout = crop(printed, to: DotRect(x: cutX0, y: cutY0, w: cutX1 - cutX0, h: cutY1 - cutY0))
                    do {
                        let decoded = try decoder.decode(cutout)
                        for barcode in prep.barcodes {
                            let matched = decoded.contains { $0.kind == barcode.kind && $0.payload == barcode.payload }
                            if !matched {
                                failures.append(BarcodeFailure(
                                    itemID: placement.itemID,
                                    itemName: placement.itemName,
                                    reason: .qrDecodeFailed(
                                        payload: barcode.payload,
                                        detail: "\(decoder.engineName) did not recover the expected \(barcode.kind.displayName) payload from the cut-out strip region."
                                    )
                                ))
                                break
                            }
                        }
                    } catch {
                        failures.append(BarcodeFailure(
                            itemID: placement.itemID,
                            itemName: placement.itemName,
                            reason: .qrDecodeFailed(payload: prep.barcodes[0].payload, detail: "\(error)")
                        ))
                    }
                }
            }
        }
        return (strips, failures)
    }

    private static func quietZoneProblem(for barcode: BarcodeRequirement,
                                         placedRect: DotRect,
                                         on printed: Bitmap,
                                         edgeLoss: EdgeLoss) -> String? {
        let qz = barcode.quietZoneDots
        let lq = barcode.checkedSides.contains(.left) ? qz : 0
        let rq = barcode.checkedSides.contains(.right) ? qz : 0
        let tq = barcode.checkedSides.contains(.top) ? qz : 0
        let bq = barcode.checkedSides.contains(.bottom) ? qz : 0

        let minX = edgeLoss.left
        let maxX = printed.width - edgeLoss.right
        let minY = edgeLoss.top
        let maxY = printed.height - edgeLoss.bottom

        if placedRect.x < minX || placedRect.right > maxX || placedRect.y < minY || placedRect.bottom > maxY {
            return "Symbol ink extends into the unprintable edge-loss area."
        }
        if placedRect.x - lq < minX {
            return "Leading quiet zone has \(placedRect.x - minX) clear dots; requires \(lq)."
        }
        if placedRect.right + rq > maxX {
            return "Trailing quiet zone has \(maxX - placedRect.right) clear dots; requires \(rq)."
        }
        if placedRect.y - tq < minY {
            return "Top quiet zone has \(placedRect.y - minY) clear dots; requires \(tq)."
        }
        if placedRect.bottom + bq > maxY {
            return "Bottom quiet zone has \(maxY - placedRect.bottom) clear dots; requires \(bq)."
        }

        let haloX0 = placedRect.x - lq
        let haloX1 = placedRect.right + rq
        let haloY0 = placedRect.y - tq
        let haloY1 = placedRect.bottom + bq
        for y in haloY0..<haloY1 {
            for x in haloX0..<haloX1 {
                if x >= placedRect.x && x < placedRect.right && y >= placedRect.y && y < placedRect.bottom {
                    continue
                }
                if printed[x, y] {
                    return "Nearby ink or cut mark intrudes into the \(qz)-dot quiet zone at dot (\(x), \(y))."
                }
            }
        }
        return nil
    }

    // MARK: Comparison & Accessible Summaries

    private static func buildComparison(items: [Item],
                                        placedPrepared: [PreparedItem],
                                        strips: [EmittedStrip],
                                        geometry: Geometry,
                                        options: Options) -> Comparison {
        let placedIDs = Set(placedPrepared.map(\.item.id))
        let placedItems = items.filter { placedIDs.contains($0.id) }
        let refusedCopies = items.filter { !placedIDs.contains($0.id) }.reduce(0) { $0 + $1.copies }

        let separateEstimate = QueuePlan.estimate(
            placedItems.map { .init(lengthMM: $0.separateLengthMM, copies: $0.copies) },
            gapMM: options.gapMM
        )
        let stripEstimate = QueuePlan.estimate(
            strips.map { .init(lengthMM: $0.lengthMM, copies: 1) },
            gapMM: 0
        )

        let savedMM = separateEstimate.tapeMM - stripEstimate.tapeMM
        let savedPct: Double = separateEstimate.tapeMM > 0
            ? (Double(savedMM) / Double(separateEstimate.tapeMM)) * 100.0
            : 0.0

        let endLossPerJob = geometry.edgeLoss.left + geometry.edgeLoss.right
        let separateEdgeDots = separateEstimate.labels * endLossPerJob
        let stripEdgeDots = stripEstimate.labels * endLossPerJob
        let overheadDots = strips.reduce(0) { $0 + $1.cutAndMarkerOverheadDots }
        let fewerStarts = max(0, separateEstimate.labels - stripEstimate.labels)

        let shortage: Int? = options.remainingRollMM.flatMap { rem in
            stripEstimate.tapeMM > rem ? stripEstimate.tapeMM - rem : nil
        }

        let notice: String?
        if strips.isEmpty {
            notice = nil
        } else if savedMM < 0 {
            notice = "Cut marks and feed markers add \(-savedMM) mm to emitted raster length compared with separate QueuePlan lengths; this layout still reduces separate print starts from \(separateEstimate.labels) to \(stripEstimate.labels)."
        } else if savedMM == 0 {
            notice = "Emitted raster length equals separate printing (\(stripEstimate.tapeMM) mm), while combining \(separateEstimate.labels) separate print starts into \(stripEstimate.labels)."
        } else {
            notice = nil
        }

        return Comparison(
            placedLabels: separateEstimate.labels,
            refusedLabels: refusedCopies,
            separateJobCount: separateEstimate.labels,
            stripJobCount: stripEstimate.labels,
            separateTapeMM: separateEstimate.tapeMM,
            stripTapeMM: stripEstimate.tapeMM,
            savedTapeMM: savedMM,
            savedPercent: savedPct,
            separateEdgeLossHorizontalDots: separateEdgeDots,
            stripEdgeLossHorizontalDots: stripEdgeDots,
            edgeLossVerticalDots: geometry.edgeLoss.top + geometry.edgeLoss.bottom,
            cutAndMarkerOverheadDots: overheadDots,
            fewerPrintStarts: fewerStarts,
            remainingRollMM: options.remainingRollMM,
            rollShortageMM: shortage,
            honestNotice: notice
        )
    }

    private static func buildCutOrientationSummary(options: Options,
                                                   geometry: Geometry,
                                                   strips: [EmittedStrip]) -> String {
        guard !strips.isEmpty else {
            return "No printable strip generated."
        }
        let clearanceMM = String(format: "%.2f", Double(geometry.cutClearanceDots) / Double(dotsPerMM))
        switch options.mode {
        case .twoUp:
            let step1 = options.includeFeedMarkers
                ? "1) Trim off the leading FEED tab along the first vertical dashed line. "
                : ""
            let nextN = options.includeFeedMarkers ? 2 : 1
            return "\(step1)\(nextN)) Slit lengthwise along the centre dot-dash line (row \(geometry.horizontalCutY ?? 48), \(clearanceMM) mm clear each side) to separate Top and Bottom rows. \(nextN + 1)) Cross-cut at each vertical dashed tick between columns."
        case .singleRow:
            let step1 = options.includeFeedMarkers
                ? "1) Trim off the leading FEED tab along the first vertical dashed line. 2) "
                : "1) "
            return "\(step1)Cross-cut straight across the tape at each vertical dashed line (\(clearanceMM) mm clear each side of the cut)."
        }
    }

    private static func buildFeedDirectionSummary(options: Options, geometry: Geometry) -> String {
        let edge = geometry.edgeLoss
        let base = "Tape exits leading-end first (left-to-right on preview; x = 0 prints first). Active \(options.profile.rawValue) profile reserves \(edge.top) top / \(edge.bottom) bottom unprintable rows and \(edge.left) leading / \(edge.right) trailing unprintable end dots."
        if options.includeFeedMarkers {
            return base + " Printable leading tab shows a solid TOP-corner triangle, a left-pointing FEED arrow, and a vertical trim line."
        }
        return base + " Printable feed-direction tab is turned off; a leading vertical cut line marks x = \(geometry.leadingCutX)."
    }

    private static func buildAccessibilitySummary(options: Options,
                                                  geometry: Geometry,
                                                  strips: [EmittedStrip],
                                                  refusals: [Refusal],
                                                  comparison: Comparison,
                                                  cutOrientation: String,
                                                  feedSummary: String) -> String {
        var parts: [String] = []
        parts.append("\(options.mode.title) on continuous tape (\(options.profile.rawValue) profile).")
        if strips.isEmpty {
            parts.append("No strips can be staged.")
        } else {
            let stripWord = strips.count == 1 ? "strip" : "strips"
            parts.append("\(strips.count) \(stripWord) totalling \(comparison.stripTapeMM) mm for \(comparison.placedLabels) placed labels (separate printing: \(comparison.separateTapeMM) mm).")
            if comparison.savedTapeMM > 0 {
                parts.append("Saves \(comparison.savedTapeMM) mm (\(String(format: "%.0f", comparison.savedPercent))%).")
            }
        }
        if !refusals.isEmpty {
            parts.append("\(refusals.count) \(refusals.count == 1 ? "item" : "items") refused.")
        }
        parts.append(feedSummary)
        parts.append("Cutting order: \(cutOrientation)")
        return parts.joined(separator: " ")
    }

    private static func emptyPlan(options: Options,
                                  geometry: Geometry,
                                  items: [Item],
                                  dieCutRestriction: String?,
                                  refusals: [Refusal]) -> Plan {
        let totalCopies = items.reduce(0) { $0 + $1.copies }
        let comparison = Comparison(
            placedLabels: 0,
            refusedLabels: totalCopies,
            separateJobCount: 0,
            stripJobCount: 0,
            separateTapeMM: 0,
            stripTapeMM: 0,
            savedTapeMM: 0,
            savedPercent: 0,
            separateEdgeLossHorizontalDots: 0,
            stripEdgeLossHorizontalDots: 0,
            edgeLossVerticalDots: geometry.edgeLoss.top + geometry.edgeLoss.bottom,
            cutAndMarkerOverheadDots: 0,
            fewerPrintStarts: 0,
            remainingRollMM: options.remainingRollMM,
            rollShortageMM: nil,
            honestNotice: nil
        )
        let feedSummary = buildFeedDirectionSummary(options: options, geometry: geometry)
        let cutOrientation = dieCutRestriction ?? "No printable strip generated."
        let accessibility = buildAccessibilitySummary(
            options: options,
            geometry: geometry,
            strips: [],
            refusals: refusals,
            comparison: comparison,
            cutOrientation: cutOrientation,
            feedSummary: feedSummary
        )
        return Plan(
            options: options,
            geometry: geometry,
            strips: [],
            refusals: refusals,
            dieCutRestriction: dieCutRestriction,
            comparison: comparison,
            cutOrientationSummary: cutOrientation,
            feedDirectionSummary: feedSummary,
            accessibilitySummary: accessibility
        )
    }

    private static func mmText(dots: Int) -> String {
        String(format: "%.1f mm", Double(dots) / Double(dotsPerMM))
    }
}
