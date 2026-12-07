import Foundation
import XCTest
@testable import SupvanPreview
@testable import SupvanMCP
@testable import SupvanCore
@testable import SupvanLabels

/// What the Mac's GUI does: nothing happens to the printer or the server until a person approves the exact proof.
private final class ApprovalGate: @unchecked Sendable {
    private(set) var approved = false
    func approve() { approved = true }
}

final class LoopbackRoundTripTests: XCTestCase {
    private struct Running { let server: LoopbackServer; let service: PreviewService; let port: UInt16; let clock: Clock }

    private func start(host: String = "127.0.0.1", limits: PreviewLimits = PreviewLimits()) throws -> Running {
        let clock = Clock()
        func rec(_ id: String, _ token: String, _ scope: PreviewScope) -> CredentialRecord {
            CredentialRecord(id: id, tenant: "home", sha256: PreviewCrypto.sha256Hex(Data(token.utf8)), scopes: [scope])
        }
        let config = PreviewConfig(host: host, port: 0, verifier: StaticTokenVerifier(credentials: [
            rec("phone", Env.homePreview, .preview), rec("mac", Env.homeBridge, .bridge)]), limits: limits, now: { clock.now })
        let service = try PreviewService(config: config)
        let server = LoopbackServer(service: service)
        let port = try server.start()
        addTeardownBlock { server.stop() }
        return Running(server: server, service: service, port: port, clock: clock)
    }

    private func call(_ r: Running, _ name: String, _ args: JSON, host: String = "127.0.0.1") throws -> JSON {
        let res = try XCTUnwrap(RawHTTP.request("POST", "/mcp", port: r.port, host: host, token: Env.homePreview,
            json: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]],
            extra: ["Accept": "application/json, text/event-stream"]))
        XCTAssertEqual(res.status, 200)
        return try JSON.parse(res.body)
    }

    func testRealListenerServesTheMCPHandshakeAndTools() throws {
        let r = try start()
        XCTAssertEqual(r.service.baseURL, "http://127.0.0.1:\(r.port)")
        XCTAssertNotEqual(r.port, 0)
        let health = try XCTUnwrap(RawHTTP.request("GET", "/healthz", port: r.port))
        XCTAssertEqual(health.status, 200)
        XCTAssertEqual(health.headers["connection"], "close")

        let list = try XCTUnwrap(RawHTTP.request("POST", "/mcp", port: r.port, token: Env.homePreview,
            json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))
        XCTAssertEqual(list.status, 200)
        XCTAssertEqual(list.headers["content-type"], "application/json")
        let names = try JSON.parse(list.body)["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        XCTAssertTrue(names.contains("stage_remote_job"))
        XCTAssertFalse(names.contains("confirm_print"))

        let unauth = try XCTUnwrap(RawHTTP.request("POST", "/mcp", port: r.port, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"]))
        XCTAssertEqual(unauth.status, 401)
        XCTAssertNotNil(unauth.headers["www-authenticate"])
    }

    func testRebindingHostIsRefusedOverTheSocket() throws {
        let r = try start()
        let res = try XCTUnwrap(RawHTTP.request("GET", "/healthz", port: r.port, hostHeader: "attacker.example:\(r.port)"))
        XCTAssertEqual(res.status, 403)
        let origin = try XCTUnwrap(RawHTTP.request("POST", "/mcp", port: r.port, token: Env.homePreview,
            json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], extra: ["Origin": "https://attacker.example"]))
        XCTAssertEqual(origin.status, 403)
    }

    func testIPv6LoopbackWorksWhenTheMachineHasIt() throws {
        let r: Running
        do { r = try start(host: "::1") } catch { throw XCTSkip("IPv6 loopback unavailable: \(error)") }
        XCTAssertEqual(r.service.baseURL, "http://[::1]:\(r.port)")
        let res = try XCTUnwrap(RawHTTP.request("GET", "/healthz", port: r.port, host: "::1"))
        XCTAssertEqual(res.status, 200)
    }

    func testListenerRefusesNonLoopbackBeforeBinding() throws {
        // PreviewConfig.validate() already refuses these; the listener checks again.
        let v = StaticTokenVerifier(credentials: [])
        var config = PreviewConfig(verifier: v)
        let service = try PreviewService(config: config)
        config.host = "0.0.0.0"
        let sneaky = LoopbackServer(service: PreviewServiceHostOverride.make(service: service, host: "0.0.0.0"))
        XCTAssertThrowsError(try sneaky.start())
    }

    func testStopClosesThePort() throws {
        let r = try start()
        XCTAssertNotNil(RawHTTP.request("GET", "/healthz", port: r.port))
        r.server.stop()
        XCTAssertNil(RawHTTP.request("GET", "/healthz", port: r.port))
    }

    // MARK: Hostile input

    func testOversizeAndMalformedRequestsAreRejected() throws {
        var limits = PreviewLimits()
        limits.maxBodyBytes = 4096
        limits.maxHeaderBytes = 2048
        limits.ioTimeout = 1
        limits.requestDeadline = 2
        let r = try start(limits: limits)

        let big = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\nAuthorization: Bearer \(Env.homePreview)\r\nContent-Type: application/json\r\nContent-Length: 999999\r\n\r\n".utf8)
        XCTAssertEqual(RawHTTP.send(big, port: r.port)?.status, 413)

        let headers = Data("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\nX-Pad: \(String(repeating: "a", count: 5000))\r\n\r\n".utf8)
        XCTAssertEqual(RawHTTP.send(headers, port: r.port)?.status, 431)

        let noLength = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\n\r\n".utf8)
        XCTAssertEqual(RawHTTP.send(noLength, port: r.port)?.status, 411)

        let chunked = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".utf8)
        XCTAssertEqual(RawHTTP.send(chunked, port: r.port)?.status, 501)

        XCTAssertEqual(RawHTTP.send(Data("garbage\r\n\r\n".utf8), port: r.port)?.status, 400)
        XCTAssertEqual(RawHTTP.send(Data("GET http://evil.example/ HTTP/1.1\r\nHost: x\r\n\r\n".utf8), port: r.port)?.status, 400, "absolute-form targets are refused")
        let dup = Data("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\nHost: evil.example\r\n\r\n".utf8)
        XCTAssertEqual(RawHTTP.send(dup, port: r.port)?.status, 400, "duplicate headers are refused")

        // A client that stalls is cut off, not held open.
        let started = Date()
        let stalled = RawHTTP.send(Data("GET /healthz HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\n".utf8), port: r.port)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        XCTAssertTrue(stalled == nil || stalled?.status == 400 || stalled?.status == 408)
        // And the server is still healthy afterwards.
        XCTAssertEqual(RawHTTP.request("GET", "/healthz", port: r.port)?.status, 200)
    }

    func testBodyIsBoundedByContentLengthNotByWhatTheClientSends() throws {
        let r = try start()
        let body = Data(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#.utf8)
        let extra = Data("POST /mcp HTTP/1.1\r\nHost: 127.0.0.1:\(r.port)\r\nAuthorization: Bearer \(Env.homePreview)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n\r\n".utf8) + body + Data(String(repeating: "x", count: 5000).utf8)
        XCTAssertEqual(RawHTTP.send(extra, port: r.port)?.status, 200)
    }

    func testConcurrentClientsOverRealSockets() throws {
        let r = try start()
        let port = r.port
        // Plain threads: the clients block on sockets and must not occupy the Swift concurrency pool the server uses.
        let lock = NSLock()
        var codes: [Int] = []
        let group = DispatchGroup()
        for _ in 0..<24 {
            group.enter()
            Thread {
                let c = RawHTTP.request("POST", "/mcp", port: port, token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])?.status ?? -1
                lock.lock(); codes.append(c); lock.unlock()
                group.leave()
            }.start()
        }
        XCTAssertEqual(group.wait(timeout: .now() + 20), .success)
        // Every client is either served or told the server is busy; none hangs or crashes it.
        XCTAssertEqual(codes.filter { $0 == 200 || $0 == 503 }.count, 24, "\(codes)")
        XCTAssertGreaterThan(codes.filter { $0 == 200 }.count, 0)
        XCTAssertEqual(RawHTTP.request("GET", "/healthz", port: port)?.status, 200)
    }

    // MARK: Round trip: assistant stages, Mac approves, simulated printer prints

    func testRoundTripWithExplicitApprovalAndSimulatedHardware() async throws {
        let r = try start()
        let port = r.port

        // 1. The assistant stages one design over the real socket.
        let staged = try call(r, "stage_remote_job", ["template_id": "asset-tag-qr", "fields": ["name": "Freezer 4", "asset": "F-4", "owner": "Kitchen"], "copies": 3])
        let stageText = try XCTUnwrap(staged["result"]?["content"]?.array?.first?["text"]?.string)
        XCTAssertEqual(staged["result"]?["isError"]?.bool, false)
        let jobID = try XCTUnwrap(try JSON.parse(Data(stageText.utf8))["jobs"]?.array?.first?["id"]?.string)
        XCTAssertTrue(stageText.contains("\"printed\":false"))

        // 2. The Mac polls with its bridge credential and shows the proof. No printer is touched yet.
        let sim = SimulatedPrinter()
        let gate = ApprovalGate()
        let poll = try XCTUnwrap(RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge))
        XCTAssertEqual(poll.status, 200)
        let job = try XCTUnwrap(try JSON.parse(poll.body)["jobs"]?.array?.first)
        XCTAssertEqual(job["id"]?.string, jobID)
        let packed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(job["dots"]?["bits"]?.string)))
        XCTAssertEqual(job["digest"]?.string, SHA256.hex(Array(packed)), "the Mac verifies the digest itself before showing the proof")
        let dots = try bitmap(of: job["dots"])
        XCTAssertTrue(sim.writes.isEmpty && !gate.approved)
        XCTAssertEqual(r.service.store.ticket(UUID(uuidString: jobID)!, tenant: "home", now: r.clock.now)?.state, .pending)

        // Waiting does not print or claim, however long the poll loop runs.
        for _ in 0..<3 { _ = RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge) }
        XCTAssertTrue(sim.writes.isEmpty)
        XCTAssertEqual(r.service.store.ticket(UUID(uuidString: jobID)!, tenant: "home", now: r.clock.now)?.state, .pending)

        // 3. The person approves this exact proof. Only now: claim, then print, then receipt.
        gate.approve()
        let claim = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(jobID)/claim", port: port, token: Env.homeBridge, json: ["digest": try XCTUnwrap(job["digest"])]))
        XCTAssertEqual(claim.status, 200)

        let length = try XCTUnwrap(job["lengthMM"]?.int)
        let layout = LabelLayout(labelLengthMM: length, profile: .eSeries)
        let printJob = PrintJob(pages: [layout.page(for: dots)], copies: try XCTUnwrap(job["copies"]?.int), density: 5,
                                tape: TapeKind(rawValue: try XCTUnwrap(job["tape"]?.string)) ?? .continuous, labelLengthMM: length)
        let driver = E11Driver(channel: FrameChannel(transport: sim, sleep: { _ in }), profile: .eSeries)
        _ = try await driver.handshake()
        try await driver.print(printJob)
        XCTAssertFalse(sim.buffers.isEmpty, "the simulated printer received raster data")

        // The wire raster is the raster of the renderer's own dots: same pixels end to end.
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let direct = try Renderer.render(template, record: ["name": "Freezer 4", "asset": "F-4", "owner": "Kitchen"]).bitmap
        let expected = PrintJob(pages: [layout.page(for: direct)], copies: 3, density: 5, tape: .continuous, labelLengthMM: length)
        XCTAssertEqual(try driver.rasters(for: printJob).map(\.dots), try driver.rasters(for: expected).map(\.dots))

        let done = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(jobID)/receipt", port: port, token: Env.homeBridge, json: ["status": "printed", "completedCopies": 3]))
        XCTAssertEqual(done.status, 200)

        // 4. The assistant sees the outcome; nothing is offered again.
        let status = try call(r, "job_status", ["job_id": .string(jobID)])
        let statusJSON = try JSON.parse(Data(try XCTUnwrap(status["result"]?["content"]?.array?.first?["text"]?.string).utf8))
        XCTAssertEqual(statusJSON["state"]?.string, "printed")
        XCTAssertEqual(statusJSON["completedCopies"]?.int, 3)
        let after = try XCTUnwrap(RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge))
        XCTAssertEqual(try JSON.parse(after.body)["jobs"]?.array?.count, 0)
        let replay = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(jobID)/claim", port: port, token: Env.homeBridge, json: ["digest": try XCTUnwrap(job["digest"])]))
        XCTAssertEqual(replay.status, 409)
    }

    func testDeclinedWithoutApprovalNeverReachesThePrinter() async throws {
        let r = try start()
        let port = r.port
        _ = try call(r, "stage_remote_job", pantry)
        let sim = SimulatedPrinter()
        let poll = try XCTUnwrap(RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge))
        let job = try XCTUnwrap(try JSON.parse(poll.body)["jobs"]?.array?.first)
        let id = try XCTUnwrap(job["id"]?.string)
        // The person says no: decline, no claim, no printer traffic.
        let decline = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(id)/receipt", port: port, token: Env.homeBridge, json: ["status": "declined"]))
        XCTAssertEqual(decline.status, 200)
        XCTAssertTrue(sim.writes.isEmpty)
        let claim = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(id)/claim", port: port, token: Env.homeBridge, json: ["digest": try XCTUnwrap(job["digest"])]))
        XCTAssertEqual(claim.status, 409)
    }

    func testLostClaimResponseNeverReplaysThePhysicalJob() async throws {
        let r = try start()
        let port = r.port
        _ = try call(r, "stage_remote_job", pantry)
        let job = try XCTUnwrap(try JSON.parse(try XCTUnwrap(RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge)).body)["jobs"]?.array?.first)
        let id = try XCTUnwrap(job["id"]?.string)
        // The claim reached the server but the Mac never saw the 200 (crash, dropped connection).
        _ = RawHTTP.request("POST", "/bridge/v1/jobs/\(id)/claim", port: port, token: Env.homeBridge, json: ["digest": try XCTUnwrap(job["digest"])])
        // After a restart the Mac polls again: the job is not offered, and a retried claim is a 409.
        let poll = try XCTUnwrap(RawHTTP.request("GET", "/bridge/v1/jobs", port: port, token: Env.homeBridge))
        XCTAssertEqual(try JSON.parse(poll.body)["jobs"]?.array?.count, 0)
        let retry = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(id)/claim", port: port, token: Env.homeBridge, json: ["digest": try XCTUnwrap(job["digest"])]))
        XCTAssertEqual(retry.status, 409)
        // It can only be closed out honestly as uncertain.
        let receipt = try XCTUnwrap(RawHTTP.request("POST", "/bridge/v1/jobs/\(id)/receipt", port: port, token: Env.homeBridge, json: ["status": "uncertain", "completedCopies": 0]))
        XCTAssertEqual(receipt.status, 200)
    }

    func testProofLinkOverTheSocketIsOneTimeAndNeedsNoCredential() throws {
        let r = try start()
        let staged = try call(r, "stage_remote_job", pantry)
        let id = try XCTUnwrap(try JSON.parse(Data(try XCTUnwrap(staged["result"]?["content"]?.array?.first?["text"]?.string).utf8))["jobs"]?.array?.first?["id"]?.string)
        let link = try call(r, "create_share_link", ["job_id": .string(id), "kind": "proof"])
        let url = try XCTUnwrap(try JSON.parse(Data(try XCTUnwrap(link["result"]?["content"]?.array?.first?["text"]?.string).utf8))["url"]?.string)
        XCTAssertTrue(url.hasPrefix("http://127.0.0.1:\(r.port)/s/"))
        let path = "/" + url.split(separator: "/", omittingEmptySubsequences: true).dropFirst(2).joined(separator: "/")
        let first = try XCTUnwrap(RawHTTP.request("GET", path, port: r.port))
        XCTAssertEqual(first.status, 200)
        XCTAssertTrue(first.headers["content-type"]?.hasPrefix("text/html") == true)
        XCTAssertEqual(RawHTTP.request("GET", path, port: r.port)?.status, 404)
    }
}

/// Builds a service whose config names a non-loopback host, bypassing `validate()`, to prove the listener's own check.
enum PreviewServiceHostOverride {
    static func make(service: PreviewService, host: String) -> PreviewService {
        var c = service.config
        c.host = host
        return PreviewService(unvalidated: c)
    }
}
