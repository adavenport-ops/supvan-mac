import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class LabelDateFieldTests: XCTestCase {
    func testLocalMidnightAndCalendarDayOffsetAcrossDaylightSaving() throws {
        let before = try context("2025-03-09T07:59:00Z")
        let after = try context("2025-03-09T08:00:00Z")
        let date = LabelDateField()
        XCTAssertEqual(try date.value(in: before), "2025-03-08")
        XCTAssertEqual(try date.value(in: after), "2025-03-09")
        XCTAssertEqual(try LabelDateField(format: .dayFirst).value(in: before), "08/03/2025")
        XCTAssertEqual(try LabelDateField(format: .monthFirst).value(in: before), "03/08/2025")
        XCTAssertEqual(try LabelDateField(format: .isoDateTime, daysOffset: 1).value(in: before), "2025-03-09 23:59 PDT")
        XCTAssertEqual(try LabelDateField(daysOffset: -1).value(in: after), "2025-03-08")
    }

    func testTemplateRoundTripKeepsDateEditableAndSpreadsheetDateLiteral() throws {
        let template = Template(name: "Dates", lengthMM: 50, elements: [
            dateText(),
            .text(.init(x: 8, y: 48, w: 320, h: 32, text: "{{received}}", size: 24)),
        ])
        let reopened = try Template.decode(template.encoded())
        XCTAssertEqual(reopened, template)
        XCTAssertEqual(reopened.fields, ["received"])
        let day = try context("2025-03-09T07:59:00Z")
        let filled = try reopened.filled(with: ["received": "2023-05-30"], dateContext: day)
        XCTAssertEqual(filled.elements, [
            .text(.init(x: 8, y: 8, w: 320, h: 32, text: "2025-03-08", size: 24)),
            .text(.init(x: 8, y: 48, w: 320, h: 32, text: "2023-05-30", size: 24)),
        ])
        let nextDay = try context("2025-03-09T08:00:00Z")
        let original = try Renderer.render(reopened, record: ["received": "2023-05-30"], dateContext: day).bitmap
        XCTAssertEqual(try Renderer.render(filled, dateContext: nextDay).bitmap, original)
        XCTAssertNotEqual(try Renderer.render(reopened, record: ["received": "2023-05-30"], dateContext: nextDay).bitmap, original)
    }

    func testBatchProofAndEveryRowUseOneDateContext() throws {
        let template = Template(name: "Dates", lengthMM: 50, elements: [dateText()])
        let table = try CSVTable.parse("item\nFirst\nSecond\n")
        let day = try context("2025-03-09T07:59:00Z")
        let batch = LabelBatch(template: template, table: table, values: [:], dateContext: day)
        let proof = try batch.render(row: 1)
        let nextDay = try context("2025-03-09T08:00:00Z")
        let lateBatch = LabelBatch(template: template, table: table, values: [:], dateContext: nextDay)
        XCTAssertNotEqual(proof.bitmap, try lateBatch.render(row: 1).bitmap)
        XCTAssertEqual(try batch.render(rows: 1...2).map(\.bitmap), [proof.bitmap, proof.bitmap])
    }

    func testOutOfRangeOffsetFailsWhenLoadingOrRendering() throws {
        let template = Template(name: "Dates", lengthMM: 50, elements: [
            dateText(.init(daysOffset: LabelDateField.allowedDayOffsets.upperBound + 1)),
        ])
        XCTAssertThrowsError(try Template.decode(template.encoded()))
        XCTAssertThrowsError(try Renderer.render(template))
    }

    private func context(_ instant: String) throws -> LabelDateContext {
        try LabelDateContext(instant: XCTUnwrap(ISO8601DateFormatter().date(from: instant)),
                             timeZone: XCTUnwrap(TimeZone(identifier: "America/Los_Angeles")))
    }

    private func dateText(_ date: LabelDateField = .init()) -> Template.Element {
        .text(.init(x: 8, y: 8, w: 320, h: 32, text: "", size: 24, dateField: date))
    }
}
