#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class PrinterAlignmentTests: XCTestCase {
    func testPreferencesArePerPrinterAndSimulatorWithClampedRangeAndReset() throws {
        let suite = "SupvanAlignmentTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var store = PrinterAlignmentStore(defaults: defaults)
        let a = AlignmentTarget.printer(UUID()), b = AlignmentTarget.printer(UUID())
        store[a] = PrinterAlignment(enabled: true, horizontal: 50, vertical: -50)
        store[.simulator] = PrinterAlignment(enabled: true, horizontal: 3)
        var restored = PrinterAlignmentStore(defaults: defaults)
        XCTAssertEqual(restored[a], PrinterAlignment(enabled: true, horizontal: 9, vertical: -9))
        XCTAssertEqual(restored[b], PrinterAlignment())
        XCTAssertEqual(restored[.simulator].horizontal, 3)
        restored[a] = PrinterAlignment()
        XCTAssertEqual(store[a], PrinterAlignment())
        XCTAssertEqual(store[.simulator].horizontal, 3)
        XCTAssertEqual(PrinterAlignmentStore(defaults: nil)[.simulator], PrinterAlignment())
    }

    func testSimulatorFramesFromQuickQueueAndReprintRespectG15Alignment() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let suite = "SupvanAlignmentTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                           printDefaults: defaults)
        app.forceSimulator = true
        let printer = SimulatedPrinter()
        app.profile = .g15
        await app.connect(simulator: printer)
        defer { app.disconnect() }
        let dots = Bitmap(width: 80, height: 12) { x, y in x == 24 + y }

        func shifts(since start: Int) -> [[UInt8]] {
            printer.writes.dropFirst(start).filter { frame in
                frame.count == 16 && (frame[7] == Cmd.setHShift || frame[7] == Cmd.setVShift)
            }
        }
        func waitForQueue() async throws {
            let deadline = Date().addingTimeInterval(12)
            while app.busy && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
            XCTAssertFalse(app.busy)
            XCTAssertEqual(app.batchOutcome?.result, .completed, app.message ?? "")
        }
        var start = printer.writes.count
        let initial = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(initial)
        XCTAssertEqual(shifts(since: start), [Frames.command(Cmd.setHShift), Frames.command(Cmd.setVShift)])

        app.alignment = PrinterAlignment(enabled: true, horizontal: 5, vertical: -4)
        let expected = [Frames.command(Cmd.setHShift, 10), Frames.command(Cmd.setVShift, -8)]
        start = printer.writes.count
        let quick = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(quick)
        XCTAssertEqual(shifts(since: start), expected)
        let label = try XCTUnwrap(app.lastPrinted)

        let file = directory.appendingPathComponent("sample.png")
        try PNG.encode(dots).write(to: file)
        start = printer.writes.count
        app.printImageBatch([file], cutMode: .continuous)
        try await waitForQueue()
        XCTAssertEqual(shifts(since: start), expected)

        start = printer.writes.count
        XCTAssertTrue(app.reprintLabel(label))
        try await waitForQueue()
        XCTAssertEqual(shifts(since: start), expected)

        start = printer.writes.count
        app.profile = .eSeries
        XCTAssertNil(app.alignmentTarget)
        let eSeries = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(eSeries)
        XCTAssertTrue(shifts(since: start).isEmpty)
        app.profile = .g15
        XCTAssertEqual(app.alignment, PrinterAlignment(enabled: true, horizontal: 5, vertical: -4))
        app.alignment = PrinterAlignment(enabled: true, horizontal: 100, vertical: -100)
        start = printer.writes.count
        let limit = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(limit)
        XCTAssertEqual(shifts(since: start), [Frames.command(Cmd.setHShift, 18), Frames.command(Cmd.setVShift, -18)])
        app.alignment = PrinterAlignment(enabled: false, horizontal: 5, vertical: -4)
        start = printer.writes.count
        let disabled = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(disabled)
        XCTAssertEqual(shifts(since: start), [Frames.command(Cmd.setHShift), Frames.command(Cmd.setVShift)])
        app.alignment = PrinterAlignment()
        start = printer.writes.count
        let reset = await app.printNow(dots, lengthMM: 30)
        XCTAssertNil(reset)
        XCTAssertEqual(shifts(since: start), [Frames.command(Cmd.setHShift), Frames.command(Cmd.setVShift)])
    }
}
#endif
