import XCTest
import SupvanLabels

final class NumberedLabelSeriesTests: XCTestCase {
    func testPrefixedNumbersAndRepeatedQRFieldMatchManualArt() throws {
        var template = try Template.load("asset-tag-qr")
        template.savedValues = ["owner": "Workshop", "name": "Old"]
        let series = try NumberedLabelSeries(template: template, field: "asset", first: "Shelf 2/B-009", count: 2,
                                             values: ["name": "Bolts", "asset": "ignored"])
        XCTAssertEqual(series.identifiers, ["Shelf 2/B-009", "Shelf 2/B-010"])
        for (index, label) in try series.renderAll().enumerated() {
            let expected = try Renderer.render(template, record: ["name": "Bolts", "owner": "Workshop", "asset": series.identifiers[index]])
            XCTAssertEqual(label.name, series.identifiers[index])
            XCTAssertEqual(label.bitmap, expected.bitmap)
            XCTAssertEqual(label.copies, 1)
        }
    }

    func testRangeAndNumberValidation() throws {
        let template = try Template.load("numbered-storage")
        func run(_ first: String, _ count: Int, field: String = "number") throws -> NumberedLabelSeries {
            try .init(template: template, field: field, first: first, count: count, values: [:])
        }
        XCTAssertEqual(try run("999", 2).identifiers, ["999", "1000"])
        XCTAssertEqual(try run("000", 200).identifiers.last, "199")
        XCTAssertEqual(try run("BOX-999999999999", 1).identifiers, ["BOX-999999999999"])
        for invalid in ["", "BIN", "9A", "１２", "1234567890123"] { XCTAssertThrowsError(try run(invalid, 1)) }
        for invalid in [-1, 0, 201] { XCTAssertThrowsError(try run("001", invalid)) }
        XCTAssertThrowsError(try run("001", 1, field: "missing"))
        XCTAssertThrowsError(try run("001", 1).render(at: 1))
        let missing = try NumberedLabelSeries(template: Template.load("asset-tag-qr"), field: "asset",
                                             first: "A-1", count: 1, values: [:])
        XCTAssertThrowsError(try missing.renderAll()) { XCTAssertTrue(String(describing: $0).contains("A-1")) }
    }
}
