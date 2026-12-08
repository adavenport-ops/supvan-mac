import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class PatchPanelStripTests: XCTestCase {
    private let documented = PatchPanelStrip.Spec(ports: 12, pitchHundredthsMM: 1450, printableWidthMM: 12, leadInMM: 1)

    func testMillimetreEntry() {
        XCTAssertEqual(PatchPanelStrip.parseMillimetres("14.5"), 1450)
        XCTAssertEqual(PatchPanelStrip.parseMillimetres(" 12,7 "), 1270)
        XCTAssertEqual(PatchPanelStrip.parseMillimetres("14"), 1400)
        XCTAssertEqual(PatchPanelStrip.parseMillimetres("17.25"), 1725)
        for bad in ["", ".", ".5", "14.", "14.555", "-14", "1e2", "14 mm", "1,2,3", "٣", "1234"] {
            XCTAssertNil(PatchPanelStrip.parseMillimetres(bad), bad)
        }
        XCTAssertEqual(PatchPanelStrip.format(hundredths: 1450), "14.5")
        XCTAssertEqual(PatchPanelStrip.format(hundredths: 1270), "12.7")
        XCTAssertEqual(PatchPanelStrip.format(hundredths: 1725), "17.25")
        XCTAssertEqual(PatchPanelStrip.format(hundredths: 1400), "14")
        XCTAssertEqual(PatchPanelStrip.format(hundredths: 1405), "14.05")
    }

    func testWholeDotPitchLandsExactlyOnTheGrid() throws {
        let check = try PatchPanelStrip.check(documented)
        XCTAssertTrue(check.wholeDotPitch)
        XCTAssertEqual(check.pitchDots, 116)
        XCTAssertEqual(check.maxPlacementErrorDots, 0)
        XCTAssertEqual(check.geometry.dividerColumns, (0...12).map { 8 + 116 * $0 })
        XCTAssertEqual(check.geometry.cellWidths, Array(repeating: 116, count: 12))
        XCTAssertEqual(check.geometry.centreColumns, (0..<12).map { 8 + 58 + 116 * $0 })
        XCTAssertEqual(check.geometry.lengthMM, (8 + 116 * 12 + 2 + 8 + 7) / 8)
        XCTAssertEqual(check.geometry.lengthMM, 177)
        XCTAssertEqual(check.geometry.heightDots, 96)
    }

    func testFractionalDotPitchRoundsFromTheOriginWithoutDrift() throws {
        let spec = PatchPanelStrip.Spec(ports: 22, pitchHundredthsMM: 1270, printableWidthMM: 12, leadInMM: 2)   // 101.6 dots
        let check = try PatchPanelStrip.check(spec)
        XCTAssertFalse(check.wholeDotPitch)
        for i in 0...22 {
            let exact = 16 + Double(i) * 101.6
            XCTAssertEqual(Double(check.geometry.dividerColumns[i]), exact.rounded(.toNearestOrAwayFromZero), accuracy: 0.0001, "divider \(i)")
            XCTAssertLessThanOrEqual(abs(Double(check.geometry.dividerColumns[i]) - exact), 0.5 + 1e-9, "no accumulated drift at \(i)")
        }
        XCTAssertEqual(Set(check.geometry.cellWidths), [101, 102])
        XCTAssertLessThanOrEqual(check.maxPlacementErrorDots, 0.5)
        XCTAssertLessThanOrEqual(check.maxPlacementErrorMM, 0.0625 + 1e-12)
        XCTAssertEqual(check.geometry.dividerColumns.last, 16 + 2235)   // 22 x 101.6 = 2235.2
    }

    func testTemplateMatchesItsSpecAndRendersDividersOnExactColumns() throws {
        for spec in [documented,
                     PatchPanelStrip.Spec(ports: 22, pitchHundredthsMM: 1270, printableWidthMM: 12, leadInMM: 2),
                     PatchPanelStrip.Spec(ports: 8, pitchHundredthsMM: 1750, printableWidthMM: 9, leadInMM: 1)] {
            let template = try PatchPanelStrip.template(for: spec)
            XCTAssertEqual(PatchPanelStrip.verify(template, against: spec), [], "\(spec)")
            XCTAssertEqual(PatchPanelStrip.measure(template), try PatchPanelStrip.check(spec).geometry)
            XCTAssertEqual(try Template.decode(try template.encoded()), template, "round-trips as an ordinary template")

            let result = try Renderer.render(template, record: template.sample ?? [:])
            XCTAssertEqual(result.warnings, [])
            let bitmap = result.bitmap
            let geometry = try PatchPanelStrip.check(spec).geometry
            XCTAssertEqual(bitmap.height, spec.printableWidthMM * 8)
            XCTAssertEqual(bitmap.width, geometry.lengthMM * 8)
            let dividerColumns = Set(geometry.dividerColumns.flatMap { [$0, $0 + 1] })
            for column in 0..<bitmap.width {
                let rows = (PatchPanelStrip.topMarginDots..<bitmap.height).filter { bitmap[column, $0] }
                if dividerColumns.contains(column) {
                    XCTAssertEqual(rows.count, bitmap.height - PatchPanelStrip.topMarginDots, "column \(column) is a full divider")
                }
                XCTAssertFalse((0..<PatchPanelStrip.topMarginDots).contains { bitmap[column, $0] }, "the unprinted top rows stay blank")
            }
            let blankBetween = Set(0..<bitmap.width).subtracting(dividerColumns)
            for column in geometry.dividerColumns.dropLast().map({ $0 + 2 }) where blankBetween.contains(column) {
                XCTAssertFalse(bitmap[column, PatchPanelStrip.topMarginDots], "column \(column) is not part of a divider")
            }
            XCTAssertEqual(geometry.dividerColumns.count, spec.ports + 1)
            let first = try XCTUnwrap(geometry.dividerColumns.first), last = try XCTUnwrap(geometry.dividerColumns.last)
            XCTAssertEqual(first, spec.leadInMM * 8)
            XCTAssertEqual(last - first, (spec.ports * spec.pitchHundredthsMM * 8 + 50) / 100, "first to last divider is ports x pitch")
        }
    }

    func testVerifyNamesAMovedDivider() throws {
        var template = try PatchPanelStrip.template(for: documented)
        guard case .box(var box) = template.elements[3] else { return XCTFail("divider expected") }
        box.x += 1
        template.elements[3] = .box(box)
        let problems = PatchPanelStrip.verify(template, against: documented)
        XCTAssertEqual(problems.first, "Divider 4 is at column 357, expected 356.")
        XCTAssertFalse(PatchPanelStrip.verify(template, against: .init(ports: 12, pitchHundredthsMM: 1400)).isEmpty, "a different pitch is a different strip")
    }

    func testEachPortIsANamedFieldInTheFormStation() throws {
        let labels = ["NAS-01", "", "Mic 3"]
        let template = try PatchPanelStrip.template(for: documented, labels: labels)
        XCTAssertEqual(template.fields, (1...12).map { String(format: "port_%02d", $0) })
        XCTAssertEqual(template.savedValues, ["port_01": "NAS-01", "port_03": "Mic 3"])
        XCTAssertEqual(template.sample?["port_02"], "2")
        let station = FormStation(template: template)
        XCTAssertEqual(station.fields.count, 12)
        XCTAssertTrue(station.fields.allSatisfy { $0.layers.count == 1 && $0.feedsText && !$0.feedsCode })
        var values = station.initialValues
        for field in station.fields where values[field.name] == nil { values[field.name] = field.name.suffix(2).description }
        let review = station.review(values: values)
        XCTAssertTrue(review.canStage, "\(review.errors)")
        XCTAssertEqual(review.label?.bitmap.width, 177 * 8)
        XCTAssertEqual(PatchPanelStrip.fieldName(port: 7, ports: 12), "port_07")
        XCTAssertEqual(PatchPanelStrip.fieldName(port: 7, ports: 120), "port_007")
    }

    func testRangesAndLengthLimitAreEnforcedWithAUsefulMessage() throws {
        func message(_ spec: PatchPanelStrip.Spec) -> String {
            do { _ = try PatchPanelStrip.check(spec); return "ok" } catch { return "\(error)" }
        }
        XCTAssertEqual(message(.init(ports: 0, pitchHundredthsMM: 1450)), "Ports must be 1 to 48.")
        XCTAssertEqual(message(.init(ports: 49, pitchHundredthsMM: 1450)), "Ports must be 1 to 48.")
        XCTAssertEqual(message(.init(ports: 4, pitchHundredthsMM: 499)), "Port spacing must be 5 to 60 mm.")
        XCTAssertEqual(message(.init(ports: 4, pitchHundredthsMM: 6001)), "Port spacing must be 5 to 60 mm.")
        XCTAssertTrue(message(.init(ports: 4, pitchHundredthsMM: 1450, printableWidthMM: 13)).hasPrefix("Printable width must be 3 to 12 mm"))
        XCTAssertTrue(message(.init(ports: 4, pitchHundredthsMM: 1450, printableWidthMM: 2)).hasPrefix("Printable width must be 3 to 12 mm"))
        XCTAssertEqual(message(.init(ports: 4, pitchHundredthsMM: 1450, leadInMM: 11)), "Lead-in must be 0 to 10 mm.")

        let tooLong = PatchPanelStrip.Spec(ports: 48, pitchHundredthsMM: 6000)
        let most = PatchPanelStrip.maximumPorts(pitchHundredthsMM: 6000)
        XCTAssertEqual(most, 4)
        XCTAssertEqual(message(tooLong), "48 ports at 60 mm is 2883 mm; a label is at most 300 mm. Use 4 ports or fewer.")
        XCTAssertNoThrow(try PatchPanelStrip.check(.init(ports: most, pitchHundredthsMM: 6000)))
        XCTAssertThrowsError(try PatchPanelStrip.check(.init(ports: most + 1, pitchHundredthsMM: 6000)))
        XCTAssertEqual(PatchPanelStrip.maximumPorts(pitchHundredthsMM: 500), 48)
        XCTAssertThrowsError(try PatchPanelStrip.template(for: documented, labels: Array(repeating: "x", count: 13)))
    }

    func testLeadInKeepsTheFirstDividerClearOfTheUnprintedEdge() throws {
        func warnings(lead: Int) throws -> [String] {
            let spec = PatchPanelStrip.Spec(ports: 6, pitchHundredthsMM: 1450, printableWidthMM: 12, leadInMM: lead)
            let template = try PatchPanelStrip.template(for: spec)
            let bitmap = try Renderer.render(template, record: template.sample ?? [:]).bitmap
            return LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).warnings(for: bitmap)
        }
        XCTAssertEqual(try warnings(lead: 1), [])
        XCTAssertEqual(try warnings(lead: 0).count, 1, "a divider in the first two columns would be lost")
    }

    func testBundledStarterIsTheGeneratorOutputForItsDocumentedSpec() throws {
        let bundled = try XCTUnwrap(StarterTemplates.named("patch-panel-strip"))
        XCTAssertEqual(bundled, try PatchPanelStrip.template(for: documented))
        XCTAssertEqual(PatchPanelStrip.verify(bundled, against: documented), [])
        XCTAssertEqual(bundled.name, "Patch panel 12 × 14.5 mm")
    }
}
