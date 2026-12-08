import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class NestedStripTests: XCTestCase {

    // MARK: Synthetic Fixture Helpers

    /// Deterministic patterned micro-label fixture with distinctive asymmetric corners and stripes
    /// so every single dot can be verified bit-for-bit in the emitted strip raster.
    private func patternedBitmap(width: Int, height: Int, seed: Int) -> Bitmap {
        Bitmap(width: width, height: height) { x, y in
            // Top-left 2x2 anchor, bottom-right 1x1 anchor, and unique interior stripes
            if x < 2 && y < 2 { return true }
            if x == width - 1 && y == height - 1 { return true }
            if y == 4 && x >= 4 && x < width - 4 { return (x + seed) % 3 != 0 }
            if x == 5 + (seed % 5) && y >= 6 && y < height - 3 { return y % 2 == 0 }
            return false
        }
    }

    /// Build a Version 1 QR bitmap (`21 x 21` dark modules) with exact configurable quiet zone.
    private func qrFixture(payload: String,
                           moduleDots: Int = 1,
                           quietZoneDots: Int = 4,
                           intrudeAtQuietOffset: (dx: Int, dy: Int)? = nil) throws -> (bitmap: Bitmap, requirement: NestedStrip.BarcodeRequirement) {
        let code = try QRCode.encode(text: payload, ecc: .low)
        let symSide = code.size * moduleDots
        let total = symSide + quietZoneDots * 2
        var canvas = Canvas(width: total, height: total)
        for y in 0..<code.size {
            for x in 0..<code.size where code.module(x, y) {
                canvas.fill(x: quietZoneDots + x * moduleDots, y: quietZoneDots + y * moduleDots, w: moduleDots, h: moduleDots)
            }
        }
        if let intrude = intrudeAtQuietOffset {
            canvas.set(quietZoneDots + intrude.dx, quietZoneDots + intrude.dy, true)
        }
        let rect = DotRect(x: quietZoneDots, y: quietZoneDots, w: symSide, h: symSide)
        let req = NestedStrip.BarcodeRequirement(kind: .qr, payload: payload, symbolRect: rect, moduleDots: moduleDots)
        return (canvas.bitmap, req)
    }

    // MARK: Fit & Exact Emitted Raster

    func testTwoUpFitAndExactEmittedRasterBitForBit() {
        let b1 = patternedBitmap(width: 120, height: 36, seed: 1)
        let b2 = patternedBitmap(width: 104, height: 34, seed: 2)
        let b3 = patternedBitmap(width: 112, height: 38, seed: 3)
        let b4 = patternedBitmap(width: 96, height: 32, seed: 4)
        let bitmaps = ["m1": b1, "m2": b2, "m3": b3, "m4": b4]

        let items = [
            NestedStrip.Item(id: "m1", name: "10kΩ", bitmap: b1, separateLengthMM: 20, allowsTrimBlankMargin: false),
            NestedStrip.Item(id: "m2", name: "4.7kΩ", bitmap: b2, separateLengthMM: 20, allowsTrimBlankMargin: false),
            NestedStrip.Item(id: "m3", name: "1kΩ", bitmap: b3, separateLengthMM: 20, allowsTrimBlankMargin: false),
            NestedStrip.Item(id: "m4", name: "220Ω", bitmap: b4, separateLengthMM: 20, allowsTrimBlankMargin: false),
        ]

        let plan = NestedStrip.plan(items, options: .init(mode: .twoUp, profile: .eSeries, cutClearanceDots: 4))
        XCTAssertTrue(plan.allPlaced, "Unexpected refusals: \(plan.refusals)")
        XCTAssertNil(plan.dieCutRestriction)
        XCTAssertEqual(plan.strips.count, 1)

        let strip = plan.strips[0]
        XCTAssertEqual(strip.requiredTape, .continuous)
        XCTAssertEqual(strip.bitmap.height, headDots)
        XCTAssertEqual(strip.bitmap.width, strip.lengthMM * dotsPerMM)
        XCTAssertEqual(strip.layoutWarnings, [], "Emitted strip must stay completely clear of eSeries edgeLoss")
        XCTAssertEqual(strip.printedDots, strip.bitmap, "Every dot on the emitted strip must reach tape")
        XCTAssertEqual(strip.placements.count, 4)

        // Verify 2 columns x 2 lanes in deterministic order.
        XCTAssertEqual(strip.placements.map(\.columnIndex), [1, 1, 2, 2])
        XCTAssertEqual(strip.placements.map(\.lane), [.top, .bottom, .top, .bottom])

        // Verify every single placed pixel matches its native input bitmap bit-for-bit.
        for placement in strip.placements {
            let expected = bitmaps[placement.itemID]!
            XCTAssertEqual(placement.rect.w, expected.width)
            XCTAssertEqual(placement.rect.h, expected.height)
            for y in 0..<expected.height {
                for x in 0..<expected.width {
                    XCTAssertEqual(
                        strip.bitmap[placement.rect.x + x, placement.rect.y + y],
                        expected[x, y],
                        "Dot mismatch for \(placement.itemID) at local (\(x), \(y))"
                    )
                }
            }
        }

        // Verify horizontal centre cut line and blank cut-clearance bands above and below it.
        let cutY = try! XCTUnwrap(plan.geometry.horizontalCutY)
        XCTAssertEqual(cutY, 48)
        let leadCutX = plan.geometry.leadingCutX
        let trailCutX = strip.cutGuides.filter { $0.axis == .crossCut }.map(\.coordinate).max()!
        let horizontalInkedCount = (leadCutX...trailCutX).filter { strip.bitmap[$0, cutY] }.count
        XCTAssertGreaterThan(horizontalInkedCount, 20, "Centre lengthwise cut guide must be visibly inked")

        // Verify 4 clear blank rows immediately above and below the centre cut line inside column content.
        for placement in strip.placements {
            for x in placement.rect.x..<placement.rect.right {
                for dy in 1...4 {
                    XCTAssertFalse(strip.bitmap[x, cutY - dy], "Ink intruded into upper cut clearance at (\(x), \(cutY - dy))")
                    XCTAssertFalse(strip.bitmap[x, cutY + dy], "Ink intruded into lower cut clearance at (\(x), \(cutY + dy))")
                }
            }
        }

        // Verify vertical cross-cut lines have 4 blank columns on both sides of each placed slot.
        let crossCuts = strip.cutGuides.filter { $0.axis == .crossCut }.map(\.coordinate).sorted()
        XCTAssertEqual(crossCuts.count, 3, "Expected leading cut, mid-column cut, and trailing cut")
        for cutX in crossCuts {
            let cutDots = (plan.geometry.printableTop..<plan.geometry.printableBottom).filter { strip.bitmap[cutX, $0] }.count
            XCTAssertGreaterThan(cutDots, 20, "Vertical cut line at x=\(cutX) must be visibly inked")
            for placement in strip.placements {
                XCTAssertTrue(
                    cutX <= placement.rect.x - 4 || cutX >= placement.rect.right + 4,
                    "Vertical cut \(cutX) violated 4-dot clearance for \(placement.itemName) (\(placement.rect))"
                )
            }
        }

        // Verify accessible feed-direction marker tab exists, is inside printable bounds, and is asymmetric top vs bottom.
        let feedRect = try! XCTUnwrap(strip.feedMarkerRect)
        XCTAssertGreaterThanOrEqual(feedRect.x, plan.geometry.edgeLoss.left)
        XCTAssertTrue(strip.bitmap[feedRect.x, feedRect.y + 1], "TOP corner triangle must ink top-left of feed tab")
        XCTAssertFalse(strip.bitmap[feedRect.x + 15, feedRect.bottom - 2], "Bottom of feed tab must remain visually distinct from TOP triangle")
    }

    func testG15ProfileHonoursStricterEdgeLossAndLaneHeight() {
        let fitsBoth = patternedBitmap(width: 100, height: 38, seed: 1)
        let fitsESeriesOnly = patternedBitmap(width: 100, height: 41, seed: 2)

        let items = [
            NestedStrip.Item(id: "ok", name: "38-dot tag", bitmap: fitsBoth, separateLengthMM: 18, allowsTrimBlankMargin: false),
            NestedStrip.Item(id: "tall", name: "41-dot tag", bitmap: fitsESeriesOnly, separateLengthMM: 18, allowsTrimBlankMargin: false),
        ]

        let ePlan = NestedStrip.plan(items, options: .init(mode: .twoUp, profile: .eSeries, cutClearanceDots: 4))
        XCTAssertTrue(ePlan.allPlaced)
        XCTAssertEqual(ePlan.geometry.maxLaneHeight, 42)
        XCTAssertEqual(ePlan.strips[0].layoutWarnings, [])

        let gPlan = NestedStrip.plan(items, options: .init(mode: .twoUp, profile: .g15, cutClearanceDots: 4))
        XCTAssertEqual(gPlan.geometry.maxLaneHeight, 39)
        XCTAssertEqual(gPlan.strips.count, 1)
        XCTAssertEqual(gPlan.strips[0].placements.map(\.itemID), ["ok"])
        XCTAssertEqual(gPlan.strips[0].layoutWarnings, [], "G15 strip must stay clear of 4-row / 16-col edge loss")
        XCTAssertEqual(gPlan.strips[0].printedDots, gPlan.strips[0].bitmap)

        // Verify zero ink in G15's 4 top/bottom rows and 16 leading/trailing columns.
        let gBitmap = gPlan.strips[0].bitmap
        for y in 0..<headDots {
            for x in 0..<gBitmap.width where gBitmap[x, y] {
                XCTAssertTrue((4..<92).contains(y), "Ink leaked into G15 vertical edge loss at y=\(y)")
                XCTAssertTrue((16..<(gBitmap.width - 16)).contains(x), "Ink leaked into G15 horizontal edge loss at x=\(x)")
            }
        }

        XCTAssertEqual(gPlan.refusals.count, 1)
        if case .tooTallForTwoUp(_, let h, let maxH, _, _) = gPlan.refusals[0].reason {
            XCTAssertEqual(h, 41)
            XCTAssertEqual(maxH, 39)
        } else {
            XCTFail("Expected tooTallForTwoUp refusal on g15, got \(gPlan.refusals[0].reason)")
        }
    }

    // MARK: Refusal Guards (No Photo Scaling, Clearances, Max Strip Length, Die-Cut)

    func testRefusalsForOversizedPhotoInsufficientClearanceAndMaxStripLength() {
        let photo = patternedBitmap(width: 160, height: 70, seed: 7)
        let photoItem = NestedStrip.Item(id: "p1", name: "Studio photo", bitmap: photo, separateLengthMM: 22, contentKind: .photo)

        // 1. Photo refused in two-up (never scaled!), fits untouched 1:1 in single-row.
        let twoUp = NestedStrip.plan([photoItem], options: .init(mode: .twoUp, profile: .eSeries, allowRotation: true))
        XCTAssertFalse(twoUp.canStage)
        XCTAssertEqual(twoUp.refusals.count, 1)
        if case .tooTallForTwoUp(let w, let h, _, let wouldFitRotated, let kind) = twoUp.refusals[0].reason {
            XCTAssertEqual(w, 160)
            XCTAssertEqual(h, 70)
            XCTAssertFalse(wouldFitRotated)
            XCTAssertEqual(kind, .photo)
            XCTAssertTrue(twoUp.refusals[0].message.contains("never scaled"))
        } else {
            XCTFail("Expected photo refusal in two-up")
        }

        let singleRow = NestedStrip.plan([photoItem], options: .init(mode: .singleRow, profile: .eSeries))
        XCTAssertTrue(singleRow.allPlaced)
        let placed = singleRow.strips[0].placements[0]
        XCTAssertEqual(placed.rect.w, 160, "Photo width must stay exact 1:1")
        XCTAssertEqual(placed.rect.h, 70, "Photo height must stay exact 1:1")
        for y in 0..<70 {
            for x in 0..<160 {
                XCTAssertEqual(singleRow.strips[0].bitmap[placed.rect.x + x, placed.rect.y + y], photo[x, y])
            }
        }

        // 2. Photo taller than printable 94-dot head refused even in single-row.
        let giantPhoto = NestedStrip.Item(id: "p2", name: "96-row photo", bitmap: patternedBitmap(width: 120, height: 96, seed: 9), contentKind: .photo)
        let giantPlan = NestedStrip.plan([giantPhoto], options: .init(mode: .singleRow, profile: .eSeries))
        XCTAssertFalse(giantPlan.canStage)
        if case .tooTallForHead(_, let h, let printableH, let kind) = giantPlan.refusals.first?.reason {
            XCTAssertEqual(h, 96)
            XCTAssertEqual(printableH, 94)
            XCTAssertEqual(kind, .photo)
        } else {
            XCTFail("Expected tooTallForHead refusal")
        }

        // 3. Insufficient cut clearance (< 3 dots) or oversized clearance (leaving < 16-dot lane).
        let micro = NestedStrip.Item(id: "s1", name: "Micro", bitmap: patternedBitmap(width: 80, height: 32, seed: 1), allowsTrimBlankMargin: false)
        let tightClearance = NestedStrip.plan([micro], options: .init(mode: .twoUp, cutClearanceDots: 2))
        XCTAssertFalse(tightClearance.canStage)
        if case .insufficientCutClearance(let req, let minDots, _) = tightClearance.refusals.first?.reason {
            XCTAssertEqual(req, 2)
            XCTAssertEqual(minDots, NestedStrip.minimumCutClearanceDots)
        } else {
            XCTFail("Expected insufficientCutClearance for 2 dots")
        }

        let hugeClearance = NestedStrip.plan([micro], options: .init(mode: .twoUp, cutClearanceDots: 35))
        XCTAssertFalse(hugeClearance.canStage)
        if case .insufficientCutClearance = hugeClearance.refusals.first?.reason {} else {
            XCTFail("Expected insufficientCutClearance when lane height drops below minimum")
        }

        // 4. Label wider than maxStripLengthMM is refused.
        let veryWide = NestedStrip.Item(id: "w1", name: "Long banner", bitmap: patternedBitmap(width: 480, height: 32, seed: 5), allowsTrimBlankMargin: false)
        let narrowCap = NestedStrip.plan([veryWide], options: .init(mode: .twoUp, maxStripLengthMM: 50))
        XCTAssertFalse(narrowCap.canStage)
        if case .exceedsMaxStripLength(let requiredMM, let maxMM) = narrowCap.refusals.first?.reason {
            XCTAssertGreaterThan(requiredMM, 50)
            XCTAssertEqual(maxMM, 50)
        } else {
            XCTFail("Expected exceedsMaxStripLength refusal")
        }
    }

    func testDieCutTapeAndDieCutItemRestrictions() {
        let micro = NestedStrip.Item(id: "m1", name: "10kΩ", bitmap: patternedBitmap(width: 100, height: 34, seed: 1), allowsTrimBlankMargin: false)

        let dieCutActive = NestedStrip.plan([micro], options: .init(mode: .twoUp, activeTape: .dieCut))
        XCTAssertFalse(dieCutActive.canStage)
        XCTAssertNotNil(dieCutActive.dieCutRestriction)
        XCTAssertTrue(dieCutActive.strips.isEmpty)
        if case .dieCutTapeNotSupported = dieCutActive.refusals.first?.reason {} else {
            XCTFail("Expected dieCutTapeNotSupported refusal")
        }

        let dieCutItem = NestedStrip.Item(id: "dc1", name: "40x12 Jar", bitmap: patternedBitmap(width: 100, height: 34, seed: 2), requiredTape: .dieCut, allowsTrimBlankMargin: false)
        let mixed = NestedStrip.plan([micro, dieCutItem], options: .init(mode: .twoUp, activeTape: .continuous))
        XCTAssertFalse(mixed.canStage)
        XCTAssertNotNil(mixed.dieCutRestriction)
        XCTAssertTrue(mixed.dieCutRestriction?.contains("40x12 Jar") == true)
    }

    // MARK: Rotation Fixtures

    func testOrthogonalRotationFitWhenEnabledAndRefusalWhenDisabled() {
        // 34 wide x 108 tall vertical tag: too tall for 42-dot lane upright, fits cleanly when rotated 90° clockwise to 108 x 34.
        let verticalTag = patternedBitmap(width: 34, height: 108, seed: 11)
        let item = NestedStrip.Item(id: "v1", name: "Vertical cable tag", bitmap: verticalTag, copies: 2, separateLengthMM: 16, allowsTrimBlankMargin: false)

        let noRotate = NestedStrip.plan([item], options: .init(mode: .twoUp, profile: .eSeries, allowRotation: false))
        XCTAssertFalse(noRotate.canStage)
        if case .tooTallForTwoUp(let w, let h, _, let wouldFitRotated, _) = noRotate.refusals.first?.reason {
            XCTAssertEqual(w, 34)
            XCTAssertEqual(h, 108)
            XCTAssertTrue(wouldFitRotated, "Refusal should advertise that 90° rotation fits")
        } else {
            XCTFail("Expected tooTallForTwoUp when allowRotation is false")
        }

        let withRotate = NestedStrip.plan([item], options: .init(mode: .twoUp, profile: .eSeries, allowRotation: true))
        XCTAssertTrue(withRotate.allPlaced)
        XCTAssertEqual(withRotate.strips.count, 1)
        let strip = withRotate.strips[0]
        XCTAssertEqual(strip.placements.count, 2)
        let expectedRotated = NestedStrip.rotateClockwise90(verticalTag)
        XCTAssertEqual(expectedRotated.width, 108)
        XCTAssertEqual(expectedRotated.height, 34)

        for placement in strip.placements {
            XCTAssertEqual(placement.rotation, .clockwise90)
            XCTAssertEqual(placement.rect.w, 108)
            XCTAssertEqual(placement.rect.h, 34)
            for y in 0..<expectedRotated.height {
                for x in 0..<expectedRotated.width {
                    XCTAssertEqual(
                        strip.bitmap[placement.rect.x + x, placement.rect.y + y],
                        expectedRotated[x, y],
                        "Rotated dot mismatch at (\(x), \(y))"
                    )
                }
            }
        }

        // Item with per-item allowsRotation = false must stay refused even when options.allowRotation = true.
        let lockedItem = NestedStrip.Item(id: "v2", name: "Locked upright", bitmap: verticalTag, allowsTrimBlankMargin: false, allowsRotation: false)
        let lockedPlan = NestedStrip.plan([lockedItem], options: .init(mode: .twoUp, allowRotation: true))
        XCTAssertFalse(lockedPlan.canStage)
        if case .tooTallForTwoUp(_, _, _, let wouldFitRotated, _) = lockedPlan.refusals.first?.reason {
            XCTAssertFalse(wouldFitRotated)
        } else {
            XCTFail("Expected locked upright refusal")
        }
    }

    // MARK: QR Quiet-Zone Preservation & Decoder Refusal

    func testQRQuietZonePreservationAndRefusalOnIntrusionOrDecodeFailure() throws {
        // 1. Valid micro-QR (21x21 + 4-dot quiet zone = 29x29) fits two-up and verifies via decoder.
        let good = try qrFixture(payload: "BIN-01", moduleDots: 1, quietZoneDots: 4)
        let goodItem = NestedStrip.Item(
            id: "qr-ok",
            name: "Bin 01 QR",
            bitmap: good.bitmap,
            copies: 2,
            separateLengthMM: 12,
            contentKind: .barcode,
            barcodes: [good.requirement],
            allowsTrimBlankMargin: false
        )

        let passingDecoder = ClosureBarcodeDecoder(engineName: "SyntheticTestDecoder") { cutout in
            // Verify cutout is non-empty and return expected payload.
            XCTAssertGreaterThanOrEqual(cutout.width, 29)
            XCTAssertGreaterThanOrEqual(cutout.height, 29)
            return [ScanPreflight.DecodedCode(kind: .qr, payload: "BIN-01")]
        }

        let passPlan = NestedStrip.plan([goodItem], options: .init(mode: .twoUp, profile: .eSeries, cutClearanceDots: 4), decoder: passingDecoder)
        XCTAssertTrue(passPlan.allPlaced, "Refusals: \(passPlan.refusals)")
        XCTAssertEqual(passPlan.strips[0].placements.count, 2)
        XCTAssertEqual(passPlan.strips[0].placements[0].verifiedBarcodes, ["BIN-01"])

        // 2. QR with stray ink intruding 2 dots inside its 4-dot quiet zone MUST be refused.
        let intruded = try qrFixture(payload: "BIN-BAD", moduleDots: 1, quietZoneDots: 4, intrudeAtQuietOffset: (dx: -2, dy: 5))
        let badQuietItem = NestedStrip.Item(
            id: "qr-intruded",
            name: "Intruded QR",
            bitmap: intruded.bitmap,
            contentKind: .barcode,
            barcodes: [intruded.requirement],
            allowsTrimBlankMargin: false
        )
        let mixedPlan = NestedStrip.plan([goodItem, badQuietItem], options: .init(mode: .twoUp, profile: .eSeries), decoder: passingDecoder)
        XCTAssertTrue(mixedPlan.canStage, "Valid QR should still pack after bad QR is refused")
        XCTAssertEqual(mixedPlan.strips[0].placements.map(\.itemID), ["qr-ok", "qr-ok"])
        XCTAssertEqual(mixedPlan.refusals.count, 1)
        if case .qrQuietZoneCompromised(let payload, _) = mixedPlan.refusals[0].reason {
            XCTAssertEqual(payload, "BIN-BAD")
        } else {
            XCTFail("Expected qrQuietZoneCompromised, got \(mixedPlan.refusals[0].reason)")
        }

        // 3. Tight QR (zero internal quiet zone) with cutClearanceDots = 3 leaves only 3 dots to cut mark (< 4-dot QR quiet zone) -> refused.
        let tight = try qrFixture(payload: "TIGHT", moduleDots: 1, quietZoneDots: 0)
        let tightItem = NestedStrip.Item(
            id: "qr-tight",
            name: "Tight QR",
            bitmap: tight.bitmap,
            contentKind: .barcode,
            barcodes: [tight.requirement],
            allowsTrimBlankMargin: false
        )
        let tightPlan = NestedStrip.plan([tightItem], options: .init(mode: .twoUp, cutClearanceDots: 3))
        XCTAssertFalse(tightPlan.canStage)
        if case .qrQuietZoneCompromised(let payload, _) = tightPlan.refusals.first?.reason {
            XCTAssertEqual(payload, "TIGHT")
        } else {
            XCTFail("Expected qrQuietZoneCompromised when cut mark enters QR quiet zone")
        }

        // 4. Decoder failing to decode rejects the QR cleanly.
        let failingDecoder = ClosureBarcodeDecoder(engineName: "FailingDecoder") { _ in [] }
        let failDecodePlan = NestedStrip.plan([goodItem], options: .init(mode: .twoUp), decoder: failingDecoder)
        XCTAssertFalse(failDecodePlan.canStage)
        if case .qrDecodeFailed(let payload, _) = failDecodePlan.refusals.first?.reason {
            XCTAssertEqual(payload, "BIN-01")
        } else {
            XCTFail("Expected qrDecodeFailed")
        }
    }

    // MARK: Exact Tape Comparison, Multi-Strip Chunking & Accessibility

    func testExactTapeComparisonMultiStripChunkingAndAccessibility() {
        let micro = patternedBitmap(width: 120, height: 36, seed: 3)
        let item = NestedStrip.Item(id: "res", name: "10kΩ", bitmap: micro, copies: 10, separateLengthMM: 20, allowsTrimBlankMargin: false)

        let plan = NestedStrip.plan([item], options: .init(mode: .twoUp, profile: .eSeries, cutClearanceDots: 4, includeFeedMarkers: true, maxStripLengthMM: 200))
        XCTAssertTrue(plan.allPlaced)
        XCTAssertEqual(plan.strips.count, 1)

        let c = plan.comparison
        XCTAssertEqual(c.placedLabels, 10)
        XCTAssertEqual(c.separateJobCount, 10)
        XCTAssertEqual(c.stripJobCount, 1)
        XCTAssertEqual(c.separateTapeMM, 200)
        XCTAssertEqual(c.stripTapeMM, plan.strips[0].lengthMM)
        XCTAssertEqual(c.savedTapeMM, c.separateTapeMM - c.stripTapeMM)
        XCTAssertGreaterThan(c.savedTapeMM, 80, "10 two-up micro-labels should save substantial tape vs 10 separate 20 mm prints")
        XCTAssertEqual(c.separateEdgeLossHorizontalDots, 30) // 10 * (2 + 1)
        XCTAssertEqual(c.stripEdgeLossHorizontalDots, 3)     // 1 * (2 + 1)
        XCTAssertEqual(c.edgeLossVerticalDots, 3)            // 3 + 0
        XCTAssertEqual(c.fewerPrintStarts, 9)
        XCTAssertNil(c.honestNotice)

        // Multi-strip pagination under a 75 mm cap splits cleanly without omitting any copy.
        let chunked = NestedStrip.plan([item], options: .init(mode: .twoUp, profile: .eSeries, maxStripLengthMM: 75))
        XCTAssertTrue(chunked.allPlaced)
        XCTAssertGreaterThan(chunked.strips.count, 1)
        XCTAssertTrue(chunked.strips.allSatisfy { $0.lengthMM <= 75 })
        XCTAssertEqual(chunked.strips.reduce(0) { $0 + $1.placements.count }, 10)

        // Single label in single-row with feed marker honestly reports negative/zero raster delta.
        let oneItem = NestedStrip.Item(id: "one", name: "Single", bitmap: micro, copies: 1, separateLengthMM: 15, allowsTrimBlankMargin: false)
        let singleOverhead = NestedStrip.plan([oneItem], options: .init(mode: .singleRow, includeFeedMarkers: true))
        XCTAssertTrue(singleOverhead.allPlaced)
        XCTAssertLessThan(singleOverhead.comparison.savedTapeMM, 0)
        XCTAssertNotNil(singleOverhead.comparison.honestNotice)

        // Accessibility & orientation strings cover feed direction, TOP edge, and cut order.
        XCTAssertTrue(plan.feedDirectionSummary.contains("x = 0"))
        XCTAssertTrue(plan.feedDirectionSummary.contains("TOP"))
        XCTAssertTrue(plan.cutOrientationSummary.contains("Slit lengthwise"))
        XCTAssertTrue(plan.accessibilitySummary.contains("Two-up rows"))

        // Disabling feed markers removes the feed tab while retaining the leading cut line.
        let noFeed = NestedStrip.plan([item], options: .init(mode: .twoUp, includeFeedMarkers: false))
        XCTAssertNil(noFeed.strips[0].feedMarkerRect)
        XCTAssertLessThan(noFeed.strips[0].lengthMM, plan.strips[0].lengthMM)
    }
}
