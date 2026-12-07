import SupvanLabels
import XCTest

final class ProjectLabelSetTests: XCTestCase {
    func testPantryReviewHoldsDuplicateAndExistingNamesAndUpdatesEstimateAfterEdits() throws {
        var items: [ProjectLabelSet.Item] = [
            .init(name: "Red lentils", detail: "Dry goods", copies: 2),
            .init(name: "Plain flour"),
            .init(name: " plain  FLOUR ", copies: 3),
            .init(name: "Brown rice")
        ]
        func review() throws -> ProjectLabelSet.Review {
            try ProjectLabelSet.review(project: "I’m organising my pantry", items: items, existing: ["brown rice"])
        }
        let proposed = try review()
        XCTAssertEqual(proposed.style, "Pantry jar")
        XCTAssertEqual(proposed.rows.map(\.included), [true, true, false, false])
        XCTAssertEqual(proposed.rows[2].duplicateOf, 2)
        XCTAssertTrue(proposed.rows[3].matchesExisting)
        XCTAssertEqual(proposed.estimate, QueuePlan.estimate([.init(lengthMM: 45, copies: 3)]))
        XCTAssertEqual(proposed.rows[0].printed?.width, 360)

        items[1].include = false
        XCTAssertTrue(try review().rows[2].included, "A skipped first occurrence leaves the second available")
        items[2].name = "Bread flour"
        items[2].copies = 1
        items[3].include = true
        let edited = try review()
        XCTAssertTrue(edited.canStage)
        XCTAssertEqual(edited.selected.map(\.id), [1, 3, 4])
        XCTAssertNil(edited.rows[2].duplicateOf)
        XCTAssertEqual(edited.estimate.tapeMM, 180)
    }

    func testSelectedInvalidItemsBlockStagingAndWireUsesTheFlag() throws {
        let items: [ProjectLabelSet.Item] = [.init(name: "HDMI"), .init(name: "", copies: 3)]
        let invalid = try ProjectLabelSet.review(project: "desk cables", items: items)
        XCTAssertFalse(invalid.canStage)
        XCTAssertEqual(invalid.style, "Wire flag")
        XCTAssertEqual(invalid.lengthMM, 65)
        XCTAssertEqual(invalid.rows[0].label?.bitmap.width, 520)
        var excluded = items
        excluded[1].include = false
        XCTAssertTrue(try ProjectLabelSet.review(project: "desk cables", items: excluded).canStage)

        let oversized = try ProjectLabelSet.review(project: "pantry", items: (1...5).map { .init(name: "Jar \($0)", copies: 50) })
        XCTAssertFalse(oversized.canStage)
        XCTAssertEqual(oversized.estimate.labels, 250)
        XCTAssertTrue(oversized.problems.contains { $0.contains("200") })
    }
}
