import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class TypefaceTests: XCTestCase {
    private let allFonts: [(FontFamily, FontWeight)] = FontFamily.allCases.flatMap { f in FontWeight.allCases.map { (f, $0) } }

    private func render(_ text: String, size: Int, font: FontFamily?, weight: FontWeight = .regular,
                        invert: Bool? = nil, w: Int = 600, h: Int = 96) throws -> RenderResult {
        let t = Template(name: "t", lengthMM: w / 8, heightDots: 96, elements: [
            .text(.init(x: 0, y: 0, w: w, h: h, text: text, size: size, weight: weight, align: .left, valign: .top, invert: invert, font: font)),
        ])
        return try Renderer.render(t)
    }

    func testEveryBundledTableLoadsWithTheSameSizes() {
        for (family, weight) in allFonts {
            let f = BitmapFont.named(family, weight)
            XCTAssertEqual(f.family, family)
            XCTAssertEqual(f.weight, weight)
            XCTAssertEqual(f.sizes, [12, 16, 20, 24, 32, 40, 48, 56, 64, 80, 96], "\(family) \(weight)")
        }
        XCTAssertTrue(BitmapFont.named(.sans, .bold) === BitmapFont.bold)
        XCTAssertTrue(BitmapFont.named(.bold) === BitmapFont.bold)
    }

    /// The point of the family: 1/l/I and 0/O are drawn differently, at every size from 20 up.
    func testHyperlegibleDrawsLookAlikesApart() throws {
        for weight in FontWeight.allCases {
            let font = BitmapFont.named(.hyperlegible, weight)
            for face in font.faces where face.pixelSize >= 20 {
                let shapes = ["I", "l", "1"].map { c -> [UInt8] in
                    let g = face.glyph(Character(c))!
                    return [UInt8(g.width & 0xFF), UInt8(g.height & 0xFF)] + g.bits
                }
                XCTAssertEqual(Set(shapes).count, 3, "I, l, 1 must differ at \(face.pixelSize) px (\(weight))")
                let zero = face.glyph("0")!, oh = face.glyph("O")!
                XCTAssertTrue(zero.width != oh.width || zero.bits != oh.bits, "0 and O must differ at \(face.pixelSize) px (\(weight))")
            }
        }
    }

    func testHyperlegibleCoversLatinExtendedAThatInterLacks() throws {
        let hyper = BitmapFont.named(.hyperlegible, .regular).face(atMost: 24)
        let inter = BitmapFont.regular.face(atMost: 24)
        XCTAssertTrue(hyper.unsupportedCharacters(in: "Łódź").isEmpty)
        XCTAssertEqual(inter.unsupportedCharacters(in: "Łódź"), ["Ł", "ź"])
        XCTAssertTrue(inter.unsupportedCharacters(in: "Café Zoë — €5 → ✓").isEmpty, "Inter's existing coverage is unchanged")
    }

    func testFontIsOptionalInStoredTemplatesAndExistingOnesKeepTheirDots() throws {
        let legacy = #"{"version":1,"name":"Old","lengthMM":30,"heightDots":96,"elements":[{"type":"text","x":4,"y":4,"w":230,"h":30,"text":"Pantry 0O1lI","size":24,"weight":"bold"}]}"#
        let t = try Template.decode(Data(legacy.utf8))
        guard case .text(let text) = t.elements[0] else { return XCTFail("expected text") }
        XCTAssertNil(text.font)
        let encoded = String(decoding: try t.encoded(), as: UTF8.self)
        XCTAssertFalse(encoded.contains("\"font\""), "an unchanged layout is saved byte-for-byte without the new key")

        var explicit = text
        explicit.font = .sans
        var withExplicit = t
        withExplicit.elements = [.text(explicit)]
        XCTAssertEqual(try Renderer.render(t).bitmap, try Renderer.render(withExplicit).bitmap, "absent font means Inter")
    }

    func testFontRoundTripsAndChangesTheDots() throws {
        let hyper = try render("Il10O-9x", size: 32, font: .hyperlegible, weight: .bold)
        let sans = try render("Il10O-9x", size: 32, font: nil, weight: .bold)
        XCTAssertNotEqual(hyper.bitmap, sans.bitmap)
        XCTAssertTrue(hyper.warnings.isEmpty)

        var t = Template(name: "t", lengthMM: 40, elements: [.text(.init(x: 0, y: 0, w: 300, h: 40, text: "Wi-Fi", size: 24, font: .hyperlegible))])
        let json = String(decoding: try t.encoded(), as: UTF8.self)
        XCTAssertTrue(json.contains("\"font\" : \"hyperlegible\""))
        XCTAssertEqual(try Template.decode(Data(json.utf8)), t)
        t.elements = []
    }

    func testMissingGlyphsAreReportedInsteadOfSilentQuestionMarks() throws {
        let r = try render("お茶 ok", size: 24, font: nil)
        XCTAssertEqual(r.warnings.count, 1)
        XCTAssertTrue(r.warnings[0].contains("unsupported glyphs (お 茶)"), r.warnings[0])
        XCTAssertTrue(r.warnings[0].contains("Text as Artwork"), r.warnings[0])
        // What prints is still the "?" stand-in, as before; only the silence is gone.
        XCTAssertEqual(r.bitmap, try render("?? ok", size: 24, font: nil).bitmap)

        XCTAssertTrue(try render("Crème brûlée", size: 24, font: nil).warnings.isEmpty)
        let long = try render("日本語中文한국어", size: 24, font: .hyperlegible)
        XCTAssertTrue(long.warnings[0].contains("…"), "long lists are shortened")
    }

    func testDecomposedAccentsUseThePrecomposedGlyph() throws {
        let decomposed = "Cafe\u{301}", composed = "Caf\u{E9}"
        XCTAssertEqual(try render(decomposed, size: 32, font: nil).bitmap, try render(composed, size: 32, font: nil).bitmap)
        XCTAssertTrue(try render(decomposed, size: 32, font: nil).warnings.isEmpty)
        XCTAssertEqual(BitmapFont.regular.face(atMost: 32).unsupportedCharacters(in: "q\u{301}"), ["q\u{301}"], "no precomposed q-acute: say so")
    }

    func testLineBreaksAreNotMissingCharacters() {
        XCTAssertTrue(BitmapFont.bold.face(atMost: 16).unsupportedCharacters(in: "a\nb\r\nc").isEmpty)
    }

    // MARK: Golden digests

    /// Every bundled table at every size, drawn through the real renderer. A change to a table, the
    /// renderer's glyph placement or the font loader changes a digest. Regenerate only with a reason.
    func testGoldenDigestsOfEveryBundledFace() throws {
        let sample = "Il10O-9x Wi-Fi Café 0123456789"
        var lines: [String] = []
        for (family, weight) in allFonts {
            var bytes: [UInt8] = []
            for size in BitmapFont.named(family, weight).sizes {
                let t = Template(name: "g", lengthMM: 300, heightDots: 96, elements: [
                    .text(.init(x: 0, y: 0, w: 2400, h: 96, text: sample, size: size, weight: weight, align: .left, valign: .top, font: family)),
                ])
                bytes += try Renderer.render(t).bitmap.data
            }
            lines.append("\(family.rawValue)-\(weight.rawValue) \(SHA256.hex(bytes))")
        }
        XCTAssertEqual(lines, Self.goldenDigests, "digests:\n" + lines.joined(separator: "\n"))
    }

    static let goldenDigests: [String] = [
        "sans-regular 080f6c933332926787115efb610c300c8e369136c21483e2ae73a3b161d5b559",
        "sans-bold 1fc2e45bf253ec43c35dc6a73ddaaaa681057906e8300502b3f746808889c0e9",
        "hyperlegible-regular 20bbace1253b697e75f588b2bde0d2075fc1d8c9941024b70d2c3bed26606357",
        "hyperlegible-bold 641b1bf03acdf958b924cb5c55918ecaeebce72b95a03fccb52a6b36d3887d49",
    ]
}

final class TextScriptTests: XCTestCase {
    func testClassifiesCommonHouseholdScripts() {
        XCTAssertEqual(TextScripts.scripts(in: "Pantry 123 — ok"), [.latin])
        XCTAssertEqual(TextScripts.scripts(in: "お茶 Tea"), [.kana, .han, .latin])
        XCTAssertEqual(TextScripts.scripts(in: "Привет мир αβγ"), [.cyrillic, .greek])
        XCTAssertEqual(TextScripts.scripts(in: "한국어"), [.hangul])
        XCTAssertEqual(TextScripts.scripts(in: "मसाला ไทย"), [.devanagari, .thai])
        XCTAssertEqual(TextScripts.scripts(in: "12:30 – 😀"), [], "digits, punctuation and emoji are shared or unclassified")
    }

    func testRightToLeftAndShapingFlags() {
        XCTAssertTrue(TextScripts.hasRightToLeft("واي فاي"))
        XCTAssertTrue(TextScripts.hasRightToLeft("שלום"))
        XCTAssertFalse(TextScripts.hasRightToLeft("Hello"))
        XCTAssertTrue(TextScript.arabic.needsShaping)
        XCTAssertFalse(TextScript.hebrew.needsShaping)
        XCTAssertEqual(TextScripts.needingShapedArtwork("Café نص"), [.arabic], "accented Latin is still bitmap-font text")
    }
}
