#if canImport(CoreText) && canImport(CoreGraphics)
import Foundation
import SupvanCore
import SupvanMac
import XCTest

/// These run against the fonts installed on the Mac running the tests, so they check structure
/// (ink exists, shaping happened, limits hold) and never compare dots with a stored digest.
final class ShapedTextArtworkTests: XCTestCase {
    private func inkCount(_ b: Bitmap) -> Int { b.data.reduce(0) { $0 + Int($1) } }

    /// Ink in the left and right halves of a bitmap.
    private func halves(_ b: Bitmap) -> (left: Int, right: Int) {
        var l = 0, r = 0
        for y in 0..<b.height { for x in 0..<b.width where b[x, y] { if x < b.width / 2 { l += 1 } else { r += 1 } } }
        return (l, r)
    }

    func testLatinTextBecomesCroppedDotsAtTheRequestedSize() throws {
        let small = try ShapedText.render("Pantry", options: .init(pixelSize: 24))
        let large = try ShapedText.render("Pantry", options: .init(pixelSize: 48))
        XCTAssertGreaterThan(inkCount(small.bitmap), 0)
        XCTAssertGreaterThan(large.bitmap.width, small.bitmap.width)
        XCTAssertGreaterThan(large.bitmap.height, small.bitmap.height)
        XCTAssertLessThanOrEqual(large.bitmap.height, headDots)
        XCTAssertFalse(small.fontNames.isEmpty)
        XCTAssertFalse(small.hasRightToLeftRuns)
        XCTAssertFalse(small.hasUncoveredCharacters)
        XCTAssertEqual(small.characterCount, 6)
        // Cropped to ink: every edge row and column holds a dot.
        let b = small.bitmap
        XCTAssertTrue((0..<b.width).contains { b[$0, 0] } && (0..<b.width).contains { b[$0, b.height - 1] })
        XCTAssertTrue((0..<b.height).contains { b[0, $0] } && (0..<b.height).contains { b[b.width - 1, $0] })
        // Same input, same machine: same dots.
        XCTAssertEqual(try ShapedText.render("Pantry", options: .init(pixelSize: 24)).bitmap, small.bitmap)
    }

    func testJapaneseDrawsWithAnInstalledFontAndNoPlaceholder() throws {
        for language in [nil, "ja"] as [String?] {
            let r = try ShapedText.render("お茶", options: .init(pixelSize: 40, language: language))
            XCTAssertGreaterThan(inkCount(r.bitmap), 100, "language \(String(describing: language))")
            XCTAssertFalse(r.hasUncoveredCharacters)
            XCTAssertFalse(r.fontNames.contains { $0.contains("LastResort") })
            XCTAssertTrue(r.warnings.isEmpty, "\(r.warnings)")
        }
    }

    func testKoreanChineseAndAccentedLatinDraw() throws {
        for text in ["한국어", "简体中文", "繁體中文", "Crème brûlée", "Łódź"] {
            let r = try ShapedText.render(text, options: .init(pixelSize: 32))
            XCTAssertGreaterThan(inkCount(r.bitmap), 50, text)
            XCTAssertFalse(r.hasUncoveredCharacters, text)
        }
    }

    func testArabicIsShapedJoinedAndRightToLeft() throws {
        let ligature = try ShapedText.render("لا", options: .init(pixelSize: 40))
        XCTAssertTrue(ligature.hasRightToLeftRuns)
        XCTAssertEqual(ligature.characterCount, 2)
        XCTAssertEqual(ligature.glyphCount, 1, "lam + alef form one ligature glyph; plain left-to-right placement would give two")
        let word = try ShapedText.render("واي فاي", options: .init(pixelSize: 40))
        XCTAssertGreaterThan(inkCount(word.bitmap), 100)
        XCTAssertTrue(word.hasRightToLeftRuns)
        XCTAssertFalse(word.hasUncoveredCharacters)
    }

    /// Widths of the separate runs of inked columns, left to right.
    private func clusterWidths(_ b: Bitmap) -> [Int] {
        var out: [Int] = [], run = 0
        for x in 0..<b.width {
            if (0..<b.height).contains(where: { b[x, $0] }) { run += 1 } else if run > 0 { out.append(run); run = 0 }
        }
        if run > 0 { out.append(run) }
        return out
    }

    func testRightToLeftOrderPutsTheFirstLetterOnTheRight() throws {
        let options = ShapedTextOptions(pixelSize: 48)
        // Logical order: final mem (wide), a space, then yod (narrow). Read right to left, mem is on the right.
        let mem = clusterWidths(try ShapedText.render("ם", options: options).bitmap)
        let yod = clusterWidths(try ShapedText.render("י", options: options).bitmap)
        XCTAssertEqual(mem.count, 1); XCTAssertEqual(yod.count, 1)
        XCTAssertGreaterThan(mem[0], yod[0] + 4, "the two letters must be told apart by width for this check")
        let both = try ShapedText.render("ם י", options: options)
        XCTAssertTrue(both.hasRightToLeftRuns)
        XCTAssertEqual(clusterWidths(both.bitmap), [yod[0], mem[0]])
        // Control, left to right: the wide capital comes first, on the left.
        let wide = clusterWidths(try ShapedText.render("M", options: options).bitmap)
        let narrow = clusterWidths(try ShapedText.render("i", options: options).bitmap)
        XCTAssertEqual(clusterWidths(try ShapedText.render("M i", options: options).bitmap), [wide[0], narrow[0]])
        XCTAssertTrue(try ShapedText.render("שלום", options: .init(pixelSize: 32)).hasRightToLeftRuns)
    }

    func testMultipleLinesStackAndAlign() throws {
        let one = try ShapedText.render("Tea", options: .init(pixelSize: 24))
        let two = try ShapedText.render("Tea\nお茶", options: .init(pixelSize: 24))
        XCTAssertGreaterThan(two.bitmap.height, one.bitmap.height)
        let left = halves(try ShapedText.render("Tea Tea Tea\nA", options: .init(pixelSize: 24, alignment: .left)).bitmap)
        let right = halves(try ShapedText.render("Tea Tea Tea\nA", options: .init(pixelSize: 24, alignment: .right)).bitmap)
        XCTAssertGreaterThan(right.right, left.right, "the short second line moves right")
    }

    func testThresholdControlsInkAndBoldAddsIt() throws {
        let loose = inkCount(try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28, threshold: 32)).bitmap)
        let tight = inkCount(try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28, threshold: 224)).bitmap)
        XCTAssertGreaterThan(loose, tight)
        let regular = inkCount(try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28)).bitmap)
        let bold = inkCount(try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28, bold: true)).bitmap)
        XCTAssertGreaterThan(bold, regular)
    }

    func testNamedFamilyIsUsedAndUnknownFamilyStillDraws() throws {
        let r = try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28, family: "Menlo"))
        XCTAssertTrue(r.fontNames.contains { $0.contains("Menlo") }, "\(r.fontNames)")
        XCTAssertGreaterThan(inkCount(try ShapedText.render("Wi-Fi", options: .init(pixelSize: 28, family: "No Such Family")).bitmap), 0)
    }

    func testSmallSizesWarnAndLimitsThrowInsteadOfScaling() throws {
        XCTAssertTrue(try ShapedText.render("Tea", options: .init(pixelSize: 12)).warnings.contains { $0.contains("16 dots") })
        XCTAssertThrowsError(try ShapedText.render("   \n ")) { XCTAssertEqual($0 as? ShapedTextError, .empty) }
        XCTAssertThrowsError(try ShapedText.render("Tea", options: .init(pixelSize: 4))) { XCTAssertEqual($0 as? ShapedTextError, .badSize(4)) }
        XCTAssertThrowsError(try ShapedText.render("Tea", options: .init(pixelSize: 200))) { XCTAssertEqual($0 as? ShapedTextError, .badSize(200)) }
        XCTAssertThrowsError(try ShapedText.render("A\nB\nC\nD", options: .init(pixelSize: 40))) {
            guard case .tooTall(_, let maximum)? = $0 as? ShapedTextError else { return XCTFail("\($0)") }
            XCTAssertEqual(maximum, headDots)
        }
        XCTAssertThrowsError(try ShapedText.render(String(repeating: "Wide ", count: 20), options: .init(pixelSize: 96, maximumWidth: 600))) {
            guard case .tooWide? = $0 as? ShapedTextError else { return XCTFail("\($0)") }
        }
    }
}
#endif
