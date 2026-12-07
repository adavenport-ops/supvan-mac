import SupvanCore
@testable import SupvanLabels
import XCTest

final class PrintDraftTests: XCTestCase {
    func testDescriptionProofUsesSelectedProfileAndTape() throws {
        let draft = try PrintDraft.render(.init(source: .description,
            text: "A framed label reading “Spare cables” with “Workshop” below.",
            profile: .g15, tape: .dieCut, lengthMM: 50, gapMM: 2))
        XCTAssertTrue(draft.canStage)
        XCTAssertEqual(draft.tape, .dieCut)
        XCTAssertEqual(draft.estimate.labels, 1)
        XCTAssertEqual(draft.estimate.tapeMM, 52)
        let label = try XCTUnwrap(draft.labels.first)
        let preview = try XCTUnwrap(draft.rows.first?.dots)
        XCTAssertEqual(label.name, "Spare cables")
        XCTAssertEqual(preview, try LabelLayout(labelLengthMM: 50, profile: .g15).printedDots(for: label.bitmap))
        XCTAssertTrue(preview.data.contains(1))
    }

    func testListPreviewDeduplicatesInSourceOrderAndEstimatesTape() throws {
        let draft = try PrintDraft.render(.init(source: .list,
            text: "  Spare cables  \r\n\r\nspare CABLES\nSocket set\nWashers\n", profile: .eSeries,
            tape: .dieCut, lengthMM: 35, gapMM: 6, existing: ["Washers"]))
        XCTAssertEqual(draft.labels.map(\.name), ["Spare cables", "Socket set"])
        XCTAssertEqual(draft.rows.map(\.included), [true, false, true, false])
        XCTAssertEqual(draft.estimate.labels, 2)
        XCTAssertEqual(draft.estimate.tapeMM, 90)
        XCTAssertEqual(draft.tape, .continuous)
    }

    func testBrokenOrEmptySelectionCannotBeStaged() throws {
        let draft = try PrintDraft.render(.init(source: .list, text: "Only a duplicate",
            profile: .eSeries, tape: .continuous, lengthMM: 50, existing: ["Only a duplicate"]))
        XCTAssertFalse(draft.canStage)
        let text = Array(repeating: "Part", count: ProjectLabelSet.maxRows + 1).joined(separator: "\n")
        XCTAssertThrowsError(try PrintDraft.render(.init(source: .list, text: text,
            profile: .eSeries, tape: .continuous, lengthMM: 50)))
    }
}
