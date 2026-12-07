import Foundation
import XCTest
@testable import SupvanPreview
@testable import SupvanMCP
@testable import SupvanCore
@testable import SupvanLabels

final class TicketLifecycleTests: XCTestCase {
    private func stagedJob(_ env: Env, _ args: JSON = pantry, token: String = Env.homePreview) async throws -> (id: String, digest: String) {
        let job = try await env.stage(args, token: token)[0]
        return (try XCTUnwrap(job["id"]?.string), try XCTUnwrap(job["digest"]?.string))
    }
    private func claim(_ env: Env, _ id: String, _ digest: String, token: String = Env.homeBridge) async -> Int {
        await env.request("POST", "/bridge/v1/jobs/\(id)/claim", token: token, json: ["digest": .string(digest)]).status
    }
    private func receipt(_ env: Env, _ id: String, _ status: String, _ copies: Int? = nil, token: String = Env.homeBridge) async -> Int {
        var body: [String: JSON] = ["status": .string(status)]
        if let copies { body["completedCopies"] = .number(Double(copies)) }
        return await env.request("POST", "/bridge/v1/jobs/\(id)/receipt", token: token, json: .object(body)).status
    }
    private func state(_ env: Env, _ id: String) async -> String {
        let r = await env.tool("job_status", ["job_id": .string(id)])
        return (try? JSON.parse(Data(r.text.utf8)))?["state"]?.string ?? r.text
    }

    // MARK: Claim and receipt

    func testStagingNeverClaimsOrPrints() async throws {
        let env = try Env()
        let (id, _) = try await stagedJob(env)
        // Listing, sharing and previewing leave the job pending: only an explicit claim moves it.
        _ = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        _ = await env.tool("create_share_link", ["job_id": .string(id), "kind": "proof"])
        let pendingState = await state(env, id)
        XCTAssertEqual(pendingState, "pending")
    }

    func testClaimIsAtomicUnderConcurrency() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let codes = await withTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<40 { group.addTask { await self.claim(env, id, digest) } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(codes.filter { $0 == 200 }.count, 1, "\(codes)")
        XCTAssertEqual(codes.filter { $0 == 409 }.count, 39)
        // Once claimed it is never offered again, so a lost claim response cannot cause a second print.
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list.body?["jobs"]?.array?.count, 0)
        let again = await claim(env, id, digest)
        XCTAssertEqual(again, 409)
    }

    func testClaimNeedsTheRightDigestAndLeavesTheJobPending() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let wrong = await claim(env, id, String(repeating: "a", count: 64))
        XCTAssertEqual(wrong, 422)
        let malformed = await env.request("POST", "/bridge/v1/jobs/\(id)/claim", token: Env.homeBridge, json: ["digest": "short"])
        XCTAssertEqual(malformed.status, 400)
        let missing = await env.request("POST", "/bridge/v1/jobs/\(id)/claim", token: Env.homeBridge, json: [:])
        XCTAssertEqual(missing.status, 400)
        let still = await state(env, id)
        XCTAssertEqual(still, "pending")
        let ok = await claim(env, id, digest.uppercased())
        XCTAssertEqual(ok, 200, "digest comparison is case-insensitive on input, lowercase on output")
    }

    func testReceiptsAreIdempotentAndRulesHold() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env, pantry.merging(["copies": 4]))
        let early = await receipt(env, id, "printed", 4)
        XCTAssertEqual(early, 409, "no print report without a claim")
        let claimed = await claim(env, id, digest)
        XCTAssertEqual(claimed, 200)
        let tooMany = await receipt(env, id, "printed", 5)
        XCTAssertEqual(tooMany, 422)
        let zeroPrinted = await receipt(env, id, "printed", 0)
        XCTAssertEqual(zeroPrinted, 422)
        let declinedWithCopies = await receipt(env, id, "declined", 1)
        XCTAssertEqual(declinedWithCopies, 422)
        let bad = await env.request("POST", "/bridge/v1/jobs/\(id)/receipt", token: Env.homeBridge, json: ["status": "done"])
        XCTAssertEqual(bad.status, 400)
        let first = await receipt(env, id, "uncertain", 2)
        XCTAssertEqual(first, 200)
        for _ in 0..<3 { let retry = await receipt(env, id, "uncertain", 2); XCTAssertEqual(retry, 200) }
        let different = await receipt(env, id, "printed", 4)
        XCTAssertEqual(different, 409, "a recorded outcome cannot be rewritten")
        let status = await env.tool("job_status", ["job_id": .string(id)])
        let json = try JSON.parse(Data(status.text.utf8))
        XCTAssertEqual(json["state"]?.string, "uncertain")
        XCTAssertEqual(json["completedCopies"]?.int, 2)
    }

    func testDeclineBeforeClaimWinsAndBlocksLaterClaim() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let declined = await receipt(env, id, "declined")
        XCTAssertEqual(declined, 200)
        let afterDecline = await state(env, id)
        XCTAssertEqual(afterDecline, "declined")
        let c = await claim(env, id, digest)
        XCTAssertEqual(c, 409)
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list.body?["jobs"]?.array?.count, 0)
    }

    func testPrintedReceiptDefaultsToAllCopies() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env, pantry.merging(["copies": 6]))
        _ = await claim(env, id, digest)
        let r = await env.request("POST", "/bridge/v1/jobs/\(id)/receipt", token: Env.homeBridge, json: ["status": "printed"])
        XCTAssertEqual(r.status, 200)
        XCTAssertEqual(r.body?["completedCopies"]?.int, 6)
    }

    // MARK: Expiry and revocation

    func testExpiredTicketsVanishAndCannotBeClaimed() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env, pantry.merging(["expires_in_minutes": 10]))
        env.clock.advance(9 * 60)
        let before = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(before.body?["jobs"]?.array?.count, 1)
        env.clock.advance(60)   // exactly at expiry
        let after = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(after.body?["jobs"]?.array?.count, 0)
        let c = await claim(env, id, digest)
        XCTAssertEqual(c, 410)
        let expired = await state(env, id)
        XCTAssertEqual(expired, "expired")
        let link = await env.tool("create_share_link", ["job_id": .string(id), "kind": "proof"])
        XCTAssertTrue(link.isError)
    }

    func testExpiryIsImmutableAndClaimedJobsKeepTheirState() async throws {
        let env = try Env()
        let first = try await env.stage(pantry.merging(["expires_in_minutes": 30]))[0]
        let list1 = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        env.clock.advance(60)
        let list2 = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list1.body?["jobs"]?.array?.first?["expiresAt"], list2.body?["jobs"]?.array?.first?["expiresAt"])
        let id = try XCTUnwrap(first["id"]?.string), digest = try XCTUnwrap(first["digest"]?.string)
        let c = await claim(env, id, digest)
        XCTAssertEqual(c, 200)
        env.clock.advance(3600)   // past expiry: the receipt for a claimed job is still accepted
        let r = await receipt(env, id, "printed", 1)
        XCTAssertEqual(r, 200)
    }

    func testRevokedJobCannotBeClaimedAndDisappears() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let revoke = await env.tool("revoke_job", ["job_id": .string(id)])
        XCTAssertFalse(revoke.isError)
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list.body?["jobs"]?.array?.count, 0)
        let c = await claim(env, id, digest)
        XCTAssertEqual(c, 410)
        let r = await receipt(env, id, "printed", 1)
        XCTAssertEqual(r, 410)   // withdrawn
        let again = await env.tool("revoke_job", ["job_id": .string(id)])
        XCTAssertFalse(again.isError, "revoking twice is harmless")
    }

    func testClaimedJobCannotBeRevoked() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        _ = await claim(env, id, digest)
        let revoke = await env.tool("revoke_job", ["job_id": .string(id)])
        XCTAssertTrue(revoke.isError)
        XCTAssertTrue(revoke.text.contains("claimed"), revoke.text)
    }

    func testFinishedTicketsAreEventuallyDropped() async throws {
        var limits = PreviewLimits()
        limits.terminalRetention = 60
        let env = try Env(limits: limits)
        let (id, digest) = try await stagedJob(env)
        _ = await claim(env, id, digest); _ = await receipt(env, id, "printed", 1)
        env.clock.advance(30)
        let kept = await state(env, id)
        XCTAssertEqual(kept, "printed")
        env.clock.advance(60)
        let dropped = await env.tool("job_status", ["job_id": .string(id)])
        XCTAssertTrue(dropped.isError)
    }

    func testPollListIsBoundedInCountAndBytes() async throws {
        var limits = PreviewLimits()
        limits.maxBridgeListJobs = 3
        let env = try Env(limits: limits)
        for _ in 0..<5 { _ = try await env.stage(pantry) }
        let list = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(list.body?["jobs"]?.array?.count, 3)

        var small = PreviewLimits()
        small.maxBridgeResponseBytes = 4000
        let env2 = try Env(limits: small)
        for _ in 0..<5 { _ = try await env2.stage(pantry) }
        let list2 = await env2.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertLessThanOrEqual(list2.raw.count, 4000 + 1000)
        XCTAssertLessThan(list2.body?["jobs"]?.array?.count ?? 99, 5)
    }

    // MARK: Isolation

    func testTenantsCannotSeeOrActOnEachOthersJobs() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let other = await env.request("GET", "/bridge/v1/jobs", token: Env.partnerBridge)
        XCTAssertEqual(other.body?["jobs"]?.array?.count, 0)
        let c = await claim(env, id, digest, token: Env.partnerBridge)
        XCTAssertEqual(c, 404)
        let r = await receipt(env, id, "declined", token: Env.partnerBridge)
        XCTAssertEqual(r, 404)
        let status = await env.tool("job_status", ["job_id": .string(id)], token: Env.partnerPreview)
        XCTAssertTrue(status.isError); XCTAssertEqual(status.text, "No such job.")
        let revoke = await env.tool("revoke_job", ["job_id": .string(id)], token: Env.partnerPreview)
        XCTAssertTrue(revoke.isError)
        let share = await env.tool("create_share_link", ["job_id": .string(id), "kind": "proof"], token: Env.partnerPreview)
        XCTAssertTrue(share.isError)
        let all = await env.tool("job_status", [:], token: Env.partnerPreview)
        XCTAssertEqual(try JSON.parse(Data(all.text.utf8))["jobs"]?.array?.count, 0)
        let missing = await env.tool("job_status", ["job_id": .string(UUID().uuidString)], token: Env.partnerPreview)
        XCTAssertEqual(missing.text, status.text, "a foreign job looks exactly like a missing one")
        // The owner is untouched.
        let own = await state(env, id)
        XCTAssertEqual(own, "pending")
        let ok = await claim(env, id, digest)
        XCTAssertEqual(ok, 200)
    }

    func testSameDesignInTwoTenantsHasIndependentTickets() async throws {
        let env = try Env()
        let a = try await stagedJob(env), b = try await stagedJob(env, token: Env.partnerPreview)
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.digest, b.digest)
        let ca = await claim(env, a.id, a.digest)
        XCTAssertEqual(ca, 200)
        let stillPending = await state(env, b.id)
        _ = stillPending
        let listB = await env.request("GET", "/bridge/v1/jobs", token: Env.partnerBridge)
        XCTAssertEqual(listB.body?["jobs"]?.array?.count, 1)
    }

    // MARK: Share links

    private func link(_ env: Env, _ id: String, kind: String, minutes: Int? = nil, token: String = Env.homePreview) async throws -> (url: String, token: String, id: String) {
        var args: [String: JSON] = ["job_id": .string(id), "kind": .string(kind)]
        if let minutes { args["expires_in_minutes"] = .number(Double(minutes)) }
        let r = await env.tool("create_share_link", .object(args), token: token)
        XCTAssertFalse(r.isError, r.text)
        let j = try JSON.parse(Data(r.text.utf8))
        let url = try XCTUnwrap(j["url"]?.string)
        let token = kind == "proof" ? String(try XCTUnwrap(url.split(separator: "/").last))
            : String(try XCTUnwrap(URLComponents(string: url)?.queryItems?.first { $0.name == "share" }?.value))
        return (url, token, try XCTUnwrap(j["linkId"]?.string))
    }

    func testProofLinkOpensOnceAndShowsTheExactDots() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env)
        let l = try await link(env, id, kind: "proof")
        XCTAssertTrue(l.url.hasPrefix("http://127.0.0.1:8787/s/"))
        let page = await env.request("GET", "/s/\(l.token)")
        XCTAssertEqual(page.status, 200)
        XCTAssertTrue(page.headers["Content-Type"]?.hasPrefix("text/html") == true)
        XCTAssertTrue(page.headers["Content-Security-Policy"]?.contains("default-src 'none'") == true)
        let html = String(decoding: page.raw, as: UTF8.self)
        XCTAssertTrue(html.contains(digest))
        let png = StaticString("data:image/png;base64,")
        XCTAssertTrue(html.contains("\(png)"))
        // The inlined PNG is the proof image the tool returned.
        let staged = await env.tool("preview_label", pantry)
        _ = staged
        let embedded = try XCTUnwrap(html.components(separatedBy: "data:image/png;base64,").dropFirst().first?.components(separatedBy: "\"").first)
        let ticket = try XCTUnwrap(env.service.store.ticket(UUID(uuidString: id)!, tenant: "home", now: env.clock.now))
        XCTAssertEqual(Data(base64Encoded: embedded), ticket.proofPNG)
        XCTAssertFalse(html.contains("Bearer"))
        let second = await env.request("GET", "/s/\(l.token)")
        XCTAssertEqual(second.status, 404, "one time")
        // Viewing prints and claims nothing.
        let st = await state(env, id)
        XCTAssertEqual(st, "pending")
    }

    func testProofLinkExpiresIsRevocableAndTiedToTheJob() async throws {
        let env = try Env()
        let (id, _) = try await stagedJob(env)
        let expiring = try await link(env, id, kind: "proof", minutes: 5)
        env.clock.advance(5 * 60)
        let late = await env.request("GET", "/s/\(expiring.token)")
        XCTAssertEqual(late.status, 404)

        let revoked = try await link(env, id, kind: "proof")
        let rv = await env.tool("revoke_share_link", ["link_id": .string(revoked.id)])
        XCTAssertFalse(rv.isError)
        let gone = await env.request("GET", "/s/\(revoked.token)")
        XCTAssertEqual(gone.status, 404)
        let foreign = await env.tool("revoke_share_link", ["link_id": .string(revoked.id)], token: Env.partnerPreview)
        XCTAssertTrue(foreign.isError, "another tenant cannot touch the link")

        let viaJob = try await link(env, id, kind: "proof")
        _ = await env.tool("revoke_job", ["job_id": .string(id)])
        let jobGone = await env.request("GET", "/s/\(viaJob.token)")
        XCTAssertEqual(jobGone.status, 404, "revoking the job kills its links")

        for junk in ["", "abc", String(repeating: "A", count: 500), "../healthz"] {
            let r = await env.request("GET", "/s/\(junk)")
            XCTAssertTrue([404].contains(r.status), junk)
        }
    }

    func testLinkNeverOutlivesTheTicketAndCannotBeGuessedFromStoredState() async throws {
        let env = try Env()
        let (id, _) = try await stagedJob(env, pantry.merging(["expires_in_minutes": 5]))
        let l = try await link(env, id, kind: "proof", minutes: 600)
        env.clock.advance(5 * 60)
        let r = await env.request("GET", "/s/\(l.token)")
        XCTAssertEqual(r.status, 404)
        XCTAssertGreaterThanOrEqual(l.token.count, 43, "256 bits of entropy")
        XCTAssertNotEqual(PreviewCrypto.randomToken(), PreviewCrypto.randomToken())
    }

    func testProofCardEscapesEveryDynamicValue() async throws {
        let env = try Env()
        let hostile = "<script>alert(1)</script>\"&'"
        let (id, _) = try await stagedJob(env, ["template_json": ["version": 1, "name": .string(hostile), "lengthMM": 20, "heightDots": 96,
            "elements": [["type": "text", "x": 0, "y": 0, "w": 160, "h": 96, "text": "hi", "size": 24]]]])
        let l = try await link(env, id, kind: "proof")
        let page = await env.request("GET", "/s/\(l.token)")
        let html = String(decoding: page.raw, as: UTF8.self)
        XCTAssertFalse(html.contains("<script>"))
        XCTAssertTrue(html.contains("&lt;script&gt;"))
    }

    func testHandoffMovesTheTicketToTheRedeemingTenantOnce() async throws {
        let env = try Env()
        let (id, digest) = try await stagedJob(env, pantry.merging(["copies": 2]))
        let l = try await link(env, id, kind: "handoff")
        XCTAssertTrue(l.url.hasPrefix("supvanprint://import-ticket?share="))
        XCTAssertTrue(l.url.hasSuffix("&sha256=\(digest)"))
        // A proof endpoint refuses a handoff token and the reverse.
        let wrongKind = await env.request("GET", "/s/\(l.token)")
        XCTAssertEqual(wrongKind.status, 404)

        // Redeeming needs a bridge credential; the preview credential cannot.
        let denied = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerPreview, json: ["token": .string(l.token)])
        XCTAssertEqual(denied.status, 403)
        let wrongDigest = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(l.token), "digest": "mismatch"])
        XCTAssertEqual(wrongDigest.status, 404)
        let redeemed = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(l.token)])
        XCTAssertEqual(redeemed.status, 200)
        let copy = try XCTUnwrap(redeemed.body)
        XCTAssertNotEqual(copy["id"]?.string, id)
        XCTAssertEqual(copy["digest"]?.string, digest)
        XCTAssertEqual(copy["copies"]?.int, 2)
        let partnerList = await env.request("GET", "/bridge/v1/jobs", token: Env.partnerBridge)
        XCTAssertEqual(partnerList.body?["jobs"]?.array?.first?["digest"]?.string, digest)

        // The original left its owner, so one design cannot print from two places.
        let ownerList = await env.request("GET", "/bridge/v1/jobs", token: Env.homeBridge)
        XCTAssertEqual(ownerList.body?["jobs"]?.array?.count, 0)
        let ownerClaim = await claim(env, id, digest)
        XCTAssertEqual(ownerClaim, 410)
        let handedOff = await state(env, id)
        XCTAssertEqual(handedOff, "handed_off")
        let again = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(l.token)])
        XCTAssertEqual(again.status, 404)
        let other = await env.request("POST", "/bridge/v1/handoff", token: Env.homeBridge, json: ["token": .string(l.token)])
        XCTAssertEqual(other.status, 404)
        // The partner claims and prints their own copy.
        let pid = try XCTUnwrap(copy["id"]?.string)
        let pc = await claim(env, pid, digest, token: Env.partnerBridge)
        XCTAssertEqual(pc, 200)
    }

    func testHandoffRespectsExpiryRevocationAndQuota() async throws {
        let env = try Env()
        let (id, _) = try await stagedJob(env)
        let expiring = try await link(env, id, kind: "handoff", minutes: 2)
        env.clock.advance(120)
        let late = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(expiring.token)])
        XCTAssertEqual(late.status, 404)

        let revoked = try await link(env, id, kind: "handoff")
        _ = await env.tool("revoke_share_link", ["link_id": .string(revoked.id)])
        let r = await env.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(revoked.token)])
        XCTAssertEqual(r.status, 404)

        var limits = PreviewLimits()
        limits.maxActiveJobsPerTenant = 1
        let q = try Env(limits: limits)
        let (qid, _) = try await stagedJob(q)
        _ = try await stagedJob(q, token: Env.partnerPreview)
        let ql = try await link(q, qid, kind: "handoff")
        let full = await q.request("POST", "/bridge/v1/handoff", token: Env.partnerBridge, json: ["token": .string(ql.token)])
        XCTAssertEqual(full.status, 429)
        let ownerStill = await state(q, qid)
        XCTAssertEqual(ownerStill, "pending", "a refused redemption must not consume the link or move the job")
    }

    func testLinkQuotaIsPerTenant() async throws {
        var limits = PreviewLimits()
        limits.maxLinksPerTenant = 2
        let env = try Env(limits: limits)
        let (id, _) = try await stagedJob(env)
        _ = try await link(env, id, kind: "proof"); _ = try await link(env, id, kind: "proof")
        let third = await env.tool("create_share_link", ["job_id": .string(id), "kind": "proof"])
        XCTAssertTrue(third.isError)
    }
}
