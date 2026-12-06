import XCTest
@testable import SupvanLabels

final class QueuePlanTests: XCTestCase {
    func testEstimate() {
        let lines = [QueuePlan.Line(lengthMM: 40, copies: 2), .init(lengthMM: 30, copies: 1)]
        XCTAssertEqual(QueuePlan.estimate(lines), .init(labels: 3, tapeMM: 110, seconds: nil))
        XCTAssertEqual(QueuePlan.estimate(lines, gapMM: 3, mmPerSecond: 10), .init(labels: 3, tapeMM: 119, seconds: 12))
        XCTAssertEqual(QueuePlan.estimate([]), .init(labels: 0, tapeMM: 0, seconds: nil))
    }

    func testSpeed() {
        XCTAssertEqual(QueuePlan.updatedSpeed(old: nil, mm: 50, seconds: 5), 10)
        XCTAssertEqual(QueuePlan.updatedSpeed(old: 10, mm: 40, seconds: 2)!, 13, accuracy: 1e-9)
        XCTAssertEqual(QueuePlan.updatedSpeed(old: 10, mm: 0, seconds: 2), 10)   // nothing measured
    }

    func testDuration() {
        XCTAssertEqual(QueuePlan.duration(40), "40 s")
        XCTAssertEqual(QueuePlan.duration(125), "2 min 05 s")
    }
}
