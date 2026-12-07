import Foundation
import XCTest
@testable import SupvanPreview
@testable import SupvanMCP
@testable import SupvanCore
@testable import SupvanLabels

final class PreviewSensitiveAndLimitsTests: XCTestCase {
    private func makeService(
        credentials: [CredentialRecord],
        limits: PreviewLimits = PreviewLimits(),
        clock: Clock = Clock(),
        log: LogSink = LogSink()
    ) throws -> PreviewService {
        let config = PreviewConfig(
            port: 8787,
            verifier: StaticTokenVerifier(credentials: credentials),
            limits: limits,
            log: { log.add($0) },
            now: { clock.now }
        )
        return try PreviewService(config: config)
    }

    private func rpc(_ service: PreviewService, token: String, tool: String, args: JSON) async -> (isError: Bool, text: String, images: [Data]) {
        let body: JSON = [
            "jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": ["name": .string(tool), "arguments": args],
        ]
        let res = await service.handle(HTTPRequest(
            method: "POST", path: "/mcp",
            headers: ["Host": "127.0.0.1:8787", "Authorization": "Bearer \(token)",
                      "Content-Type": "application/json", "Accept": "application/json"],
            body: body.serialized()
        ))
        guard res.status == 200, let parsed = try? JSON.parse(res.body), let result = parsed["result"] else {
            return (true, "HTTP \(res.status): \(String(decoding: res.body, as: UTF8.self))", [])
        }
        let content = result["content"]?.array ?? []
        let text = content.compactMap { $0["text"]?.string }.joined(separator: "\n")
        let images = content.compactMap { $0["data"]?.string.flatMap { Data(base64Encoded: $0) } }
        return (result["isError"]?.bool == true, text, images)
    }

    private func bridge(_ service: PreviewService, method: String, path: String, token: String, json: JSON? = nil) async -> (status: Int, body: JSON?, raw: String) {
        var headers = ["Host": "127.0.0.1:8787", "Authorization": "Bearer \(token)"]
        if json != nil { headers["Content-Type"] = "application/json" }
        let res = await service.handle(HTTPRequest(method: method, path: path, headers: headers, body: json?.serialized() ?? Data()))
        return (res.status, try? JSON.parse(res.body), String(decoding: res.body, as: UTF8.self))
    }

    func testConfigBackwardCompatibilityAndScopedAgentLimitsPerCredential() async throws {
        // Existing config JSON without any `limits` or `defaultAgentLimits` decodes unchanged.
        let tokA = "test-preview-agent-a"
        let tokB = "test-preview-agent-b"
        let tokBridge = "test-bridge-home"
        let legacyJSON = """
        {"credentials":[
          {"id":"agent-a","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokA.utf8)))","scopes":["supvan:preview"]},
          {"id":"mac","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokBridge.utf8)))","scopes":["supvan:bridge"]}
        ]}
        """
        let legacyFile = try PreviewConfigFile.load(Data(legacyJSON.utf8))
        XCTAssertNil(legacyFile.defaultAgentLimits)
        XCTAssertNil(legacyFile.credentials.first?.limits)

        // Config with invalid limits is rejected.
        let badJSON = """
        {"defaultAgentLimits":{"maxCopiesPerJob":0},"credentials":[
          {"id":"agent-a","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokA.utf8)))","scopes":["supvan:preview"]}
        ]}
        """
        XCTAssertThrowsError(try PreviewConfigFile.load(Data(badJSON.utf8)))

        // Per-credential limits isolate agent-a from agent-b inside the same tenant.
        let scopedJSON = """
        {"defaultAgentLimits":{"maxCopiesPerJob":10,"maxTapeMMPerJob":500,"maxCopiesPerClient":20,"maxTapeMMPerClient":1000,"windowSeconds":3600},
         "credentials":[
          {"id":"agent-a","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokA.utf8)))","scopes":["supvan:preview"],
           "limits":{"maxCopiesPerJob":2,"maxTapeMMPerJob":100,"maxCopiesPerClient":3,"maxTapeMMPerClient":150,"windowSeconds":3600}},
          {"id":"agent-b","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokB.utf8)))","scopes":["supvan:preview"]},
          {"id":"mac","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data(tokBridge.utf8)))","scopes":["supvan:bridge"]}
        ]}
        """
        let scopedFile = try PreviewConfigFile.load(Data(scopedJSON.utf8))
        let clock = Clock()
        var previewLimits = PreviewLimits()
        previewLimits.defaultAgentLimits = scopedFile.defaultAgentLimits
        let service = try makeService(credentials: scopedFile.credentials, limits: previewLimits, clock: clock)

        // agent-a per-job copies cap (3 > 2).
        let jobCopiesFail = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf\"", "length_mm": 30, "copies": 3,
        ])
        XCTAssertTrue(jobCopiesFail.isError)
        XCTAssertTrue(jobCopiesFail.text.contains("per-job limit"))

        // agent-a per-job tape cap (2 * 60 = 120 > 100).
        let jobTapeFail = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf\"", "length_mm": 60, "copies": 2,
        ])
        XCTAssertTrue(jobTapeFail.isError)
        XCTAssertTrue(jobTapeFail.text.contains("per-job limit"))

        // agent-a stages 2 * 50 = 100 mm -> succeeds.
        let ok1 = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf 1\"", "length_mm": 50, "copies": 2,
        ])
        XCTAssertFalse(ok1.isError, ok1.text)

        // agent-a tries 2 * 30 = 60 mm -> exceeds remaining 1 copy (and 50 mm tape).
        let clientCapFail = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf 2\"", "length_mm": 30, "copies": 2,
        ])
        XCTAssertTrue(clientCapFail.isError)
        XCTAssertTrue(clientCapFail.text.contains("remaining allowance"))

        // agent-b in the SAME tenant uses defaultAgentLimits (unaffected by agent-a).
        let okB = await rpc(service, token: tokB, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf 3\"", "length_mm": 50, "copies": 4,
        ])
        XCTAssertFalse(okB.isError, okB.text)

        // Advance past rolling window -> agent-a can stage again.
        clock.advance(3601)
        let okAfterWindow = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "description": "Label \"Shelf 4\"", "length_mm": 50, "copies": 2,
        ])
        XCTAssertFalse(okAfterWindow.isError, okAfterWindow.text)
    }

    func testQuotaReservationRollsBackWhenTenantActiveJobCapIsHit() async throws {
        let tokA = "test-rollback-agent"
        let clock = Clock()
        var previewLimits = PreviewLimits()
        previewLimits.maxActiveJobsPerTenant = 1
        let creds = [
            CredentialRecord(
                id: "agent-a", tenant: "home",
                sha256: PreviewCrypto.sha256Hex(Data(tokA.utf8)),
                scopes: [.preview],
                limits: AgentLimits(maxCopiesPerJob: 5, maxTapeMMPerJob: 500, maxCopiesPerClient: 2, maxTapeMMPerClient: 200, windowSeconds: 3600)
            ),
        ]
        let service = try makeService(credentials: creds, limits: previewLimits, clock: clock)

        // Staging 2 records hits maxActiveJobsPerTenant (1) on the 2nd ticket and must roll back quota.
        let failed = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "template_id": "asset-tag-qr",
            "records": [
                ["name": "A", "asset": "1", "owner": "O"],
                ["name": "B", "asset": "2", "owner": "O"],
            ],
        ])
        XCTAssertTrue(failed.isError)
        XCTAssertTrue(failed.text.contains("pending jobs"))

        // Because quota rolled back, agent-a still has its full allowance of 2 copies for a 1-record job.
        let single = await rpc(service, token: tokA, tool: "stage_remote_job", args: [
            "template_id": "asset-tag-qr",
            "fields": ["name": "A", "asset": "1", "owner": "O"],
            "copies": 2,
        ])
        XCTAssertFalse(single.isError, single.text)
    }

    func testPreviewRelaySensitiveModeAndRedactedReceiptsScrubPayloadAndProtectSecrets() async throws {
        let env = try Env()
        let fakeSSID = "FAKE_RELAY_SSID_6vK1"
        let fakePass = "FAKE_RELAY_PASS_3nQ8"
        let fakeQR = "WIFI:T:WPA;S:\(fakeSSID);P:\(fakePass);;"

        let sensitivePreviewArgs: JSON = [
            "template_id": "wifi-qr",
            "fields": ["ssid": .string(fakeSSID), "password": .string(fakePass), "security": "WPA"],
            "sensitive": true,
        ]
        let sensitiveArgs: JSON = [
            "template_id": "wifi-qr",
            "fields": ["ssid": .string(fakeSSID), "password": .string(fakePass), "security": "WPA"],
            "copies": 2,
            "sensitive": true,
        ]

        // 1. Sensitive preview_label returns no raster PNG and no canary text.
        let preview = await env.tool("preview_label", sensitivePreviewArgs)
        XCTAssertFalse(preview.isError, preview.text)
        XCTAssertTrue(preview.images.isEmpty, "sensitive preview must not return PNG raster")
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(preview.text.contains(canary))
        }
        XCTAssertTrue(preview.text.contains(SensitiveLabel.redactedDisplayName))

        // 2. Sensitive stage_remote_job returns redacted JSON and no PNG raster.
        let stagedRes = await env.tool("stage_remote_job", sensitiveArgs)
        XCTAssertFalse(stagedRes.isError, stagedRes.text)
        XCTAssertTrue(stagedRes.images.isEmpty, "sensitive stage must not return PNG raster")
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(stagedRes.text.contains(canary))
        }
        let stagedBody = try JSON.parse(Data(stagedRes.text.utf8))
        let job = try XCTUnwrap(stagedBody["jobs"]?.array?.first)
        let jobID = try XCTUnwrap(job["id"]?.string)
        let digest = try XCTUnwrap(job["digest"]?.string)
        let lengthMM = try XCTUnwrap(job["lengthMM"]?.int)
        XCTAssertEqual(job["name"]?.string, SensitiveLabel.redactedDisplayName)
        XCTAssertEqual(job["sensitive"]?.bool, true)

        // 3. Unauthenticated proof share links are forbidden for sensitive tickets.
        let proofLink = await env.tool("create_share_link", ["job_id": .string(jobID), "kind": "proof"])
        XCTAssertTrue(proofLink.isError)
        XCTAssertTrue(proofLink.text.lowercased().contains("sensitive"))

        // 4. Bridge poll receives exact immutable bitmap + digest, redacted name, and sensitive: true.
        let poll = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(poll.status, 200)
        let bridgeJob = try XCTUnwrap(poll.body?["jobs"]?.array?.first)
        XCTAssertEqual(bridgeJob["name"]?.string, SensitiveLabel.redactedDisplayName)
        XCTAssertEqual(bridgeJob["sensitive"]?.bool, true)
        XCTAssertEqual(bridgeJob["digest"]?.string, digest)
        let bridgeText = String(decoding: poll.raw, as: UTF8.self)
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(bridgeText.contains(canary))
        }

        // Verify BridgeTicketValidator preserves sensitive + immutable digest.
        let validated = try BridgeTicketValidator.decodePollResponse(poll.raw, now: env.clock.now)
        XCTAssertEqual(validated.valid.count, 1)
        XCTAssertTrue(validated.valid[0].sensitive)
        XCTAssertEqual(validated.valid[0].digest, digest)

        // 5. Claim with immutable digest and post printed receipt -> redacted receipt returned.
        let claim = await env.request("POST", "/bridge/v1/jobs/\(jobID)/claim", token: Env.homeBridge, json: ["digest": .string(digest)])
        XCTAssertEqual(claim.status, 200)

        let receiptRes = await env.request("POST", "/bridge/v1/jobs/\(jobID)/receipt", token: Env.homeBridge, json: ["status": "printed", "completedCopies": 2])
        XCTAssertEqual(receiptRes.status, 200)
        let receiptBody = try XCTUnwrap(receiptRes.body)
        XCTAssertEqual(receiptBody["status"]?.string, "printed")
        XCTAssertEqual(receiptBody["completedCopies"]?.int, 2)
        XCTAssertEqual(receiptBody["tapeMM"]?.int, 2 * lengthMM)
        XCTAssertEqual(receiptBody["digest"]?.string, digest)
        XCTAssertEqual(receiptBody["sensitive"]?.bool, true)
        XCTAssertEqual(receiptBody["redacted"]?.bool, true)
        XCTAssertNotNil(receiptBody["recordedAt"]?.string)
        let receiptRaw = String(decoding: receiptRes.raw, as: UTF8.self)
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(receiptRaw.contains(canary))
        }

        // 6. job_status returns the redacted receipt and zero private payload.
        let status = await env.tool("job_status", ["job_id": .string(jobID)])
        XCTAssertFalse(status.isError)
        for canary in [fakeSSID, fakePass, fakeQR] {
            XCTAssertFalse(status.text.contains(canary))
        }
        let statusJSON = try JSON.parse(Data(status.text.utf8))
        XCTAssertEqual(statusJSON["receipt"]?["redacted"]?.bool, true)
        XCTAssertEqual(statusJSON["receipt"]?["tapeMM"]?.int, 2 * lengthMM)
        XCTAssertEqual(statusJSON["receipt"]?["sensitive"]?.bool, true)
        XCTAssertEqual(statusJSON["receipt"]?["digest"]?.string, digest)

        // 7. In-memory sensitive raster & proofPNG were scrubbed immediately on terminal receipt.
        let storedTicket = try XCTUnwrap(env.service.store.ticket(try XCTUnwrap(UUID(uuidString: jobID)), tenant: "home", now: env.clock.now))
        XCTAssertTrue(storedTicket.dots.bits.isEmpty)
        XCTAssertTrue(storedTicket.proofPNG.isEmpty)

        // 8. Access logs contain zero canary strings or tokens.
        let logs = env.log.all.joined(separator: "\n")
        for canary in [fakeSSID, fakePass, fakeQR, Env.homePreview, Env.homeBridge] {
            XCTAssertFalse(logs.contains(canary))
        }
    }
}
