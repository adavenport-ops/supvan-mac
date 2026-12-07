import Foundation
import XCTest
@testable import SupvanPreview
@testable import SupvanMCP
@testable import SupvanCore
@testable import SupvanLabels

final class PreviewServiceTests: XCTestCase {
    func testSHA256KnownVectors() {
        XCTAssertEqual(SHA256.hex(Array("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256.hex([]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    // MARK: Same pixels

    func testStagedTicketDotsAreTheRendererDotsAndDigestMatches() async throws {
        let env = try Env()
        let jobs = try await env.stage(pantry.merging(["copies": 3]))
        XCTAssertEqual(jobs.count, 1)
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list.status, 200)
        let job = try XCTUnwrap(list.body?["jobs"]?.array?.first)

        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let direct = try Renderer.render(template, record: ["name": "Red lentils", "asset": "A-1", "owner": "Pantry"]).bitmap
        let served = try bitmap(of: job["dots"])
        XCTAssertEqual(served, direct, "the service must serve the renderer's dots, unchanged")

        // Contract: width is exactly 8 * lengthMM, height at most 96, tape a raw TapeKind value.
        let length = try XCTUnwrap(job["lengthMM"]?.int)
        XCTAssertEqual(served.width, 8 * length)
        XCTAssertLessThanOrEqual(served.height, 96)
        XCTAssertEqual(job["copies"]?.int, 3)
        XCTAssertTrue(["continuous", "dieCut"].contains(job["tape"]?.string ?? ""))
        XCTAssertNotNil(ISO8601DateFormatter().date(from: try XCTUnwrap(job["expiresAt"]?.string)))
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(job["id"]?.string)))

        // Digest: lowercase SHA-256 of the decoded packed bits.
        let packed = try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(job["dots"]?["bits"]?.string)))
        XCTAssertEqual(job["digest"]?.string, SHA256.hex(Array(packed)))
        XCTAssertEqual(job["digest"]?.string, job["digest"]?.string?.lowercased())
        XCTAssertEqual(Array(packed), Array(Data(base64Encoded: PackedBitmap(direct).bits)!))

        // `e11print render` writes PNG of layout.page(for:): the served dots give the same bytes.
        let layout = LabelLayout(labelLengthMM: length, profile: .eSeries)
        XCTAssertEqual(PNG.encode(layout.page(for: served), scale: 1), PNG.encode(layout.page(for: direct), scale: 1))
    }

    func testPreviewMatchesRendererForEveryStarterTemplate() async throws {
        let env = try Env()
        XCTAssertFalse(StarterTemplates.all.isEmpty)
        for st in StarterTemplates.all {
            let r = await env.tool("preview_label", ["template_id": .string(st.id)])
            XCTAssertFalse(r.isError, "\(st.id): \(r.text)")
            let rendered = try Renderer.render(st.template, record: st.template.sample ?? [:]).bitmap
            let expected = PNG.encode(try LabelLayout(labelLengthMM: st.template.lengthMM, profile: .eSeries).printedDots(for: rendered), scale: 2)
            XCTAssertEqual(r.images.first, expected, "\(st.id) proof differs from the app's printed dots")
        }
    }

    func testProofPNGInStageResultIsThePrintedDots() async throws {
        let env = try Env()
        let r = await env.tool("stage_remote_job", pantry)
        let template = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let bitmap = try Renderer.render(template, record: ["name": "Red lentils", "asset": "A-1", "owner": "Pantry"]).bitmap
        let printed = try LabelLayout(labelLengthMM: template.lengthMM, profile: .eSeries).printedDots(for: bitmap)
        XCTAssertEqual(r.images.first, PNG.encode(printed, scale: 2))
        XCTAssertTrue(r.text.contains("\"printed\":false"))
    }

    func testShortArtworkIsCentredOnTheCompletePrinterPage() async throws {
        let env = try Env()
        let template: JSON = ["version": 1, "name": "Short artwork", "lengthMM": 45, "heightDots": 32,
                              "elements": [["type": "box", "x": 24, "y": 0, "w": 8, "h": 8, "fill": true]]]
        _ = try await env.stage(["template_json": template])
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        let job = try XCTUnwrap(list.body?["jobs"]?.array?.first)
        let page = try bitmap(of: job["dots"])
        XCTAssertEqual(page.height, 96)
        XCTAssertFalse(page[24, 0])
        XCTAssertTrue(page[24, 32])
    }

    func testDescribedLabelStagesWithExactLength() async throws {
        let env = try Env()
        let jobs = try await env.stage(["description": "A framed label reading “Red lentils” with “Dry goods” below.", "length_mm": 45, "copies": 2])
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        let job = try XCTUnwrap(list.body?["jobs"]?.array?.first)
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(job["lengthMM"]?.int, 45)
        XCTAssertEqual(try bitmap(of: job["dots"]).width, 360)
    }

    func testRecordsStageOneTicketPerDesign() async throws {
        let env = try Env()
        let jobs = try await env.stage(["template_id": "asset-tag-qr", "records": [
            ["name": "A", "asset": "1", "owner": "x"], ["name": "B", "asset": "2", "owner": "x"]]])
        XCTAssertEqual(jobs.count, 2)
        XCTAssertNotEqual(jobs[0]["digest"]?.string, jobs[1]["digest"]?.string)
    }

    func testStagingNeverFallsBackToTemplateSamples() async throws {
        let env = try Env()
        let r = await env.tool("stage_remote_job", ["template_id": "asset-tag-qr"])
        XCTAssertTrue(r.isError)
        XCTAssertTrue(r.text.contains("Missing field"), r.text)
    }

    func testProjectSetHandoffPreservesExactDotsAndPerRowQuantities() async throws {
        let env = try Env()
        let args: JSON = ["project": "I’m organising my pantry", "items": [
            ["name": "Red lentils", "detail": "Dry goods", "copies": 2],
            ["name": "Flour"], ["name": " flour "]
        ]]
        let preview = await env.tool("build_project_label_set", args)
        XCTAssertFalse(preview.isError, preview.text)
        let plan = try JSON.parse(Data(preview.text.utf8))
        XCTAssertEqual(plan["label_count"], 3)
        XCTAssertEqual(plan["tape_mm"], 135)
        XCTAssertEqual(preview.images.count, 1)
        let before = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(before.body?["jobs"]?.array?.count, 0)
        let receipt = try XCTUnwrap(plan["review_id"])
        let staged = await env.tool("build_project_label_set", args.merging(["stage": true, "review_id": receipt]))
        XCTAssertFalse(staged.isError, staged.text)
        XCTAssertEqual(try JSON.parse(Data(staged.text.utf8))["printed"], false)
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        let tickets = try XCTUnwrap(list.body?["jobs"]?.array)
        let direct = try ProjectLabelSet.review(project: "I’m organising my pantry", items: [
            .init(name: "Red lentils", detail: "Dry goods", copies: 2), .init(name: "Flour"), .init(name: " flour ")
        ])
        XCTAssertEqual(tickets.count, direct.selected.count)
        for row in direct.selected {
            let label = try XCTUnwrap(row.label)
            let ticket = try XCTUnwrap(tickets.first { $0["name"]?.string == label.name })
            XCTAssertEqual(ticket["copies"]?.int, label.copies)
            XCTAssertEqual(try bitmap(of: ticket["dots"]), label.bitmap)
        }
    }

    // MARK: Surface

    func testToolListHasNoPrintingAndNoPathInputs() async throws {
        let env = try Env()
        let res = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"])
        let tools = try XCTUnwrap(res.body?["result"]?["tools"]?.array)
        let names = tools.compactMap { $0["name"]?.string }
        XCTAssertFalse(names.contains("confirm_print"))
        XCTAssertFalse(names.contains { $0.contains("print") && $0 != "preview_label" } , "\(names)")
        XCTAssertEqual(Set(names), ["suggest_label_project", "suggest_label_ideas", "build_project_label_set", "list_templates", "search_icons", "preview_label", "stage_remote_job", "job_status", "revoke_job", "create_share_link", "revoke_share_link"])
        let forbidden: Set<String> = ["path", "paths", "folder", "data", "url", "uri", "file", "template", "sheet", "image_url"]
        for t in tools {
            guard case .object(let props)? = t["inputSchema"]?["properties"] else { continue }
            XCTAssertTrue(Set(props.keys).isDisjoint(with: forbidden), "\(t["name"]?.string ?? "?") takes a path-like argument")
        }
    }

    func testPathsAndUrlsAreRefusedNotIgnored() async throws {
        let env = try Env()
        for bad: JSON in [["path": "/etc/passwd"], ["folder": "/tmp"], ["url": "http://127.0.0.1:1/x"], ["data": "/tmp/a.csv"], ["template": "/tmp/t.json"]] {
            var args = pantry
            if case .object(var o) = args, case .object(let extra) = bad { o.merge(extra) { _, n in n }; args = .object(o) }
            let r = await env.tool("preview_label", args)
            XCTAssertTrue(r.isError, "\(bad) should be refused")
            XCTAssertTrue(r.text.contains("Unknown argument"), r.text)
        }
        for id in ["/etc/hosts", "../x", "~/x.json", "http://127.0.0.1/t.json"] {
            let r = await env.tool("preview_label", ["template_id": .string(id)])
            XCTAssertTrue(r.isError, id)
            XCTAssertTrue(r.text.contains("starter template id"), r.text)
        }
    }

    func testInputBoundsAreEnforced() async throws {
        var limits = PreviewLimits()
        limits.maxElements = 3
        limits.maxRecords = 2
        let env = try Env(limits: limits)
        func isError(_ args: JSON) async -> Bool { await env.tool("stage_remote_job", args).isError }
        let copies201 = await isError(pantry.merging(["copies": 201]))
        let copies0 = await isError(pantry.merging(["copies": 0]))
        XCTAssertTrue(copies201); XCTAssertTrue(copies0)
        let longDescription = await isError(["description": .string(String(repeating: "x", count: 2001))])
        XCTAssertTrue(longDescription)
        let lengthRange = await isError(["description": "Hi", "length_mm": 301])
        XCTAssertTrue(lengthRange)
        let ttl = await isError(pantry.merging(["expires_in_minutes": 1441]))
        XCTAssertTrue(ttl)
        let tooMany = await isError(["template_id": "asset-tag-qr", "records": [[:], [:], [:]]])
        XCTAssertTrue(tooMany)
        let many = JSON.array((0..<4).map { _ in ["type": "box", "x": 0, "y": 0, "w": 8, "h": 8] })
        let elements = await isError(["template_json": ["version": 1, "name": "t", "lengthMM": 20, "heightDots": 96, "elements": many]])
        XCTAssertTrue(elements)
        let notBoth = await isError(pantry.merging(["description": "x"]))
        XCTAssertTrue(notBoth)
        let hugeField = await isError(["template_id": "asset-tag-qr", "fields": ["name": .string(String(repeating: "x", count: 2000)), "asset": "1", "owner": "o"]])
        XCTAssertTrue(hugeField)
    }

    func testPendingQuotaIsPerTenant() async throws {
        var limits = PreviewLimits()
        limits.maxActiveJobsPerTenant = 2
        let env = try Env(limits: limits)
        _ = try await env.stage(pantry); _ = try await env.stage(pantry)
        let third = await env.tool("stage_remote_job", pantry)
        XCTAssertTrue(third.isError)
        XCTAssertTrue(third.text.contains("pending jobs"), third.text)
        _ = try await env.stage(pantry, token: Env.partnerPreview)   // another tenant is unaffected
    }

    // MARK: Auth and scopes

    func testMissingOrWrongBearerIs401WithChallenge() async throws {
        let env = try Env()
        for token in [nil, "nope", ""] as [String?] {
            let r = await env.request("POST", "/mcp", token: token, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
            XCTAssertEqual(r.status, 401)
            XCTAssertTrue(r.headers["WWW-Authenticate"]?.hasPrefix("Bearer") == true)
        }
        let bridge = await env.request("GET", "/bridge/v1/jobs")
        XCTAssertEqual(bridge.status, 401)
        // A token in the query string is never accepted.
        let res = await env.service.handle(HTTPRequest(method: "GET", path: "/bridge/v1/jobs", query: "access_token=\(Env.homeBridge)", headers: ["Host": "127.0.0.1:8787"]))
        XCTAssertEqual(res.status, 401)
    }

    func testCredentialScopesAreSeparate() async throws {
        let env = try Env()
        // The assistant's credential cannot touch the bridge, and the Mac's cannot stage or call tools.
        let a = await env.request("GET", "/bridge/v1/jobs", token: Env.homePreview)
        XCTAssertEqual(a.status, 403)
        XCTAssertTrue(a.headers["WWW-Authenticate"]?.contains("insufficient_scope") == true)
        let b = await env.request("POST", "/mcp", token: Env.homeBridge, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
        XCTAssertEqual(b.status, 403)
    }

    func testTenantComesFromTheCredentialNotTheRequest() async throws {
        let env = try Env()
        _ = try await env.stage(pantry)
        // Tenant hints in headers, query or body are ignored.
        let sneaky = await env.service.handle(HTTPRequest(method: "GET", path: "/bridge/v1/jobs", query: "tenant=home",
            headers: ["Host": "127.0.0.1:8787", "Authorization": "Bearer \(Env.partnerBridge)", "X-Tenant": "home"]))
        XCTAssertEqual(try JSON.parse(sneaky.body)["jobs"]?.array?.count, 0)
    }

    func testOAuthResourceServerSeam() async throws {
        struct AudienceVerifier: TokenVerifier {
            let resource: String
            func verify(token: String, now: Date) -> Principal? {
                // Stand-in for JWT or introspection: "<audience>|<tenant>|<scope>".
                let p = token.split(separator: "|").map(String.init)
                guard p.count == 3, p[0] == resource, let scope = PreviewScope(rawValue: p[2]) else { return nil }
                return Principal(credentialID: "oauth", tenant: p[1], scopes: [scope])
            }
        }
        let resource = "http://127.0.0.1:8787/mcp"
        let env = try Env(resource: resource, verifier: AudienceVerifier(resource: resource))
        let challenge = await env.request("POST", "/mcp", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
        XCTAssertEqual(challenge.status, 401)
        XCTAssertTrue(challenge.headers["WWW-Authenticate"]?.contains("resource_metadata=\"http://127.0.0.1:8787/.well-known/oauth-protected-resource\"") == true)
        for path in ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"] {
            let meta = await env.request("GET", path)
            XCTAssertEqual(meta.status, 200)
            XCTAssertEqual(meta.body?["resource"]?.string, resource)
            XCTAssertEqual(meta.body?["authorization_servers"]?.array?.first?.string, "https://auth.example.test")
        }
        let good = await env.request("POST", "/mcp", token: "\(resource)|home|supvan:preview", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
        XCTAssertEqual(good.status, 200)
        let wrongAudience = await env.request("POST", "/mcp", token: "https://other.example|home|supvan:preview", json: ["jsonrpc": "2.0", "id": 1, "method": "ping"])
        XCTAssertEqual(wrongAudience.status, 401)
        let scope = await env.request("GET", "/bridge/v1/jobs", token: "\(resource)|home|supvan:preview")
        XCTAssertEqual(scope.status, 403)
        XCTAssertTrue(scope.headers["WWW-Authenticate"]?.contains("scope=\"supvan:bridge\"") == true)
    }

    func testNoMetadataWithoutOAuthConfiguration() async throws {
        let env = try Env()
        let meta = await env.request("GET", "/.well-known/oauth-protected-resource")
        XCTAssertEqual(meta.status, 404)
    }

    func testStaticVerifierHoldsOnlyHashes() throws {
        let file = try PreviewConfigFile.load(Data("""
        {"credentials":[{"id":"mac","tenant":"home","sha256":"\(PreviewCrypto.sha256Hex(Data("secret".utf8)))","scopes":["supvan:bridge"]}]}
        """.utf8))
        let v = StaticTokenVerifier(credentials: file.credentials)
        XCTAssertNotNil(v.verify(token: "secret", now: Date()))
        XCTAssertNil(v.verify(token: "Secret", now: Date()))
        XCTAssertNil(v.verify(token: PreviewCrypto.sha256Hex(Data("secret".utf8)), now: Date()), "the hash is not a token")
        XCTAssertThrowsError(try PreviewConfigFile.load(Data(#"{"credentials":[{"id":"x","tenant":"t","sha256":"secret","scopes":["supvan:bridge"]}]}"#.utf8)))
        XCTAssertThrowsError(try PreviewConfigFile.load(Data(#"{"credentials":[]}"#.utf8)))
    }

    func testOnlyLoopbackLiteralsAreAccepted() throws {
        let v = StaticTokenVerifier(credentials: [])
        for host in ["0.0.0.0", "::", "192.168.1.20", "localhost", "example.com", "127.0.0.2", ""] {
            XCTAssertThrowsError(try PreviewService(config: PreviewConfig(host: host, verifier: v)), host)
        }
        XCTAssertNoThrow(try PreviewService(config: PreviewConfig(host: "127.0.0.1", verifier: v)))
        XCTAssertNoThrow(try PreviewService(config: PreviewConfig(host: "::1", verifier: v)))
    }

    // MARK: Transport rules

    func testHostAndOriginAreValidated() async throws {
        let env = try Env()
        for host in ["evil.example", "evil.example:8787", "127.0.0.1.evil.example", "0.0.0.0:8787", "[::1"] {
            let r = await env.request("GET", "/healthz", headers: ["Host": host])
            XCTAssertEqual(r.status, 403, host)
        }
        for host in ["127.0.0.1:8787", "localhost:8787", "[::1]:8787", "127.0.0.1"] {
            let r = await env.request("GET", "/healthz", headers: ["Host": host])
            XCTAssertEqual(r.status, 200, host)
        }
        let rebinding = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], headers: ["Origin": "https://evil.example"])
        XCTAssertEqual(rebinding.status, 403)
        let local = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], headers: ["Origin": "http://localhost:3000"])
        XCTAssertEqual(local.status, 200)
        XCTAssertNil(local.headers["Access-Control-Allow-Origin"], "no CORS: a web page must not read this service")
    }

    func testStreamableHTTPBasics() async throws {
        let env = try Env()
        let accept = ["Accept": "application/json, text/event-stream"]
        let initialize = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]]], headers: accept)
        XCTAssertEqual(initialize.status, 200)
        XCTAssertEqual(initialize.headers["Content-Type"], "application/json")
        XCTAssertEqual(initialize.body?["result"]?["protocolVersion"]?.string, "2025-11-25")
        XCTAssertNotNil(initialize.body?["result"]?["capabilities"]?["tools"])
        XCTAssertNil(initialize.headers["Mcp-Session-Id"], "stateless: no session")

        let note = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "method": "notifications/initialized"], headers: accept)
        XCTAssertEqual(note.status, 202); XCTAssertTrue(note.raw.isEmpty)
        let response = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 9, "result": [:]], headers: accept)
        XCTAssertEqual(response.status, 202)

        for method in ["GET", "DELETE"] {
            let r = await env.request(method, "/mcp", token: Env.homePreview)
            XCTAssertEqual(r.status, 405); XCTAssertEqual(r.headers["Allow"], "POST")
        }
        let badVersion = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], headers: ["MCP-Protocol-Version": "1999-01-01"])
        XCTAssertEqual(badVersion.status, 400)
        let goodVersion = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], headers: ["MCP-Protocol-Version": "2025-06-18"])
        XCTAssertEqual(goodVersion.status, 200)
        let notJSON = await env.service.handle(HTTPRequest(method: "POST", path: "/mcp", headers: ["Host": "127.0.0.1:8787", "Authorization": "Bearer \(Env.homePreview)", "Content-Type": "text/plain"], body: Data("x".utf8)))
        XCTAssertEqual(notJSON.status, 415)
        let batch = await env.request("POST", "/mcp", token: Env.homePreview, json: [["jsonrpc": "2.0", "id": 1, "method": "ping"]])
        XCTAssertEqual(batch.status, 400)
        let unacceptable = await env.request("POST", "/mcp", token: Env.homePreview, json: ["jsonrpc": "2.0", "id": 1, "method": "ping"], headers: ["Accept": "text/event-stream"])
        XCTAssertEqual(unacceptable.status, 406)
        let unknown = await env.request("GET", "/etc/passwd", token: Env.homePreview)
        XCTAssertEqual(unknown.status, 404)
    }

    func testResponsesNeverRedirectAndAreNotCacheable() async throws {
        let env = try Env()
        for (m, p) in [("GET", "/healthz"), ("GET", "/nope"), ("GET", "/s/abc"), ("GET", "/bridge/v1/jobs")] {
            let r = await env.request(m, p)
            XCTAssertFalse((300..<400).contains(r.status))
            XCTAssertNil(r.headers["Location"])
            XCTAssertEqual(r.headers["Cache-Control"], "no-store")
            XCTAssertEqual(r.headers["X-Content-Type-Options"], "nosniff")
        }
    }

    func testLogsCarryNoTokensShareLinksOrJobIds() async throws {
        let env = try Env()
        let jobs = try await env.stage(pantry)
        let id = try XCTUnwrap(jobs.first?.uuidString)
        let share = await env.tool("create_share_link", ["job_id": .string(id), "kind": "proof"])
        let url = try XCTUnwrap(JSON.parse(Data(share.text.utf8))["url"]?.string)
        let token = String(try XCTUnwrap(url.split(separator: "/").last))
        _ = await env.request("GET", "/s/\(token)")
        _ = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        let claim = await env.request("POST", "/bridge/v1/jobs/\(id)/claim", token: Env.homeBridge, json: ["digest": .string(String(repeating: "0", count: 64))])
        XCTAssertEqual(claim.status, 422)
        let logs = env.log.all.joined(separator: "\n")
        XCTAssertFalse(logs.isEmpty)
        for secret in [Env.homePreview, Env.homeBridge, token, id] { XCTAssertFalse(logs.contains(secret), "log leaked a secret") }
        XCTAssertTrue(logs.contains("cred=home-bridge"))
    }
}

extension JSON {
    func merging(_ other: [String: JSON]) -> JSON {
        guard case .object(var o) = self else { return self }
        o.merge(other) { _, n in n }
        return .object(o)
    }
}
