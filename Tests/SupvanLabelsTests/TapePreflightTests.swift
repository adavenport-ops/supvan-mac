import SupvanCore
import XCTest
@testable import SupvanLabels

final class TapePreflightTests: XCTestCase {
    func testDetectedStockOverridesSelectedStockForTemplates() {
        let continuous = TapePreflight(selected: .dieCut, detected: .continuous)
        XCTAssertNil(continuous.problem(for: .continuous))
        let problem = continuous.problem(for: .dieCut)
        XCTAssertTrue(problem?.contains("detected continuous") ?? false)
        XCTAssertTrue(problem?.contains("Recheck tape") ?? false)
        XCTAssertTrue(problem?.contains("skip incompatible rows") ?? false)
        XCTAssertNil(continuous.problem(for: nil))
    }

    func testFallbackAndStaleStock() {
        let selected = TapePreflight(selected: .dieCut, detected: nil)
        XCTAssertNil(selected.problem(for: .dieCut))
        XCTAssertTrue(selected.problem(for: .continuous)?.contains("Selected tape is die-cut") ?? false)

        let needsRecheck = TapePreflight(selected: .dieCut, detected: nil, needsRecheck: true)
        XCTAssertTrue(needsRecheck.problem(for: .dieCut)?.contains("Recheck tape") ?? false)
        XCTAssertNil(needsRecheck.problem(for: nil))
    }

    func testRecheckingReplacementRollReadsTapeAndStatusWithoutSendingAJob() async throws {
        let printer = SimulatedPrinter()
        let driver = E11Driver(channel: FrameChannel(transport: printer, sleep: { _ in }))
        var material = [UInt8](repeating: 0, count: 37)
        material[19] = 0x12
        material[30] = 12
        material[31] = 40
        printer.material = material

        let first = try await TapePreflight.read(using: driver)
        XCTAssertEqual(first.tape?.kind, .continuous)
        XCTAssertNotNil(TapePreflight(selected: .dieCut, detected: first.tape?.kind).problem(for: .dieCut))
        material[29] = 129
        printer.material = material

        let replacement = try await TapePreflight.read(using: driver)
        XCTAssertEqual(replacement.tape?.kind, .dieCut)
        XCTAssertFalse(replacement.status.noTape)
        XCTAssertNil(TapePreflight(selected: .continuous, detected: replacement.tape?.kind).problem(for: .dieCut))

        let query = [Cmd.returnMaterial, Cmd.rereadMaterial, Cmd.inquiryStatus]
        XCTAssertEqual(printer.writes.map { $0[7] }, query + query)
        XCTAssertTrue(printer.buffers.isEmpty)
    }

    func testTemplateHintsMapToTapeKind() {
        var template = Template(name: "Stock test", lengthMM: 50, elements: [])
        XCTAssertNil(template.tapeHint)
        template.tape = "die-cut"
        XCTAssertEqual(template.tapeHint, .dieCut)
        template.tape = "continuous"
        XCTAssertEqual(template.tapeHint, .continuous)
    }
}
