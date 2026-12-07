#if os(macOS)
import SupvanCore
import SupvanLabels
import XCTest
@testable import SupvanPreview
@testable import SupvanPrintApp

@MainActor
final class PhoneProjectApprovalTests: XCTestCase {
    func testApprovedPhoneProofEntersQueueWithIdenticalDotsAndQuantity() throws {
        let app = AppModel(persist: false)
        let review = try ProjectLabelSet.review(project: "Organising my pantry", items: [.init(name: "Red lentils", copies: 2)])
        let row = try XCTUnwrap(review.selected.first)
        let label = try XCTUnwrap(row.label)
        let png = PNG.encode(try XCTUnwrap(row.printed), scale: 1)
        let phoneRow = PhoneProjectSession.ProofRow(id: row.id, label: label, png: png)
        let rejected = PhoneProjectSession.Submission(id: UUID(), project: "Pantry", profile: .g15,
                                                      estimate: review.estimate, rows: [phoneRow])
        XCTAssertFalse(app.stagePhoneProject(rejected))
        XCTAssertTrue(app.queue.isEmpty)
        let reviewed = PhoneProjectSession.Submission(id: UUID(), project: "Pantry", profile: .eSeries,
                                                      estimate: review.estimate, rows: [phoneRow])
        XCTAssertTrue(app.stagePhoneProject(reviewed))
        let queued = try XCTUnwrap(app.pending.first)
        XCTAssertEqual(app.copies(for: queued), 2)
        XCTAssertEqual(queued.requiredTape, .continuous)
        XCTAssertEqual(queued.image, label.bitmap)
        XCTAssertEqual(PNG.encode(try app.layout(for: queued).printedDots(for: queued.image), scale: 1), png)
        XCTAssertEqual(app.workspacePage, .queue)
        XCTAssertTrue(app.history.isEmpty)
    }
}
#endif
