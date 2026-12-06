import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class AccountedPrintTests: XCTestCase {
    /// Exercise a physical connection's accounting contract using only an in-process transport.
    private final class Device: ByteTransport {
        let emulator = SimulatedPrinter()
        var beforeWrite: (([UInt8], SimulatedPrinter) -> Void)?
        var onReceive: (([UInt8]) -> Void)? {
            get { emulator.onReceive }
            set { emulator.onReceive = newValue }
        }
        func write(_ data: [UInt8]) async throws {
            beforeWrite?(data, emulator)
            try await emulator.write(data)
        }
    }

    private func store() throws -> PrintUsageStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: dir) }
        return PrintUsageStore(directory: dir)
    }

    private func driver(_ transport: ByteTransport, _ profile: ProtocolProfile) -> E11Driver {
        E11Driver(channel: FrameChannel(transport: transport, sleep: { _ in }), profile: profile)
    }

    private func job(tape: TapeKind = .continuous) -> PrintJob {
        let page = Bitmap(width: 320, height: 96) { x, y in x == y + 20 }
        return PrintJob(pages: [page, page], copies: 2, density: 4, tape: tape, labelLengthMM: 40)
    }

    func testESeriesRecordsEachConfirmedPageOfAPartialCollatedInput() async throws {
        let store = try store(), id = UUID(), device = Device()
        let roll = UsageRoll(kind: .dieCut, tag: "01020304050607")
        try store.update { $0.setRemaining(6, for: roll, printer: id) }
        var stock = [UInt8](repeating: 0, count: 38)
        stock.replaceSubrange(12..<19, with: [1, 2, 3, 4, 5, 6, 7])
        stock[19] = 1 // Non-empty material code.
        stock[29] = 1 // RETURN_MAT byte 39 identifies die-cut stock.
        device.emulator.material = stock
        device.beforeWrite = { bytes, emu in
            if bytes == Frames.command(Cmd.startPrint), emu.writes.contains(bytes) {
                emu.extra[2] = 0x08 // Cover opens as the second label starts.
            }
        }
        do {
            try await AccountedPrint.send(job(tape: .dieCut), using: driver(device, .eSeries), printer: id, store: store)
            XCTFail("A jam after the first copy must stop the job")
        } catch let failure as AccountedPrintFailure {
            XCTAssertEqual(failure.confirmed, 1)
            XCTAssertEqual(failure.total, 4)
        }
        let result = try store.load()
        XCTAssertEqual(result.confirmed(for: id), 1)
        XCTAssertEqual(result.remaining(for: roll, printer: id), 5)
    }

    func testMixedLengthCommandReportsPriorGroupsAndOnlyConfirmedCopiesInFailingGroup() async throws {
        for failAtPreflight in [true, false] {
            let ledger = try store(), id = UUID(), device = Device()
            var first = job()
            first.copies = 1 // two 40 mm labels
            let second = PrintJob(pages: [TestPattern.borderAndGrid(lengthMM: 50)], copies: 3,
                                  density: 4, tape: .continuous, labelLengthMM: 50)
            let last = PrintJob(pages: [TestPattern.borderAndGrid(lengthMM: 60)], copies: 1,
                                density: 4, tape: .continuous, labelLengthMM: 60)
            let start = Frames.command(Cmd.startPrint)
            let faultCommand = failAtPreflight ? Frames.command(Cmd.returnMaterial) : start
            let startsBeforeFault = failAtPreflight ? 2 : 3
            device.beforeWrite = { bytes, emu in
                if bytes == faultCommand, emu.writes.filter({ $0 == start }).count == startsBeforeFault {
                    emu.extra[2] = 0x08 // Cover opens before the second group or as its second copy starts.
                }
            }
            let expected = failAtPreflight ? 2 : 3
            do {
                try await AccountedPrint.sendGroups([first, second, last], using: driver(device, .eSeries), printer: id, store: ledger)
                XCTFail("The command must stop in the second group")
            } catch let failure as AccountedPrintFailure {
                XCTAssertEqual(failure.confirmed, expected)
                XCTAssertEqual(failure.total, 6)
                XCTAssertEqual(failure.groupLengthMM, 50)
                XCTAssertTrue(String(describing: failure.underlying).localizedCaseInsensitiveContains("cover"))
                XCTAssertTrue(failure.description.contains("50 mm group"))
                XCTAssertTrue(failure.description.contains("Confirmed \(expected) of 6"))
            }
            XCTAssertEqual(try ledger.load().confirmed(for: id), expected)
            XCTAssertEqual(device.emulator.writes.filter { $0 == start }.count, failAtPreflight ? 2 : 4)
        }
    }

    func testG15ChargesTheCompleteGroupOnlyAfterCleanIdle() async throws {
        let id = UUID(), store = try store(), device = Device()
        let roll = UsageRoll(kind: .continuous, tag: nil)
        try store.update { $0.setRemaining(200, for: roll, printer: id) }
        let total = try await AccountedPrint.send(job(), using: driver(device, .g15), printer: id, store: store)
        XCTAssertEqual(total, 4)
        let beforeFault = try store.load()
        XCTAssertEqual(beforeFault.confirmed(for: id), 4)
        XCTAssertEqual(beforeFault.remaining(for: roll, printer: id), 40)
        let stuck = Device()
        stuck.beforeWrite = { bytes, emu in
            if bytes == Frames.command(Cmd.inquiryStatus), !emu.buffers.isEmpty, !emu.printing {
                emu.printing = true // All buffers sent, final status never becomes idle.
            }
        }
        do {
            try await AccountedPrint.send(job(), using: driver(stuck, .g15), printer: id, store: store)
            XCTFail("A busy collated job must remain unconfirmed")
        } catch let failure as AccountedPrintFailure {
            XCTAssertEqual(failure.confirmed, 0)
            XCTAssertEqual(failure.total, 4)
        }
        XCTAssertEqual(try store.load(), beforeFault)
    }

    func testLedgerFailureWarnsWithoutTurningCompletedPrintIntoAFailedJob() async throws {
        let store = try store(), device = Device()
        let file = store.directory.appendingPathComponent("print-usage.json")
        let original = Data("damaged ledger".utf8)
        try original.write(to: file)
        var warnings: [String] = []
        let count = try await AccountedPrint.send(job(), using: driver(device, .eSeries), printer: UUID(),
                                                  store: store, warning: { warnings.append($0) })
        XCTAssertEqual(count, 4)
        XCTAssertEqual(warnings.count, 1)
        XCTAssertTrue(warnings[0].contains("confirmed 4 of 4"))
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(device.emulator.writes.filter { $0 == Frames.command(Cmd.startPrint) }.count, 4)
    }

    func testSimulatorCannotChangeUsageWithAStalePhysicalIdentity() async throws {
        let id = UUID(), store = try store()
        let count = try await AccountedPrint.send(job(), using: driver(SimulatedPrinter(), .eSeries), printer: id, store: store)
        XCTAssertEqual(count, 4)
        XCTAssertEqual(try store.load().total, 0)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: store.directory.path).isEmpty)
    }

    func testLostCheckpointRejectsAWriteEvenWhenReplacementHasEqualTotals() throws {
        let id = UUID(), roll = UsageRoll(kind: .continuous, tag: nil), store = try store()
        let original = try store.update { $0.record(printer: id, roll: roll, run: UUID(), completed: 2, lengthMM: 40) }
        let replacement = try store.update {
            $0 = PrintUsage()
            $0.record(printer: id, roll: roll, run: UUID(), completed: 2, lengthMM: 40)
        }
        XCTAssertTrue(original.containsConfirmations(from: original))
        XCTAssertFalse(replacement.containsConfirmations(from: original))
        XCTAssertThrowsError(try store.update {
            guard $0.containsConfirmations(from: original) else { throw CocoaError(.fileReadCorruptFile) }
            $0.setRemaining(300, for: roll, printer: id)
        })
        XCTAssertEqual(try store.load(), replacement)
    }
}
