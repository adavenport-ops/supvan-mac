import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

/// Decode Code 128 module widths back to text (sets B and C), checking the checksum.
func decode128(_ modules: [Int]) throws -> String {
    var syms: [Int] = []
    var i = 0
    while i + 6 <= modules.count {
        let p = modules[i..<(i + 6)].map(String.init).joined()
        if let v = Code128.patterns.firstIndex(of: p) { syms.append(v); i += 6 }
        else if Array(modules[i...]).map(String.init).joined() == Code128.patterns[106] { break }
        else { throw LabelError.barcode("bad pattern at module \(i)") }
    }
    XCTAssertEqual(Array(modules[i...]).map(String.init).joined(), Code128.patterns[106], "stop pattern")
    let check = syms.removeLast()
    var sum = syms[0]
    for (k, v) in syms.enumerated().dropFirst() { sum += k * v }
    XCTAssertEqual(sum % 103, check, "checksum")
    var setC = syms[0] == 105
    var out = ""
    for v in syms.dropFirst() {
        if v == 99 { setC = true } else if v == 100 { setC = false }
        else if setC { out += String(format: "%02d", v) } else { out.append(Character(UnicodeScalar(v + 32)!)) }
    }
    return out
}

final class Code128Tests: XCTestCase {
    func testPatternTable() {
        XCTAssertEqual(Code128.patterns.count, 107)
        for (i, p) in Code128.patterns.enumerated() {
            XCTAssertEqual(p.reduce(0) { $0 + Int(String($1))! }, i == 106 ? 13 : 11, "pattern \(i)")
        }
    }

    func testRoundTripsAndSetChoice() throws {
        for s in ["Hello", "12345678", "ABC123456", "A1", "1234", "X12345678Y", "INV-2026-0042", "~!@# ", "123", "9"] {
            XCTAssertEqual(try decode128(try Code128.modules(s)), s, s)
        }
        XCTAssertEqual(try Code128.values("12345678").first, 105, "all-digit even string starts in C")
        XCTAssertEqual(try Code128.values("12345678").count, 1 + 4 + 1)
        XCTAssertEqual(try Code128.values("Hello").first, 104)
        XCTAssertThrowsError(try Code128.values("café"))
        XCTAssertThrowsError(try Code128.values(""))
    }
}

final class FontTests: XCTestCase {
    func testFontsLoad() {
        for f in [BitmapFont.bold, BitmapFont.regular] {
            XCTAssertEqual(f.sizes, [12, 16, 20, 24, 32, 40, 48, 56, 64, 80, 96])
            let face = f.face(atMost: 32)
            XCTAssertEqual(face.pixelSize, 32)
            XCTAssertNotNil(face.glyph("A"))
            XCTAssertNotNil(face.glyph("é"))
            XCTAssertNotNil(face.glyph("→"))
            XCTAssertGreaterThan(face.width(of: "WWW"), face.width(of: "iii"))
        }
        XCTAssertEqual(BitmapFont.bold.face(atMost: 30).pixelSize, 24)
        XCTAssertEqual(BitmapFont.bold.face(atMost: 5).pixelSize, 12)
    }
}

final class TemplateTests: XCTestCase {
    static let asset = Template(name: "Asset tag", lengthMM: 50, elements: [
        .box(.init(x: 0, y: 0, w: 400, h: 96, thickness: 2)),
        .text(.init(x: 8, y: 6, w: 384, h: 30, text: "{{name}}", size: 24, align: .center, fit: true)),
        .line(.init(x1: 8, y1: 38, x2: 391, y2: 38, thickness: 2)),
        .barcode(.init(x: 8, y: 44, h: 32, data: "{{asset}}", moduleDots: 2, w: 384)),
        .text(.init(x: 8, y: 78, w: 384, h: 16, text: "{{asset}}", size: 12, weight: .regular, align: .center)),
    ])

    func testJSONRoundTripAndValidation() throws {
        let data = try Self.asset.encoded()
        XCTAssertEqual(try Template.decode(data), Self.asset)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"type\" : \"barcode\""))
        var bad = Self.asset; bad.version = 9
        XCTAssertThrowsError(try Template.decode(try bad.encoded()))
        XCTAssertThrowsError(try Template.decode(Data("{\"version\":1}".utf8)))
    }

    func testFields() throws {
        XCTAssertEqual(Self.asset.fields, ["name", "asset"])
        XCTAssertThrowsError(try Self.asset.filled(with: ["name": "x"])) { e in
            XCTAssertEqual(e as? LabelError, .missingFields(["asset"]))
        }
        let f = try Self.asset.filled(with: ["name": "Drill", "asset": "A-0042"])
        if case .text(let t) = f.elements[1] { XCTAssertEqual(t.text, "Drill") } else { XCTFail() }
    }

    func testRenderIsDeterministicAndScans() throws {
        let r1 = try Renderer.render(Self.asset, record: ["name": "Makita drill", "asset": "A-0042"])
        let r2 = try Renderer.render(Self.asset, record: ["name": "Makita drill", "asset": "A-0042"])
        XCTAssertEqual(r1.bitmap, r2.bitmap)
        XCTAssertEqual(r1.bitmap.width, 400)
        XCTAssertEqual(r1.bitmap.height, 96)
        XCTAssertEqual(r1.warnings, [])
        XCTAssertTrue(r1.bitmap.data.allSatisfy { $0 <= 1 }, "1-bit only")
        // Read the barcode back from the middle row of its bars.
        let y = 60
        var runs: [Int] = []
        // Inside the 2-dot border.
        var x = 3
        let end = 397
        while x < end && !r1.bitmap[x, y] { x += 1 }
        var cur = true, n = 0
        while x < end {
            if r1.bitmap[x, y] == cur { n += 1 } else { runs.append(n); cur.toggle(); n = 1 }
            x += 1
        }
        if cur { runs.append(n) }
        while runs.count % 2 == 0 { runs.removeLast() } // drop trailing quiet zone
        XCTAssertEqual(try decode128(runs.map { $0 / 2 }), "A-0042")
        if let dir = ProcessInfo.processInfo.environment["SUPVAN_DUMP"] {
            try SupvanLabelsDump.pbm(r1.bitmap).write(to: URL(fileURLWithPath: dir).appendingPathComponent("asset.pbm"))
        }
    }

    func testFitAndClipWarnings() throws {
        let long = "An unusually long label name that will not fit"
        let shrink = Template(name: "t", lengthMM: 30, elements: [.text(.init(x: 0, y: 0, w: 240, h: 40, text: long, size: 96, fit: true))])
        let r = try Renderer.render(shrink)
        XCTAssertEqual(r.warnings.count, 0, "fit shrinks and wraps to fit: \(r.warnings)")
        let clip = Template(name: "t", lengthMM: 10, elements: [.text(.init(x: 0, y: 0, w: 80, h: 20, text: long, size: 48))])
        XCTAssertEqual(try Renderer.render(clip).warnings.count, 1)
        let wide = Template(name: "t", lengthMM: 10, elements: [.barcode(.init(x: 0, y: 0, h: 40, data: "TOO-LONG-FOR-TEN-MM"))])
        XCTAssertEqual(try Renderer.render(wide).warnings.count, 1)
    }
}

final class CSVTests: XCTestCase {
    func testRFC4180() throws {
        let t = try CSVTable.parse("\u{FEFF}name,asset,notes\r\nDrill,A-1,\"has, comma\"\nSaw,A-2,\"line1\nline2\"\n\"Quote \"\"q\"\"\",A-3\n\n")
        XCTAssertEqual(t.header, ["name", "asset", "notes"])
        XCTAssertEqual(t.rows.count, 3)
        XCTAssertEqual(t.records[0]["notes"], "has, comma")
        XCTAssertEqual(t.records[1]["notes"], "line1\nline2")
        XCTAssertEqual(t.records[2]["name"], "Quote \"q\"")
        XCTAssertEqual(t.records[2]["notes"], "")
        XCTAssertThrowsError(try CSVTable.parse("a,\"b\n"))
        XCTAssertThrowsError(try CSVTable.parse("a,a\n1,2"))
        XCTAssertThrowsError(try CSVTable.parse(""))
        XCTAssertEqual(try CSVTable.parse("a;b\n1;2", separator: ";").records, [["a": "1", "b": "2"]])
    }

    func testCSVIntoTemplate() throws {
        let csv = try CSVTable.parse("name,asset\nDrill,A-1\nSaw,A-2\n")
        let labels = try csv.records.map { try Renderer.render(TemplateTests.asset, record: $0).bitmap }
        XCTAssertEqual(labels.count, 2)
        XCTAssertNotEqual(labels[0], labels[1])
    }
}

enum SupvanLabelsDump {
    static func pbm(_ b: Bitmap) -> Data {
        var s = "P1\n\(b.width) \(b.height)\n"
        for y in 0..<b.height { s += (0..<b.width).map { b[$0, y] ? "1" : "0" }.joined(separator: " ") + "\n" }
        return Data(s.utf8)
    }
}

final class StarterTemplateTests: XCTestCase {
    func testEveryStarterRendersItsSampleCleanly() throws {
        let all = StarterTemplates.all
        XCTAssertGreaterThanOrEqual(all.count, 10)
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for s in all {
            let t = s.template
            XCTAssertNotNil(t.summary, s.id)
            XCTAssertFalse(t.fields.isEmpty, s.id)
            XCTAssertEqual(Set(t.sample?.keys.map { $0 } ?? []), Set(t.fields), "\(s.id): sample must cover exactly its fields")
            let r = try Renderer.render(t, record: t.sample ?? [:])
            XCTAssertEqual(r.warnings, [], s.id)
            XCTAssertEqual(r.bitmap.width, t.lengthMM * 8, s.id)
            XCTAssertTrue(r.bitmap.data.contains { $0 != 0 }, "\(s.id) renders ink")
            XCTAssertEqual(try Template.decode(try t.encoded()), t, "\(s.id) round-trips")
        }
        XCTAssertTrue(all.contains { $0.template.tape == "die-cut" && $0.template.lengthMM == 40 })
    }

    func testStartersLoseNoInkOnTheDefaultProfile() throws {
        for s in StarterTemplates.all {
            let r = try Renderer.render(s.template, record: s.template.sample ?? [:])
            let layout = LabelLayout(labelLengthMM: s.template.lengthMM, profile: .eSeries)
            XCTAssertEqual(layout.warnings(for: r.bitmap), [], s.id)
        }
    }

    func testEndWarningNeedsInk() {
        let layout = LabelLayout(labelLengthMM: 10, profile: .eSeries)
        var b = Bitmap(width: 80, height: 96, data: [UInt8](repeating: 0, count: 80 * 96))
        XCTAssertEqual(layout.warnings(for: b), [], "a full-width bitmap with clean ends prints as is")
        b.data[40 * 80 + 79] = 1
        XCTAssertEqual(layout.warnings(for: b).count, 1, "ink in the last column is lost")
        let g15 = LabelLayout(labelLengthMM: 10, profile: .g15)
        var c = Bitmap(width: 40, height: 96, data: [UInt8](repeating: 0, count: 40 * 96))
        XCTAssertEqual(g15.warnings(for: c), [])
        c.data[1 * 40 + 20] = 1
        XCTAssertEqual(g15.warnings(for: c), ["g15 profile prints only the middle 88 of 96 rows; ink outside them is lost"])
    }

    func testESeriesWarnsWhereTheE11LeftDotsBlank() {
        // ADR 0004: on the E11 the top 3 rows and the first 2 columns did not print.
        XCTAssertEqual(ProtocolProfile.eSeries.edgeLoss, EdgeLoss(top: 3, bottom: 0, left: 2, right: 1))
        let layout = LabelLayout(labelLengthMM: 10, profile: .eSeries)
        func one(_ x: Int, _ y: Int) -> Bitmap {
            var b = Bitmap(width: 80, height: 96, data: [UInt8](repeating: 0, count: 80 * 96))
            b.data[y * 80 + x] = 1
            return b
        }
        XCTAssertEqual(layout.warnings(for: one(40, 2)), ["The top 3 rows do not print on the E11 (eSeries profile, ADR 0004); ink there is lost"])
        XCTAssertEqual(layout.warnings(for: one(40, 3)), [], "row 3 printed")
        XCTAssertEqual(layout.warnings(for: one(40, 95)), [], "the bottom row printed")
        XCTAssertEqual(layout.warnings(for: one(1, 50)).count, 1, "column 1 did not print")
        XCTAssertEqual(layout.warnings(for: one(2, 50)), [])
        XCTAssertEqual(layout.warnings(for: one(78, 50)), [])
        XCTAssertEqual(ProtocolProfile.g15.edgeLoss, EdgeLoss(top: 4, bottom: 4, left: 16, right: 16))
    }

    func testProofMasksOnlyTheObservedEdgesAndLeavesPrintPageIntact() throws {
        let full = Bitmap(width: 80, height: 96) { _, _ in true }
        for profile in [ProtocolProfile.eSeries, .g15] {
            let layout = LabelLayout(labelLengthMM: 10, profile: profile)
            let edge = profile.edgeLoss
            let expected = Bitmap(width: 80, height: 96) { x, y in
                x >= edge.left && x < 80 - edge.right && y >= edge.top && y < 96 - edge.bottom
            }
            XCTAssertEqual(try layout.printedDots(for: full), expected)
            XCTAssertEqual(layout.page(for: full), full)
        }
    }

    func testLoadByIDOrPath() throws {
        XCTAssertEqual(try Template.load("asset-tag-qr").name, "Asset tag, QR")
        XCTAssertThrowsError(try Template.load("no-such-template"))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try StarterTemplates.named("caution")!.encoded().write(to: url)
        XCTAssertEqual(try Template.load(url.path).name, "Caution")
    }

    func testTapeHintIsValidated() {
        let bad = #"{"version":1,"name":"x","lengthMM":20,"heightDots":96,"tape":"glitter","elements":[]}"#
        XCTAssertThrowsError(try Template.decode(Data(bad.utf8)))
    }
}
