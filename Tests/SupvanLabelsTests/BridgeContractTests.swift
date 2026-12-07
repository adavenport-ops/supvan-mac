import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class BridgeContractTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-bridge-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeBitmap(lengthMM: Int) -> Bitmap {
        TestPattern.borderAndGrid(lengthMM: lengthMM)
    }

    func testLoopbackEndpointValidationRejectsNonLoopbackAndEmbeddedCredentials() throws {
        XCTAssertEqual(try BridgeEndpoint(urlString: "http://127.0.0.1:8765/").jobsURL.absoluteString,
                       "http://127.0.0.1:8765/bridge/v1/jobs")
        XCTAssertEqual(try BridgeEndpoint(urlString: "http://[::1]:8765").jobsURL.absoluteString,
                       "http://[::1]:8765/bridge/v1/jobs")
        XCTAssertEqual(try BridgeEndpoint(urlString: "https://127.0.0.1:9443").baseURL.absoluteString,
                       "https://127.0.0.1:9443")

        let rejected = [
            "http://example.com:8765",
            "https://192.168.1.25:8765",
            "http://10.0.0.1:8765",
            "http://0.0.0.0:8765",
            "http://[::]:8765",
            "http://127.0.0.2:8765",
            "http://localhost:8765",
            "http://127.0.0.1.evil.test:8765",
            "http://user:secret@127.0.0.1:8765",
            "http://127.0.0.1:8765/?token=secret",
            "http://127.0.0.1:8765/#frag",
            "file:///tmp/jobs.json",
        ]
        for candidate in rejected {
            XCTAssertThrowsError(try BridgeEndpoint(urlString: candidate), "Expected rejection for \(candidate)")
        }
    }

    func testCredentialNeverLeaksInDescriptions() throws {
        let secret = "supvan_bridge_secret_token_987654"
        let cred = try BridgeCredential(validating: secret)
        XCTAssertFalse("\(cred)".contains(secret))
        XCTAssertFalse(cred.description.contains(secret))
        XCTAssertFalse(cred.debugDescription.contains(secret))
        XCTAssertThrowsError(try BridgeCredential(validating: "   "))
        XCTAssertThrowsError(try BridgeCredential(validating: "has\nnewline"))
    }

    func testValidatorAcceptsValidTicketAndRejectsTamperedAndMalformedContent() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiry = now.addingTimeInterval(600)
        let bitmap = makeBitmap(lengthMM: 45)
        let validTicket = try BridgeTicket.make(
            name: "Red lentils",
            lengthMM: 45,
            copies: 2,
            tape: .continuous,
            expiresAt: expiry,
            bitmap: bitmap
        )
        let validWire = validTicket.wireRepresentation()
        let decoded = try BridgeTicketValidator.validate(validWire, now: now)
        XCTAssertEqual(decoded.bitmap, bitmap)
        XCTAssertEqual(decoded.digest, validTicket.digest)

        // Tampered digest
        var badDigest = validWire
        badDigest.digest = String(repeating: "0", count: 64)
        XCTAssertThrowsError(try BridgeTicketValidator.validate(badDigest, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .digestMismatch)
        }

        // Uppercase digest rejected (must be lowercase hex)
        var upperDigest = validWire
        upperDigest.digest = validWire.digest.uppercased()
        XCTAssertThrowsError(try BridgeTicketValidator.validate(upperDigest, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .invalidDigestFormat)
        }

        // Expired
        XCTAssertThrowsError(try BridgeTicketValidator.validate(validWire, now: expiry.addingTimeInterval(1))) {
            XCTAssertEqual($0 as? BridgeValidationError, .expired(expiry))
        }

        // Oversized length (> 300 mm)
        var tooLong = validWire
        tooLong.lengthMM = 301
        XCTAssertThrowsError(try BridgeTicketValidator.validate(tooLong, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .invalidLengthMM(301))
        }

        // Wrong dimensions (width != 8 * lengthMM)
        var wrongWidth = validWire
        wrongWidth.dots.width = 352
        XCTAssertThrowsError(try BridgeTicketValidator.validate(wrongWidth, now: now))

        // Wrong height (height != 96)
        var wrongHeight = validWire
        wrongHeight.dots.height = 88
        XCTAssertThrowsError(try BridgeTicketValidator.validate(wrongHeight, now: now))

        // Copies out of range (0 and 201)
        for badCopies in [0, 201] {
            var wire = validWire
            wire.copies = badCopies
            XCTAssertThrowsError(try BridgeTicketValidator.validate(wire, now: now)) {
                XCTAssertEqual($0 as? BridgeValidationError, .invalidCopies(badCopies))
            }
        }

        // Tape raw values: continuous and dieCut only (reject "die-cut")
        var dieCutWire = validWire
        dieCutWire.tape = "dieCut"
        XCTAssertEqual(try BridgeTicketValidator.validate(dieCutWire, now: now).tape, .dieCut)

        var badTape = validWire
        badTape.tape = "die-cut"
        XCTAssertThrowsError(try BridgeTicketValidator.validate(badTape, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .invalidTape("die-cut"))
        }

        // Oversized response byte cap
        let huge = Data(repeating: 0x20, count: BridgeLimits.maxResponseBytes + 1)
        XCTAssertThrowsError(try BridgeTicketValidator.decodePollResponse(huge, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .responseTooLarge(bytes: huge.count, limit: BridgeLimits.maxResponseBytes))
        }

        // Poll job list limit (> 50)
        let tooMany = BridgeJobsResponseWire(jobs: Array(repeating: validWire, count: BridgeLimits.maxPollJobs + 1))
        let tooManyData = try JSONEncoder().encode(tooMany)
        XCTAssertThrowsError(try BridgeTicketValidator.decodePollResponse(tooManyData, now: now)) {
            XCTAssertEqual($0 as? BridgeValidationError, .tooManyJobs(count: BridgeLimits.maxPollJobs + 1, limit: BridgeLimits.maxPollJobs))
        }
    }

    func testLoopbackRoundTripWithScopedAuthTenantIsolationAndSimulatedPrinter() async throws {
        let dir = try makeDirectory()
        let relay = try LocalBridgeRelay(bind: .ipv4Loopback)
        defer { relay.stop() }

        let aliceToken = "scoped_alice_token_abc123"
        let bobToken = "scoped_bob_token_xyz789"
        relay.registerCredential(aliceToken, tenant: "alice")
        relay.registerCredential(bobToken, tenant: "bob")

        let now = Date()
        let aliceBitmap = makeBitmap(lengthMM: 45)
        let aliceTicket = try BridgeTicket.make(
            name: "Red lentils",
            lengthMM: 45,
            copies: 2,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: aliceBitmap
        )
        let bobTicket = try BridgeTicket.make(
            name: "Bob secret jar",
            lengthMM: 30,
            copies: 1,
            tape: .dieCut,
            expiresAt: now.addingTimeInterval(600),
            bitmap: makeBitmap(lengthMM: 30)
        )
        relay.enqueue(aliceTicket, tenant: "alice")
        relay.enqueue(bobTicket, tenant: "bob")

        let endpoint = try BridgeEndpoint(urlString: relay.baseURLString)
        // Wrong credential rejected with 401 and never leaks secret in error description.
        let badSecret = "wrong_secret_token_never_log"
        let unauthClient = LoopbackBridgeHTTPClient(endpoint: endpoint, credential: try BridgeCredential(validating: badSecret))
        do {
            _ = try await unauthClient.fetchJobs(now: now)
            XCTFail("Expected 401 unauthorized")
        } catch let error as BridgeClientError {
            XCTAssertEqual(error, .unauthorised(statusCode: 401))
            XCTAssertFalse(error.description.contains(badSecret))
        }

        // Alice only sees Alice's ticket; polling NEVER prints.
        let aliceClient = LoopbackBridgeHTTPClient(endpoint: endpoint, credential: try BridgeCredential(validating: aliceToken))
        let journalStore = BridgeJournalStore(directory: dir)
        let service = LocalBridgeService(transport: aliceClient, journalStore: journalStore, now: { now })
        let sim = SimulatedPrinter()

        let polled = try await service.poll()
        XCTAssertEqual(polled.pending.map(\.id), [aliceTicket.id])
        XCTAssertTrue(sim.writes.isEmpty, "Polling must never invoke the printer")

        // Verify credential was sent only in Authorization header, never in URL.
        let getReq = try XCTUnwrap(relay.recordedRequests().last)
        XCTAssertEqual(getReq.path, "/bridge/v1/jobs")
        XCTAssertFalse(getReq.path.contains(aliceToken))
        XCTAssertEqual(getReq.authorization, "Bearer \(aliceToken)")

        // Explicit local approval -> atomic claim -> print exact dots on SimulatedPrinter -> receipt.
        let outcome = try await service.approveAndPrint(
            ticketID: aliceTicket.id,
            expectedDigest: aliceTicket.digest,
            preflight: {},
            execute: { approved in
                let channel = FrameChannel(transport: sim, sleep: { _ in })
                let driver = E11Driver(channel: channel, profile: .eSeries)
                _ = try await driver.handshake()
                let job = PrintJob(pages: [approved.bitmap], copies: approved.copies, density: 5,
                                   tape: approved.tape, labelLengthMM: approved.lengthMM)
                var confirmed = 0
                try await driver.print(job, progress: nil, eSeriesCopyConfirmed: { confirmed = $0 })
                return .printed(completedCopies: confirmed)
            }
        )

        XCTAssertEqual(outcome, .printed(ticket: aliceTicket, completedCopies: 2, receiptDelivered: true))
        XCTAssertEqual(sim.events.filter { $0.hasPrefix("cmd 13 ") }.count, 2, "Expected 2 START_PRINT copies")
        // Verify exact decoded LZMA buffers match printing aliceBitmap directly via E11Driver.
        let referenceSim = SimulatedPrinter()
        let referenceDriver = E11Driver(channel: FrameChannel(transport: referenceSim, sleep: { _ in }), profile: .eSeries)
        _ = try await referenceDriver.handshake()
        try await referenceDriver.print(PrintJob(pages: [aliceBitmap], copies: 2, density: 5, tape: .continuous, labelLengthMM: 45))
        XCTAssertEqual(sim.buffers, referenceSim.buffers)
        let stored = try XCTUnwrap(relay.job(id: aliceTicket.id))
        XCTAssertTrue(stored.claimed)
        XCTAssertEqual(stored.receipts, [BridgeReceiptRequest(status: .printed, completedCopies: 2)])

        // Direct second claim on relay must return 409 Conflict.
        let secondClaim = try await aliceClient.claimJob(id: aliceTicket.id, digest: aliceTicket.digest)
        XCTAssertEqual(secondClaim, .conflict)
    }

    func testIPv6LoopbackRedirectRejectionAndOversizedResponseRejection() async throws {
        let relay = try LocalBridgeRelay(bind: .ipv6Loopback)
        defer { relay.stop() }
        let token = "ipv6_token_123"
        relay.registerCredential(token, tenant: "home")

        let endpoint = try BridgeEndpoint(urlString: relay.baseURLString)
        let client = LoopbackBridgeHTTPClient(endpoint: endpoint, credential: try BridgeCredential(validating: token), maxResponseBytes: 4096)

        // Valid IPv6 loopback empty poll succeeds.
        let empty = try await client.fetchJobs(now: Date())
        XCTAssertTrue(empty.valid.isEmpty)

        // HTTP 302 redirect is strictly rejected.
        relay.redirectLocation = "http://example.com/evil"
        do {
            _ = try await client.fetchJobs(now: Date())
            XCTFail("Expected redirect to be rejected")
        } catch let error as BridgeClientError {
            XCTAssertEqual(error, .redirectRejected(statusCode: 302))
        }
        relay.redirectLocation = nil

        // Oversized response is rejected before decoding.
        relay.rawJobsBodyOverride = Data(repeating: 0x20, count: 8192)
        do {
            _ = try await client.fetchJobs(now: Date())
            XCTFail("Expected oversized response rejection")
        } catch let error as BridgeClientError {
            XCTAssertEqual(error, .responseTooLarge(limit: 4096))
        }
    }

    func testLostClaimResponseNeverSendsToHardware() async throws {
        let dir = try makeDirectory()
        let relay = try LocalBridgeRelay(bind: .ipv4Loopback)
        defer { relay.stop() }
        let token = "lost_claim_token"
        relay.registerCredential(token, tenant: "home")
        relay.dropClaimResponseAfterCommitting = true

        let now = Date()
        let ticket = try BridgeTicket.make(
            name: "Oats",
            lengthMM: 40,
            copies: 1,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: makeBitmap(lengthMM: 40)
        )
        relay.enqueue(ticket, tenant: "home")

        let client = LoopbackBridgeHTTPClient(endpoint: try BridgeEndpoint(urlString: relay.baseURLString),
                                              credential: try BridgeCredential(validating: token))
        let journalStore = BridgeJournalStore(directory: dir)
        let service = LocalBridgeService(transport: client, journalStore: journalStore, now: { now })

        _ = try await service.poll()
        var executeCalled = false
        let outcome = try await service.approveAndPrint(
            ticketID: ticket.id,
            expectedDigest: ticket.digest,
            preflight: {},
            execute: { _ in
                executeCalled = true
                return .printed(completedCopies: 1)
            }
        )

        XCTAssertFalse(executeCalled, "Must NEVER send to hardware when claim response is lost")
        if case .claimUncertain(let id, _) = outcome {
            XCTAssertEqual(id, ticket.id)
        } else {
            XCTFail("Expected .claimUncertain, got \(outcome)")
        }
        // Durable journal prevents any future replay of the same ticket.
        let journal = try journalStore.load()
        XCTAssertFalse(journal.canAttemptClaim(for: ticket.id))
    }

    func testCrashAfterClaimNeverReplaysPhysicalJobAndDeliversUncertainReceipt() async throws {
        let dir = try makeDirectory()
        let relay = try LocalBridgeRelay(bind: .ipv4Loopback)
        defer { relay.stop() }
        let token = "crash_recovery_token"
        relay.registerCredential(token, tenant: "home")

        let now = Date()
        let ticket = try BridgeTicket.make(
            name: "Soup",
            lengthMM: 40,
            copies: 3,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: makeBitmap(lengthMM: 40)
        )
        relay.enqueue(ticket, tenant: "home")

        // Simulate a process crash right after HTTP 200 claim was persisted in the journal (1 copy printed).
        let journalStore = BridgeJournalStore(directory: dir)
        try journalStore.update { journal in
            journal[ticket.id] = BridgeJournalEntry(ticket: ticket, phase: .claimed(completedCopies: 1), updatedAt: now)
        }

        // New session launches after crash.
        let client = LoopbackBridgeHTTPClient(endpoint: try BridgeEndpoint(urlString: relay.baseURLString),
                                              credential: try BridgeCredential(validating: token))
        let restarted = LocalBridgeService(transport: client, journalStore: journalStore, now: { now.addingTimeInterval(5) })

        let snapshot = try await restarted.poll()
        XCTAssertTrue(snapshot.pending.isEmpty, "Crashed claimed ticket must never reappear for printing")
        XCTAssertEqual(snapshot.recoveredOnLaunch.count, 1)

        // Relay received `uncertain` receipt with the 1 confirmed copy, never replayed.
        let stored = try XCTUnwrap(relay.job(id: ticket.id))
        XCTAssertEqual(stored.receipts, [BridgeReceiptRequest(status: .uncertain, completedCopies: 1)])
        let journal = try journalStore.load()
        XCTAssertEqual(journal[ticket.id]?.phase, .settled(status: .uncertain, completedCopies: 1))
    }

    func testDeclineBeforeClaimAndIdempotentReceiptRetries() async throws {
        let dir = try makeDirectory()
        let relay = try LocalBridgeRelay(bind: .ipv4Loopback)
        defer { relay.stop() }
        let token = "decline_retry_token"
        relay.registerCredential(token, tenant: "home")
        relay.failReceiptsRemaining = 1

        let now = Date()
        let ticket = try BridgeTicket.make(
            name: "Unwanted label",
            lengthMM: 35,
            copies: 1,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: makeBitmap(lengthMM: 35)
        )
        relay.enqueue(ticket, tenant: "home")

        let client = LoopbackBridgeHTTPClient(endpoint: try BridgeEndpoint(urlString: relay.baseURLString),
                                              credential: try BridgeCredential(validating: token))
        let journalStore = BridgeJournalStore(directory: dir)
        let service = LocalBridgeService(transport: client, journalStore: journalStore, now: { now })

        let polled = try await service.poll()
        XCTAssertEqual(polled.pending.count, 1)

        // First receipt attempt fails with 503; ticket is still removed locally and queued for idempotent retry.
        let declined = try await service.decline(ticketID: ticket.id)
        XCTAssertFalse(declined.receiptDelivered)
        XCTAssertTrue(try journalStore.load().pendingReceipts.count == 1)
        XCTAssertFalse(try XCTUnwrap(relay.job(id: ticket.id)).claimed, "Decline must work before claiming")

        // Next poll flushes the receipt cleanly (idempotent retry).
        let afterRetry = try await service.poll()
        XCTAssertTrue(afterRetry.pending.isEmpty)
        XCTAssertTrue(afterRetry.unsettledReceipts.isEmpty)
        let stored = try XCTUnwrap(relay.job(id: ticket.id))
        XCTAssertFalse(stored.claimed)
        XCTAssertEqual(stored.receipts, [BridgeReceiptRequest(status: .declined, completedCopies: 0)])

        // Repeating the same receipt POST directly is idempotent.
        try await client.postReceipt(id: ticket.id, receipt: BridgeReceiptRequest(status: .declined, completedCopies: 0))
    }

    func testMutatedTicketAcrossPollsAndDuplicateIDsAreRejected() async throws {
        let dir = try makeDirectory()
        let relay = try LocalBridgeRelay(bind: .ipv4Loopback)
        defer { relay.stop() }
        let token = "immutability_token"
        relay.registerCredential(token, tenant: "home")

        let now = Date()
        let ticket = try BridgeTicket.make(
            name: "Spice jar",
            lengthMM: 35,
            copies: 1,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: makeBitmap(lengthMM: 35)
        )
        relay.enqueue(ticket, tenant: "home")

        let client = LoopbackBridgeHTTPClient(endpoint: try BridgeEndpoint(urlString: relay.baseURLString),
                                              credential: try BridgeCredential(validating: token))
        let service = LocalBridgeService(transport: client, journalStore: BridgeJournalStore(directory: dir), now: { now })

        let first = try await service.poll()
        XCTAssertEqual(first.pending.map(\.id), [ticket.id])
        XCTAssertTrue(first.rejected.isEmpty)

        // Server attempts to mutate copies on the same ticket ID between polls.
        var mutatedWire = ticket.wireRepresentation()
        mutatedWire.copies = 5
        relay.enqueueWire(mutatedWire, expiresAt: ticket.expiresAt, tenant: "home")

        let second = try await service.poll()
        XCTAssertTrue(second.pending.isEmpty, "Mutated ticket must not remain pending")
        XCTAssertEqual(second.rejected.count, 1)
        XCTAssertEqual(second.rejected.first?.reason, .mutatedTicket(ticket.id))

        // Duplicate job IDs within one poll payload are rejected.
        let duplicatePayload = try JSONEncoder().encode(BridgeJobsResponseWire(jobs: [ticket.wireRepresentation(), ticket.wireRepresentation()]))
        let decoded = try BridgeTicketValidator.decodePollResponse(duplicatePayload, now: now)
        XCTAssertEqual(decoded.valid.count, 1)
        XCTAssertEqual(decoded.rejected.count, 1)
        XCTAssertEqual(decoded.rejected.first?.reason, .duplicateJobID(ticket.id))
    }
}
