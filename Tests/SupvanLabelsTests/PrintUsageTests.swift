import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class PrintUsageTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testCheckpointsAreIdempotentAcrossRestartsHistoryPruningAndIntentionalRepeats() throws {
        let dir = try temporaryDirectory()
        let printer = UUID(), run = UUID()
        let roll = UsageRoll(kind: .continuous, tag: "AABBCCDDEEFF12")
        let store = PrintUsageStore(directory: dir)
        try store.update {
            $0.setRemaining(240, for: roll, printer: printer)
            $0.record(printer: printer, roll: roll, run: run, completed: 1, lengthMM: 50)
        }
        let restored = PrintUsageStore(directory: dir)
        try QueueStore(directory: dir).clearHistory()
        let usage = try restored.update {
            for count in [1, 3, 2, 3] {
                $0.record(printer: printer, roll: roll, run: run, completed: count, lengthMM: 50)
            }
            $0.record(printer: printer, roll: roll, run: UUID(), completed: 1, lengthMM: 50)
        }
        XCTAssertEqual(usage.total, 4)
        XCTAssertEqual(usage.remaining(for: roll, printer: printer), 40)
        XCTAssertEqual(try store.load(), usage)
    }

    func testRollsPrintersAndUnitsStaySeparateIncludingPartUsedAndUnknownStock() {
        let a = UUID(), b = UUID()
        let continuous = UsageRoll(kind: .continuous, tag: nil)
        let die = UsageRoll(kind: .dieCut, tag: "00000000000000")
        let other = UsageRoll(kind: .dieCut, tag: "FF001122334455")
        var usage = PrintUsage()
        XCTAssertNil(die.tag)
        XCTAssertNil(UsageRoll(kind: .continuous, tag: "FFFFFFFFFFFFFF").tag)
        XCTAssertNil(usage.remaining(for: die, printer: a))
        usage.setRemaining(8, for: die, printer: a)
        usage.setRemaining(4, for: other, printer: a)
        usage.setRemaining(66, for: continuous, printer: a)
        let run = UUID()
        usage.record(printer: a, roll: die, run: run, completed: 3, lengthMM: 48)
        usage.record(printer: b, roll: die, run: UUID(), completed: 1, lengthMM: 48)
        XCTAssertEqual(usage.remaining(for: die, printer: a), 5)
        XCTAssertNil(usage.remaining(for: die, printer: b))
        XCTAssertEqual(usage.remaining(for: other, printer: a), 4)
        XCTAssertEqual(usage.remaining(for: continuous, printer: a), 66)
        usage.setRemaining(1, for: die, printer: a)
        usage.record(printer: a, roll: die, run: run, completed: 5, lengthMM: 48)
        XCTAssertEqual(usage.remaining(for: die, printer: a), 0)
        XCTAssertEqual(usage.confirmed(for: a), 5)
        XCTAssertEqual(usage.total, 6)
    }

    func testConcurrentStoresPreserveEveryIndependentConfirmation() async throws {
        let directory = try temporaryDirectory()
        let printer = UUID(), roll = UsageRoll(kind: .dieCut, tag: nil)
        let first = PrintUsageStore(directory: directory)
        try first.update { $0.setRemaining(12, for: roll, printer: printer) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let store = PrintUsageStore(directory: directory)
                    try store.update {
                        $0.record(printer: printer, roll: roll, run: UUID(), completed: 1, lengthMM: 35)
                    }
                }
            }
            try await group.waitForAll()
        }
        let usage = try first.load()
        XCTAssertEqual(usage.total, 8)
        XCTAssertEqual(usage.remaining(for: roll, printer: printer), 4)
    }

    func testDamagedLedgerSurvivesAnAttemptedUpdate() throws {
        let directory = try temporaryDirectory()
        let store = PrintUsageStore(directory: directory)
        XCTAssertEqual(try store.load().total, 0)
        let file = directory.appendingPathComponent("print-usage.json")
        let bytes = Data("broken".utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try store.update { _ in })
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
