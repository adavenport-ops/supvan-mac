#if os(macOS)
import SupvanLabels
import XCTest
@testable import SupvanPrintApp

final class BatchReviewModelTests: XCTestCase {
    private let template = Template(name: "Inventory", lengthMM: 45, elements: [
        .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
        .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}"))
    ])

    func testRowProofsEqualQueuedLabelsAndBadRowsCanBeExcluded() throws {
        let table = try SpreadsheetTable.parse("Display,Barcode\nPliers,P1\nWrench,Ü\nHammer,H3")
        var review = BatchReviewModel(template: template, table: table, values: [:], templateID: UUID().uuidString)
        review.bind("title", to: .column(0))
        review.bind("code", to: .column(1))
        let first = try review.batch.render(row: 1)
        let third = try review.batch.render(row: 3)
        XCTAssertNotEqual(first.bitmap, third.bitmap)
        var queued = [first]
        XCTAssertThrowsError(try queued.append(contentsOf: review.labels())) { error in
            XCTAssertEqual((error as? BatchReviewModel.RowProblem)?.row, 2)
        }
        XCTAssertEqual(queued.count, 1)
        review.excluded = [2]
        XCTAssertEqual(review.selectedCount, 2)
        XCTAssertEqual(try review.labels().map(\.bitmap), [first.bitmap, third.bitmap])
        review.firstRow = "2"
        XCTAssertEqual(try review.labels().map(\.bitmap), [third.bitmap])
        review.excluded.insert(3)
        XCTAssertThrowsError(try review.labels())
    }

    func testColumnChangesKeepTheDateShownWhenTheReviewOpened() throws {
        let instant = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-06T07:59:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let captured = LabelDateContext(instant: instant, timeZone: zone)
        let template = Template(name: "Inventory", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 4, w: 320, h: 32, text: "", size: 24, dateField: .init())),
            .text(.init(x: 8, y: 48, w: 320, h: 32, text: "{{item}}", size: 24)),
        ])
        let table = try SpreadsheetTable.parse("item,alt\nPliers,Hammer\nWrench,Clamps")
        var review = BatchReviewModel(template: template, table: table, values: [:], templateID: UUID().uuidString,
                                      dateContext: captured)
        let original = try review.batch.render(row: 1).bitmap
        review.bind("item", to: .column(1))
        XCTAssertNotEqual(try review.batch.render(row: 1).bitmap, original)
        let expected = try ["Hammer", "Clamps"].map {
            try Renderer.render(template, record: ["item": $0], dateContext: captured).bitmap
        }
        XCTAssertEqual(try review.labels().map(\.bitmap), expected)
        review.bind("item", to: .column(0))
        XCTAssertEqual(try review.batch.render(row: 1).bitmap, original)
    }

    func testSuccessfulImportCanRememberOrForgetMatchesAfterColumnReorder() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let first = try SpreadsheetTable.parse("Display,Barcode\nPliers,P1")
        let second = try SpreadsheetTable.parse("Barcode,Display\nH3,Hammer")
        var review = BatchReviewModel(template: template, table: first, values: [:], templateID: "tools", preferences: prefs)
        review.bind("title", to: .column(0))
        review.bind("code", to: .column(1))
        review.rememberMapping(true, in: prefs)
        let fresh = BatchReviewModel(template: template, table: second, values: [:], templateID: "tools", preferences: prefs)
        XCTAssertEqual(try fresh.batch.record(row: 1), ["title": "Hammer", "code": "H3"])
        fresh.rememberMapping(false, in: prefs)
        let forgotten = BatchReviewModel(template: template, table: second, values: [:], templateID: "tools", preferences: prefs)
        XCTAssertEqual(Set(forgotten.batch.missingBindings), ["title", "code"])
    }
}
#endif
