import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class DesignVariantsTests: XCTestCase {
    private let fixedDate = LabelDateContext(
        instant: Date(timeIntervalSince1970: 1_796_600_000),
        timeZone: TimeZone(secondsFromGMT: 0)!
    )

    func testDescriptionVariantsPreserveAllLockedFactsAndGeometryAcrossProfiles() throws {
        let embedded = Bitmap(width: 16, height: 16) { x, y in (x + y) % 2 == 0 }
        let packed = PackedBitmap(embedded)
        let artwork = Template.Element.Image(x: 4, y: 4, bitmap: packed)
        let dateField = LabelDateField(format: .isoDate, daysOffset: 7, remindDaysBefore: 2)
        let qrPayload = " HTTPS://Example.org/A%2fb?x=01+02 "

        let draft = DescriptionDraft(
            title: "Oat Milk",
            subtitle: "Refrigerate",
            qr: qrPayload,
            icon: "home:freezer-safe",
            style: DraftStyle(framed: false, centred: false),
            dateField: dateField,
            embeddedArtwork: artwork
        )
        let blank = Template(name: "Pantry", lengthMM: 75, elements: [], tape: "continuous")

        for profile in ProtocolProfile.allCases {
            let comparison = try DesignVariants.forDescription(
                draft,
                original: blank,
                profile: profile,
                dateContext: fixedDate,
                decoder: nil
            )
            XCTAssertGreaterThanOrEqual(comparison.variants.count, 3, "Expected comparable alternatives on \(profile)")
            XCTAssertTrue(comparison.readDistanceDisclaimer.localizedCaseInsensitiveContains("approximate"))

            var seenBitmaps = Set<[UInt8]>()
            for variant in comparison.variants {
                XCTAssertTrue(variant.verification.allPreserved, "\(variant.title) on \(profile) must preserve all locked facts")
                XCTAssertTrue(seenBitmaps.insert(variant.bitmap.data).inserted, "Variants must be visually distinct")

                // Exact literal title, subtitle, date field (including offset & reminder), QR UTF-8 bytes, icon and artwork bytes.
                let rawTexts = variant.template.elements.compactMap { el -> Template.Element.Text? in
                    if case .text(let t) = el, t.dateField == nil { return t }
                    return nil
                }
                XCTAssertTrue(rawTexts.contains(where: { $0.text == "Oat Milk" }), "\(variant.title): title verbatim")
                XCTAssertTrue(rawTexts.contains(where: { $0.text == "Refrigerate" }), "\(variant.title): subtitle verbatim")

                let dateLayers = variant.template.elements.compactMap { el -> LabelDateField? in
                    if case .text(let t) = el { return t.dateField }
                    return nil
                }
                XCTAssertEqual(dateLayers, [dateField], "\(variant.title): date field with offset and reminder preserved")

                let qrs = variant.template.elements.compactMap { el -> Template.Element.QR? in
                    if case .qr(let q) = el { return q }
                    return nil
                }
                XCTAssertEqual(qrs.count, 1)
                XCTAssertEqual(Array(qrs[0].data.utf8), Array(qrPayload.utf8), "\(variant.title): QR bytes verbatim")

                let icons = variant.template.elements.compactMap { el -> Template.Element.Icon? in
                    if case .icon(let i) = el { return i }
                    return nil
                }
                XCTAssertTrue(icons.contains(where: { $0.name == "home:freezer-safe" }), "\(variant.title): icon preserved")

                let images = variant.template.elements.compactMap { el -> Template.Element.Image? in
                    if case .image(let img) = el { return img }
                    return nil
                }
                XCTAssertEqual(images.map(\.bitmap), [packed], "\(variant.title): embedded artwork bytes verbatim")

                // Verify local Renderer parity, edge-loss safety, and 4-module QR quiet zone.
                let rerendered = try Renderer.render(variant.template, dateContext: fixedDate)
                XCTAssertEqual(variant.bitmap.data, rerendered.bitmap.data)
                XCTAssertEqual(variant.renderWarnings, [], "\(variant.title) on \(profile): \(variant.renderWarnings)")
                XCTAssertEqual(LabelLayout(labelLengthMM: variant.template.lengthMM, profile: profile).warnings(for: rerendered.bitmap), [])
                XCTAssertNotNil(variant.scanReport)
                XCTAssertEqual(variant.scanReport?.status, .pass, "\(variant.title) on \(profile): \(variant.scanWarnings)")
            }
        }
    }

    func testBilingualPairLocksEqualSharedFontSizeAndUsesHyperlegible() throws {
        let draft = DescriptionDraft(
            title: "Red lentils",
            subtitle: "Lentejas rojas",
            qr: "pantry:07"
        )
        let original = Template(name: "Jar", lengthMM: 65, elements: [], tape: "continuous")
        let comparison = try DesignVariants.forDescription(draft, original: original, profile: .eSeries, dateContext: fixedDate)

        let bilingual = try XCTUnwrap(comparison.variants.first { $0.kind == .bilingualPair })
        XCTAssertTrue(bilingual.verification.allPreserved)
        XCTAssertEqual(bilingual.allWarnings, [])

        let langMeasurements = bilingual.textMeasurements.filter { $0.role == "Language 1" || $0.role == "Language 2" }
        XCTAssertEqual(langMeasurements.count, 2)
        XCTAssertEqual(langMeasurements[0].literalText, "Red lentils")
        XCTAssertEqual(langMeasurements[1].literalText, "Lentejas rojas")
        XCTAssertEqual(langMeasurements[0].fontFamily, .hyperlegible)
        XCTAssertEqual(langMeasurements[1].fontFamily, .hyperlegible)
        XCTAssertEqual(langMeasurements[0].resolvedPixelSize, langMeasurements[1].resolvedPixelSize)
        XCTAssertFalse(langMeasurements[0].isClipped)
        XCTAssertFalse(langMeasurements[1].isClipped)
        XCTAssertTrue(bilingual.template.elements.contains { if case .line = $0 { return true }; return false },
                      "Bilingual pair includes a 1-dot horizontal divider")
    }

    func testDistancePresetsReportMeasuredDotHeightsAndExcludeWhenDataDoesNotFit() throws {
        // Case A: Short single word on 50 mm fits Shelf Glance at 64 px Hyperlegible Bold (43-dot 'H' cap).
        let shortDraft = DescriptionDraft(title: "OATS")
        let stock50 = Template(name: "Jar", lengthMM: 50, elements: [], tape: "continuous")
        let fitComp = try DesignVariants.forDescription(shortDraft, original: stock50, profile: .eSeries, dateContext: fixedDate)

        let shelf = try XCTUnwrap(fitComp.variants.first { $0.kind == .distanceShelf })
        let primary = try XCTUnwrap(shelf.primaryTextMeasurement)
        XCTAssertEqual(primary.fontFamily, .hyperlegible)
        XCTAssertEqual(primary.resolvedPixelSize, 64)
        XCTAssertEqual(primary.capHeightDots, 43)
        XCTAssertGreaterThan(primary.inkHeightDots, 35)
        XCTAssertEqual(primary.capHeightMM, 43.0 / 8.0, accuracy: 0.001)
        XCTAssertGreaterThan(primary.approximateReadDistanceMeters, 0.9)
        XCTAssertTrue(primary.approximateReadDistanceLabel.contains("approx."))
        XCTAssertEqual(shelf.allWarnings, [])

        // Case B: Tight 36 mm label with long title + QR cannot honestly reach Shelf Glance (>= 48 px);
        // it must be excluded and explained in unavailablePresets rather than shrinking or substituting text.
        let tightDraft = DescriptionDraft(title: "Organic Rolled Wholegrain Oats", qr: "inv:oats-01")
        let stock36 = Template(name: "Tight", lengthMM: 36, elements: [], tape: "continuous")
        let tightComp = try DesignVariants.forDescription(tightDraft, original: stock36, profile: .eSeries, dateContext: fixedDate)
        XCTAssertNil(tightComp.variants.first { $0.kind == .distanceShelf })
        let excludedShelf = try XCTUnwrap(tightComp.unavailablePresets.first { $0.kind == .distanceShelf })
        XCTAssertFalse(excludedShelf.reason.isEmpty)
        for variant in tightComp.variants {
            XCTAssertTrue(variant.verification.allPreserved)
        }
    }

    func testActualScanWarningsSurfaceFromBarcodeDecoder() throws {
        let draft = DescriptionDraft(title: "Router", qr: "WIFI:S:Home;P:12345678;;")
        let original = Template(name: "Wi-Fi", lengthMM: 60, elements: [], tape: "continuous")

        // Decoder that succeeds on raw bitmap (small height) but fails on bloom bitmap (upscaled 5x height).
        let bloomFailingDecoder = ClosureBarcodeDecoder(engineName: "MockVision") { bitmap in
            if bitmap.height == headDots {
                return [ScanPreflight.DecodedCode(kind: .qr, payload: "WIFI:S:Home;P:12345678;;")]
            }
            return []
        }

        let comp = try DesignVariants.forDescription(
            draft,
            original: original,
            profile: .eSeries,
            dateContext: fixedDate,
            decoder: bloomFailingDecoder
        )
        let balanced = try XCTUnwrap(comp.variants.first { $0.kind == .balanced })
        XCTAssertEqual(balanced.scanReport?.status, .warning)
        XCTAssertFalse(balanced.scanWarnings.isEmpty)
        XCTAssertTrue(balanced.scanWarnings.joined(separator: " ").localizedCaseInsensitiveContains("bloom"))
    }

    func testScopedEditPositionLockedAndReflowPreserveUnselectedLayersAndLockedFacts() throws {
        let stamp = PackedBitmap(Bitmap(width: 12, height: 12) { x, y in x == y || x + y == 11 })
        let dateField = LabelDateField(format: .dayFirst, daysOffset: 14, remindDaysBefore: 3)
        let original = Template(
            name: "Shelf Bin",
            lengthMM: 75,
            elements: [
                .text(.init(x: 12, y: 8, w: 220, h: 46, text: "Oats", size: 24, weight: .bold, fit: true)),
                .text(.init(x: 12, y: 56, w: 220, h: 28, text: "Avena", size: 20, weight: .regular, fit: true)),
                .text(.init(x: 240, y: 56, w: 120, h: 28, text: "", size: 16, weight: .regular, fit: true, dateField: dateField)),
                .icon(.init(x: 370, y: 24, size: 32, name: "wrench")),
                .image(.init(x: 410, y: 36, bitmap: stamp)),
                .qr(.init(x: 460, y: 12, size: 72, data: "bin:42")),
            ],
            tape: "continuous"
        )

        // Mode A: Lock unselected layer positions (select only layer 0).
        let lockedComp = try DesignVariants.forScopedEdit(
            template: original,
            selectedIndices: IndexSet(integer: 0),
            lockUnselectedPositions: true,
            profile: .eSeries,
            dateContext: fixedDate
        )
        XCTAssertEqual(lockedComp.variants.first?.kind, .keepCurrent)
        XCTAssertEqual(lockedComp.variants.first?.template, original)
        XCTAssertGreaterThanOrEqual(lockedComp.variants.count, 3)

        for variant in lockedComp.variants {
            XCTAssertTrue(variant.verification.allPreserved)
            // Every unselected layer (indices 1...5) must remain byte-for-byte identical.
            for idx in 1..<original.elements.count {
                XCTAssertEqual(variant.template.elements[idx], original.elements[idx],
                               "\(variant.title) must not disturb unselected layer \(idx)")
            }
        }

        // Mode B: Whole-label reflow preserving all locked facts verbatim.
        let reflowComp = try DesignVariants.forScopedEdit(
            template: original,
            selectedIndices: IndexSet(integersIn: 0...1),
            lockUnselectedPositions: false,
            profile: .eSeries,
            dateContext: fixedDate
        )
        XCTAssertEqual(reflowComp.variants.first?.kind, .keepCurrent)
        XCTAssertTrue(reflowComp.variants.contains { $0.kind == .bilingualPair })
        XCTAssertTrue(reflowComp.variants.contains { $0.kind == .highContrast })
        for variant in reflowComp.variants {
            XCTAssertTrue(variant.verification.allPreserved, "\(variant.title) must preserve all locked facts")
            XCTAssertTrue(variant.template.elements.contains {
                if case .image(let img) = $0 { return img.bitmap == stamp }
                return false
            }, "\(variant.title) must preserve embedded artwork bytes")
            XCTAssertTrue(variant.template.elements.contains {
                if case .text(let t) = $0 { return t.dateField == dateField }
                return false
            }, "\(variant.title) must preserve date field and reminder")
            XCTAssertTrue(variant.template.elements.contains {
                if case .qr(let q) = $0 { return q.data == "bin:42" }
                return false
            }, "\(variant.title) must preserve QR payload verbatim")
        }
    }

    func testMeasuredDotHeightsRespectFontFamilyAndAccessibilityDescriptionsAreComplete() throws {
        let sans48 = Template.Element.Text(x: 4, y: 4, w: 300, h: 80, text: "H", size: 48, weight: .bold, fit: true, font: .sans)
        let hyper48 = Template.Element.Text(x: 4, y: 4, w: 300, h: 80, text: "H", size: 48, weight: .bold, fit: true, font: .hyperlegible)
        let mSans = DesignVariants.measureText(sans48, layerIndex: 0, role: "Title")
        let mHyper = DesignVariants.measureText(hyper48, layerIndex: 0, role: "Title")
        XCTAssertEqual(mSans.capHeightDots, 35)
        XCTAssertEqual(mHyper.capHeightDots, 33)
        XCTAssertEqual(mSans.inkHeightDots, 35)
        XCTAssertEqual(mHyper.inkHeightDots, 33)
        XCTAssertEqual(AccessibleLabel.resolvedTextSize(for: hyper48), 48)

        let draft = DescriptionDraft(title: "Flour", subtitle: "Harina")
        let comp = try DesignVariants.forDescription(
            draft,
            original: Template(name: "Tin", lengthMM: 55, elements: [], tape: "continuous"),
            profile: .eSeries,
            dateContext: fixedDate
        )
        for variant in comp.variants {
            let desc = variant.accessibilityDescription
            XCTAssertTrue(desc.contains(variant.title), desc)
            XCTAssertTrue(desc.contains("dots"), desc)
            XCTAssertTrue(desc.localizedCaseInsensitiveContains("approximate"), desc)
        }
    }

    func testDescriptionDraftInterpretsDateAdditionsAndRemovalsAndExtractsFromExisting() throws {
        var draft = try DescriptionDraft.interpreting("Label “Soup” with today’s date")
        XCTAssertEqual(draft.title, "Soup")
        XCTAssertEqual(draft.dateField, LabelDateField(format: .isoDate, daysOffset: 0))

        draft = try DescriptionDraft.interpreting("Remove the date", previous: draft)
        XCTAssertEqual(draft.title, "Soup")
        XCTAssertNil(draft.dateField)

        let existing = Template(
            name: "Existing",
            lengthMM: 60,
            elements: [
                .text(.init(x: 8, y: 8, w: 200, h: 40, text: "Lentils", size: 32)),
                .text(.init(x: 8, y: 50, w: 200, h: 24, text: "", size: 16, dateField: .init(format: .isoDate, daysOffset: 5, remindDaysBefore: 1))),
                .qr(.init(x: 360, y: 12, size: 72, data: "jar:12")),
                .icon(.init(x: 280, y: 20, size: 32, name: "home:freezer-safe")),
            ]
        )
        let extracted = try XCTUnwrap(DescriptionDraft.fromExisting(existing, dateContext: fixedDate))
        XCTAssertEqual(extracted.title, "Lentils")
        XCTAssertEqual(extracted.dateField, LabelDateField(format: .isoDate, daysOffset: 5, remindDaysBefore: 1))
        XCTAssertEqual(extracted.qr, "jar:12")
        XCTAssertEqual(extracted.icon, "home:freezer-safe")
    }
}
