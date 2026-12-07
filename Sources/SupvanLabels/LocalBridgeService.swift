// Orchestration of the local Mac bridge: polling pending tickets, enforcing
// immutability and bounds, requiring explicit local approval before claiming,
// at-most-once hardware execution, crash-safe recovery and idempotent receipt delivery.

import Foundation
import SupvanCore

public enum BridgePrintExecutionResult: Equatable, Sendable {
    case printed(completedCopies: Int)
    case uncertain(completedCopies: Int, reason: String)
}

public enum BridgeApprovalOutcome: Equatable, Sendable {
    case printed(ticket: BridgeTicket, completedCopies: Int, receiptDelivered: Bool)
    case uncertain(ticket: BridgeTicket, completedCopies: Int, reason: String, receiptDelivered: Bool)
    case conflict(ticketID: UUID, reason: String)
    case claimUncertain(ticketID: UUID, reason: String)
}

public enum BridgeServiceError: Error, Equatable, CustomStringConvertible {
    case ticketNotPending
    case digestMismatch
    case ticketExpired
    case alreadyHandled
    case preflightFailed(String)

    public var description: String {
        switch self {
        case .ticketNotPending:
            return "This remote ticket is no longer awaiting approval."
        case .digestMismatch:
            return "The approved proof digest does not match the pending ticket."
        case .ticketExpired:
            return "This remote ticket expired before it was claimed."
        case .alreadyHandled:
            return "This remote ticket was already claimed, printed or declined and will not be replayed."
        case .preflightFailed(let reason):
            return reason
        }
    }
}

public struct BridgePollSnapshot: Equatable, Sendable {
    public let pending: [BridgeTicket]
    public let rejected: [BridgeRejectedTicket]
    public let unsettledReceipts: [BridgeJournalEntry]
    public let uncertainClaims: [BridgeJournalEntry]
    public let recoveredOnLaunch: [BridgeJournalEntry]
    public let polledAt: Date

    public init(pending: [BridgeTicket],
                rejected: [BridgeRejectedTicket],
                unsettledReceipts: [BridgeJournalEntry],
                uncertainClaims: [BridgeJournalEntry],
                recoveredOnLaunch: [BridgeJournalEntry],
                polledAt: Date) {
        self.pending = pending
        self.rejected = rejected
        self.unsettledReceipts = unsettledReceipts
        self.uncertainClaims = uncertainClaims
        self.recoveredOnLaunch = recoveredOnLaunch
        self.polledAt = polledAt
    }
}

/// Stateful bridge session that owns ticket caching, immutability checks,
/// durable at-most-once journal transitions and idempotent receipt retries.
/// Never auto-prints on poll or recovery.
public actor LocalBridgeService {
    private let transport: BridgeTransport
    private let journalStore: BridgeJournalStore
    private let now: @Sendable () -> Date

    private var pendingByID: [UUID: BridgeTicket] = [:]
    private var pendingOrder: [UUID] = []
    private var observedImmutable: [UUID: BridgeTicket] = [:]
    private var lastRejected: [BridgeRejectedTicket] = []
    private var recoveredEntries: [BridgeJournalEntry] = []
    private var hasRecovered = false

    public init(transport: BridgeTransport,
                journalStore: BridgeJournalStore,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.transport = transport
        self.journalStore = journalStore
        self.now = now
    }

    public var pendingTickets: [BridgeTicket] {
        let current = now()
        return pendingOrder.compactMap { id in
            guard let ticket = pendingByID[id], !ticket.isExpired(at: current) else { return nil }
            return ticket
        }
    }

    /// Recover any entries interrupted by a crash before the session started,
    /// without ever replaying hardware output, and retry pending receipts idempotently.
    @discardableResult
    public func recoverAndFlushReceipts() async throws -> [BridgeJournalEntry] {
        let timestamp = now()
        var recoveredNow: [BridgeJournalEntry] = []
        if !hasRecovered {
            hasRecovered = true
            _ = try journalStore.update { journal in
                recoveredNow = journal.recoverInterrupted(now: timestamp)
            }
            recoveredEntries = recoveredNow
        }
        await flushPendingReceipts()
        return recoveredNow
    }

    /// Accept a single-use transfer into the paired queue. Approval is a separate action.
    public func redeemHandoff(token: String, digest: String) async throws -> UUID {
        try await transport.redeemHandoff(token: token, digest: digest, now: now()).id
    }

    /// Fetch pending tickets from the authenticated local relay. Never prints.
    public func poll() async throws -> BridgePollSnapshot {
        let recovered = try await recoverAndFlushReceipts()
        let timestamp = now()
        let batch = try await transport.fetchJobs(now: timestamp)
        let journal = try journalStore.load()

        var nextPending: [UUID: BridgeTicket] = [:]
        var nextOrder: [UUID] = []
        var rejected = batch.rejected

        for ticket in batch.valid {
            // Never re-offer a job already claimed, declined, uncertain or settled.
            if journal.shouldHideFromPending(ticket.id) {
                continue
            }
            if let existing = observedImmutable[ticket.id], !existing.matchesImmutableFields(of: ticket) {
                rejected.append(BridgeRejectedTicket(
                    id: ticket.id.uuidString.lowercased(),
                    reason: .mutatedTicket(ticket.id)
                ))
                continue
            }
            observedImmutable[ticket.id] = ticket
            nextPending[ticket.id] = ticket
            nextOrder.append(ticket.id)
        }

        pendingByID = nextPending
        pendingOrder = nextOrder
        lastRejected = rejected

        let refreshedJournal = try journalStore.load()
        return BridgePollSnapshot(
            pending: pendingTickets,
            rejected: rejected,
            unsettledReceipts: refreshedJournal.pendingReceipts,
            uncertainClaims: refreshedJournal.uncertainClaims,
            recoveredOnLaunch: recovered,
            polledAt: timestamp
        )
    }

    /// Decline a pending ticket before claiming it. Never touches hardware.
    public func decline(ticketID: UUID) async throws -> (entry: BridgeJournalEntry, receiptDelivered: Bool) {
        guard let ticket = pendingByID[ticketID] else {
            throw BridgeServiceError.ticketNotPending
        }
        let timestamp = now()
        var entry = BridgeJournalEntry(
            ticket: ticket,
            phase: .receiptPending(status: .declined, completedCopies: 0),
            updatedAt: timestamp
        )
        try journalStore.update { journal in
            guard journal.canAttemptClaim(for: ticket.id) else {
                throw BridgeServiceError.alreadyHandled
            }
            journal[ticket.id] = entry
        }
        removePending(ticketID)

        let delivered = await deliverReceipt(id: ticket.id, status: .declined, completedCopies: 0)
        if delivered {
            entry.phase = .settled(status: .declined, completedCopies: 0)
            entry.updatedAt = now()
        }
        return (entry, delivered)
    }

    /// Explicit human approval gate: verify exact digest and expiry, run local
    /// printer preflight BEFORE claiming, atomically claim on the relay, execute
    /// the exact approved bitmap at most once, and post the receipt.
    public func approveAndPrint(
        ticketID: UUID,
        expectedDigest: String,
        simulated: Bool = false,
        preflight: () async throws -> Void,
        execute: (BridgeTicket) async throws -> BridgePrintExecutionResult
    ) async throws -> BridgeApprovalOutcome {
        _ = try await recoverAndFlushReceipts()

        guard let ticket = pendingByID[ticketID] else {
            throw BridgeServiceError.ticketNotPending
        }
        guard ticket.digest == expectedDigest else {
            throw BridgeServiceError.digestMismatch
        }
        let timestamp = now()
        guard !ticket.isExpired(at: timestamp) else {
            removePending(ticketID)
            throw BridgeServiceError.ticketExpired
        }

        // Check local journal before preflight so already-handled jobs fail fast.
        let initialJournal = try journalStore.load()
        guard initialJournal.canAttemptClaim(for: ticket.id) else {
            removePending(ticketID)
            throw BridgeServiceError.alreadyHandled
        }

        // Run printer readiness & tape preflight BEFORE claiming so we do not burn a claim on wrong tape.
        do {
            try await preflight()
        } catch {
            throw BridgeServiceError.preflightFailed(String(describing: error))
        }

        // Record durable `.claiming` marker before sending POST /claim.
        // If we crash before getting the HTTP 200 response, recovery converts this to
        // `.claimUncertain` and never prints.
        try journalStore.update { journal in
            guard journal.canAttemptClaim(for: ticket.id) else {
                throw BridgeServiceError.alreadyHandled
            }
            journal[ticket.id] = BridgeJournalEntry(ticket: ticket, phase: .claiming, updatedAt: now())
        }
        removePending(ticketID)

        let claimOutcome: BridgeClaimOutcome
        do {
            claimOutcome = try await transport.claimJob(id: ticket.id, digest: ticket.digest)
        } catch {
            let reason = "Claim response was lost or failed (\(error)). Physical print was not started."
            _ = try? journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .claimUncertain(reason: reason)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
            return .claimUncertain(ticketID: ticket.id, reason: reason)
        }

        switch claimOutcome {
        case .conflict:
            let reason = "This ticket was already claimed elsewhere (HTTP 409). Physical print was not started."
            _ = try? journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .claimRejected(reason: reason)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
            return .conflict(ticketID: ticket.id, reason: reason)

        case .unavailable(let code):
            let reason = "This ticket is no longer available to claim (HTTP \(code)). Physical print was not started."
            _ = try? journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .claimRejected(reason: reason)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
            return .conflict(ticketID: ticket.id, reason: reason)

        case .claimed:
            // Persist `.claimed` BEFORE sending any frame to the printer.
            // On a crash after this write, startup recovery posts `uncertain` and never replays.
            try journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .claimed(completedCopies: 0)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
        }

        // Execute the exact approved bitmap at most once.
        let execution: BridgePrintExecutionResult
        do {
            execution = try await execute(ticket)
        } catch {
            execution = .uncertain(completedCopies: 0, reason: String(describing: error))
        }

        switch execution {
        case .printed(let completedCopies):
            let status: BridgeReceiptStatus = simulated ? .simulated : .printed
            _ = try? journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .receiptPending(status: status, completedCopies: completedCopies)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
            let delivered = await deliverReceipt(id: ticket.id, status: status, completedCopies: completedCopies)
            return .printed(ticket: ticket, completedCopies: completedCopies, receiptDelivered: delivered)

        case .uncertain(let completedCopies, let reason):
            _ = try? journalStore.update { journal in
                if var entry = journal[ticket.id] {
                    entry.phase = .receiptPending(status: .uncertain, completedCopies: completedCopies)
                    entry.updatedAt = now()
                    journal[ticket.id] = entry
                }
            }
            let delivered = await deliverReceipt(id: ticket.id, status: .uncertain, completedCopies: completedCopies)
            return .uncertain(ticket: ticket, completedCopies: completedCopies, reason: reason, receiptDelivered: delivered)
        }
    }

    /// Retry every unsettled receipt idempotently without touching hardware.
    public func flushPendingReceipts() async {
        guard let journal = try? journalStore.load() else { return }
        for entry in journal.pendingReceipts {
            guard let pending = entry.pendingReceipt else { continue }
            _ = await deliverReceipt(id: entry.id, status: pending.status, completedCopies: pending.completedCopies)
        }
    }

    private func deliverReceipt(id: UUID, status: BridgeReceiptStatus, completedCopies: Int) async -> Bool {
        let request = BridgeReceiptRequest(status: status, completedCopies: completedCopies)
        do {
            try await transport.postReceipt(id: id, receipt: request)
            _ = try? journalStore.update { journal in
                if var entry = journal[id] {
                    entry.phase = .settled(status: status, completedCopies: completedCopies)
                    entry.updatedAt = now()
                    journal[id] = entry
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func removePending(_ id: UUID) {
        pendingByID.removeValue(forKey: id)
        pendingOrder.removeAll { $0 == id }
    }
}
