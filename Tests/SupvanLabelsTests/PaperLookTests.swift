import SupvanCore
@testable import SupvanLabels
import XCTest

final class PaperLookTests: XCTestCase {
    private let sample = Bitmap(width: 12, height: 8) { x, y in (x >= 2 && x < 6 && y >= 1 && y < 7) || (x == 9) }

    func testScaleOneColoursEachDotExactly() {
        for substrate in PaperSubstrate.allCases {
            let image = PaperLook.render(sample, paper: substrate.paper, ink: substrate.ink, smooth: false, scale: 1)
            XCTAssertEqual(image.width, 12); XCTAssertEqual(image.height, 8)
            for y in 0..<8 { for x in 0..<12 {
                XCTAssertEqual(image.pixel(x, y), sample[x, y] ? substrate.ink : substrate.paper, "\(substrate) \(x),\(y)")
            } }
        }
    }

    func testRawDotsIsBlackOnWhiteWithHardSquares() {
        let image = PaperLook.rawDots(sample, scale: 3)
        XCTAssertEqual(image.width, 36)
        let black = RGB8(0, 0, 0), white = RGB8(255, 255, 255)
        for y in 0..<24 { for x in 0..<36 { XCTAssertEqual(image.pixel(x, y), sample[x / 3, y / 3] ? black : white) } }
    }

    func testPaperLookNeverChangesTheBitmapOrThePrintedPage() throws {
        let t = StarterTemplates.named("wifi-qr")!
        let rendered = try Renderer.render(t, record: t.sample ?? [:]).bitmap
        let before = rendered
        for substrate in PaperSubstrate.allCases { _ = PaperLook.render(rendered, substrate: substrate, scale: 4) }
        _ = PaperLook.rawDots(rendered, scale: 2)
        XCTAssertEqual(rendered, before)
        XCTAssertEqual(try Renderer.render(t, record: t.sample ?? [:]).bitmap, before, "rendering again gives the same dots")
        let layout = LabelLayout(labelLengthMM: t.lengthMM, profile: .eSeries)
        XCTAssertEqual(layout.page(for: before), layout.page(for: rendered))
    }

    func testSmoothedLookStaysWithinTheTwoColoursAndInkBudget() {
        let image = PaperLook.render(sample, substrate: .yellowTape, scale: 4)
        XCTAssertEqual(image.width, 48)
        var colours = Set<[UInt8]>()
        for y in 0..<image.height { for x in 0..<image.width { let p = image.pixel(x, y); colours.insert([p.r, p.g, p.b]) } }
        let tape = PaperSubstrate.yellowTape
        XCTAssertEqual(colours, [[tape.paper.r, tape.paper.g, tape.paper.b], [tape.ink.r, tape.ink.g, tape.ink.b]])
        let huge = Bitmap(width: 2400, height: 96, data: [UInt8](repeating: 0, count: 2400 * 96))
        let capped = PaperLook.render(huge, substrate: .whiteTape, scale: 40)
        XCTAssertLessThanOrEqual(capped.width * capped.height, InkPreview.pixelBudget)
    }

    func testSubstrateNamesAndContrastAreHonest() {
        XCTAssertEqual(Set(PaperSubstrate.allCases.map(\.title)).count, PaperSubstrate.allCases.count)
        XCTAssertGreaterThan(PaperSubstrate.whiteTape.simulatedContrast, 10)
        XCTAssertNil(PaperSubstrate.whiteTape.lowContrastNote)
        XCTAssertNil(PaperSubstrate.yellowTape.lowContrastNote)
        XCTAssertLessThan(PaperSubstrate.clearOnDark.simulatedContrast, 3)
        XCTAssertNotNil(PaperSubstrate.clearOnDark.lowContrastNote)
        XCTAssertTrue(PaperSubstrate.clearOnDark.lowContrastNote!.contains("real label"))
        for s in PaperSubstrate.allCases { XCTAssertFalse(s.title.lowercased().contains("verified") || s.detail.lowercased().contains("measured")) }
    }

    func testRawValuesAreStableForStoredPreferences() {
        XCTAssertEqual(PaperSubstrate.allCases.map(\.rawValue), ["whiteTape", "clearOnLight", "clearOnDark", "yellowTape", "pastelPink", "pastelBlue"])
    }
}
