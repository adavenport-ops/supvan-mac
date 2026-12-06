#if os(macOS)
import Foundation
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class SharedUsageRefreshTests: XCTestCase {
    private func workspace() throws -> (app: AppModel, store: PrintUsageStore, file: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let model = AppModel(log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: directory))
        model.forceSimulator = true
        return (model, PrintUsageStore(directory: directory), directory.appendingPathComponent("print-usage.json"))
    }

    func testRefreshReadsOtherClientsWhileOpenAndReconnectReloadsTotals() async throws {
        let (app, store, file) = try workspace()
        let printer = UUID(), roll = UsageRoll(kind: .continuous, tag: nil)
        app.refreshPrintUsage()
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try store.update {
            $0.setRemaining(300, for: roll, printer: printer)
            $0.record(printer: printer, roll: roll, run: UUID(), completed: 2, lengthMM: 50)
        }
        app.refreshPrintUsage()
        XCTAssertEqual(app.printUsage.confirmed(for: printer), 2)
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: printer), 200)
        try store.update { $0.record(printer: printer, roll: roll, run: UUID(), completed: 1, lengthMM: 30) }
        await app.connect()
        defer { app.disconnect() }
        XCTAssertEqual(app.printUsage.confirmed(for: printer), 3)
        let external = try store.update { $0.setRemaining(120, for: roll, printer: printer) }
        await app.recheckTape()
        XCTAssertEqual(app.printUsage, external)
        XCTAssertNil(app.usageError)
    }

    func testCorruptOrMissingFileKeepsKnownTotalsAndPendingWritesUntilRecovery() throws {
        let (app, store, file) = try workspace()
        let printer = UUID(), roll = UsageRoll(kind: .continuous, tag: nil), run = UUID()
        let baseline = try store.update {
            $0.setRemaining(500, for: roll, printer: printer)
            $0.record(printer: printer, roll: roll, run: UUID(), completed: 1, lengthMM: 40)
        }
        app.refreshPrintUsage()
        let goodData = try Data(contentsOf: file)
        let broken = Data("incomplete".utf8)
        try broken.write(to: file)
        app.recordUsage(printer: printer, roll: roll, run: run, completed: 1, lengthMM: 30)
        XCTAssertEqual(app.printUsage, baseline)
        XCTAssertNotNil(app.usageError)
        XCTAssertEqual(try Data(contentsOf: file), broken)
        try FileManager.default.removeItem(at: file)
        app.recordUsage(printer: printer, roll: roll, run: run, completed: 2, lengthMM: 30)
        XCTAssertEqual(app.printUsage, baseline)
        XCTAssertNotNil(app.usageError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try goodData.write(to: file, options: .atomic)
        try store.update { $0.record(printer: printer, roll: roll, run: UUID(), completed: 3, lengthMM: 20) }
        app.refreshPrintUsage()
        XCTAssertNil(app.usageError)
        XCTAssertEqual(app.printUsage.confirmed(for: printer), 6)
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: printer), 340)
        app.refreshPrintUsage()
        XCTAssertEqual(try store.load(), app.printUsage)
        XCTAssertEqual(app.printUsage.total, 6)
    }

    func testReplacedLedgerWithSameTotalCannotEraseAnotherPrintersConfirmations() throws {
        let (app, store, file) = try workspace()
        let printer = UUID(), roll = UsageRoll(kind: .dieCut, tag: nil)
        let baseline = try store.update {
            $0.record(printer: printer, roll: roll, run: UUID(), completed: 3, lengthMM: 10)
        }
        app.refreshPrintUsage()
        try FileManager.default.removeItem(at: file)
        let replacement = try store.update {
            $0.record(printer: UUID(), roll: roll, run: UUID(), completed: 3, lengthMM: 10)
        }
        app.refreshPrintUsage()
        XCTAssertNotNil(app.usageError)
        XCTAssertEqual(app.printUsage, baseline)
        XCTAssertEqual(try store.load(), replacement)
    }
}
#endif
