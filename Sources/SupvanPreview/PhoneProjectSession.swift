import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP

/// Temporary, single-submission browser session. This surface cannot call the MCP or printer.
public actor PhoneProjectSession {
    public struct ProofRow: Sendable, Identifiable {
        public let id: Int
        public let label: LabelBatch.Label
        public let png: Data
    }

    public struct Submission: Sendable, Identifiable {
        public let id: UUID
        public let project: String
        public let profile: ProtocolProfile
        public let estimate: QueuePlan.Estimate
        public let rows: [ProofRow]
    }

    public static let lifetime: TimeInterval = 20 * 60
    private let profile: ProtocolProfile
    private let existing: [String]
    private let now: @Sendable () -> Date
    private let token = PreviewCrypto.randomToken()
    private let tokenDigest: String
    private var server: LoopbackServer?
    private var expiryTask: Task<Void, Never>?
    private var origin: String?
    private var expires: Date?
    private var latest: Submission?
    private var sent: Submission?
    private var frozen = false
    private var lastPreview = Date.distantPast

    public init(profile: ProtocolProfile, existing: [String], now: @escaping @Sendable () -> Date = { Date() }) {
        self.profile = profile
        self.existing = existing
        self.now = now
        tokenDigest = PreviewCrypto.sha256Hex(Data(token.utf8))
    }

    public static func isPrivateIPv4(_ host: String) -> Bool {
        let pieces = host.split(separator: ".", omittingEmptySubsequences: false)
        let octets = pieces.compactMap { UInt8($0) }
        guard pieces.count == 4, octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) || (octets[0] == 192 && octets[1] == 168)
    }

    public func start(host: String) throws -> URL {
        guard Self.isPrivateIPv4(host) else { throw ToolError("Select a private IPv4 address on your Mac.") }
        return try listen(host: host)
    }

    // The production entry point only accepts a private LAN address.
    func listen(host: String) throws -> URL {
        guard server == nil, expires == nil else { throw ToolError("This phone session has already started.") }
        var limits = PreviewLimits()
        limits.maxBodyBytes = 32 * 1024
        limits.maxConnections = 6
        limits.ioTimeout = 4
        limits.requestDeadline = 8
        let listener = LoopbackServer(phoneHost: host, limits: limits) { [weak self] req in
            guard let self else { return .error(410, "closed", "Start a new session on the Mac.") }
            return await self.respond(req)
        }
        let port = try listener.start()
        let address = "http://\(host):\(port)"
        guard let url = URL(string: address + "/#" + token) else { listener.stop(); throw ToolError("Could not create a pairing link.") }
        server = listener
        origin = address
        expires = now().addingTimeInterval(Self.lifetime)
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.lifetime))
            guard !Task.isCancelled else { return }
            await self?.stopListening()
        }
        return url
    }

    public var isListening: Bool { server != nil && (expires.map { now() < $0 } ?? false) }

    public func submission() -> Submission? { sent }

    /// Only the installed Mac app can take the already reviewed snapshot.
    public func take(id: UUID, profile: ProtocolProfile) -> Submission? {
        guard let sent, sent.id == id, sent.profile == profile else { return nil }
        self.sent = nil
        stopListening()
        return sent
    }

    public func close() {
        expires = .distantPast
        sent = nil
        stopListening()
    }

    private func stopListening() {
        expiryTask?.cancel()
        expiryTask = nil
        origin = nil
        latest = nil
        server?.stop()
        server = nil
    }

    func respond(_ request: HTTPRequest) -> HTTPResponse {
        var result = route(request)
        result.headers["Cache-Control"] = "no-store"
        result.headers["Cross-Origin-Resource-Policy"] = "same-origin"
        result.headers["Referrer-Policy"] = "no-referrer"
        result.headers["X-Content-Type-Options"] = "nosniff"
        result.headers["Content-Security-Policy"] = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src data:; frame-ancestors 'none'; base-uri 'none'; form-action 'none'"
        return result
    }

    private func route(_ request: HTTPRequest) -> HTTPResponse {
        guard let origin, let expires, now() < expires else {
            return .error(410, "expired", "This session has ended. Start a new one on the Mac.")
        }
        guard request.headers["host"] == String(origin.dropFirst("http://".count)) else {
            return .error(403, "host", "Open the pairing link from your Mac.")
        }
        if request.method == "GET", request.query == nil {
            let assets = ["/": ("phone-project.html", "text/html"), "/phone-project.css": ("phone-project.css", "text/css"),
                          "/phone-project.js": ("phone-project.js", "text/javascript")]
            if let (name, type) = assets[request.path], let body = ProjectLabelSet.phoneEditorAsset(name) {
                return HTTPResponse(status: 200, headers: ["Content-Type": type + "; charset=utf-8"], body: body)
            }
        }
        guard request.method == "POST", request.query == nil, ["/preview", "/submit"].contains(request.path) else {
            return .error(404, "route", "Page not found.")
        }
        let supplied = request.headers["authorization"].flatMap { field -> String? in
            guard field.hasPrefix("Bearer "), field.count == 50 else { return nil }
            return String(field.dropFirst(7))
        }
        guard request.headers["origin"] == origin, let supplied,
              constantTimeEqual(Array(PreviewCrypto.sha256Hex(Data(supplied.utf8)).utf8), Array(tokenDigest.utf8)) else {
            return .error(403, "pairing", "Scan the pairing code on your Mac again.")
        }
        guard request.headers["content-type"]?.split(separator: ";").first?.lowercased() == "application/json",
              let payload = try? JSON.parse(request.body), case .object(let fields) = payload else {
            return .error(400, "input", "Send a project or proof ID.")
        }
        if request.path == "/submit" {
            guard fields.count == 1, let id = payload["review_id"]?.string.flatMap(UUID.init(uuidString:)) else {
                return .error(400, "review", "Review the labels before sending.")
            }
            if frozen, sent?.id == id { return .json(200, ["sent": true]) }
            guard !frozen, let latest, latest.id == id else { return .error(409, "review", "Review the current labels before sending.") }
            sent = latest
            self.latest = nil
            frozen = true
            return .json(200, ["sent": true])
        }
        guard !frozen else { return .error(409, "sent", "The project is already waiting on your Mac.") }
        // Only a completed review can be sent after a newer edit or failed render.
        latest = nil
        guard now().timeIntervalSince(lastPreview) >= 0.25 else {
            return .error(429, "busy", "Wait a moment before reviewing again.")
        }
        lastPreview = now()
        do { return try preview(payload, fields: fields) }
        catch { return .error(422, "project", String(describing: error)) }
    }

    private func preview(_ payload: JSON, fields: [String: JSON]) throws -> HTTPResponse {
        guard Set(fields.keys) == ["project", "items"], let project = payload["project"]?.string,
              let list = payload["items"]?.array, (1...ProjectLabelSet.maxRows).contains(list.count) else {
            throw ToolError("Enter a project and 1 to \(ProjectLabelSet.maxRows) items.")
        }
        let items = try list.map { row -> ProjectLabelSet.Item in
            guard case .object(let values) = row, Set(values.keys).isSubset(of: ["name", "detail", "copies", "include"]),
                  let name = row["name"]?.string, let detail = row["detail"]?.string, let copies = row["copies"]?.int,
                  row["include"] == nil || row["include"]?.bool != nil else { throw ToolError("Check each item’s fields.") }
            return .init(name: name, detail: detail, copies: copies, include: row["include"]?.bool)
        }
        let review = try ProjectLabelSet.review(project: project, items: items, existing: existing, profile: profile)
        var proofs: [ProofRow] = []
        let rows = review.rows.map { row -> JSON in
            let png = row.printed.map { PNG.encode($0, scale: 1) }
            if row.included, let label = row.label, let png {
                proofs.append(ProofRow(id: row.id, label: label, png: png))
            }
            return ["row": .number(Double(row.id)), "included": .bool(row.included), "existing": .bool(row.matchesExisting),
                    "duplicate_of": row.duplicateOf.map { .number(Double($0)) } ?? .null,
                    "preview": png.map { .string($0.base64EncodedString()) } ?? .null,
                    "warnings": .array(row.warnings.map(JSON.string)), "problem": row.problem.map(JSON.string) ?? .null]
        }
        if review.canStage {
            latest = Submission(id: UUID(), project: project, profile: profile, estimate: review.estimate, rows: proofs)
        }
        return .json(200, ["rows": .array(rows), "style": .string(review.style), "length_mm": .number(Double(review.lengthMM)),
                           "label_count": .number(Double(review.estimate.labels)), "tape_mm": .number(Double(review.estimate.tapeMM)),
                           "problems": .array(review.problems.map(JSON.string)),
                           "review_id": latest.map { .string($0.id.uuidString) } ?? .null])
    }
}
