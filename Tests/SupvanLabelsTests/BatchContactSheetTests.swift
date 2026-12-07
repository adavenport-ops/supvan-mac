import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class BatchContactSheetTests: XCTestCase {
    private func makeEntries(count: Int, lengthMM: Int = 45, copies: (Int) -> Int = { _ in 1 },
                             tape: TapeKind = .continuous, profile: ProtocolProfile = .eSeries) throws -> [BatchContactSheet.Entry] {
        let template = try XCTUnwrap(StarterTemplates.named("numbered-storage"))
        let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
        return try (1...count).map { idx in
            var t = template
            t.lengthMM = lengthMM
            let id = String(format: "GARAGE-%02d", idx)
            let rendered = try Renderer.render(t, record: ["number": id])
            let page = layout.page(for: rendered.bitmap)
            let printed = try layout.printedDots(for: rendered.bitmap)
            return BatchContactSheet.Entry(
                index: idx,
                identifier: id,
                page: page,
                printed: printed,
                lengthMM: lengthMM,
                copies: copies(idx),
                warnings: rendered.warnings,
                tape: tape
            )
        }
    }

    func testContactSheetFor1And6And24LabelsStaysWithinPixelBudget() throws {
        for count in [1, 6, 24] {
            let entries = try makeEntries(count: count, lengthMM: 45)
            let sheet = try BatchContactSheet.render(entries, options: .init(page: 1, pageSize: 24, scale: 2))
            XCTAssertEqual(sheet.pageNumber, 1)
            XCTAssertEqual(sheet.totalPages, 1)
            XCTAssertEqual(sheet.totalEntries, count)
            XCTAssertEqual(sheet.totalCopies, count)
            XCTAssertEqual(sheet.totalTapeMM, count * 45)
            XCTAssertEqual(sheet.entries.count, count)
            XCTAssertEqual(sheet.manifest.count, count)
            XCTAssertLessThanOrEqual(sheet.renderedPixelCount, InkPreview.pixelBudget)
            let png = sheet.pngData()
            XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            let summary = sheet.textSummary()
            for idx in 1...count {
                XCTAssertTrue(summary.contains(String(format: "#%d GARAGE-%02d", idx, idx)))
            }
        }
    }

    func testMaxWidth24LabelsStaysWithinPixelBudget() throws {
        let wide = Bitmap(width: 2400, height: headDots) { x, y in (x + y) % 16 == 0 }
        let entries = (1...24).map { idx in
            BatchContactSheet.Entry(index: idx, identifier: "WIDE-\(idx)", page: wide, printed: wide, lengthMM: 300)
        }
        let sheet = try BatchContactSheet.render(entries, options: .init(page: 1, pageSize: 24, scale: 2))
        XCTAssertLessThanOrEqual(sheet.renderedPixelCount, InkPreview.pixelBudget)
        XCTAssertGreaterThan(sheet.bitmap.width, 2400)
    }

    func testLargeBatchPaginatesAndNeverSilentlyOmitsLabels() throws {
        let entries = try makeEntries(count: 55, lengthMM: 45, copies: { $0 % 5 == 0 ? 3 : 1 })
        let page1 = try BatchContactSheet.render(entries, options: .init(page: 1, pageSize: 24))
        let page2 = try BatchContactSheet.render(entries, options: .init(page: 2, pageSize: 24))
        let page3 = try BatchContactSheet.render(entries, options: .init(page: 3, pageSize: 24))

        XCTAssertEqual(page1.totalPages, 3)
        XCTAssertEqual(page1.startIndex, 1)
        XCTAssertEqual(page1.endIndex, 24)
        XCTAssertEqual(page2.startIndex, 25)
        XCTAssertEqual(page2.endIndex, 48)
        XCTAssertEqual(page3.startIndex, 49)
        XCTAssertEqual(page3.endIndex, 55)

        // Whole-batch totals and manifest include ALL 55 labels on every page.
        let expectedCopies = (1...55).reduce(0) { $0 + ($1 % 5 == 0 ? 3 : 1) }
        XCTAssertEqual(page1.totalCopies, expectedCopies)
        XCTAssertEqual(page1.totalTapeMM, expectedCopies * 45)
        XCTAssertEqual(page1.manifest.count, 55)
        XCTAssertEqual(page3.manifest.count, 55)

        let summary = page1.textSummary()
        XCTAssertTrue(summary.contains("page 1 of 3"))
        XCTAssertTrue(summary.contains("#1 GARAGE-01  x1"))
        XCTAssertTrue(summary.contains("#5 GARAGE-05  x3"))
        XCTAssertTrue(summary.contains("#55 GARAGE-55  x3"))

        XCTAssertThrowsError(try BatchContactSheet.render(entries, options: .init(page: 4, pageSize: 24)))
        XCTAssertThrowsError(try BatchContactSheet.render(entries, options: .init(page: 1, pageSize: 25)))
    }

    func testRollPercentageMatchesPrintUsageStoreSemantics() throws {
        // 18 continuous 45 mm labels = 810 mm; against 4050 mm remaining roll = 20.0%.
        let printer = UUID()
        let roll = UsageRoll(kind: .continuous, tag: "01020304050607")
        var usage = PrintUsage()
        usage.setRemaining(4050, for: roll, printer: printer)
        let remaining = try XCTUnwrap(usage.remaining(for: roll, printer: printer))

        let entries = try makeEntries(count: 18, lengthMM: 45, tape: .continuous)
        let sheet = try BatchContactSheet.render(entries, options: .init(remainingRollAmount: remaining))
        XCTAssertEqual(sheet.totalTapeMM, 810)
        XCTAssertEqual(sheet.rollUnit, "mm")
        XCTAssertEqual(sheet.rollUsagePercent ?? -1, 20.0, accuracy: 0.01)
        XCTAssertNil(sheet.rollShortage)
        XCTAssertTrue(sheet.textSummary().contains("20.0%"))

        // Die-cut roll counts labels rather than mm and flags shortages.
        let dieRoll = UsageRoll(kind: .dieCut, tag: nil)
        usage.setRemaining(10, for: dieRoll, printer: printer)
        let dieRemaining = try XCTUnwrap(usage.remaining(for: dieRoll, printer: printer))
        let dieEntries = try makeEntries(count: 6, lengthMM: 40, copies: { _ in 2 }, tape: .dieCut)
        let dieSheet = try BatchContactSheet.render(dieEntries, options: .init(gapMM: 3, remainingRollAmount: dieRemaining))
        XCTAssertEqual(dieSheet.totalCopies, 12)
        XCTAssertEqual(dieSheet.totalTapeMM, 12 * (40 + 3))
        XCTAssertEqual(dieSheet.rollUnit, "labels")
        XCTAssertEqual(dieSheet.rollUsagePercent ?? -1, 120.0, accuracy: 0.01)
        XCTAssertEqual(dieSheet.rollShortage, 2)
        XCTAssertTrue(dieSheet.textSummary().contains("shortage of 2 labels"))
    }
}
