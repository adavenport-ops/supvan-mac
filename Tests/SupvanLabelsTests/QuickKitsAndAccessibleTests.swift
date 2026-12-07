import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

final class QuickKitsAndAccessibleTests: XCTestCase {

    // MARK: Idea 19 — Accessible Large Print & QR-Linked Inventory

    func testLargePrintStarterRendersAt64PxWithZeroWarningsAndPassesLegibilityGuard() throws {
        let template = try XCTUnwrap(StarterTemplates.named("large-print"))
        let sample = try XCTUnwrap(template.sample)
        let rendered = try Renderer.render(template, record: sample)
        XCTAssertEqual(rendered.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).warnings(for: rendered.bitmap), [])

        let filled = try template.filled(with: sample)
        let textLayer = try XCTUnwrap(filled.elements.compactMap { element -> Template.Element.Text? in
            if case .text(let t) = element { return t }
            return nil
        }.first)
        XCTAssertGreaterThanOrEqual(AccessibleLabel.resolvedTextSize(for: textLayer), 64)
        XCTAssertEqual(try AccessibleLabel.legibilityWarnings(for: template, record: sample), [])
    }

    func testLargePrintQRInventoryStarterRendersCleanlyAndPassesLegibilityGuard() throws {
        let template = try XCTUnwrap(StarterTemplates.named("large-print-qr"))
        let sample = try XCTUnwrap(template.sample)
        XCTAssertEqual(template.fields, ["qr", "item", "detail"])

        let rendered = try Renderer.render(template, record: sample)
        XCTAssertEqual(rendered.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).warnings(for: rendered.bitmap), [])
        XCTAssertEqual(try AccessibleLabel.legibilityWarnings(for: template, record: sample), [])

        // Verify printed orientation bar and QR layer exist inside eSeries printable margins.
        let hasOrientationBar = template.elements.contains { element in
            if case .box(let b) = element { return b.fill == true && b.x >= 2 && b.y >= 2 && b.h >= 80 }
            return false
        }
        let hasQR = template.elements.contains { element in
            if case .qr(let q) = element { return q.size >= 80 && q.y >= 2 }
            return false
        }
        XCTAssertTrue(hasOrientationBar)
        XCTAssertTrue(hasQR)
    }

    func testLegibilityGuardFlagsSub16PxTextAndPasses16PxOrLarger() throws {
        let small = Template(name: "Small", lengthMM: 40, elements: [
            .text(.init(x: 8, y: 8, w: 300, h: 40, text: "Tiny note", size: 12, weight: .regular)),
        ])
        let warnings = try AccessibleLabel.legibilityWarnings(for: small)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("12 px"))

        let legible = Template(name: "Legible", lengthMM: 40, elements: [
            .text(.init(x: 8, y: 8, w: 300, h: 40, text: "Clear note", size: 16, weight: .regular)),
        ])
        XCTAssertEqual(try AccessibleLabel.legibilityWarnings(for: legible), [])
    }

    func testAccessibleLargePrintBuilderVariantsRenderWithoutEdgeLoss() throws {
        let variants = [
            AccessibleLabel.largePrintTemplate("OATS"),
            AccessibleLabel.largePrintTemplate("OATS", inverted: true),
            AccessibleLabel.largePrintTemplate("IBUPROFEN", detail: "200 mg", qr: "https://home.local/inv/med-01"),
            AccessibleLabel.largePrintTemplate("BIN A-1", qr: "Spoken note for shelf A", inverted: true),
        ]
        for template in variants {
            let rendered = try Renderer.render(template)
            XCTAssertEqual(rendered.warnings, [], template.name)
            XCTAssertEqual(LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).warnings(for: rendered.bitmap), [], template.name)
            XCTAssertEqual(try AccessibleLabel.legibilityWarnings(for: template), [], template.name)
        }
    }

    // MARK: Idea 22 — Multiline Quick Label, :icon Lookup & Explicit URL-to-QR Paste

    func testQuickLabelMultilineNormalizationAndCap() throws {
        XCTAssertEqual(QuickLabel.normalizedLines("Line 1\r\nLine 2\rLine 3\nLine 4"), ["Line 1", "Line 2", "Line 3"])
        XCTAssertEqual(QuickLabel.normalizedText("A\r\nB\r\nC\r\nD"), "A\nB\nC")

        let template = QuickLabel.template("Router\r\nCloset B\r\nDo not unplug")
        let rendered = try Renderer.render(template)
        XCTAssertEqual(rendered.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).warnings(for: rendered.bitmap), [])
    }

    func testQuickLabelCompanionQRAndIconLayoutsRenderCleanly() throws {
        let qrWithText = QuickLabel.template("Router\nAdmin", qr: "https://router.local/admin")
        XCTAssertEqual(qrWithText.elements.count, 2)
        let r1 = try Renderer.render(qrWithText)
        XCTAssertEqual(r1.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: qrWithText.lengthMM, profile: .eSeries).warnings(for: r1.bitmap), [])

        let qrOnly = QuickLabel.template("", qr: "https://example.com")
        XCTAssertEqual(qrOnly.elements.count, 1)
        let r2 = try Renderer.render(qrOnly)
        XCTAssertEqual(r2.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: qrOnly.lengthMM, profile: .eSeries).warnings(for: r2.bitmap), [])

        let iconAndQR = QuickLabel.template("Wi-Fi", icon: "wifi", qr: "WIFI:T:WPA;S:Studio;P:secret;;")
        XCTAssertEqual(iconAndQR.elements.count, 3)
        let r3 = try Renderer.render(iconAndQR)
        XCTAssertEqual(r3.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: iconAndQR.lengthMM, profile: .eSeries).warnings(for: r3.bitmap), [])
    }

    func testQuickLabelIconTokenParsingIgnoresURLsAndTimestamps() {
        let token = QuickLabel.activeIconToken(in: "Router :wifi")
        XCTAssertEqual(token?.query, "wifi")
        XCTAssertEqual(QuickLabel.removingIconToken(token!, from: "Router :wifi"), "Router")

        let multilineToken = QuickLabel.activeIconToken(in: "Desk\n:cable")
        XCTAssertEqual(multilineToken?.query, "cable")
        XCTAssertEqual(QuickLabel.removingIconToken(multilineToken!, from: "Desk\n:cable"), "Desk\n")

        XCTAssertNotNil(QuickLabel.iconSuggestions(for: "NAS :router", limit: 5))
        XCTAssertNil(QuickLabel.activeIconToken(in: "https://router.local"))
        XCTAssertNil(QuickLabel.activeIconToken(in: "Meeting 12:30"))
        XCTAssertNil(QuickLabel.activeIconToken(in: "Short :a"))
    }

    func testQuickLabelSmartPasteClassificationAndExplicitURLToQR() throws {
        let urlSuggestion = QuickLabel.classifyPaste("  https://www.example.com/setlist  ")
        if case .url(let url) = urlSuggestion.kind {
            XCTAssertEqual(url.absoluteString, "https://www.example.com/setlist")
        } else {
            return XCTFail("Expected .url, got \(urlSuggestion.kind)")
        }
        XCTAssertEqual(urlSuggestion.qrPayload, "https://www.example.com/setlist")
        XCTAssertEqual(urlSuggestion.suggestedTitle, "example.com/setlist")

        let wifiSuggestion = QuickLabel.classifyPaste("WIFI:T:WPA;S:Studio-5G;P:secret;;")
        XCTAssertEqual(wifiSuggestion.kind, .wifi(ssid: "Studio-5G", payload: "WIFI:T:WPA;S:Studio-5G;P:secret;;"))
        XCTAssertEqual(wifiSuggestion.suggestedTitle, "Wi-Fi\nStudio-5G")
        XCTAssertEqual(wifiSuggestion.qrPayload, "WIFI:T:WPA;S:Studio-5G;P:secret;;")

        let multiSuggestion = QuickLabel.classifyPaste("Jordan Lee\r\n1200 Main St\r\nPortland, OR")
        XCTAssertEqual(multiSuggestion.kind, .multiline(["Jordan Lee", "1200 Main St", "Portland, OR"]))
        XCTAssertNil(multiSuggestion.qrPayload)

        let plainSuggestion = QuickLabel.classifyPaste("Spare cables")
        XCTAssertEqual(plainSuggestion.kind, .plainText("Spare cables"))
        XCTAssertNil(plainSuggestion.qrPayload)

        let qrTemplate = try XCTUnwrap(QuickLabel.urlQRTemplate(for: "https://router.local/admin"))
        let rendered = try Renderer.render(qrTemplate)
        XCTAssertEqual(rendered.warnings, [])
        XCTAssertEqual(LabelLayout(labelLengthMM: qrTemplate.lengthMM, profile: .eSeries).warnings(for: rendered.bitmap), [])

        XCTAssertNil(QuickLabel.urlQRTemplate(for: "Not a link"))
        XCTAssertNil(QuickLabel.urlQRTemplate(for: "file:///etc/hosts"))
        XCTAssertNil(QuickLabel.urlQRTemplate(for: "https://example.com with spaces"))
    }

    // MARK: Idea 23 — Household Kits (Cable Pairs, Spice Rack, Breaker Panel)

    func testCablePairsKitGeneratesOrderedPairedFlagsAndExactTapeEstimate() throws {
        let pairs = HouseholdKits.parseCablePairs("""
            NAS-01 eth0 -> SW1 p7
            Router WAN → Modem
            Desk USB-C | Dock
            Monitor DP, GPU 1
            Audio L -> Interface 1
            Audio R -> Interface 2
            """)
        XCTAssertEqual(pairs.count, 6)

        let plan = try HouseholdKits.cablePairs(pairs, lengthMM: 70, copiesPerEnd: 1)
        XCTAssertEqual(plan.requiredTape, .continuous)
        XCTAssertEqual(plan.items.count, 12)
        XCTAssertEqual(plan.items[0].name, "NAS-01 eth0 -> SW1 p7 (End A)")
        XCTAssertEqual(plan.items[1].name, "SW1 p7 -> NAS-01 eth0 (End B)")
        XCTAssertEqual(plan.items[2].name, "Router WAN -> Modem (End A)")
        XCTAssertEqual(plan.items[3].name, "Modem -> Router WAN (End B)")

        let estimate = plan.estimate(gapMM: 0)
        XCTAssertEqual(estimate, QueuePlan.Estimate(labels: 12, tapeMM: 840, seconds: nil))

        let doubled = try HouseholdKits.cablePairs(Array(pairs.prefix(2)), lengthMM: 70, copiesPerEnd: 2)
        XCTAssertEqual(doubled.estimate(gapMM: 3), QueuePlan.Estimate(labels: 8, tapeMM: 584, seconds: nil))

        let labels = try plan.renderAll()
        XCTAssertEqual(labels.count, 12)
        XCTAssertNotEqual(labels[0].bitmap, labels[1].bitmap, "End A and End B swap inverted local emphasis and destination")
        for label in labels {
            XCTAssertEqual(label.warnings, [], label.name)
            XCTAssertEqual(label.bitmap.width, 70 * 8, label.name)
            XCTAssertEqual(LabelLayout(labelLengthMM: 70, profile: .eSeries).warnings(for: label.bitmap), [], label.name)
        }
    }

    func testCablePairsValidationRejectsIncompleteInputs() {
        XCTAssertThrowsError(try HouseholdKits.cablePairs([]))
        XCTAssertThrowsError(try HouseholdKits.cablePairs([.init(endA: "NAS", endB: "")]))
        XCTAssertThrowsError(try HouseholdKits.cablePairs([.init(endA: "A", endB: "B")], lengthMM: 30))
        XCTAssertThrowsError(try HouseholdKits.cablePairs([.init(endA: "A", endB: "B")], copiesPerEnd: 0))
    }

    func testSpiceRackKitLocksSingleSharedFontSizeAcrossShortAndLongNames() throws {
        let names = ["Salt", "Smoked Paprika", "Oregano", "Ground Coriander", "Chili"]
        let plan = try HouseholdKits.spiceRack(names: names, lengthMM: 45, framed: true, inverted: false, uppercase: false)
        let sharedSize = try XCTUnwrap(plan.sharedFontSize)
        XCTAssertGreaterThanOrEqual(sharedSize, 16)
        XCTAssertEqual(plan.items.map(\.name), names)
        XCTAssertEqual(plan.estimate(gapMM: 0), QueuePlan.Estimate(labels: 5, tapeMM: 225, seconds: nil))

        for item in plan.items {
            let textSizes = item.template.elements.compactMap { element -> Int? in
                if case .text(let t) = element { return t.size }
                return nil
            }
            XCTAssertEqual(textSizes, [sharedSize], "Every jar must lock to the same font size: \(item.name)")
        }

        for label in try plan.renderAll() {
            XCTAssertEqual(label.warnings, [], label.name)
            XCTAssertEqual(LabelLayout(labelLengthMM: 45, profile: .eSeries).warnings(for: label.bitmap), [], label.name)
        }

        // Inverted uppercase variant also stays clean on eSeries.
        let inverted = try HouseholdKits.spiceRack(names: ["Salt", "Turmeric"], lengthMM: 45, framed: false, inverted: true, uppercase: true)
        for label in try inverted.renderAll() {
            XCTAssertEqual(label.warnings, [], label.name)
            XCTAssertEqual(LabelLayout(labelLengthMM: 45, profile: .eSeries).warnings(for: label.bitmap), [], label.name)
        }
    }

    func testBreakerPanelKitAlternatesAlignmentAndLocksTitleFontSize() throws {
        let circuits: [HouseholdKits.BreakerCircuit] = [
            .init(number: 1, title: "Kitchen Outlets", detail: "20A GFCI"),
            .init(number: 2, title: "Master Bedroom", detail: "15A"),
            .init(number: 3, title: "Oven", detail: "40A"),
            .init(number: 4, title: "Office", detail: "15A"),
        ]
        let plan = try HouseholdKits.breakerPanel(circuits, lengthMM: 50, alignment: .alternatingTwoColumn)
        let sharedSize = try XCTUnwrap(plan.sharedFontSize)
        XCTAssertEqual(plan.items.count, 4)
        XCTAssertEqual(plan.items.map(\.role), ["Left", "Right", "Left", "Right"])
        XCTAssertEqual(plan.estimate(gapMM: 0), QueuePlan.Estimate(labels: 4, tapeMM: 200, seconds: nil))

        // Verify odd/even mirroring: badge flips from left to right and title alignment mirrors.
        func badgeX(_ template: Template) -> Int? {
            template.elements.compactMap { element -> Int? in
                if case .text(let t) = element, t.invert == true { return t.x }
                return nil
            }.first
        }
        func titleElement(_ template: Template) -> Template.Element.Text? {
            template.elements.compactMap { element -> Template.Element.Text? in
                if case .text(let t) = element, t.invert != true, t.weight == .bold { return t }
                return nil
            }.first
        }

        XCTAssertEqual(badgeX(plan.items[0].template), 4)
        XCTAssertEqual(titleElement(plan.items[0].template)?.align, .left)
        XCTAssertEqual(badgeX(plan.items[1].template), 50 * 8 - 4 - 68)
        XCTAssertEqual(titleElement(plan.items[1].template)?.align, .right)

        for item in plan.items {
            XCTAssertEqual(titleElement(item.template)?.size, sharedSize)
        }

        for label in try plan.renderAll() {
            XCTAssertEqual(label.warnings, [], label.name)
            XCTAssertEqual(LabelLayout(labelLengthMM: 50, profile: .eSeries).warnings(for: label.bitmap), [], label.name)
        }
    }
}
