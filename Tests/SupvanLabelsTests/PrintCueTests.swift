import XCTest
@testable import SupvanLabels

final class PrintCueTests: XCTestCase {
    private let events: [PrintCueEvent] = [
        .cutDue(done: 3, total: 10, seconds: 5),
        .cutDue(done: 1, total: 2, seconds: nil),
        .batchComplete(finished: 12, cutLast: true),
        .batchComplete(finished: 1, cutLast: false),
        .fault("The printer cover is open."),
        .fault("  "),
    ]

    func testOffIsSilentForEveryEvent() {
        for event in events { XCTAssertNil(PrintCueMapper.cue(for: event, mode: .off), "\(event)") }
        XCTAssertEqual(PrintCueMode.allCases, [.off, .chime, .spoken])
    }

    func testChimeModeNeverSpeaksAndFaultsUseTheDistinctTone() {
        for event in events {
            let cue = PrintCueMapper.cue(for: event, mode: .chime)
            XCTAssertNotNil(cue)
            XCTAssertNil(cue?.speech, "\(event)")
        }
        XCTAssertEqual(PrintCueMapper.cue(for: .cutDue(done: 3, total: 10, seconds: 5), mode: .chime)?.sound, .chime)
        XCTAssertEqual(PrintCueMapper.cue(for: .batchComplete(finished: 3, cutLast: true), mode: .chime)?.sound, .chime)
        XCTAssertEqual(PrintCueMapper.cue(for: .fault("x"), mode: .chime)?.sound, .alert)
    }

    func testSpokenModeAnnouncesCutsFaultsAndCompletion() {
        func speech(_ event: PrintCueEvent) -> String? { PrintCueMapper.cue(for: event, mode: .spoken)?.speech }
        XCTAssertEqual(speech(.cutDue(done: 3, total: 10, seconds: 5)), "Printed 3 of 10. Cut now, 5 seconds.")
        XCTAssertEqual(speech(.cutDue(done: 1, total: 2, seconds: 1)), "Printed 1 of 2. Cut now, 1 second.")
        XCTAssertEqual(speech(.cutDue(done: 1, total: 2, seconds: nil)), "Printed 1 of 2. Cut now.")
        XCTAssertEqual(speech(.batchComplete(finished: 12, cutLast: true)), "Batch complete. 12 labels. Cut the last label.")
        XCTAssertEqual(speech(.batchComplete(finished: 1, cutLast: false)), "Batch complete. 1 label.")
        XCTAssertEqual(speech(.fault("Requires die-cut tape.")), "Printer fault. Requires die-cut tape.")
        XCTAssertEqual(speech(.fault("  ")), "Printer fault.")
        XCTAssertEqual(PrintCueMapper.cue(for: .fault("x"), mode: .spoken)?.sound, .alert)
        XCTAssertEqual(PrintCueMapper.cue(for: .cutDue(done: 1, total: 2, seconds: nil), mode: .spoken)?.sound, .chime)
    }
}
