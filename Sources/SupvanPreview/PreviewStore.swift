// Tenant-isolated tickets and share links, in memory (ADR 0007).
//
// Every operation takes the tenant the server derived from the credential. A ticket or link that
// belongs to another tenant is indistinguishable from one that does not exist. State is never
// written to disk, so a restart drops pending tickets; the Mac treats a vanished ticket as
// "do not print".

import Foundation
import SupvanCore
import SupvanLabels

public enum PreviewCrypto {
    public static func sha256Hex(_ data: Data) -> String { SHA256.hex(Array(data)) }

    /// 32 random bytes as base64url, from the system generator.
    public static func randomToken() -> String {
        var g = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

public enum TicketState: Equatable, Sendable {
    case pending
    case claimed
    case printed, simulated, uncertain, declined
    case revoked
    /// Moved to another tenant by a handoff link.
    case handedOff
}

public enum ReceiptStatus: String, Sendable { case printed, simulated, uncertain, declined }

public struct Ticket: Sendable {
    public let id: UUID
    public let name: String
    public let lengthMM: Int
    public let copies: Int
    public let tape: TapeKind
    public let created: Date
    public let expiresAt: Date
    public internal(set) var dots: PackedBitmap
    /// Lowercase SHA-256 of the decoded packed bits.
    public let digest: String
    public internal(set) var proofPNG: Data
    public let warnings: [String]
    public let sensitive: Bool
    public let credentialID: String?
    public internal(set) var state: TicketState = .pending
    public internal(set) var receipt: (status: ReceiptStatus, completedCopies: Int)?
    public internal(set) var receiptRecordedAt: Date?
    /// When the ticket reached a final state; drives retention.
    public internal(set) var ended: Date?

    public var byteCost: Int { dots.bits.utf8.count + proofPNG.count }

    func isExpired(at now: Date) -> Bool { now >= expiresAt }

    /// Clear in-memory raster and proof PNG for sensitive tickets once they leave pending/claimed.
    mutating func scrubSensitivePayload() {
        guard sensitive else { return }
        dots = PackedBitmap(width: 0, height: 0, bits: "")
        proofPNG = Data()
    }
}

public enum ShareKind: String, Sendable { case proof, handoff }

public struct ShareLink: Sendable {
    public let id: UUID
    public let tenant: String
    public let jobID: UUID
    public let kind: ShareKind
    public let expiresAt: Date
    public internal(set) var used = false
    public internal(set) var revoked = false
}

public enum StoreError: Error, Equatable, CustomStringConvertible {
    case notFound, quota(String), conflict(String), gone(String), invalid(String)
    public var description: String {
        switch self {
        case .notFound: return "not found"
        case .quota(let m), .conflict(let m), .gone(let m), .invalid(let m): return m
        }
    }
}

public final class PreviewStore: @unchecked Sendable {
    private let limits: PreviewLimits
    public let quotaTracker = AgentQuotaTracker(directory: nil)
    private let lock = NSLock()
    private var tickets: [String: [UUID: Ticket]] = [:]
    private var links: [String: [UUID: ShareLink]] = [:]
    /// SHA-256 of the link token -> (tenant, link). The token itself is never kept.
    private var tokenIndex: [String: (tenant: String, link: UUID)] = [:]
    private var tokenHashByLink: [UUID: String] = [:]

    public init(limits: PreviewLimits) { self.limits = limits }

    // MARK: Tickets

    @discardableResult
    public func add(_ ticket: Ticket, tenant: String, now: Date) throws -> Ticket {
        lock.lock(); defer { lock.unlock() }
        purge(tenant: tenant, now: now)
        let mine = tickets[tenant] ?? [:]
        guard mine.count < limits.maxRetainedJobsPerTenant else { throw StoreError.quota("This account holds too many jobs; revoke some or wait for them to expire.") }
        let active = mine.values.filter { $0.state == .pending && !$0.isExpired(at: now) }.count
        guard active < limits.maxActiveJobsPerTenant else { throw StoreError.quota("This account has \(limits.maxActiveJobsPerTenant) pending jobs already.") }
        tickets[tenant, default: [:]][ticket.id] = ticket
        return ticket
    }

    public func ticket(_ id: UUID, tenant: String, now: Date) -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        purge(tenant: tenant, now: now)
        return tickets[tenant]?[id]
    }

    public func tickets(tenant: String, now: Date) -> [Ticket] {
        lock.lock(); defer { lock.unlock() }
        purge(tenant: tenant, now: now)
        return (tickets[tenant] ?? [:]).values.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }
    }

    /// Pending, unexpired tickets oldest first, within the poll limits.
    public func pending(tenant: String, now: Date) -> [Ticket] {
        var out: [Ticket] = [], bytes = 0
        for t in tickets(tenant: tenant, now: now) where t.state == .pending && !t.isExpired(at: now) {
            guard out.count < limits.maxBridgeListJobs, bytes + t.byteCost <= limits.maxBridgeResponseBytes else { break }
            out.append(t); bytes += t.byteCost
        }
        return out
    }

    public enum ClaimResult: Equatable, Sendable { case claimed, notFound, claimedAlready, gone, digestMismatch }

    /// Atomic: of any number of concurrent calls, at most one returns `.claimed`.
    public func claim(_ id: UUID, digest: String, tenant: String, now: Date) -> ClaimResult {
        lock.lock(); defer { lock.unlock() }
        guard var t = tickets[tenant]?[id] else { return .notFound }
        switch t.state {
        case .pending: break
        case .revoked, .handedOff: return .gone
        default: return .claimedAlready
        }
        if t.isExpired(at: now) { return .gone }
        guard constantTimeEqual(Array(digest.lowercased().utf8), Array(t.digest.utf8)) else { return .digestMismatch }
        t.state = .claimed
        tickets[tenant]?[id] = t
        return .claimed
    }

    public enum ReceiptResult: Equatable, Sendable { case recorded, notFound, notClaimed, conflict, gone, invalid(String) }

    /// Retries with the same status and count return `.recorded` again; a different outcome is `.conflict`.
    public func receipt(_ id: UUID, status: ReceiptStatus, completedCopies: Int?, tenant: String, now: Date) -> ReceiptResult {
        lock.lock(); defer { lock.unlock() }
        guard var t = tickets[tenant]?[id] else { return .notFound }
        let count: Int
        switch status {
        case .printed, .simulated: count = completedCopies ?? t.copies
        case .declined: count = completedCopies ?? 0
        case .uncertain: count = completedCopies ?? 0
        }
        switch status {
        case .simulated where count != t.copies: return .invalid("The simulation must complete every copy.")
        case .printed where !(1...t.copies).contains(count): return .invalid("printed needs completedCopies from 1 to \(t.copies)")
        case .declined where count != 0: return .invalid("declined means nothing printed: completedCopies must be 0")
        case .uncertain where !(0...t.copies).contains(count): return .invalid("completedCopies is 0 to \(t.copies)")
        default: break
        }
        if let r = t.receipt { return r.status == status && r.completedCopies == count ? .recorded : .conflict }
        switch t.state {
        case .pending:
            // Declining needs no claim; anything else would mean paper moved without one.
            guard status == .declined else { return .notClaimed }
        case .claimed: break
        case .revoked, .handedOff: return .gone
        default: return .conflict
        }
        t.receipt = (status, count)
        t.receiptRecordedAt = now
        switch status {
        case .printed: t.state = .printed
        case .simulated: t.state = .simulated
        case .uncertain: t.state = .uncertain
        case .declined: t.state = .declined
        }
        t.ended = now
        t.scrubSensitivePayload()
        tickets[tenant]?[id] = t
        return .recorded
    }

    /// Only a pending ticket can be revoked; once claimed it is the Mac's.
    public func revoke(_ id: UUID, tenant: String, now: Date) throws {
        lock.lock(); defer { lock.unlock() }
        guard var t = tickets[tenant]?[id] else { throw StoreError.notFound }
        switch t.state {
        case .pending:
            t.state = .revoked
            t.ended = now
            t.scrubSensitivePayload()
            tickets[tenant]?[id] = t
            for (lid, var l) in links[tenant] ?? [:] where l.jobID == id && !l.revoked { l.revoked = true; links[tenant]?[lid] = l }
        case .revoked, .handedOff: break
        default: throw StoreError.conflict("Job is already \(describe(t.state)); it can no longer be revoked.")
        }
    }

    // MARK: Share links

    public func createLink(jobID: UUID, kind: ShareKind, ttl: TimeInterval, tenant: String, now: Date) throws -> (link: ShareLink, token: String) {
        lock.lock(); defer { lock.unlock() }
        purge(tenant: tenant, now: now)
        guard let t = tickets[tenant]?[jobID] else { throw StoreError.notFound }
        guard t.state == .pending, !t.isExpired(at: now) else { throw StoreError.conflict("Only a pending, unexpired job can be shared.") }
        if t.sensitive && kind == .proof {
            throw StoreError.invalid("Sensitive tickets cannot create unauthenticated proof share links; review directly on the paired Mac.")
        }
        guard (links[tenant] ?? [:]).count < limits.maxLinksPerTenant else { throw StoreError.quota("This account has too many share links; revoke some.") }
        let ttl = min(max(ttl, 1), limits.maxShareLifetime)
        let token = PreviewCrypto.randomToken()
        // A link never outlives its ticket.
        let link = ShareLink(id: UUID(), tenant: tenant, jobID: jobID, kind: kind, expiresAt: min(now.addingTimeInterval(ttl), t.expiresAt))
        let hash = PreviewCrypto.sha256Hex(Data(token.utf8))
        links[tenant, default: [:]][link.id] = link
        tokenIndex[hash] = (tenant, link.id)
        tokenHashByLink[link.id] = hash
        return (link, token)
    }

    public func revokeLink(_ id: UUID, tenant: String) throws {
        lock.lock(); defer { lock.unlock() }
        guard var l = links[tenant]?[id] else { throw StoreError.notFound }
        l.revoked = true
        links[tenant]?[id] = l
    }

    /// Redeem a proof link: returns the ticket once, to anyone holding the token.
    public func consumeProof(token: String, now: Date) -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        guard let (tenant, lid, link) = lookup(token: token, kind: .proof, now: now),
              let t = tickets[tenant]?[link.jobID], t.state == .pending, !t.isExpired(at: now) else { return nil }
        var used = link; used.used = true
        links[tenant]?[lid] = used
        return t
    }

    /// Redeem a handoff link into `tenant`'s own queue. The original ticket leaves its owner, so one design
    /// can only ever be printed from one place. Returns nil for any bad, used, expired or revoked token.
    public func redeemHandoff(token: String, expectedDigest: String? = nil, into tenant: String, now: Date) throws -> Ticket? {
        lock.lock(); defer { lock.unlock() }
        purge(tenant: tenant, now: now)
        guard let (owner, lid, link) = lookup(token: token, kind: .handoff, now: now),
              var original = tickets[owner]?[link.jobID], expectedDigest == nil || expectedDigest == original.digest,
              original.state == .pending, !original.isExpired(at: now) else { return nil }
        let mine = tickets[tenant] ?? [:]
        guard mine.count < limits.maxRetainedJobsPerTenant,
              mine.values.filter({ $0.state == .pending && !$0.isExpired(at: now) }).count < limits.maxActiveJobsPerTenant else {
            throw StoreError.quota("This account has too many jobs to accept another.")
        }
        var used = link; used.used = true
        links[owner]?[lid] = used
        original.state = .handedOff
        original.ended = now
        tickets[owner]?[original.id] = original
        let copy = Ticket(id: UUID(), name: original.name, lengthMM: original.lengthMM, copies: original.copies, tape: original.tape,
                          created: now, expiresAt: original.expiresAt, dots: original.dots, digest: original.digest,
                          proofPNG: original.proofPNG, warnings: original.warnings,
                          sensitive: original.sensitive, credentialID: original.credentialID)
        original.scrubSensitivePayload()
        tickets[owner]?[original.id] = original
        tickets[tenant, default: [:]][copy.id] = copy
        return copy
    }

    public func linkCount(tenant: String) -> Int { lock.lock(); defer { lock.unlock() }; return links[tenant]?.count ?? 0 }

    // MARK: Internals (lock held)

    private func lookup(token: String, kind: ShareKind, now: Date) -> (String, UUID, ShareLink)? {
        guard token.utf8.count <= 128 else { return nil }
        let hash = PreviewCrypto.sha256Hex(Data(token.utf8))
        guard let (tenant, lid) = tokenIndex[hash], let link = links[tenant]?[lid],
              link.kind == kind, !link.used, !link.revoked, now < link.expiresAt else { return nil }
        return (tenant, lid, link)
    }

    private func purge(tenant: String, now: Date) {
        let cutoff = limits.terminalRetention
        var dropped = Set<UUID>()
        for (id, t) in tickets[tenant] ?? [:] {
            let finished = t.ended.map { now.timeIntervalSince($0) > cutoff } ?? false
            if finished || now.timeIntervalSince(t.expiresAt) > cutoff { dropped.insert(id) }
        }
        for id in dropped { tickets[tenant]?[id] = nil }
        for (lid, l) in links[tenant] ?? [:] where now.timeIntervalSince(l.expiresAt) > cutoff || dropped.contains(l.jobID) {
            links[tenant]?[lid] = nil
            if let h = tokenHashByLink.removeValue(forKey: lid) { tokenIndex[h] = nil }
        }
    }

    func describe(_ s: TicketState) -> String {
        switch s {
        case .pending: return "pending"
        case .claimed: return "claimed by the Mac"
        case .simulated: return "simulated"
        case .printed: return "printed"
        case .uncertain: return "marked uncertain"
        case .declined: return "declined"
        case .revoked: return "revoked"
        case .handedOff: return "handed off"
        }
    }
}
