import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMCP

private final class SensitiveTestPeripheralLink: ByteTransport {
    let device: SimulatedPrinter
    var failAfterStarts: Int?
    private var startsSeen = 0

    init(_ device: SimulatedPrinter) { self.device = device }

    var onReceive: (([UInt8]) -> Void)? {
        get { device.onReceive }
        set { device.onReceive = newValue }
    }

    func write(_ data: [UInt8]) async throws {
        if let limit = failAfterStarts, data == Frames.command(Cmd.startPrint) {
            startsSeen += 1
            if startsSeen > limit {
                throw E11Error.device("Simulated mid-batch transport failure")
            }
        }
        try await device.write(data)
    }
}

private final class SensitiveSimBackend: PrinterBackend, @unchecked Sendable {
    var simulated = true
    var supportsSourcePayloadRedaction: Bool
    let peripheralID = UUID()
    let printer = SimulatedPrinter()
    lazy var link = SensitiveTestPeripheralLink(printer)
    lazy var channel: FrameChannel = {
        let ch = FrameChannel(transport: simulated ? printer : link, sleep: { _ in })
        ch.logger = { [weak self] dir, bytes, label in
            self?.recordLog(dir, bytes, label)
        }
        return ch
    }()
    let frameLogPath: String
    private let logURL: URL?
    private let lock = NSLock()
    var loggedLines: [String] = []
    var decoder: BarcodeDecoder?

    init(supportsSourcePayloadRedaction: Bool, logURL: URL? = nil) {
        self.supportsSourcePayloadRedaction = supportsSourcePayloadRedaction
        self.logURL = logURL
        self.frameLogPath = logURL?.path ?? "memory"
    }

    private func recordLog(_ dir: FrameDirection, _ bytes: [UInt8], _ label: String) {
        let line = "\(dir.rawValue) \(label)\(bytes.isEmpty ? "" : " " + hex(bytes))"
        lock.lock()
        loggedLines.append(line)
        if let logURL {
            let data = Data((line + "\n").utf8)
            if FileManager.default.fileExists(atPath: logURL.path),
               let handle = try? FileHandle(forWritingTo: logURL) {
                _ = try? handle.seekToEnd()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: logURL)
            }
        }
        lock.unlock()
    }

    func physicalPrinterID(for driver: E11Driver) throws -> UUID? { peripheralID }
    func barcodeDecoder() -> BarcodeDecoder? { decoder }
    func driver(profile: ProtocolProfile) async throws -> E11Driver {
        let d = E11Driver(channel: channel, profile: profile)
        _ = try await d.handshake()
        return d
    }
    func loadImage(path: String, threshold: UInt8) throws -> (Bitmap, [String]) { throw ToolError("unused") }
    func images(inFolder path: String) throws -> [String] { [] }
}

final class MCPSensitiveAndLimitsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-mcp-sensitive-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func call(_ server: MCPServer, _ name: String, _ args: JSON) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                         "params": ["name": .string(name), "arguments": args]]
        let raw = await server.handle(line: req.serialized())
        let out = try XCTUnwrap(raw)
        return try XCTUnwrap(try JSON.parse(out)["result"])
    }

    private func text(_ r: JSON) -> String {
        r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? ""
    }

    private func images(_ r: JSON) -> [JSON] {
        r["content"]?.array?.filter { $0["type"] == "image" } ?? []
    }

    private func extractJobID(_ output: String) throws -> String {
        let range = try XCTUnwrap(output.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression))
        return String(output[range].dropFirst(8).dropLast())
    }

    func testMCPSensitiveModeRedactsDiagnosticsHistoryAndFrameLogWhileAllowingAggregateUsage() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let store = PrintUsageStore(directory: dir)
        let backend = SensitiveSimBackend(supportsSourcePayloadRedaction: true, logURL: logURL)
        backend.simulated = false

        var chip = [UInt8](repeating: 0, count: 37)
        chip.replaceSubrange(12..<19, with: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77])
        chip[19] = 0x80
        chip[30] = 15
        backend.printer.material = chip
        let roll = UsageRoll(kind: .continuous, tag: "11223344556677")
        try store.update { $0.setRemaining(500, for: roll, printer: backend.peripheralID) }

        let fakeSSID = "FAKE_SSID_5tN8"
        let fakePass = "FAKE_WIFI_PASS_9xK2"
        let fakeQR = "WIFI:T:WPA;S:\(fakeSSID);P:\(fakePass);;"
        backend.decoder = ClosureBarcodeDecoder(engineName: "MockVision") { _ in
            [ScanPreflight.DecodedCode(kind: .qr, payload: fakeQR)]
        }

        let tools = PrinterTools(backend: backend, usageStore: store)
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        let args: JSON = [
            "template": "wifi-qr",
            "fields": ["ssid": .string(fakeSSID), "password": .string(fakePass), "security": "WPA"],
            "copies": 2,
            "sensitive": true,
        ]

        // 1. preview_label in sensitive mode omits PNG raster and redacts all private content.
        let preview = try await call(server, "preview_label", args)
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertTrue(images(preview).isEmpty, "sensitive preview must omit raster image from assistant response")
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(text(preview).contains(canary), "preview leaked canary: \(canary)")
        }
        XCTAssertTrue(text(preview).contains("Private label"))

        // 2. batch_contact_sheet in sensitive mode omits PNG raster and redacts identifiers.
        let sheet = try await call(server, "batch_contact_sheet", args)
        XCTAssertEqual(sheet["isError"], false, text(sheet))
        XCTAssertTrue(images(sheet).isEmpty, "sensitive contact sheet must omit raster image")
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(text(sheet).contains(canary))
        }

        // 3. print_labels stages with two-step confirm_print, omitting PNG raster and private text.
        let staged = try await call(server, "print_labels", args)
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(images(staged).isEmpty, "sensitive stage must omit raster image")
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(text(staged).contains(canary))
        }
        XCTAssertTrue(backend.printer.writes.isEmpty)

        // 4. confirm_print prints exact label, updates aggregate usage, skips history, redacts frame log.
        let jobID = try extractJobID(text(staged))
        let printed = try await call(server, "confirm_print", ["job_id": .string(jobID), "confirm": true])
        XCTAssertEqual(printed["isError"], false, text(printed))
        XCTAssertTrue(text(printed).contains("Printed private job"))
        XCTAssertTrue(text(printed).contains("payloads redacted"))
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(text(printed).contains(canary))
        }

        // Aggregate usage updated accurately (2 copies * 60 mm = 120 mm -> 380 mm remaining).
        let usage = try store.load()
        XCTAssertEqual(usage.confirmed(for: backend.peripheralID), 2)
        let templateLen = try XCTUnwrap(StarterTemplates.named("wifi-qr")?.lengthMM)
        XCTAssertEqual(usage.remaining(for: roll, printer: backend.peripheralID), 500 - 2 * templateLen)

        // Persisted history contains ZERO entries.
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)

        // Per-frame protocol log contains ZERO payload hex bytes and ZERO canaries.
        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(frameLog.contains(canary))
        }
        let dataLines = frameLog.split(separator: "\n").filter { $0.contains("TX DATA ") }
        XCTAssertFalse(dataLines.isEmpty)
        for line in dataLines {
            XCTAssertTrue(line.hasSuffix("[redacted]"), "unexpected unredacted DATA line: \(line)")
        }
    }

    func testMCPSensitiveModeWithheldWhenBackendOrChannelCannotRedactAtSource() async throws {
        let dir = try makeTempDir()
        let store = PrintUsageStore(directory: dir)

        // Case 1: Backend does not confirm source redaction (fail-closed default).
        let unredactedBackend = SensitiveSimBackend(supportsSourcePayloadRedaction: false)
        let tools1 = PrinterTools(backend: unredactedBackend, usageStore: store)
        let server1 = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools1.tools)

        let refused = try await call(server1, "print_labels", [
            "description": "Label \"FAKE_SECRET_99\"",
            "sensitive": true,
        ])
        XCTAssertEqual(refused["isError"], true)
        XCTAssertTrue(text(refused).lowercased().contains("withheld"))
        XCTAssertFalse(text(refused).contains("FAKE_SECRET_99"))
        XCTAssertEqual(tools1.pendingCount, 0)
        XCTAssertTrue(unredactedBackend.printer.writes.isEmpty)

        // Case 2: Backend supports redaction at stage time, but channel loses redaction before confirm_print.
        let backend2 = SensitiveSimBackend(supportsSourcePayloadRedaction: true)
        let tools2 = PrinterTools(backend: backend2, usageStore: store)
        let server2 = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools2.tools)

        let staged = try await call(server2, "print_labels", [
            "description": "Label \"FAKE_SECRET_88\"",
            "sensitive": true,
        ])
        XCTAssertEqual(staged["isError"], false, text(staged))
        let id = try extractJobID(text(staged))
        backend2.channel.canRedactPayloadsAtSource = false

        let blocked = try await call(server2, "confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(blocked["isError"], true)
        XCTAssertTrue(text(blocked).lowercased().contains("withheld"))
        XCTAssertTrue(backend2.printer.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty, "No START_PRINT may reach transport when redaction fails")
        XCTAssertTrue(backend2.printer.buffers.isEmpty, "No print buffers may reach transport when redaction fails")
    }

    func testMCPSensitiveModeUnderMidJobFailureKeepsUsageAndDropsHistoryAndPayloads() async throws {
        let dir = try makeTempDir()
        let logURL = dir.appendingPathComponent("frames.log")
        let store = PrintUsageStore(directory: dir)
        let backend = SensitiveSimBackend(supportsSourcePayloadRedaction: true, logURL: logURL)
        backend.simulated = false
        backend.link.failAfterStarts = 1

        let tools = PrinterTools(backend: backend, usageStore: store)
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        let staged = try await call(server, "print_labels", [
            "description": "Label \"FAKE_PIN_482910\"",
            "copies": 2,
            "sensitive": true,
        ])
        XCTAssertEqual(staged["isError"], false, text(staged))
        let id = try extractJobID(text(staged))

        let failed = try await call(server, "confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(failed["isError"], true)
        XCTAssertFalse(text(failed).contains("FAKE_PIN_482910"))

        // Copy 1 was confirmed -> aggregate usage recorded 1, history still empty, frame log redacted.
        XCTAssertEqual(try store.load().confirmed(for: backend.peripheralID), 1)
        XCTAssertTrue(try QueueStore(directory: dir).readHistory().isEmpty)
        let frameLog = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertFalse(frameLog.contains("FAKE_PIN_482910"))
        for line in frameLog.split(separator: "\n") where line.contains("TX DATA ") {
            XCTAssertTrue(line.hasSuffix("[redacted]"))
        }
    }

    func testMCPLocalAgentLimitsEnforcePerJobAndPerClientCapsAndPersistAcrossRestart() async throws {
        let dir = try makeTempDir()
        let store = PrintUsageStore(directory: dir)
        let backend = SensitiveSimBackend(supportsSourcePayloadRedaction: true)
        final class ClockBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Date
            init(_ value: Date) { self.value = value }
            func get() -> Date { lock.lock(); defer { lock.unlock() }; return value }
            func advance(by seconds: TimeInterval) { lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(seconds) }
        }
        let clock = ClockBox(Date(timeIntervalSince1970: 1_760_000_000))
        let limits = AgentLimits(
            maxCopiesPerJob: 3,
            maxTapeMMPerJob: 150,
            maxCopiesPerClient: 4,
            maxTapeMMPerClient: 200,
            windowSeconds: 3600
        )

        let tools = PrinterTools(
            backend: backend,
            usageStore: store,
            clientID: "local-agent",
            agentLimits: limits,
            quotaStoreDirectory: dir
        )
        tools.now = { clock.get() }
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        // Per-job copies limit exceeded (4 > 3).
        let tooManyCopies = try await call(server, "print_labels", [
            "description": "Label \"Boxes\"", "length_mm": 30, "copies": 4,
        ])
        XCTAssertEqual(tooManyCopies["isError"], true)
        XCTAssertTrue(text(tooManyCopies).contains("per-job limit"))

        // Per-job tape limit exceeded (2 * 80 = 160 > 150).
        let tooMuchTape = try await call(server, "print_labels", [
            "description": "Label \"Boxes\"", "length_mm": 80, "copies": 2,
        ])
        XCTAssertEqual(tooMuchTape["isError"], true)
        XCTAssertTrue(text(tooMuchTape).contains("per-job limit"))

        // Stage 2 labels * 50 mm = 100 mm -> succeeds.
        let job1 = try await call(server, "print_labels", [
            "description": "Label \"Shelf A\"", "length_mm": 50, "copies": 2,
        ])
        XCTAssertEqual(job1["isError"], false, text(job1))
        let id1 = try extractJobID(text(job1))

        // Staging another 3 * 50 = 150 mm while job1 is still pending exceeds client cap (2+3=5 > 4).
        let floodAttempt = try await call(server, "print_labels", [
            "description": "Label \"Shelf B\"", "length_mm": 50, "copies": 3,
        ])
        XCTAssertEqual(floodAttempt["isError"], true)
        XCTAssertTrue(text(floodAttempt).contains("remaining allowance"))

        // Confirm job1 (consumes 2 copies, 100 mm).
        let confirmed1 = try await call(server, "confirm_print", ["job_id": .string(id1), "confirm": true])
        XCTAssertEqual(confirmed1["isError"], false, text(confirmed1))

        // Restart PrinterTools against the same directory: persisted client quota remembers 2 copies / 100 mm.
        let restarted = PrinterTools(
            backend: backend,
            usageStore: store,
            clientID: "local-agent",
            agentLimits: limits,
            quotaStoreDirectory: dir
        )
        restarted.now = { clock.get() }
        let server2 = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: restarted.tools)

        // 2 more copies of 60 mm = 120 mm exceeds remaining 100 mm tape.
        let overTape = try await call(server2, "print_labels", [
            "description": "Label \"Shelf C\"", "length_mm": 60, "copies": 2,
        ])
        XCTAssertEqual(overTape["isError"], true)
        XCTAssertTrue(text(overTape).contains("remaining allowance"))

        // Advance past the 1-hour rolling window -> allowance resets.
        clock.advance(by: 3601)
        let afterWindow = try await call(server2, "print_labels", [
            "description": "Label \"Shelf C\"", "length_mm": 60, "copies": 2,
        ])
        XCTAssertEqual(afterWindow["isError"], false, text(afterWindow))

        // Verify agent-quota.json contains zero label text.
        let quotaJSON = try String(contentsOf: dir.appendingPathComponent("agent-quota.json"), encoding: .utf8)
        XCTAssertFalse(quotaJSON.contains("Shelf A"))
        XCTAssertFalse(quotaJSON.contains("Shelf C"))
    }
}
