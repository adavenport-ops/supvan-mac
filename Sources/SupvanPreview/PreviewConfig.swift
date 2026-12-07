// Configuration, credentials and limits for the local preview service (ADR 0007).
//
// The service binds to a loopback literal only. Credentials arrive as SHA-256 hashes, so a config
// file never holds a usable token. Tenant and scopes come from the credential on the server;
// a client cannot name another owner's queue.

import Foundation
import SupvanLabels

public enum PreviewScope: String, Codable, CaseIterable, Sendable {
    /// MCP tools: render, stage, share. Never claims or prints.
    case preview = "supvan:preview"
    /// Bridge API: list pending jobs, claim, receipt, redeem a handoff. Held by the Mac.
    case bridge = "supvan:bridge"
}

/// An authenticated caller.
public struct Principal: Equatable, Sendable {
    public let credentialID: String
    public let tenant: String
    public let scopes: Set<PreviewScope>
    /// Optional per-client quantity and tape limits derived from the credential.
    public let limits: AgentLimits?
    public init(credentialID: String, tenant: String, scopes: Set<PreviewScope>, limits: AgentLimits? = nil) {
        self.credentialID = credentialID; self.tenant = tenant; self.scopes = scopes; self.limits = limits
    }
}

/// How a bearer token becomes a `Principal`. The built-in verifier compares against configured hashes.
/// A production OAuth deployment supplies its own (JWT or introspection) and must check the audience
/// against `PreviewConfig.resource` (docs/PREVIEW-SERVICE.md, "Gaps").
public protocol TokenVerifier: Sendable {
    func verify(token: String, now: Date) -> Principal?
}

public struct CredentialRecord: Codable, Equatable, Sendable {
    public var id: String
    public var tenant: String
    /// Lowercase hex SHA-256 of the token.
    public var sha256: String
    public var scopes: [PreviewScope]
    /// Optional scoped per-job and per-client quantity/tape limits for this credential.
    public var limits: AgentLimits?
    public init(id: String, tenant: String, sha256: String, scopes: [PreviewScope], limits: AgentLimits? = nil) {
        self.id = id; self.tenant = tenant; self.sha256 = sha256; self.scopes = scopes; self.limits = limits
    }
}

public struct StaticTokenVerifier: TokenVerifier {
    public let credentials: [CredentialRecord]
    public init(credentials: [CredentialRecord]) { self.credentials = credentials }

    public func verify(token: String, now: Date) -> Principal? {
        guard !token.isEmpty, token.utf8.count <= 512 else { return nil }
        let digest = Array(SHA256.hex(Array(token.utf8)).utf8)
        var match: CredentialRecord?
        // Visit every record so timing does not reveal which one matched.
        for c in credentials where constantTimeEqual(digest, Array(c.sha256.lowercased().utf8)) { match = c }
        return match.map { Principal(credentialID: $0.id, tenant: $0.tenant, scopes: Set($0.scopes), limits: $0.limits) }
    }
}

func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var diff: UInt8 = 0
    for i in a.indices { diff |= a[i] ^ b[i] }
    return diff == 0
}

public struct PreviewLimits: Equatable, Sendable {
    public var maxHeaderBytes = 16 * 1024
    public var maxBodyBytes = 256 * 1024
    public var maxConnections = 16
    public var ioTimeout: TimeInterval = 10
    public var requestDeadline: TimeInterval = 15
    public var maxConcurrentRenders = 2

    public var maxActiveJobsPerTenant = 50
    public var maxRetainedJobsPerTenant = 200
    public var maxLinksPerTenant = 100
    public var defaultTicketLifetime: TimeInterval = 4 * 3600
    public var maxTicketLifetime: TimeInterval = 24 * 3600
    public var defaultShareLifetime: TimeInterval = 15 * 60
    public var maxShareLifetime: TimeInterval = 24 * 3600
    /// How long finished jobs stay readable before they are dropped.
    public var terminalRetention: TimeInterval = 3600

    public var maxElements = 64
    public var maxTemplateTextBytes = 8 * 1024
    public var maxFieldValueBytes = 1024
    public var maxFields = 64
    public var maxRecords = 24
    public var maxBridgeListJobs = 20
    public var maxBridgeResponseBytes = 1_048_576
    /// Optional fallback per-job and per-client quantity/tape limits when a credential defines none.
    public var defaultAgentLimits: AgentLimits?
    public init() {}
}

public enum PreviewConfigError: Error, Equatable, CustomStringConvertible {
    case notLoopback(String)
    case invalid(String)
    public var description: String {
        switch self {
        case .notLoopback(let h): return "host \(h) is not a loopback address; use 127.0.0.1 or ::1"
        case .invalid(let m): return m
        }
    }
}

public struct PreviewConfig: Sendable {
    public var host: String
    /// 0 picks a free port.
    public var port: UInt16
    public var verifier: TokenVerifier
    /// Canonical URI of the MCP endpoint, for RFC 9728 metadata and audience checks. Nil with static tokens.
    public var resource: String?
    public var authorizationServers: [String]
    public var limits: PreviewLimits
    /// Receives one redacted line per request: method, route class, status and credential id. Never tokens or share links.
    public var log: (@Sendable (String) -> Void)?
    public var now: @Sendable () -> Date

    public static let loopbackHosts: Set<String> = ["127.0.0.1", "::1"]

    public init(host: String = "127.0.0.1", port: UInt16 = 0, verifier: TokenVerifier,
                resource: String? = nil, authorizationServers: [String] = [],
                limits: PreviewLimits = PreviewLimits(), log: (@Sendable (String) -> Void)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.host = host; self.port = port; self.verifier = verifier; self.resource = resource
        self.authorizationServers = authorizationServers; self.limits = limits; self.log = log; self.now = now
    }

    public func validate() throws {
        guard Self.loopbackHosts.contains(host) else { throw PreviewConfigError.notLoopback(host) }
        if resource != nil, authorizationServers.isEmpty {
            throw PreviewConfigError.invalid("resource metadata needs at least one authorization server (RFC 9728)")
        }
        if let agentLimits = limits.defaultAgentLimits {
            do { try agentLimits.validate() }
            catch { throw PreviewConfigError.invalid("\(error)") }
        }
    }
}

/// The on-disk JSON form. Hashes only; see `supvan-preview hash-token`.
public struct PreviewConfigFile: Codable, Equatable, Sendable {
    public var host: String?
    public var port: UInt16?
    public var credentials: [CredentialRecord]
    public var defaultAgentLimits: AgentLimits?

    public init(host: String? = nil, port: UInt16? = nil, credentials: [CredentialRecord], defaultAgentLimits: AgentLimits? = nil) {
        self.host = host; self.port = port; self.credentials = credentials; self.defaultAgentLimits = defaultAgentLimits
    }

    public static func load(_ data: Data) throws -> PreviewConfigFile {
        let file: PreviewConfigFile
        do { file = try JSONDecoder().decode(PreviewConfigFile.self, from: data) }
        catch { throw PreviewConfigError.invalid("config is not valid: \(error)") }
        guard !file.credentials.isEmpty else { throw PreviewConfigError.invalid("config has no credentials") }
        if let defaults = file.defaultAgentLimits {
            do { try defaults.validate() }
            catch { throw PreviewConfigError.invalid("defaultAgentLimits: \(error)") }
        }
        var seen = Set<String>()
        for c in file.credentials {
            guard seen.insert(c.id).inserted else { throw PreviewConfigError.invalid("duplicate credential id \(c.id)") }
            guard Self.valid(identifier: c.tenant), Self.valid(identifier: c.id) else {
                throw PreviewConfigError.invalid("tenant and credential ids are 1 to 64 of letters, digits, - and _")
            }
            guard c.sha256.count == 64, c.sha256.allSatisfy({ $0.isHexDigit }) else {
                throw PreviewConfigError.invalid("credential \(c.id): sha256 must be 64 hex characters (a hash, not the token)")
            }
            guard !c.scopes.isEmpty else { throw PreviewConfigError.invalid("credential \(c.id) has no scopes") }
            if let limits = c.limits {
                do { try limits.validate() }
                catch { throw PreviewConfigError.invalid("credential \(c.id) limits: \(error)") }
            }
        }
        return file
    }

    static func valid(identifier s: String) -> Bool {
        (1...64).contains(s.utf8.count) && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    public func config(log: (@Sendable (String) -> Void)? = nil) throws -> PreviewConfig {
        var limits = PreviewLimits()
        limits.defaultAgentLimits = defaultAgentLimits
        let c = PreviewConfig(host: host ?? "127.0.0.1", port: port ?? 0, verifier: StaticTokenVerifier(credentials: credentials), limits: limits, log: log)
        try c.validate()
        return c
    }
}
