#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class PrintUsageIntegrationTests: XCTestCase {
    func testConnectedSimulatorNeverChargesThePhysicalLedger() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = QueueStore(directory: directory)
        let printer = UUID(), roll = UsageRoll(kind: .continuous, tag: nil)
        let usageStore = PrintUsageStore(directory: directory)
        let prior = try usageStore.update {
            $0.setRemaining(500, for: roll, printer: printer)
            $0.record(printer: printer, roll: roll, run: UUID(), completed: 2, lengthMM: 55)
        }
        let app = AppModel(log: FrameLogFile(url: directory.appendingPathComponent("frames.log")), store: store)
        app.forceSimulator = true
        await app.connect(simulator: SimulatedPrinter())
        defer { app.disconnect() }
        app.forceSimulator = false // The transport is still simulated.
        XCTAssertNil(app.usagePrinter)
        XCTAssertNil(app.usageRoll)
        let dots = Bitmap(width: 80, height: 12) { $0 == $1 + 24 }
        let error = await app.printNow(dots, lengthMM: 35)
        XCTAssertNil(error)
        let file = directory.appendingPathComponent("Small.png")
        try PNG.encode(dots).write(to: file)
        app.printImageBatch([file], cutMode: .continuous)
        let deadline = Date().addingTimeInterval(12)
        while app.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(app.batchOutcome?.result, .completed, app.message ?? "")
        XCTAssertEqual(app.batchOutcome?.simulated, true)
        XCTAssertTrue(store.loadHistory().isEmpty)
        XCTAssertEqual(app.printUsage, prior)
        XCTAssertEqual(try usageStore.load(), prior)
    }

    func testContinuousESeriesKeepsFirstConfirmedCopyWhenSecondCopyFaults() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let defaults = UserDefaults.standard
        let previous = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(previous.merging(["cutMode": "continuous", "profile": "eSeries"]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(previous, forName: UserDefaults.argumentDomain) }
        let app = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")))
        let printer = SimulatedPrinter()
        app.forceSimulator = true
        await app.connect(simulator: printer)
        defer { app.disconnect() }
        app.addTestPattern()
        app.queue[0].copies = 3
        let receive = printer.onReceive
        printer.onReceive = { [weak printer] reply in
            if reply.count > 7, reply[7] == Cmd.startPrint,
               printer?.writes.filter({ $0 == Frames.command(Cmd.startPrint) }).count == 2 {
                printer?.extra[2] = 0x08 // Cover opened after the second START.
            }
            receive?(reply)
        }
        app.printAll()
        let deadline = Date().addingTimeInterval(12)
        while app.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let outcome = try XCTUnwrap(app.batchOutcome)
        guard case .unconfirmed = outcome.result else { return XCTFail("Expected an unconfirmed second copy") }
        XCTAssertTrue(outcome.checkedEachCopy)
        XCTAssertEqual(outcome.finished, 1)
        XCTAssertEqual(app.pending.first?.copies, 2)
    }
}
#endif
