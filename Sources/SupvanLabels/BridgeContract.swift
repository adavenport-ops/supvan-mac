// Local Mac bridge contract, ticket validation, loopback policy and durable
// at-most-once journal. Pure Foundation + SupvanCore so it builds and tests
// identically on macOS and Linux.

import Foundation
import SupvanCore

/// Pure-Foundation SHA-256 (lowercase hex) so ticket digests verify identically
/// on macOS and Linux without platform-specific crypto frameworks.
public enum BridgeDigest {
    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
    ]

    public static func sha256Hex(_ data: Data) -> String {
        sha256Hex([UInt8](data))
    }

    public static func sha256Hex(_ message: [UInt8]) -> String {
        var h: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        var m = message
        let bitLen = UInt64(message.count) * 8
        m.append(0x80)
        while m.count % 64 != 56 { m.append(0) }
        for i in (0..<8).reversed() { m.append(UInt8(truncatingIfNeeded: bitLen >> (UInt64(i) * 8))) }
        @inline(__always) func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
        var w = [UInt32](repeating: 0, count: 64)
        for chunk in stride(from: 0, to: m.count, by: 64) {
            for i in 0..<16 {
                let j = chunk + i * 4
                w[i] = UInt32(m[j]) << 24 | UInt32(m[j + 1]) << 16 | UInt32(m[j + 2]) << 8 | UInt32(m[j + 3])
            }
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
            for i in 0..<64 {
                let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
                let ch = (e & f) ^ (~e & g)
                let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
                let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let t2 = s0 &+ maj
                hh = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
            }
            h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e; h[5] &+= f; h[6] &+= g; h[7] &+= hh
        }
        return h.map { String(format: "%08x", $0) }.joined()
    }

    public static func isValidLowercaseSHA256(_ value: String) -> Bool {
        guard value.utf8.count == 64 else { return false }
        return value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

/// Bounds shared with the local preview relay contract.
public enum BridgeLimits {
    public static let maxResponseBytes = 2 * 1024 * 1024
    public static let maxPollJobs = 50
    public static let minLengthMM = 5
    public static let maxLengthMM = Template.maximumLengthMM
    public static let requiredHeightDots = headDots
    public static let minCopies = 1
    public static let maxCopies = 200
    public static let maxNameLength = 200
    public static let maxCredentialLength = 512
}

/// Opaque bearer credential wrapper that never prints its raw secret into logs or descriptions.
public struct BridgeCredential: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let rawValue: String

    public init(validating raw: String) throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BridgeEndpointError.emptyCredential }
        guard trimmed.utf8.count <= BridgeLimits.maxCredentialLength else { throw BridgeEndpointError.invalidCredential }
        // HTTP bearer token characters only (no whitespace or control characters that could inject headers).
        let validBytes = trimmed.utf8.allSatisfy { $0 >= 0x21 && $0 <= 0x7E }
        guard validBytes else { throw BridgeEndpointError.invalidCredential }
        self.rawValue = trimmed
    }

    public var description: String { "<redacted>" }
    public var debugDescription: String { "BridgeCredential(<redacted>)" }
}

public enum BridgeEndpointError: Error, Equatable, CustomStringConvertible {
    case invalidURL
    case unsupportedScheme(String)
    case credentialsInURL
    case queryOrFragmentNotAllowed
    case nonLoopbackHost(String)
    case emptyCredential
    case invalidCredential

    public var description: String {
        switch self {
        case .invalidURL:
            return "Enter a valid loopback URL, such as http://127.0.0.1:8765."
        case .unsupportedScheme(let scheme):
            return "Bridge URL scheme “\(scheme)” is not allowed. Use http or https on loopback."
        case .credentialsInURL:
            return "Bridge URL must not embed credentials. Enter the bearer credential separately."
        case .queryOrFragmentNotAllowed:
            return "Bridge URL must not include a query string or fragment."
        case .nonLoopbackHost(let host):
            return "Bridge host “\(host)” is not allowed. Only local loopback (127.0.0.1 or ::1) is permitted."
        case .emptyCredential:
            return "Enter a scoped bridge credential before pairing."
        case .invalidCredential:
            return "Bridge credential contains invalid characters or exceeds the maximum length."
        }
    }
}

/// Validated loopback base URL for the local preview relay (`127.0.0.1` or `::1` only).
public struct BridgeEndpoint: Equatable, Sendable, CustomStringConvertible {
    public let baseURL: URL

    public init(urlString: String) throws {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              let rawHost = components.host, !rawHost.isEmpty else {
            throw BridgeEndpointError.invalidURL
        }
        guard scheme == "http" || scheme == "https" else {
            throw BridgeEndpointError.unsupportedScheme(scheme)
        }
        guard components.user == nil, components.password == nil else {
            throw BridgeEndpointError.credentialsInURL
        }
        guard components.query == nil, components.fragment == nil else {
            throw BridgeEndpointError.queryOrFragmentNotAllowed
        }
        let normalizedHost = Self.normalizeHost(rawHost)
        guard normalizedHost == "127.0.0.1" || normalizedHost == "::1" else {
            throw BridgeEndpointError.nonLoopbackHost(rawHost)
        }
        var clean = components
        clean.scheme = scheme
        while clean.path.hasSuffix("/") && !clean.path.isEmpty {
            clean.path.removeLast()
        }
        guard let url = clean.url else { throw BridgeEndpointError.invalidURL }
        self.baseURL = url
    }

    public init(url: URL) throws {
        try self.init(urlString: url.absoluteString)
    }

    static func normalizeHost(_ host: String) -> String {
        var h = host.lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") {
            h.removeFirst()
            h.removeLast()
        }
        return h
    }

    public var handoffURL: URL { endpointURL(appending: "/bridge/v1/handoff") }

    public var jobsURL: URL {
        endpointURL(appending: "/bridge/v1/jobs")
    }

    public func claimURL(for id: UUID) -> URL {
        endpointURL(appending: "/bridge/v1/jobs/\(id.uuidString.lowercased())/claim")
    }

    public func receiptURL(for id: UUID) -> URL {
        endpointURL(appending: "/bridge/v1/jobs/\(id.uuidString.lowercased())/receipt")
    }

    private func endpointURL(appending suffix: String) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        components.path += suffix
        return components.url!
    }

    public var description: String { baseURL.absoluteString }
}

// MARK: - Wire JSON Contract

public struct BridgeJobWire: Codable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var lengthMM: Int
    public var copies: Int
    public var tape: String
    public var expiresAt: String
    public var dots: PackedBitmap
    public var digest: String
    /// Opt-in private label flag. Omitted / nil for ordinary jobs so existing wire payloads stay compatible.
    public var sensitive: Bool?

    public init(id: String, name: String, lengthMM: Int, copies: Int, tape: String,
                expiresAt: String, dots: PackedBitmap, digest: String, sensitive: Bool? = nil) {
        self.id = id
        self.name = name
        self.lengthMM = lengthMM
        self.copies = copies
        self.tape = tape
        self.expiresAt = expiresAt
        self.dots = dots
        self.digest = digest
        self.sensitive = sensitive
    }
}

public struct BridgeJobsResponseWire: Codable, Equatable, Sendable {
    public var jobs: [BridgeJobWire]
    public init(jobs: [BridgeJobWire]) { self.jobs = jobs }
}

public struct BridgeClaimRequest: Codable, Equatable, Sendable {
    public var digest: String
    public init(digest: String) { self.digest = digest }
}

public enum BridgeReceiptStatus: String, Codable, Equatable, Sendable {
    case printed
    case simulated
    case uncertain
    case declined
}

public struct BridgeReceiptRequest: Codable, Equatable, Sendable {
    public var status: BridgeReceiptStatus
    public var completedCopies: Int

    public init(status: BridgeReceiptStatus, completedCopies: Int) {
        self.status = status
        self.completedCopies = max(0, completedCopies)
    }
}

// MARK: - Validated Ticket Model

public struct BridgeTicket: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let lengthMM: Int
    public let copies: Int
    public let tape: TapeKind
    public let expiresAt: Date
    public let dots: PackedBitmap
    public let bitmap: Bitmap
    public let digest: String
    public let sensitive: Bool

    public init(id: UUID, name: String, lengthMM: Int, copies: Int, tape: TapeKind,
                expiresAt: Date, dots: PackedBitmap, bitmap: Bitmap, digest: String,
                sensitive: Bool = false) {
        self.id = id
        self.name = sensitive ? SensitiveLabel.redactedDisplayName : name
        self.lengthMM = lengthMM
        self.copies = copies
        self.tape = tape
        self.expiresAt = expiresAt
        self.dots = dots
        self.bitmap = bitmap
        self.digest = digest
        self.sensitive = sensitive
    }

    public func isExpired(at now: Date) -> Bool {
        expiresAt <= now
    }

    /// True if all immutable contract fields match another representation of the same job ID.
    public func matchesImmutableFields(of other: BridgeTicket) -> Bool {
        id == other.id
            && lengthMM == other.lengthMM
            && copies == other.copies
            && tape == other.tape
            && expiresAt == other.expiresAt
            && dots == other.dots
            && digest == other.digest
            && sensitive == other.sensitive
    }

    /// Encode a valid wire payload (used by local relay fixtures and tests).
    public func wireRepresentation() -> BridgeJobWire {
        BridgeJobWire(
            id: id.uuidString.lowercased(),
            name: sensitive ? SensitiveLabel.redactedDisplayName : name,
            lengthMM: lengthMM,
            copies: copies,
            tape: tape.rawValue,
            expiresAt: BridgeISO8601.format(expiresAt),
            dots: dots,
            digest: digest,
            sensitive: sensitive ? true : nil
        )
    }

    /// Construct a valid ticket from an approved 1-bit bitmap of exact head height and 8*lengthMM width.
    public static func make(id: UUID = UUID(), name: String, lengthMM: Int, copies: Int = 1,
                            tape: TapeKind = .continuous, expiresAt: Date, bitmap: Bitmap,
                            sensitive: Bool = false) throws -> BridgeTicket {
        let packed = PackedBitmap(bitmap)
        guard let packedBytes = packed.decodedPackedBytes else {
            throw BridgeValidationError.malformedBitmap
        }
        let digest = BridgeDigest.sha256Hex(packedBytes)
        let wire = BridgeJobWire(
            id: id.uuidString.lowercased(),
            name: sensitive ? SensitiveLabel.redactedDisplayName : name,
            lengthMM: lengthMM,
            copies: copies,
            tape: tape.rawValue,
            expiresAt: BridgeISO8601.format(expiresAt),
            dots: packed,
            digest: digest,
            sensitive: sensitive ? true : nil
        )
        return try BridgeTicketValidator.validate(wire, now: expiresAt.addingTimeInterval(-1))
    }
}

public enum BridgeValidationError: Error, Equatable, CustomStringConvertible {
    case responseTooLarge(bytes: Int, limit: Int)
    case malformedJSON
    case tooManyJobs(count: Int, limit: Int)
    case duplicateJobID(UUID)
    case invalidID(String)
    case invalidName
    case invalidLengthMM(Int)
    case invalidCopies(Int)
    case invalidTape(String)
    case invalidExpiry(String)
    case expired(Date)
    case invalidDimensions(width: Int, height: Int, expectedWidth: Int, expectedHeight: Int)
    case malformedBitmap
    case invalidDigestFormat
    case digestMismatch
    case mutatedTicket(UUID)

    public var description: String {
        switch self {
        case .responseTooLarge(let bytes, let limit):
            return "Bridge response size (\(bytes) bytes) exceeds limit (\(limit) bytes)."
        case .malformedJSON:
            return "Bridge response is not valid JSON matching the job schema."
        case .tooManyJobs(let count, let limit):
            return "Bridge returned \(count) jobs, exceeding the maximum of \(limit)."
        case .duplicateJobID(let id):
            return "Bridge returned duplicate ticket ID \(id.uuidString.lowercased())."
        case .invalidID:
            return "Ticket has an invalid UUID."
        case .invalidName:
            return "Ticket name is empty, too long, or contains control characters."
        case .invalidLengthMM(let mm):
            return "Ticket length \(mm) mm is outside \(BridgeLimits.minLengthMM)...\(BridgeLimits.maxLengthMM) mm."
        case .invalidCopies(let c):
            return "Ticket copy count \(c) is outside \(BridgeLimits.minCopies)...\(BridgeLimits.maxCopies)."
        case .invalidTape(let raw):
            return "Ticket tape “\(raw)” is unsupported (expected continuous or dieCut)."
        case .invalidExpiry:
            return "Ticket expiry is not a valid ISO-8601 timestamp."
        case .expired:
            return "Ticket has expired."
        case .invalidDimensions(let w, let h, let ew, let eh):
            return "Ticket bitmap dimensions \(w)×\(h) do not match expected \(ew)×\(eh) dots."
        case .malformedBitmap:
            return "Ticket packed bitmap is malformed or truncated."
        case .invalidDigestFormat:
            return "Ticket digest must be 64 lowercase hexadecimal characters."
        case .digestMismatch:
            return "Ticket bitmap digest does not match decoded packed bits."
        case .mutatedTicket(let id):
            return "Ticket \(id.uuidString.lowercased()) changed immutable fields after initial fetch."
        }
    }
}

public struct BridgeRejectedTicket: Equatable, Sendable, Identifiable {
    public let id: String
    public let reason: BridgeValidationError

    public init(id: String, reason: BridgeValidationError) {
        self.id = id
        self.reason = reason
    }
}

public struct BridgePollBatch: Equatable, Sendable {
    public let valid: [BridgeTicket]
    public let rejected: [BridgeRejectedTicket]

    public init(valid: [BridgeTicket], rejected: [BridgeRejectedTicket]) {
        self.valid = valid
        self.rejected = rejected
    }
}

public enum BridgeISO8601 {
    public static func parse(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let withFractional = ISO8601DateFormatter()
        withFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFractional.date(from: trimmed) { return d }
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]
        return standard.date(from: trimmed)
    }

    public static func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

public enum BridgeTicketValidator {
    public static func validate(_ wire: BridgeJobWire, now: Date) throws -> BridgeTicket {
        guard let uuid = UUID(uuidString: wire.id) else {
            throw BridgeValidationError.invalidID(wire.id)
        }
        let trimmedName = wire.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasControl = trimmedName.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
        guard !trimmedName.isEmpty, trimmedName.count <= BridgeLimits.maxNameLength, !hasControl else {
            throw BridgeValidationError.invalidName
        }
        guard (BridgeLimits.minLengthMM...BridgeLimits.maxLengthMM).contains(wire.lengthMM) else {
            throw BridgeValidationError.invalidLengthMM(wire.lengthMM)
        }
        guard (BridgeLimits.minCopies...BridgeLimits.maxCopies).contains(wire.copies) else {
            throw BridgeValidationError.invalidCopies(wire.copies)
        }
        guard let tape = TapeKind(rawValue: wire.tape) else {
            throw BridgeValidationError.invalidTape(wire.tape)
        }
        guard let expiresAt = BridgeISO8601.parse(wire.expiresAt) else {
            throw BridgeValidationError.invalidExpiry(wire.expiresAt)
        }
        guard expiresAt > now else {
            throw BridgeValidationError.expired(expiresAt)
        }
        let expectedWidth = wire.lengthMM * dotsPerMM
        let expectedHeight = BridgeLimits.requiredHeightDots
        guard wire.dots.width == expectedWidth, wire.dots.height == expectedHeight else {
            throw BridgeValidationError.invalidDimensions(
                width: wire.dots.width, height: wire.dots.height,
                expectedWidth: expectedWidth, expectedHeight: expectedHeight
            )
        }
        guard let packedBytes = wire.dots.decodedPackedBytes,
              let bitmap = wire.dots.bitmap,
              bitmap.width == expectedWidth,
              bitmap.height == expectedHeight else {
            throw BridgeValidationError.malformedBitmap
        }
        guard BridgeDigest.isValidLowercaseSHA256(wire.digest) else {
            throw BridgeValidationError.invalidDigestFormat
        }
        let computed = BridgeDigest.sha256Hex(packedBytes)
        guard computed == wire.digest else {
            throw BridgeValidationError.digestMismatch
        }
        let isSensitive = wire.sensitive ?? false
        return BridgeTicket(
            id: uuid,
            name: isSensitive ? SensitiveLabel.redactedDisplayName : trimmedName,
            lengthMM: wire.lengthMM,
            copies: wire.copies,
            tape: tape,
            expiresAt: expiresAt,
            dots: wire.dots,
            bitmap: bitmap,
            digest: wire.digest,
            sensitive: isSensitive
        )
    }

    public static func decodePollResponse(_ data: Data, now: Date) throws -> BridgePollBatch {
        guard data.count <= BridgeLimits.maxResponseBytes else {
            throw BridgeValidationError.responseTooLarge(bytes: data.count, limit: BridgeLimits.maxResponseBytes)
        }
        let decoded: BridgeJobsResponseWire
        do {
            decoded = try JSONDecoder().decode(BridgeJobsResponseWire.self, from: data)
        } catch {
            throw BridgeValidationError.malformedJSON
        }
        guard decoded.jobs.count <= BridgeLimits.maxPollJobs else {
            throw BridgeValidationError.tooManyJobs(count: decoded.jobs.count, limit: BridgeLimits.maxPollJobs)
        }
        var seen = Set<UUID>()
        var valid: [BridgeTicket] = []
        var rejected: [BridgeRejectedTicket] = []
        for (index, wire) in decoded.jobs.enumerated() {
            do {
                let ticket = try validate(wire, now: now)
                if !seen.insert(ticket.id).inserted {
                    rejected.append(BridgeRejectedTicket(id: ticket.id.uuidString.lowercased(), reason: .duplicateJobID(ticket.id)))
                } else {
                    valid.append(ticket)
                }
            } catch let error as BridgeValidationError {
                let identifier = wire.id.isEmpty ? "item-\(index)" : wire.id
                rejected.append(BridgeRejectedTicket(id: identifier, reason: error))
            }
        }
        return BridgePollBatch(valid: valid, rejected: rejected)
    }
}

// MARK: - Durable At-Most-Once Bridge Journal

public struct BridgeJournalEntry: Codable, Equatable, Sendable, Identifiable {
    public enum Phase: Codable, Equatable, Sendable {
        case claiming
        case claimed(completedCopies: Int)
        case claimRejected(reason: String)
        case claimUncertain(reason: String)
        case receiptPending(status: BridgeReceiptStatus, completedCopies: Int)
        case settled(status: BridgeReceiptStatus, completedCopies: Int)
    }

    public let id: UUID
    public let digest: String
    public let name: String
    public let copies: Int
    public let lengthMM: Int
    public let tape: TapeKind
    public let expiresAt: Date
    public var sensitive: Bool?
    public var phase: Phase
    public var updatedAt: Date

    public init(ticket: BridgeTicket, phase: Phase, updatedAt: Date) {
        self.id = ticket.id
        self.digest = ticket.digest
        self.name = ticket.sensitive ? SensitiveLabel.redactedDisplayName : ticket.name
        self.copies = ticket.copies
        self.lengthMM = ticket.lengthMM
        self.tape = ticket.tape
        self.expiresAt = ticket.expiresAt
        self.sensitive = ticket.sensitive ? true : nil
        self.phase = phase
        self.updatedAt = updatedAt
    }

    public var isSettled: Bool {
        if case .settled = phase { return true }
        return false
    }

    public var pendingReceipt: (status: BridgeReceiptStatus, completedCopies: Int)? {
        if case .receiptPending(let status, let copies) = phase { return (status, copies) }
        return nil
    }
}

public struct BridgeJournal: Codable, Equatable, Sendable {
    public static let settledHistoryLimit = 200
    public var entries: [String: BridgeJournalEntry] = [:]

    public init() {}

    public subscript(_ id: UUID) -> BridgeJournalEntry? {
        get { entries[id.uuidString.lowercased()] }
        set { entries[id.uuidString.lowercased()] = newValue }
    }

    /// Strict at-most-once guard: once any claim/decline/settlement entry exists for a job ID,
    /// the bridge will never send a second claim or replay hardware output for it.
    public func canAttemptClaim(for id: UUID) -> Bool {
        self[id] == nil
    }

    public func shouldHideFromPending(_ id: UUID) -> Bool {
        self[id] != nil
    }

    public var pendingReceipts: [BridgeJournalEntry] {
        entries.values.filter { $0.pendingReceipt != nil }.sorted { $0.updatedAt < $1.updatedAt }
    }

    public var uncertainClaims: [BridgeJournalEntry] {
        entries.values.filter {
            if case .claimUncertain = $0.phase { return true }
            return false
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    /// On launch after a crash, never replay hardware jobs.
    /// - `.claiming` becomes `.claimUncertain` (claim outcome unknown -> do not print).
    /// - `.claimed(n)` becomes `.receiptPending(.uncertain, n)` (print may have happened -> report uncertain, never replay).
    @discardableResult
    public mutating func recoverInterrupted(now: Date) -> [BridgeJournalEntry] {
        var recovered: [BridgeJournalEntry] = []
        for (key, var entry) in entries {
            switch entry.phase {
            case .claiming:
                entry.phase = .claimUncertain(reason: "App closed before claim confirmation arrived. Physical print was not started.")
                entry.updatedAt = now
                entries[key] = entry
                recovered.append(entry)
            case .claimed(let completed):
                entry.phase = .receiptPending(status: .uncertain, completedCopies: completed)
                entry.updatedAt = now
                entries[key] = entry
                recovered.append(entry)
            default:
                break
            }
        }
        return recovered
    }

    public mutating func pruneSettled() {
        let settled = entries.values.filter(\.isSettled).sorted { $0.updatedAt > $1.updatedAt }
        guard settled.count > Self.settledHistoryLimit else { return }
        for old in settled.dropFirst(Self.settledHistoryLimit) {
            entries.removeValue(forKey: old.id.uuidString.lowercased())
        }
    }
}

/// Atomic file-backed store for the bridge's at-most-once journal. Never stores credentials.
public struct BridgeJournalStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("bridge-journal.json") }
    private var lockFile: URL { directory.appendingPathComponent("bridge-journal.lock") }

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: BridgeJournalStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return BridgeJournalStore(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    public func load() throws -> BridgeJournal {
        do {
            let data = try Data(contentsOf: file)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(BridgeJournal.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return BridgeJournal()
        }
    }

    @discardableResult
    public func update(_ change: (inout BridgeJournal) throws -> Void) throws -> BridgeJournal {
        try withStorageLock(lockFile) {
            var journal = try load()
            try change(&journal)
            journal.pruneSettled()
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(journal).write(to: file, options: .atomic)
            return journal
        }
    }
}
