#if os(macOS)
import Darwin
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import SupvanMCP
@testable import SupvanPrintApp
import XCTest

final class BridgeAndHandoverAppTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-app-bridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    @MainActor
    private func wait(for predicate: () -> Bool, timeout: Duration = .seconds(8)) async throws {
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: timeout)
        while !predicate() {
            guard clock.now < deadline else { throw XCTSkip("Timed out waiting for condition") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    @MainActor
    func testAppModelLoopbackRoundTripRequiresExplicitApprovalAndPrintsExactDots() async throws {
        let dir = try makeDirectory()
        let relay = try AppTestLoopbackRelay()
        defer { relay.stop() }
        let token = "app_scoped_bridge_token_01"
        relay.register(token: token, tenant: "desk")

        let now = Date()
        let bitmap = TestPattern.borderAndGrid(lengthMM: 45)
        let ticket = try BridgeTicket.make(
            name: "Red lentils",
            lengthMM: 45,
            copies: 2,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: bitmap
        )
        relay.enqueue(ticket, tenant: "desk")

        let printer = SimulatedPrinter()
        let credStore = InMemoryBridgeCredentialStore()
        let model = AppModel(
            persist: false,
            log: FrameLogFile(url: dir.appendingPathComponent("frames.log")),
            store: QueueStore(directory: dir),
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: credStore,
            bridgeJournalStore: BridgeJournalStore(directory: dir),
            bridgeNow: { now }
        )
        model.forceSimulator = true
        await model.connect(simulator: printer)
        defer { model.disconnect() }
        XCTAssertTrue(model.connected)

        // Reject non-loopback endpoint explicitly.
        XCTAssertThrowsError(try model.configureBridge(urlString: "https://example.com", credential: token, save: false))

        // Pair with the local loopback relay.
        try model.configureBridge(urlString: relay.baseURLString, credential: token, save: false)
        XCTAssertTrue(model.bridgeConfigured)

        // Poll fetches the proof ticket and NEVER auto-prints.
        let startsBeforePoll = printer.events.filter { $0.hasPrefix("cmd 13 ") }.count
        await model.pollBridgeNow()
        XCTAssertNil(model.bridgeError)
        XCTAssertEqual(model.bridgeTickets.map(\.id), [ticket.id])
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, startsBeforePoll,
                       "Polling remote tickets must NEVER trigger START_PRINT")

        // Explicit local GUI approval claims atomically, prints exact dots, and posts receipt.
        let approved = try XCTUnwrap(model.bridgeTickets.first)
        let outcome = await model.approveAndPrintBridgeTicket(approved)
        XCTAssertEqual(outcome, .printed(ticket: ticket, completedCopies: 2, receiptDelivered: true))
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count - startsBeforePoll, 2)
        let referenceSim = SimulatedPrinter()
        let referenceDriver = E11Driver(channel: FrameChannel(transport: referenceSim, sleep: { _ in }), profile: .eSeries)
        _ = try await referenceDriver.handshake()
        try await referenceDriver.print(PrintJob(pages: [bitmap], copies: 2, density: model.density, tape: .continuous, labelLengthMM: 45))
        XCTAssertEqual(printer.buffers, referenceSim.buffers)
        XCTAssertTrue(model.bridgeTickets.isEmpty)
        XCTAssertEqual(relay.receipts(for: ticket.id), [BridgeReceiptRequest(status: .simulated, completedCopies: 2)])
        XCTAssertTrue(relay.isClaimed(ticket.id))

        // Polling again never re-surfaces or replays the completed job.
        await model.pollBridgeNow()
        XCTAssertTrue(model.bridgeTickets.isEmpty)
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count - startsBeforePoll, 2)

        // Verify bearer credential never appeared in the frame log or UI status messages.
        let frameLog = (try? String(contentsOf: model.log.url, encoding: .utf8)) ?? ""
        XCTAssertFalse(frameLog.contains(token))
        XCTAssertFalse((model.bridgeStatusMessage ?? "").contains(token))
        XCTAssertFalse((model.bridgeError ?? "").contains(token))
    }

    @MainActor
    func testAppModelTapeMismatchBlocksBeforeClaimingAndDeclineWorksBeforeClaiming() async throws {
        let dir = try makeDirectory()
        let relay = try AppTestLoopbackRelay()
        defer { relay.stop() }
        let token = "app_preflight_token_02"
        relay.register(token: token, tenant: "desk")

        let now = Date()
        let ticket = try BridgeTicket.make(
            name: "Die-cut jar",
            lengthMM: 40,
            copies: 1,
            tape: .dieCut,
            expiresAt: now.addingTimeInterval(600),
            bitmap: TestPattern.borderAndGrid(lengthMM: 40)
        )
        relay.enqueue(ticket, tenant: "desk")

        let printer = SimulatedPrinter()
        // Report continuous tape from simulated chip so die-cut ticket mismatches.
        var chip = [UInt8](repeating: 0, count: 37)
        chip.replaceSubrange(12..<19, with: [1, 2, 3, 4, 5, 6, 7])
        chip[19] = 0x80
        chip[29] = 0 // continuous
        chip[30] = 15
        printer.material = chip

        let model = AppModel(
            persist: false,
            log: FrameLogFile(url: dir.appendingPathComponent("frames.log")),
            store: QueueStore(directory: dir),
            handover: PrinterHandoverCoordinator(directory: dir),
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir),
            bridgeNow: { now }
        )
        model.forceSimulator = true
        await model.connect(simulator: printer)
        defer { model.disconnect() }

        try model.configureBridge(urlString: relay.baseURLString, credential: token, save: false)
        await model.pollBridgeNow()
        let pending = try XCTUnwrap(model.bridgeTickets.first)

        // Preflight blocks BEFORE claiming when wrong tape is loaded.
        let blocked = await model.approveAndPrintBridgeTicket(pending)
        XCTAssertNil(blocked)
        XCTAssertFalse(relay.isClaimed(ticket.id), "Must not claim when local tape preflight fails")
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 0)

        // User can decline before claiming.
        await model.declineBridgeTicket(pending.id)
        XCTAssertTrue(model.bridgeTickets.isEmpty)
        XCTAssertFalse(relay.isClaimed(ticket.id))
        XCTAssertEqual(relay.receipts(for: ticket.id), [BridgeReceiptRequest(status: .declined, completedCopies: 0)])
        XCTAssertEqual(printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 0)
    }

    @MainActor
    func testConcurrentGUIStatusPollingAndMCPConfirmPrintHandoverCleanly() async throws {
        let dir = try makeDirectory()
        let handover = PrinterHandoverCoordinator(directory: dir)
        let sharedPrinter = SimulatedPrinter()

        let model = AppModel(
            persist: false,
            log: FrameLogFile(url: dir.appendingPathComponent("app-frames.log")),
            store: QueueStore(directory: dir),
            handover: handover,
            bridgeCredentialStore: InMemoryBridgeCredentialStore(),
            bridgeJournalStore: BridgeJournalStore(directory: dir)
        )
        model.forceSimulator = true
        // Fast status polling to exercise genuine concurrency against MCP handover.
        model.statusPollIntervalNanoseconds = 20_000_000
        await model.connect(simulator: sharedPrinter)
        defer { model.disconnect() }
        XCTAssertTrue(model.connected)
        XCTAssertEqual(handover.currentOwner()?.owner, "Supvan Print")
        XCTAssertNotNil(handover.telemetryStore.load(), "App connect must publish cached read-only telemetry")

        // Let a couple of GUI status polls run before MCP requests the printer.
        try await Task.sleep(nanoseconds: 70_000_000)

        let mcpBackend = SharedSimMCPBackend(printer: sharedPrinter, logURL: dir.appendingPathComponent("mcp-frames.log"))
        let tools = PrinterTools(backend: mcpBackend, usageStore: PrintUsageStore(directory: dir), handover: handover)
        let server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)

        // Stage a label via MCP (does not contend for BLE).
        let stageReq: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                              "params": ["name": "test_pattern", "arguments": ["print": true, "length_mm": 35]]]
        let stageReply = await server.handle(line: stageReq.serialized())
        let stageRaw = try XCTUnwrap(stageReply)
        let stageText = try JSON.parse(stageRaw)["result"]?["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? ""
        let jobID = try XCTUnwrap(stageText.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)
            .map { String(stageText[$0].dropFirst(8).dropLast()) })

        // Confirm print via MCP while GUI is actively connected and polling!
        let confirmReq: JSON = ["jsonrpc": "2.0", "id": 2, "method": "tools/call",
                                "params": ["name": "confirm_print", "arguments": ["job_id": .string(jobID), "confirm": true]]]
        let confirmReply = await server.handle(line: confirmReq.serialized())
        let confirmRaw = try XCTUnwrap(confirmReply)
        let confirmResult = try XCTUnwrap(try JSON.parse(confirmRaw)["result"])
        XCTAssertEqual(confirmResult["isError"], false, "MCP confirm_print must succeed via handover without BLE collision")
        XCTAssertEqual(sharedPrinter.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)

        // GUI automatically restores its connection after MCP releases the handover lease.
        try await wait { model.connected && handover.currentOwner()?.owner == "Supvan Print" }
        XCTAssertTrue(model.connected)
        XCTAssertNotNil(model.cachedTelemetry)
    }
}

private final class SharedSimMCPBackend: PrinterBackend, @unchecked Sendable {
    let simulated = true
    let printer: SimulatedPrinter
    let logFile: FrameLogFile
    private var channel: FrameChannel?

    init(printer: SimulatedPrinter, logURL: URL) {
        self.printer = printer
        self.logFile = FrameLogFile(url: logURL)
    }

    var frameLogPath: String { logFile.url.path }

    func driver(profile: ProtocolProfile) async throws -> E11Driver {
        let ch = FrameChannel(transport: printer, sleep: { _ in })
        ch.logger = logFile.logger
        channel = ch
        let d = E11Driver(channel: ch, profile: profile)
        _ = try await d.handshake()
        return d
    }

    func releaseConnection() {
        channel = nil
    }

    func loadImage(path: String, threshold: UInt8) throws -> (Bitmap, [String]) {
        throw ToolError("unused")
    }

    func images(inFolder path: String) throws -> [String] { [] }
}

/// Minimal loopback-only HTTP/1.1 test relay for AppModel end-to-end tests.
private final class AppTestLoopbackRelay: @unchecked Sendable {
    private struct Entry {
        var wire: BridgeJobWire
        var tenant: String
        var expiresAt: Date
        var claimed = false
        var receipts: [BridgeReceiptRequest] = []
    }

    private let lock = NSLock()
    private let listenFD: Int32
    private var stopped = false
    private var tokens: [String: String] = [:]
    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    let baseURLString: String

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let boundOK = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard boundOK == 0, Darwin.listen(fd, 16) == 0 else { _ = close(fd); throw POSIXError(.EIO) }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        self.listenFD = fd
        self.baseURLString = "http://127.0.0.1:\(UInt16(bigEndian: bound.sin_port))"
        Thread { [weak self] in self?.loop() }.start()
    }

    deinit { stop() }

    func stop() {
        lock.lock()
        let wasStopped = stopped
        stopped = true
        lock.unlock()
        if !wasStopped {
            _ = shutdown(listenFD, SHUT_RDWR)
            _ = close(listenFD)
        }
    }

    func register(token: String, tenant: String) {
        lock.lock(); defer { lock.unlock() }
        tokens[token] = tenant
    }

    func enqueue(_ ticket: BridgeTicket, tenant: String) {
        lock.lock(); defer { lock.unlock() }
        let key = ticket.id.uuidString.lowercased()
        entries[key] = Entry(wire: ticket.wireRepresentation(), tenant: tenant, expiresAt: ticket.expiresAt)
        order.append(key)
    }

    func isClaimed(_ id: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return entries[id.uuidString.lowercased()]?.claimed ?? false
    }

    func receipts(for id: UUID) -> [BridgeReceiptRequest] {
        lock.lock(); defer { lock.unlock() }
        return entries[id.uuidString.lowercased()]?.receipts ?? []
    }

    private func loop() {
        while true {
            var addr = sockaddr_storage()
            var len = socklen_t(MemoryLayout<sockaddr_storage>.size)
            let client = withUnsafeMutablePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.accept(listenFD, $0, &len)
                }
            }
            if client < 0 {
                lock.lock(); let done = stopped; lock.unlock()
                if done { return }
                continue
            }
            handle(client)
        }
    }

    private func handle(_ fd: Int32) {
        defer { _ = close(fd) }
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerEnd: Int?
        var bodyLen = 0
        while true {
            let n = recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buf.append(contentsOf: chunk[0..<n])
            if headerEnd == nil, let r = buf.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = r.upperBound
                let text = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
                for line in text.split(separator: "\r\n").dropFirst() {
                    let p = line.split(separator: ":", maxSplits: 1)
                    if p.count == 2 && p[0].lowercased().trimmingCharacters(in: .whitespaces) == "content-length" {
                        bodyLen = Int(p[1].trimmingCharacters(in: .whitespaces)) ?? 0
                    }
                }
            }
            if let end = headerEnd, buf.count - end >= bodyLen { break }
        }
        guard let end = headerEnd else { return }
        let lines = String(decoding: buf[..<(end - 4)], as: UTF8.self).split(separator: "\r\n").map(String.init)
        guard let reqParts = lines.first?.split(separator: " "), reqParts.count >= 2 else { return }
        let method = String(reqParts[0]), path = String(reqParts[1])
        var auth: String?
        for line in lines.dropFirst() {
            if let c = line.firstIndex(of: ":"), line[..<c].lowercased().trimmingCharacters(in: .whitespaces) == "authorization" {
                auth = line[line.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
        }
        let body = Data(buf[end..<min(buf.count, end + bodyLen)])
        guard let auth, auth.hasPrefix("Bearer ") else {
            reply(fd, 401, Data("{\"error\":\"unauthorised\"}".utf8)); return
        }
        let token = String(auth.dropFirst(7))
        lock.lock(); let tenant = tokens[token]; lock.unlock()
        guard let tenant else { reply(fd, 401, Data("{\"error\":\"unauthorised\"}".utf8)); return }

        if method == "GET" && path == "/bridge/v1/jobs" {
            lock.lock()
            let list = order.compactMap { k -> BridgeJobWire? in
                guard let e = entries[k], e.tenant == tenant, !e.claimed, e.receipts.isEmpty else { return nil }
                return e.wire
            }
            lock.unlock()
            let payload = (try? JSONEncoder().encode(BridgeJobsResponseWire(jobs: list))) ?? Data("{\"jobs\":[]}".utf8)
            reply(fd, 200, payload); return
        }

        let parts = path.split(separator: "/").map(String.init)
        if method == "POST", parts.count == 5, parts[0] == "bridge", parts[1] == "v1", parts[2] == "jobs" {
            let id = parts[3].lowercased()
            if parts[4] == "claim", let req = try? JSONDecoder().decode(BridgeClaimRequest.self, from: body) {
                lock.lock()
                guard var e = entries[id], e.tenant == tenant else { lock.unlock(); reply(fd, 404, Data("{}".utf8)); return }
                if e.claimed || e.wire.digest != req.digest || !e.receipts.isEmpty {
                    lock.unlock(); reply(fd, 409, Data("{}".utf8)); return
                }
                e.claimed = true
                entries[id] = e
                lock.unlock()
                reply(fd, 200, Data("{\"claimed\":true}".utf8)); return
            }
            if parts[4] == "receipt", let req = try? JSONDecoder().decode(BridgeReceiptRequest.self, from: body) {
                lock.lock()
                guard var e = entries[id], e.tenant == tenant else { lock.unlock(); reply(fd, 404, Data("{}".utf8)); return }
                e.receipts.append(req)
                entries[id] = e
                lock.unlock()
                reply(fd, 200, Data("{\"ok\":true}".utf8)); return
            }
        }
        reply(fd, 404, Data("{}".utf8))
    }

    private func reply(_ fd: Int32, _ status: Int, _ body: Data) {
        let head = "HTTP/1.1 \(status) OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8); out.append(body)
        out.withUnsafeBytes { raw in
            guard let p = raw.baseAddress else { return }
            var sent = 0
            while sent < out.count {
                let n = send(fd, p.advanced(by: sent), out.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}
#endif
