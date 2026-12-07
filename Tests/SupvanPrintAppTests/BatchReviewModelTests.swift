#if os(macOS)
import SupvanLabels
import XCTest
@testable import SupvanPrintApp

final class BatchReviewModelTests: XCTestCase {
    private let template = Template(name: "Inventory", lengthMM: 45, elements: [
        .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
        .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}"))
    ])

    @MainActor
    func testQuantityReviewAndQueueAgreeOnLabelsAndTape() throws {
        let table = try SpreadsheetTable.parse("title,code,Qty\nPliers,P1, 6 \nHammer,H3,2")
        var review = BatchReviewModel(template: template, table: table, values: [:],
                                      templateID: UUID().uuidString, defaultCopies: 3)
        XCTAssertEqual(try review.labels().map(\.copies), [3, 3])
        review.quantityColumn = 2
        let total = try review.estimate(gapMM: 0)
        XCTAssertEqual(total.labels, 8)
        XCTAssertEqual(total.tapeMM, 360)
        XCTAssertEqual(try review.estimate(gapMM: 3).tapeMM, 384)
        review.excluded.insert(2)
        let app = AppModel(persist: false)
        app.add(rendered: try review.labels(), requiredTape: .continuous)
        XCTAssertEqual(app.pending.count, 1)
        XCTAssertEqual(app.pending.first?.copies, 6)
        XCTAssertEqual(app.pending.first?.requiredTape, .continuous)
        let estimate = try review.estimate(gapMM: app.estimatedGapMM)
        XCTAssertEqual(app.estimate.labels, estimate.labels)
        XCTAssertEqual(app.estimate.tapeMM, estimate.tapeMM)
    }

    @MainActor
    func testNumberedStorageQueueRetainsFullNamesAndOneCopyPerNumber() throws {
        let series = try NumberedLabelSeries(template: Template.load("numbered-storage"), field: "number",
                                             first: "Room/BIN-001", count: 6, values: [:])
        let app = AppModel(persist: false)
        app.copies = 4
        app.add(rendered: try series.renderAll(), requiredTape: .continuous)
        XCTAssertEqual(app.pending.map(\.displayName), series.identifiers)
        XCTAssertEqual(app.estimate.labels, 6)
        XCTAssertEqual(app.estimate.tapeMM, 270)
        XCTAssertEqual(app.pending.last?.image, try series.render(at: 5).bitmap)
    }

    func testInvalidIncludedQuantityBlocksWholeImport() throws {
        for value in ["", "0", "-1", "1.5", "100", "six", "999999999999999999999999"] {
            let table = try SpreadsheetTable.parse("title,code,Qty\nPliers,P1,99\nHammer,H3,\(value)")
            var review = BatchReviewModel(template: template, table: table, values: [:], templateID: UUID().uuidString)
            review.quantityColumn = 2
            XCTAssertThrowsError(try review.estimate(gapMM: 0))
            XCTAssertThrowsError(try review.labels()) { error in
                XCTAssertEqual((error as? BatchReviewModel.RowProblem)?.row, 2)
            }
            review.lastRow = "1"
            XCTAssertEqual(try review.estimate(gapMM: 0).labels, 99)
        }
    }

    func testQuantityMappingRestoresByNameAndCanBeForgotten() throws {
        let suite = ThrowawayDefaults.suite("batch-review")
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ThrowawayDefaults.remove(suite) }
        func model(_ csv: String) throws -> BatchReviewModel {
            BatchReviewModel(template: template, table: try SpreadsheetTable.parse(csv), values: [:],
                             templateID: "tools", preferences: preferences)
        }
        var initial = try model("title,code,Count\nPliers,P1,6")
        initial.quantityColumn = 2
        initial.rememberMapping(true, in: preferences)
        let reordered = try model("Count,title,code\n7,Pliers,P1")
        XCTAssertEqual(reordered.quantityColumn, 0)
        XCTAssertEqual(try reordered.labels().first?.copies, 7)
        reordered.rememberMapping(false, in: preferences)
        XCTAssertNil(try model("Count,title,code\n7,Pliers,P1").quantityColumn)
        var duplicate = try model("Count,title,code,Count\n6,Pliers,P1,8")
        duplicate.quantityColumn = 3
        XCTAssertNil(duplicate.reusableMapping)
        XCTAssertEqual(try duplicate.estimate(gapMM: 0).labels, 8)
    }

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
        let suite = ThrowawayDefaults.suite("batch-review")
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ThrowawayDefaults.remove(suite) }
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
