#if os(macOS)
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

@MainActor
final class PrinterDetailsTests: XCTestCase {
    func testReadOnlyRefreshAndExclusiveCommandsClearOnDisconnect() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let model = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: directory))
        let sim = SimulatedPrinter(deviceName: "G15")
        sim.dpi = 765
        var chip = [UInt8](repeating: 0, count: 37)
        chip[19] = 0xaa
        chip[30] = 15
        chip[33] = 42
        sim.material = chip
        model.forceSimulator = true
        await model.connect(simulator: sim)
        XCTAssertTrue(model.simulatedConnection)
        XCTAssertEqual(model.model, "G15")
        XCTAssertEqual(model.firmware, 0)
        XCTAssertNil(model.bluetoothDetails)
        XCTAssertEqual(model.tape?.remaining, 42)
        XCTAssertEqual(model.tape?.materialCode, "AA00000000000000")
        XCTAssertNil(model.protocolReplies[Cmd.readDPI])
        let before = sim.writes.count
        await model.recheckTape(bluetooth: .standardInformation)
        XCTAssertEqual(sim.writes.dropFirst(before).map { $0[7] }, [Cmd.returnMaterial, Cmd.rereadMaterial, Cmd.inquiryStatus, Cmd.readDPI])
        XCTAssertEqual(Replies.reportedDotsPerMM(model.protocolReplies[Cmd.readDPI]), 7.65)
        XCTAssertEqual(model.protocolReplies[Cmd.inquiryStatus], model.status?.raw)
        XCTAssertNotNil(model.statusReadAt)

        model.busy = true
        let checked = sim.writes.count
        await model.recheckTape(bluetooth: .standardInformation)
        XCTAssertEqual(sim.writes.count, checked)
        model.busy = false

        model.feed()
        model.feed()
        XCTAssertTrue(model.servicingPrinter)
        await model.recheckTape(bluetooth: .allReadable)
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while model.feedingTape && clock.now < deadline { try await clock.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(model.feedingTape)
        XCTAssertEqual(sim.writes.dropFirst(checked).map { $0[7] }, [Cmd.paperSkip])

        model.disconnect()
        XCTAssertNil(model.tape)
        XCTAssertNil(model.model)
        XCTAssertNil(model.firmware)
        XCTAssertNil(model.statusReadAt)
        XCTAssertTrue(model.protocolReplies.isEmpty)

        await model.connect(simulator: SimulatedPrinter())
        XCTAssertNil(model.tape)
        XCTAssertNil(model.protocolReplies[Cmd.readDPI])
        model.disconnect()
    }
}
#endif
