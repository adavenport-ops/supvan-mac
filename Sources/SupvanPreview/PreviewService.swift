// The HTTP surface, independent of sockets so tests can drive it in process:
//
//   POST   /mcp                         Streamable HTTP MCP endpoint (JSON responses), scope supvan:preview
//   GET    /bridge/v1/jobs              pending tickets for the credential's tenant, scope supvan:bridge
//   POST   /bridge/v1/jobs/{id}/claim   {"digest"}; atomic; 200 once, 409 after
//   POST   /bridge/v1/jobs/{id}/receipt {"status","completedCopies"}; idempotent
//   POST   /bridge/v1/handoff           {"token"}; redeem a handoff link into the caller's tenant
//   GET    /s/{token}                   one-time proof card, no sign-in
//   GET    /.well-known/oauth-protected-resource[/mcp]   RFC 9728 metadata, when configured
//   GET    /healthz
//
// Never redirects, never serves a file, never fetches a URL.

import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP

public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: String?
    /// Lowercased names.
    public var headers: [String: String]
    public var body: Data
    public init(method: String, path: String, query: String? = nil, headers: [String: String] = [:], body: Data = Data()) {
        self.method = method; self.path = path; self.query = query
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) }); self.body = body
    }
}

public struct HTTPResponse: Sendable, Error {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status; self.headers = headers; self.body = body
    }
    static func json(_ status: Int, _ j: JSON, headers: [String: String] = [:]) -> HTTPResponse {
        HTTPResponse(status: status, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a }, body: j.serialized())
    }
    static func error(_ status: Int, _ code: String, _ message: String, headers: [String: String] = [:]) -> HTTPResponse {
        json(status, ["error": .string(code), "message": .string(message)], headers: headers)
    }
}

public final class PreviewService: @unchecked Sendable {
    public let config: PreviewConfig
    let store: PreviewStore
    let rendering: LabelRendering
    /// `http://127.0.0.1:PORT`; set when the listener is bound.
    public var baseURL: String { lock.lock(); defer { lock.unlock() }; return _baseURL }
    private var _baseURL: String
    private let lock = NSLock()

    public init(config: PreviewConfig) throws {
        try config.validate()
        self.config = config
        store = PreviewStore(limits: config.limits)
        rendering = LabelRendering(limits: config.limits, gate: RenderGate(limit: config.limits.maxConcurrentRenders))
        _baseURL = Self.base(host: config.host, port: config.port)
    }

    /// For tests of the listener's own loopback check only.
    init(unvalidated config: PreviewConfig) {
        self.config = config
        store = PreviewStore(limits: config.limits)
        rendering = LabelRendering(limits: config.limits, gate: RenderGate(limit: config.limits.maxConcurrentRenders))
        _baseURL = Self.base(host: config.host, port: config.port)
    }

    static func base(host: String, port: UInt16) -> String { host.contains(":") ? "http://[\(host)]:\(port)" : "http://\(host):\(port)" }

    public func bound(port: UInt16) { lock.lock(); _baseURL = Self.base(host: config.host, port: port); lock.unlock() }

    private var metadataURL: String { "\(baseURL)/.well-known/oauth-protected-resource" }

    // MARK: Entry point

    public func handle(_ req: HTTPRequest) async -> HTTPResponse {
        var principal: Principal?
        var res = await route(req, principal: &principal)
        res.headers["Cache-Control"] = "no-store"
        res.headers["X-Content-Type-Options"] = "nosniff"
        res.headers["Referrer-Policy"] = "no-referrer"
        // Redact capability tokens: only the route class and credential id are logged.
        config.log?("\(req.method) \(Self.loggable(req.path)) -> \(res.status) cred=\(principal?.credentialID ?? "-")")
        return res
    }

    /// Share tokens and job ids never reach the log.
    static func loggable(_ path: String) -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if parts.first == "s" { return "/s/…" }
        return "/" + parts.prefix(6).map { UUID(uuidString: $0) == nil ? $0 : ":id" }.joined(separator: "/")
    }

    private func route(_ req: HTTPRequest, principal: inout Principal?) async -> HTTPResponse {
        // DNS-rebinding defence (MCP Streamable HTTP transport): the Host must be this loopback listener
        // and any Origin must be a loopback origin.
        guard hostAllowed(req.headers["host"]) else { return .error(403, "forbidden_host", "Host header is not this loopback listener.") }
        if let origin = req.headers["origin"], !originAllowed(origin) { return .error(403, "forbidden_origin", "Origin is not allowed.") }

        let parts = req.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        switch (parts.first ?? "") {
        case "healthz" where parts.count == 1:
            guard req.method == "GET" else { return methodNotAllowed("GET") }
            return .json(200, ["status": "ok"])
        case ".well-known":
            guard req.method == "GET", parts.first == ".well-known", parts.count >= 2, parts[1] == "oauth-protected-resource",
                  parts.count == 2 || (parts.count == 3 && parts[2] == "mcp"), let resource = config.resource else {
                return .error(404, "not_found", "No such resource.")
            }
            return .json(200, ["resource": .string(resource), "authorization_servers": .array(config.authorizationServers.map { .string($0) }),
                               "scopes_supported": .array(PreviewScope.allCases.map { .string($0.rawValue) }),
                               "bearer_methods_supported": ["header"]])
        case "s" where parts.count == 2:
            guard req.method == "GET" else { return methodNotAllowed("GET") }
            guard let t = store.consumeProof(token: parts[1], now: config.now()) else {
                return .error(404, "not_found", "This link was already used, has expired or was revoked.")
            }
            return HTTPResponse(status: 200, headers: [
                "Content-Type": "text/html; charset=utf-8",
                "Content-Security-Policy": "default-src 'none'; img-src data:; style-src 'unsafe-inline'; frame-ancestors 'none'",
            ], body: Data(ProofCard.html(for: t).utf8))
        case "mcp" where parts.count == 1:
            let auth = authenticate(req, need: .preview, principal: &principal)
            guard let p = auth.ok else { return auth.failure! }
            return await mcp(req, principal: p)
        case "bridge" where parts.count >= 3 && parts[1] == "v1":
            let auth = authenticate(req, need: .bridge, principal: &principal)
            guard let p = auth.ok else { return auth.failure! }
            return bridge(req, parts: Array(parts.dropFirst(2)), principal: p)
        default:
            return .error(404, "not_found", "No such resource.")
        }
    }

    func methodNotAllowed(_ allow: String) -> HTTPResponse { .error(405, "method_not_allowed", "Use \(allow).", headers: ["Allow": allow]) }

    // MARK: Host, Origin

    func hostAllowed(_ host: String?) -> Bool {
        guard let host else { return false }
        let h = host.lowercased()
        let name: String, port: String?
        if h.hasPrefix("[") {
            guard let close = h.firstIndex(of: "]") else { return false }
            name = String(h[h.index(after: h.startIndex)..<close])
            let rest = h[h.index(after: close)...]
            port = rest.isEmpty ? nil : (rest.hasPrefix(":") ? String(rest.dropFirst()) : "x")
        } else {
            let bits = h.split(separator: ":", omittingEmptySubsequences: false)
            guard bits.count <= 2 else { return false }
            name = String(bits[0]); port = bits.count == 2 ? String(bits[1]) : nil
        }
        guard ["127.0.0.1", "localhost", "::1"].contains(name) else { return false }
        return port == nil || port.flatMap { UInt16($0) } != nil
    }

    func originAllowed(_ origin: String) -> Bool {
        guard let c = URLComponents(string: origin), c.scheme == "http" || c.scheme == "https", let host = c.host?.lowercased() else { return false }
        return ["127.0.0.1", "localhost", "::1"].contains(host)
    }

    // MARK: Auth

    struct AuthResult { var ok: Principal?; var failure: HTTPResponse? }

    func authenticate(_ req: HTTPRequest, need scope: PreviewScope, principal: inout Principal?) -> AuthResult {
        var challenge = "Bearer realm=\"supvan-preview\""
        if config.resource != nil { challenge += ", resource_metadata=\"\(metadataURL)\"" }
        let header = req.headers["authorization"] ?? ""
        let bits = header.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard bits.count == 2, bits[0].lowercased() == "bearer",
              let p = config.verifier.verify(token: String(bits[1]), now: config.now()) else {
            return AuthResult(failure: .error(401, "unauthorized", "A valid bearer token is required.",
                                              headers: ["WWW-Authenticate": challenge + (header.isEmpty ? "" : ", error=\"invalid_token\"")]))
        }
        principal = p
        guard p.scopes.contains(scope) else {
            return AuthResult(failure: .error(403, "insufficient_scope", "This credential cannot use this endpoint.",
                                              headers: ["WWW-Authenticate": challenge + ", error=\"insufficient_scope\", scope=\"\(scope.rawValue)\""]))
        }
        return AuthResult(ok: p)
    }

    // MARK: MCP

    private func mcp(_ req: HTTPRequest, principal: Principal) async -> HTTPResponse {
        guard req.method == "POST" else { return methodNotAllowed("POST") }   // no SSE stream, no session to delete
        if let v = req.headers["mcp-protocol-version"], !MCPServer.supportedVersions.contains(v) {
            return .error(400, "unsupported_protocol_version", "MCP-Protocol-Version \(v) is not supported.")
        }
        guard (req.headers["content-type"] ?? "").lowercased().hasPrefix("application/json") else { return .error(415, "unsupported_media_type", "Send application/json.") }
        if let accept = req.headers["accept"]?.lowercased(), !accept.contains("application/json"), !accept.contains("*/*") {
            return .error(406, "not_acceptable", "This endpoint answers with application/json.")
        }
        let message: JSON
        do { message = try JSON.parse(req.body) } catch { return .json(400, MCPServer.parseError) }
        guard case .object = message else {
            return .json(400, MCPServer.invalidRequest)   // batches are not part of the 2025-06-18 and later transport
        }
        if message["method"] == nil, message["result"] != nil || message["error"] != nil { return HTTPResponse(status: 202) }
        let server = MCPServer(name: "supvan-preview", version: "0.1.0", instructions: Self.instructions, tools: tools(for: principal))
        guard let out = await server.handle(line: req.body) else { return HTTPResponse(status: 202) }
        return HTTPResponse(status: 200, headers: ["Content-Type": "application/json"], body: out)
    }

    static let instructions = "Previews and stages Supvan label designs. It cannot print: staged jobs wait for a person to approve the exact proof on their Mac. Share links are one-time and expire."

    // MARK: Bridge

    private func bridge(_ req: HTTPRequest, parts: [String], principal: Principal) -> HTTPResponse {
        let tenant = principal.tenant, now = config.now()
        switch (req.method, parts) {
        case ("GET", ["jobs"]):
            return .json(200, ["jobs": .array(store.pending(tenant: tenant, now: now).map(bridgeJSON))])
        case ("POST", ["handoff"]):
            guard let body = jsonBody(req), let token = body["token"]?.string else { return .error(400, "bad_request", "Send {\"token\": ...}.") }
            do {
                guard body["digest"] == nil || body["digest"]?.string != nil else { return .error(400, "bad_request", "digest must be a string.") }
                guard let t = try store.redeemHandoff(token: token, expectedDigest: body["digest"]?.string, into: tenant, now: now) else {
                    return .error(404, "not_found", "This link was already used, has expired or was revoked.")
                }
                return .json(200, bridgeJSON(t))
            } catch let e as StoreError { return .error(429, "quota", e.description) } catch { return .error(500, "internal", "Unexpected error.") }
        case ("POST", let p) where p.count == 3 && p[0] == "jobs" && (p[2] == "claim" || p[2] == "receipt"):
            guard let id = UUID(uuidString: p[1]) else { return .error(404, "not_found", "No such job.") }
            guard let body = jsonBody(req) else { return .error(400, "bad_request", "Send a JSON object.") }
            return p[2] == "claim" ? claim(id, body, tenant: tenant, now: now) : receipt(id, body, tenant: tenant, now: now)
        default:
            if ["jobs", "handoff"].contains(parts.first ?? ""), parts.count <= 3 { return methodNotAllowed(parts == ["jobs"] ? "GET" : "POST") }
            return .error(404, "not_found", "No such resource.")
        }
    }

    private func jsonBody(_ req: HTTPRequest) -> JSON? {
        guard (req.headers["content-type"] ?? "").lowercased().hasPrefix("application/json"),
              let j = try? JSON.parse(req.body), case .object = j else { return nil }
        return j
    }

    func bridgeJSON(_ t: Ticket) -> JSON {
        var o: [String: JSON] = [
            "id": .string(t.id.uuidString.lowercased()),
            "name": .string(t.sensitive ? SensitiveLabel.redactedDisplayName : t.name),
            "lengthMM": .number(Double(t.lengthMM)),
            "copies": .number(Double(t.copies)),
            "tape": .string(t.tape.rawValue),
            "expiresAt": .string(ISO.string(t.expiresAt)),
            "dots": .object(["width": .number(Double(t.dots.width)), "height": .number(Double(t.dots.height)), "bits": .string(t.dots.bits)]),
            "digest": .string(t.digest),
        ]
        if t.sensitive { o["sensitive"] = .bool(true) }
        return .object(o)
    }

    private func claim(_ id: UUID, _ body: JSON, tenant: String, now: Date) -> HTTPResponse {
        guard let digest = body["digest"]?.string, digest.utf8.count == 64 else { return .error(400, "bad_request", "Send {\"digest\": <64 hex characters>}.") }
        switch store.claim(id, digest: digest, tenant: tenant, now: now) {
        case .claimed: return .json(200, ["id": .string(id.uuidString.lowercased()), "status": "claimed"])
        case .notFound: return .error(404, "not_found", "No such job.")
        case .claimedAlready: return .error(409, "already_claimed", "This job was already claimed. It will not be offered again.")
        case .gone: return .error(410, "gone", "This job expired or was withdrawn.")
        case .digestMismatch: return .error(422, "digest_mismatch", "The digest does not match this job; it was not claimed.")
        }
    }

    private func receipt(_ id: UUID, _ body: JSON, tenant: String, now: Date) -> HTTPResponse {
        guard let s = body["status"]?.string, let status = ReceiptStatus(rawValue: s) else {
            return .error(400, "bad_request", "status is printed, simulated, uncertain or declined.")
        }
        var completed: Int?
        if let c = body["completedCopies"] {
            guard let v = c.int else { return .error(400, "bad_request", "completedCopies must be an integer.") }
            completed = v
        }
        switch store.receipt(id, status: status, completedCopies: completed, tenant: tenant, now: now) {
        case .recorded:
            let t = store.ticket(id, tenant: tenant, now: now)
            let completedCopies = t?.receipt?.completedCopies ?? 0
            let tapeMM = (t?.lengthMM ?? 0) * completedCopies
            return .json(200, [
                "id": .string(id.uuidString.lowercased()),
                "status": .string(s),
                "completedCopies": .number(Double(completedCopies)),
                "tapeMM": .number(Double(tapeMM)),
                "tape": .string((t?.tape ?? .continuous).rawValue),
                "digest": .string(t?.digest ?? ""),
                "recordedAt": .string(ISO.string(t?.receiptRecordedAt ?? now)),
                "sensitive": .bool(t?.sensitive ?? false),
                "redacted": .bool(true),
            ])
        case .notFound: return .error(404, "not_found", "No such job.")
        case .notClaimed: return .error(409, "not_claimed", "Claim the job before reporting a print; only declined may be sent without a claim.")
        case .conflict: return .error(409, "conflict", "A different outcome is already recorded for this job.")
        case .gone: return .error(410, "gone", "This job was withdrawn.")
        case .invalid(let m): return .error(422, "invalid_receipt", m)
        }
    }
}

extension MCPServer {
    private static func rpcError(_ code: Int, _ message: String) -> JSON {
        ["jsonrpc": "2.0", "id": .null, "error": ["code": .number(Double(code)), "message": .string(message)]]
    }
    static var parseError: JSON { rpcError(-32700, "Parse error") }
    static var invalidRequest: JSON { rpcError(-32600, "Invalid request: send one JSON-RPC message per POST") }
}
