import Foundation
import XCTest
@testable import SupvanLabels

final class XLSXTests: XCTestCase {
    func fixture(_ name: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    func testInflateMatchesZlibAtEveryLevel() throws {
        let text = Array(try fixture("inflate.txt"))
        for level in [0, 1, 9] {
            let raw = Array(try fixture("inflate-\(level).deflate"))
            XCTAssertEqual(try Inflate.inflate(raw), text, "level \(level)")
        }
        XCTAssertThrowsError(try Inflate.inflate(Array(try fixture("inflate-9.deflate").prefix(100))))
    }

    func testOpenpyxlWorkbook() throws {
        let wb = try XLSXWorkbook(data: try fixture("assets.xlsx"))
        XCTAssertEqual(wb.sheetNames, ["Assets", "Food"])
        let t = try wb.table()
        XCTAssertEqual(t.header, ["name", "asset", "count", "bought", "active"])
        XCTAssertEqual(t.rows, [
            ["MacBook Pro 14", "A-0042", "3", "2026-12-06", "TRUE"],
            ["Dell U2723QE", "A-0107", "2.5", "2025-01-31 14:30", "FALSE"],
            ["Ünïcode & <tags>", "A-0200", "1000000", "1999-12-31", "TRUE"],
        ], "the blank row is skipped")
        let food = try wb.table(sheet: "Food")
        XCTAssertEqual(food.header, ["item", "use_by"], "header is the first non-empty row")
        XCTAssertEqual(food.records, [["item": "Beef chilli", "use_by": "2027-03-06"]])
        XCTAssertEqual(try wb.table(sheet: "2"), food)
        XCTAssertThrowsError(try wb.table(sheet: "Nope")) { e in
            XCTAssertTrue("\(e)".contains("Sheets: Assets, Food"))
        }
    }

    func testHandmadeWorkbook() throws {
        let wb = try XLSXWorkbook(data: try fixture("handmade.xlsx"))
        XCTAssertEqual(wb.sheetNames, ["Labels"])
        let t = try wb.table()
        XCTAssertEqual(t.header, ["label", "qty", "when"], "blank header column C dropped")
        XCTAssertEqual(t.rows, [
            ["Rich text ", "2", "1904-01-01"],          // rich runs joined, phonetic run ignored; cached formula value; 1904 epoch
            ["AB & \u{263A}", "0.25", "2028-12-06"],    // str formula with entities; percent is not a date
            ["TRUE", "#N/A", ""],                       // boolean, error, sparse row 5 after missing row 4
        ])
    }

    func testDatesAndColumns() {
        XCTAssertEqual(XLSXWorkbook.dateString(1, date1904: false), "1899-12-31")
        XCTAssertEqual(XLSXWorkbook.dateString(61, date1904: false), "1900-03-01")
        XCTAssertEqual(XLSXWorkbook.dateString(46362, date1904: false), "2026-12-06")
        XCTAssertEqual(XLSXWorkbook.dateString(0.5, date1904: false), "12:00")
        XCTAssertEqual(XLSXWorkbook.dateString(46362.99999999, date1904: false), "2026-12-07")
        XCTAssertEqual(XLSXWorkbook.column("A1"), 0)
        XCTAssertEqual(XLSXWorkbook.column("Z9"), 25)
        XCTAssertEqual(XLSXWorkbook.column("AA10"), 26)
        XCTAssertTrue(XLSXWorkbook.isDateFormat(id: 14, code: nil))
        XCTAssertTrue(XLSXWorkbook.isDateFormat(id: 170, code: "[$-409]d mmm yyyy;@"))
        XCTAssertFalse(XLSXWorkbook.isDateFormat(id: 171, code: "#,##0.00\" days\""))
        XCTAssertFalse(XLSXWorkbook.isDateFormat(id: 172, code: "[Red]0.00"))
    }

    func testLoadPicksReaderByExtension() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let x = dir.appendingPathComponent("Food.XLSX")
        try fixture("assets.xlsx").write(to: x)
        XCTAssertEqual(try CSVTable.load(path: x.path, sheet: "Food").records.first?["item"], "Beef chilli")
        let tsv = dir.appendingPathComponent("rows.tsv")
        try "item\tsku\nWashers\t2001\n".write(to: tsv, atomically: true, encoding: .utf8)
        XCTAssertEqual(try CSVTable.load(path: tsv.path).records, [["item": "Washers", "sku": "2001"]])
        XCTAssertThrowsError(try CSVTable.load(path: tsv.path, sheet: "1"))
        XCTAssertThrowsError(try CSVTable.load(path: dir.appendingPathComponent("old.xls").path)) { e in
            XCTAssertTrue("\(e)".contains(".xls workbooks"))
        }
    }

    func testRejectsNonWorkbooks() {
        XCTAssertThrowsError(try XLSXWorkbook(data: Data("name,asset\n".utf8)))
        XCTAssertThrowsError(try XLSXWorkbook(data: Data()))
    }
}
