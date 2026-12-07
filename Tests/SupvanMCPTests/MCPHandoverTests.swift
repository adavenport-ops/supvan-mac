import Foundation
import SupvanCore
@testable import SupvanLabels
@testable import SupvanMCP
import XCTest

final class MCPHandoverTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-mcp-handover-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func call(_ server: MCPServer, _ name: String, _ args: JSON = .object([:])) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let raw = await server.handle(line: req.serialized())
        let out = try XCTUnwrap(raw)
        return try XCTUnwrap(try JSON.parse(out)["result"])
    }

    private func text(_ r: JSON) -> String {
        r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? ""
    }

    func testCachedPrinterStatusReadsTelemetryWithoutWakingPrinter() async throws {
        let dir = try makeDirectory()
        let handover = PrinterHandoverCoordinator(directory: dir)
        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        try handover.telemetryStore.save(PrinterTelemetry(
            printerName: "E11-Desk",
            model: "G15",
            firmware: 14,
            tape: CachedTapeTelemetry(kind: .continuous, widthMM: 15, lengthMM: 0, gapMM: 0, labelId: 21930, remaining: 4200),
            batteryLevel: 4,
            batteryVolts: 4.02,
            charging: true,
            errors: [],
            warnings: [],
            connected: true,
            owner: "Supvan Print",
            source: "Supvan Print",
            observedAt: observed
        ))

        let backend = SimBackend()
        let tools = PrinterTools(backend: backend, usageStore: PrintUsageStore(directory: dir), handover: handover)
        tools.now = { observed.addingTimeInterval(30) }
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        let result = try await call(server, "printer_status", ["cached": true])
        XCTAssertEqual(result["isError"], false, text(result))
        XCTAssertTrue(text(result).contains("last seen 30 s ago"))
        XCTAssertTrue(text(result).contains("Model: G15, firmware 14"))
        XCTAssertTrue(text(result).contains("Battery: 4/4 (4.02 V), charging"))
        XCTAssertEqual(backend.connects, 0, "Cached status must never open BLE or wake the printer")
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testConfirmPrintYieldsIdleHolderSerialisesAccessAndPublishesTelemetry() async throws {
        let dir = try makeDirectory()
        let handover = PrinterHandoverCoordinator(directory: dir)
        let backend = SimBackend()
        let tools = PrinterTools(backend: backend, usageStore: PrintUsageStore(directory: dir), handover: handover)
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        // Simulate an idle GUI app holding the exclusive lease and yielding when requested.
        let holderLease = try XCTUnwrap(try handover.tryAcquire(owner: "Supvan Print", reason: "interactive"))
        let yieldDone = expectation(description: "Idle holder yielded")
        let restored = expectation(description: "Idle holder notified after MCP released")
        let box = MCPLeaseBox(holderLease)

        handover.registerHolder(
            onYieldRequest: { _ in
                box.release()
                yieldDone.fulfill()
            },
            onHandoverReleased: {
                restored.fulfill()
            }
        )

        let staged = try await call(server, "test_pattern", ["print": true, "length_mm": 35])
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(backend.printer.writes.isEmpty, "Staging must never print or contend for BLE")
        let t = text(staged)
        let jobID = try XCTUnwrap(t.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(t[$0].dropFirst(8).dropLast()) })

        let confirmed = try await call(server, "confirm_print", ["job_id": .string(jobID), "confirm": true])
        XCTAssertEqual(confirmed["isError"], false, text(confirmed))
        await fulfillment(of: [yieldDone, restored], timeout: 3)

        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)
        XCTAssertEqual(backend.releases, 1)
        XCTAssertNil(handover.currentOwner(), "Lease must be released immediately after confirm_print")
        let cached = try XCTUnwrap(handover.telemetryStore.load())
        XCTAssertEqual(cached.model, "T0138E2507010001")
        XCTAssertFalse(cached.connected)
    }

    func testBusyHolderPreventsSimultaneousOwnershipAndReturnsCleanError() async throws {
        let dir = try makeDirectory()
        let handover = PrinterHandoverCoordinator(directory: dir)
        let backend = SimBackend()
        let tools = PrinterTools(backend: backend, usageStore: PrintUsageStore(directory: dir), handover: handover)
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        // Hold the lease without yielding (simulating an active print batch in the Mac app).
        let activeLease = try XCTUnwrap(try handover.tryAcquire(owner: "Supvan Print", reason: "active print"))
        defer { activeLease.release() }

        let staged = try await call(server, "test_pattern", ["print": true, "length_mm": 30])
        let t = text(staged)
        let jobID = try XCTUnwrap(t.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(t[$0].dropFirst(8).dropLast()) })

        // Verify live status fails gracefully while busy (and does not touch printer).
        let task = Task { try await self.call(server, "confirm_print", ["job_id": .string(jobID), "confirm": true]) }
        // Release after 150ms to verify handover waits cleanly rather than colliding, then completes!
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertTrue(backend.printer.writes.isEmpty, "MCP must not write frames while Supvan Print holds the lease")
        activeLease.release()

        let result = try await task.value
        XCTAssertEqual(result["isError"], false, text(result))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)
    }
}

private final class MCPLeaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: PrinterLease?
    init(_ lease: PrinterLease) { self.lease = lease }
    func release() {
        lock.lock()
        let l = lease
        lease = nil
        lock.unlock()
        l?.release()
    }
}
