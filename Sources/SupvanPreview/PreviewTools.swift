// The MCP tools the preview service offers. They render, stage, inspect and share. There is no
// printer tool: nothing here can reach Bluetooth, and a staged job prints only after a person
// approves the exact proof on the Mac (ADR 0007).

import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP

enum ISO {
    static func string(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
}

/// `supvanprint://import-ticket` links. They carry a job id or a one-time share token plus the digest the
/// Mac must see; never a bridge credential. Opening one stages nothing by itself and never prints.
public enum ProofLinks {
    public static func importURL(jobID: UUID, digest: String) -> String {
        "supvanprint://import-ticket?id=\(jobID.uuidString.lowercased())&sha256=\(digest)"
    }
    public static func importURL(shareToken: String, digest: String) -> String {
        "supvanprint://import-ticket?share=\(shareToken)&sha256=\(digest)"
    }
}

extension PreviewService {
    func ticketJSON(_ t: Ticket, now: Date) -> JSON {
        var o: [String: JSON] = [
            "id": .string(t.id.uuidString.lowercased()),
            "name": .string(t.sensitive ? SensitiveLabel.redactedDisplayName : t.name),
            "lengthMM": .number(Double(t.lengthMM)),
            "copies": .number(Double(t.copies)),
            "tape": .string(t.tape.rawValue),
            "expiresAt": .string(ISO.string(t.expiresAt)),
            "digest": .string(t.digest),
            "state": .string(stateName(t, now: now)),
            "warnings": .array(t.warnings.map { .string($0) }),
        ]
        if t.sensitive {
            o["sensitive"] = .bool(true)
        }
        if t.state == .pending, !t.isExpired(at: now) {
            o["handoffURL"] = .string(ProofLinks.importURL(jobID: t.id, digest: t.digest))
        }
        if let r = t.receipt {
            o["completedCopies"] = .number(Double(r.completedCopies))
            o["receipt"] = .object([
                "status": .string(r.status.rawValue),
                "completedCopies": .number(Double(r.completedCopies)),
                "tapeMM": .number(Double(r.completedCopies * t.lengthMM)),
                "tape": .string(t.tape.rawValue),
                "digest": .string(t.digest),
                "recordedAt": .string(ISO.string(t.receiptRecordedAt ?? t.ended ?? now)),
                "sensitive": .bool(t.sensitive),
                "redacted": .bool(true),
            ])
        }
        return .object(o)
    }

    func stateName(_ t: Ticket, now: Date) -> String {
        switch t.state {
        case .pending: return t.isExpired(at: now) ? "expired" : "pending"
        case .claimed: return "claimed"
        case .simulated: return "simulated"
        case .printed: return "printed"
        case .uncertain: return "uncertain"
        case .declined: return "declined"
        case .revoked: return "revoked"
        case .handedOff: return "handed_off"
        }
    }

    static func text(_ j: JSON) -> String { String(decoding: j.serialized(), as: UTF8.self) }

    func makeTicket(_ l: RenderedLabel, copies: Int, tape: TapeKind, lifetime: TimeInterval, now: Date, credentialID: String? = nil) -> Ticket {
        let packed = PackedBitmap(l.bitmap)
        let digest = SHA256.hex(Array(Data(base64Encoded: packed.bits) ?? Data()))
        return Ticket(id: UUID(), name: l.sensitive ? SensitiveLabel.redactedDisplayName : l.name, lengthMM: l.lengthMM, copies: copies, tape: tape, created: now,
                      expiresAt: now.addingTimeInterval(lifetime), dots: packed, digest: digest,
                      proofPNG: PNG.encode(l.printed, scale: 2), warnings: l.warnings,
                      sensitive: l.sensitive, credentialID: credentialID)
    }

    private func rejectUnknown(_ a: JSON, allowed: Set<String>) throws {
        guard case .object(let o) = a else { throw ToolError("arguments must be an object") }
        let extra = o.keys.filter { !allowed.contains($0) }.sorted()
        guard extra.isEmpty else { throw ToolError("Unknown argument\(extra.count == 1 ? "" : "s"): \(extra.joined(separator: ", ")). This service takes no file paths or URLs.") }
    }

    private func uuid(_ a: JSON, _ key: String) throws -> UUID {
        guard let s = a[key]?.string, let id = UUID(uuidString: s) else { throw ToolError("\(key) must be a UUID") }
        return id
    }

    private func minutes(_ a: JSON, _ key: String, default d: TimeInterval, max m: TimeInterval) throws -> TimeInterval {
        guard let j = a[key] else { return d }
        guard let v = j.int, v >= 1, TimeInterval(v) * 60 <= m else { throw ToolError("\(key) is 1 to \(Int(m / 60))") }
        return TimeInterval(v) * 60
    }

    private func stageLabels(_ labels: [(art: RenderedLabel, copies: Int, tape: TapeKind)],
                             lifetime: TimeInterval, principal p: Principal) throws -> ToolResult {
        let tenant = p.tenant
        let limits = config.limits
        let now = config.now()
        let effectiveLimits = p.limits ?? limits.defaultAgentLimits
        var reservationID: UUID?
        if let effectiveLimits {
            let batchCopies = labels.reduce(0) { $0 + $1.copies }
            let batchTapeMM = labels.reduce(0) { $0 + $1.art.lengthMM * $1.copies }
            do {
                reservationID = try store.quotaTracker.reserve(
                    clientID: p.credentialID,
                    copies: batchCopies,
                    tapeMM: batchTapeMM,
                    limits: effectiveLimits,
                    now: now
                )
            } catch {
                throw ToolError("\(error)")
            }
        }
        var staged: [Ticket] = []
        for label in labels {
            do {
                staged.append(try store.add(
                    makeTicket(label.art, copies: label.copies, tape: label.tape,
                               lifetime: lifetime, now: now, credentialID: p.credentialID),
                    tenant: tenant, now: now
                ))
            } catch {
                for t in staged { try? store.revoke(t.id, tenant: tenant, now: now) }   // all or nothing
                if let reservationID { store.quotaTracker.release(clientID: p.credentialID, eventID: reservationID) }
                throw ToolError("\(error)")
            }
        }
        let isSensitive = staged.contains(where: \.sensitive)
        let note = isSensitive
            ? "Staged in sensitive mode. Raster preview is withheld from assistant output; inspect and approve the exact proof directly on the paired Mac."
            : "Staged only. Open each job on the Mac, check the proof and approve it there to print."
        let body: JSON = .object([
            "printed": false,
            "note": .string(note),
            "jobs": .array(staged.map { ticketJSON($0, now: now) }),
        ])
        if isSensitive {
            return ToolResult([.text(Self.text(body))])
        }
        return ToolResult([.text(Self.text(body))] + staged.prefix(3).map { .image(data: $0.proofPNG, mimeType: "image/png") })
    }

    func tools(for p: Principal) -> [Tool] {
        let tenant = p.tenant
        let limits = config.limits
        let renderProps: [String: JSON] = [
            "template_id": ["type": "string", "description": "A starter template id from list_templates."],
            "template_json": ["type": "object", "description": "An inline template object (docs/TEMPLATES.md). Inline image elements carry their own dots."],
            "description": ["type": "string", "maxLength": 2000, "description": "Describe one label in words. Quote exact title, subtitle and QR contents. Defaults to 50 mm."],
            "fields": ["type": "object", "description": "Values for the template's {{fields}}."],
            "records": ["type": "array", "maxItems": .number(Double(limits.maxRecords)), "items": ["type": "object"], "description": "One label per object of field values."],
            "length_mm": ["type": "integer", "minimum": 5, "maximum": 300, "description": "With description only: label length in mm."],
            "sensitive": ["type": "boolean", "description": "Opt-in private label mode (default false). Omits raster proofs from assistant responses, redacts names and receipts, and forbids unauthenticated proof links."],
        ]
        var stageProps = renderProps
        stageProps["copies"] = ["type": "integer", "minimum": 1, "maximum": 200, "description": "Copies of each label. Default 1."]
        stageProps["tape"] = ["type": "string", "enum": ["continuous", "dieCut"], "description": "Tape the label needs. Default: the template's hint, else continuous."]
        stageProps["expires_in_minutes"] = ["type": "integer", "minimum": 1, "maximum": .number(limits.maxTicketLifetime / 60),
                                            "description": .string("How long the Mac may claim it. Default \(Int(limits.defaultTicketLifetime / 60)).")]
        let idSchema: [String: JSON] = ["job_id": ["type": "string", "description": "Job id from stage_remote_job."]]
        var shareProps = idSchema
        shareProps["kind"] = ["type": "string", "enum": ["proof", "handoff"]]
        shareProps["expires_in_minutes"] = ["type": "integer", "minimum": 1, "maximum": .number(limits.maxShareLifetime / 60)]

        return [
            .suggestLabelProject,
            .suggestLabelIdeas,
            .projectLabelSet(profiles: ["e-series"], enterRender: { [rendering] in rendering.gate.enter() },
                             leaveRender: { [rendering] in rendering.gate.leave() }) { [self] review, _ in
                guard review.selected.count <= limits.maxRecords else {
                    throw ToolError("Select at most \(limits.maxRecords) rows for Mac hand-off.")
                }
                let labels = try review.selected.map { row -> (RenderedLabel, Int, TapeKind) in
                    guard let label = row.label, let printed = row.printed else { throw ToolError("A selected row is missing its proof.") }
                    return (RenderedLabel(name: label.name, lengthMM: review.lengthMM, tapeHint: .continuous,
                                          bitmap: label.bitmap, printed: printed, warnings: row.warnings, sensitive: false),
                            label.copies, .continuous)
                }
                return try stageLabels(labels, lifetime: limits.defaultTicketLifetime, principal: p)
            },
            Tool(name: "list_templates",
                 description: "List the built-in starter templates: id, size, tape, the fields each needs and sample values. Does not print.",
                 inputSchema: ["type": "object", "properties": [:]]) { _ in
                let items: [JSON] = StarterTemplates.all.map { st in
                    let t = st.template
                    return .object([
                        "id": .string(st.id), "name": .string(t.name), "summary": .string(t.summary ?? ""),
                        "length_mm": .number(Double(t.lengthMM)), "tape": .string(t.tape ?? "continuous"),
                        "fields": .array(t.fields.map { .string($0) }),
                        "sample": .object((t.sample ?? [:]).mapValues { .string($0) }),
                    ])
                }
                return .text(Self.text(.array(items)))
            },
            Tool(name: "search_icons",
                 description: "Search the bundled 1-bit icons by name or tag. Brand marks are prefixed brands: and belong to their owners. Names only; no printing.",
                 inputSchema: ["type": "object", "properties": [
                    "query": ["type": "string", "maxLength": 100], "set": ["type": "string", "enum": ["home", "lucide", "brands"]],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100]]]) { [self] a in
                try rejectUnknown(a, allowed: ["query", "set", "limit"])
                let q = String((a["query"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(100))
                let set = a["set"]?.string
                if a["set"] != nil, !Icons.sets.contains(where: { $0.id == set }) { return .error("Choose home, lucide or brands.") }
                guard !q.isEmpty || set != nil else { return .error("Give a query or an icon set to browse.") }
                let hits = Icons.search(q, limit: min(100, max(1, a["limit"]?.int ?? 24)), setID: set)
                guard !hits.isEmpty else { return .text("No icons match \"\(q)\".") }
                var list = hits.map { "\($0.identifier)  (\($0.tags.prefix(6).joined(separator: ", ")))" }.joined(separator: "\n")
                if hits.contains(where: { $0.set == "brands" }) { list += "\n\n" + Icons.trademarkNote }
                return .text(list)
            },
            Tool(name: "preview_label",
                 description: "Render a starter template, an inline template or a described label exactly as it would print (1-bit, true dots, unprintable ends removed) and return PNG proofs and warnings. Stores nothing and never prints.",
                 inputSchema: ["type": "object", "properties": .object(renderProps)]) { [self] a in
                try rejectUnknown(a, allowed: LabelRendering.inputKeys)
                let ls = try rendering.labels(from: a, preview: true)
                let isSensitive = ls.contains(where: \.sensitive)
                var lines = ls.map { "\($0.name): \($0.bitmap.width) x \($0.bitmap.height) dots, \($0.lengthMM) mm" + $0.warnings.map { "\n  warning: \($0)" }.joined() }
                if isSensitive {
                    lines.append("Sensitive mode: \(SensitiveLabel.scopeSummary) Preview raster is omitted from assistant output.")
                    return ToolResult([.text(lines.joined(separator: "\n"))])
                }
                return ToolResult([.text(lines.joined(separator: "\n"))] + ls.prefix(3).map { .image(data: PNG.encode($0.printed, scale: 2), mimeType: "image/png") })
            },
            Tool(name: "stage_remote_job",
                 description: "Stage one label design per job for the Mac. Returns job ids, SHA-256 digests, expiry and PNG proofs. Nothing prints: a person must open the job on the Mac, check the proof and approve it there. There is no confirm_print on this service.",
                 inputSchema: ["type": "object", "properties": .object(stageProps)]) { [self] a in
                try rejectUnknown(a, allowed: LabelRendering.inputKeys.union(["copies", "tape", "expires_in_minutes"]))
                let copies = try a["copies"].map { j -> Int in
                    guard let v = j.int, (1...200).contains(v) else { throw ToolError("copies is 1 to 200") }
                    return v
                } ?? 1
                let lifetime = try minutes(a, "expires_in_minutes", default: limits.defaultTicketLifetime, max: limits.maxTicketLifetime)
                var explicitTape: TapeKind?
                if let t = a["tape"]?.string {
                    switch t {
                    case "continuous": explicitTape = .continuous
                    case "dieCut", "die-cut": explicitTape = .dieCut
                    default: throw ToolError("tape is continuous or dieCut")
                    }
                } else if a["tape"] != nil { throw ToolError("tape is continuous or dieCut") }
                let ls = try rendering.labels(from: a, preview: false)
                return try stageLabels(ls.map { ($0, copies, explicitTape ?? $0.tapeHint ?? .continuous) },
                                       lifetime: lifetime, principal: p)
            },
            Tool(name: "job_status",
                 description: "Status of your staged jobs: pending, claimed, printed, uncertain, declined, revoked, handed_off or expired. Pass job_id for one job.",
                 inputSchema: ["type": "object", "properties": .object(idSchema)]) { [self] a in
                try rejectUnknown(a, allowed: ["job_id"])
                let now = config.now()
                if a["job_id"] != nil {
                    guard let t = store.ticket(try uuid(a, "job_id"), tenant: tenant, now: now) else { return .error("No such job.") }
                    return .text(Self.text(ticketJSON(t, now: now)))
                }
                return .text(Self.text(["jobs": .array(store.tickets(tenant: tenant, now: now).map { ticketJSON($0, now: now) })]))
            },
            Tool(name: "revoke_job",
                 description: "Withdraw a pending job (and its share links). A job the Mac has already claimed cannot be revoked.",
                 inputSchema: ["type": "object", "required": ["job_id"], "properties": .object(idSchema)]) { [self] a in
                try rejectUnknown(a, allowed: ["job_id"])
                do { try store.revoke(try uuid(a, "job_id"), tenant: tenant, now: config.now()) }
                catch StoreError.notFound { return .error("No such job.") }
                catch { return .error("\(error)") }
                return .text("Revoked.")
            },
            Tool(name: "create_share_link",
                 description: "Make a one-time, expiring link for a pending job. kind proof: a local web page showing the exact dots (opens once, needs no sign-in). kind handoff: a supvanprint://import-ticket link that moves the job to the Mac account that redeems it. The link is shown once and is never stored; opening it prints nothing.",
                 inputSchema: ["type": "object", "required": ["job_id", "kind"], "properties": .object(shareProps)]) { [self] a in
                try rejectUnknown(a, allowed: ["job_id", "kind", "expires_in_minutes"])
                guard let k = a["kind"]?.string, let kind = ShareKind(rawValue: k) else { return .error("kind is proof or handoff") }
                let ttl = try minutes(a, "expires_in_minutes", default: limits.defaultShareLifetime, max: limits.maxShareLifetime)
                let id = try uuid(a, "job_id")
                let now = config.now()
                let made: (link: ShareLink, token: String)
                do { made = try store.createLink(jobID: id, kind: kind, ttl: ttl, tenant: tenant, now: now) }
                catch StoreError.notFound { return .error("No such job.") }
                catch { return .error("\(error)") }
                guard let t = store.ticket(id, tenant: tenant, now: now) else { return .error("No such job.") }
                let url = kind == .proof ? "\(baseURL)/s/\(made.token)" : ProofLinks.importURL(shareToken: made.token, digest: t.digest)
                return .text(Self.text(["linkId": .string(made.link.id.uuidString.lowercased()), "kind": .string(k), "url": .string(url),
                                        "expiresAt": .string(ISO.string(made.link.expiresAt)), "oneTime": true,
                                        "note": "Shown once. Keep it private until it is used."]))
            },
            Tool(name: "revoke_share_link",
                 description: "Cancel a share link by its linkId before it is used.",
                 inputSchema: ["type": "object", "required": ["link_id"], "properties": ["link_id": ["type": "string"]]]) { [self] a in
                try rejectUnknown(a, allowed: ["link_id"])
                do { try store.revokeLink(try uuid(a, "link_id"), tenant: tenant) } catch { return .error("No such link.") }
                return .text("Revoked.")
            },
        ]
    }
}
