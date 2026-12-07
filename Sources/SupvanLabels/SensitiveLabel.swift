// Opt-in sensitive label helpers and scoped local agent quantity/tape quotas.
// Pure Foundation + SupvanCore so macOS and Linux targets share identical rules.

import Foundation
import SupvanCore

/// Shared naming, scope copy and advisory sensitive-pattern detection for
/// opt-in private / sensitive label mode.
public enum SensitiveLabel {
    public static let redactedDisplayName = "Private label"
    public static let scopeSummary =
        "Not saved to queue, history, recent items, reminders, template saved values, or frame payload logs. Aggregate tape counts still update."
    public static let shortScopeSummary =
        "Not saved to queue, history, recents, or frame payload logs. Tape totals still count."
    public static let sourceRedactionUnavailableMessage =
        "Sensitive label printing is withheld because this logging path cannot redact payloads at source."

    public struct Detection: Equatable, Sendable {
        public let reason: String
        public init(reason: String) { self.reason = reason }
    }

    public static func redactedName(index: Int? = nil, total: Int = 1) -> String {
        guard total > 1, let index else { return redactedDisplayName }
        return "\(redactedDisplayName) \(index)"
    }

    /// Advisory detector used only to offer an opt-in suggestion pill in Quick Label
    /// or Designer. Never enforces mode silently and never logs matched strings.
    public static func detectSensitivePattern(
        text: String = "",
        qr: String? = nil,
        fields: [String: String] = [:],
        templateName: String? = nil
    ) -> Detection? {
        let combinedQR = qr?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if hasWiFiPassword(combinedQR) || hasWiFiPassword(text) {
            return Detection(reason: "Wi-Fi password detected")
        }

        let sensitiveFieldNames: Set<String> = [
            "password", "pass", "passcode", "pin", "secret", "token",
            "key", "api_key", "apikey", "recovery", "code", "ssn", "rx", "medication",
        ]
        for (rawKey, rawVal) in fields {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let val = rawVal.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !val.isEmpty else { continue }
            if hasWiFiPassword(val) {
                return Detection(reason: "Wi-Fi password detected")
            }
            if sensitiveFieldNames.contains(key) || key.contains("pass") || key.contains("secret") || key.contains("token") {
                return Detection(reason: "Sensitive field value detected")
            }
        }

        if let name = templateName?.lowercased(), name.contains("wi-fi") || name.contains("wifi") {
            let hasPopulatedField = fields.values.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if hasPopulatedField {
                return Detection(reason: "Wi-Fi template with populated fields")
            }
        }

        let lower = (text + "\n" + combinedQR).lowercased()
        let markers = [
            "password:", "passcode:", "pin:", "secret:", "recovery:",
            "api_key", "bearer ", "otpauth://", "private key",
        ]
        if markers.contains(where: { lower.contains($0) }) {
            return Detection(reason: "Credential or secret pattern detected")
        }
        return nil
    }

    private static func hasWiFiPassword(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.uppercased().hasPrefix("WIFI:") else { return false }
        let body = trimmed.dropFirst(5)
        for part in body.split(separator: ";") {
            if part.hasPrefix("P:") || part.hasPrefix("p:") {
                let value = part.dropFirst(2)
                if !value.isEmpty { return true }
            }
        }
        return false
    }
}

// MARK: - Scoped Local Agent Per-Job and Per-Client Limits

/// Scoped per-job and per-client quantity/tape limits for local agent paths
/// (stdio MCP and loopback preview relay). All limits are optional so existing
/// configurations and default preferences remain compatible.
public struct AgentLimits: Codable, Equatable, Sendable {
    public static let defaultWindowSeconds = 86_400
    public static let maxWindowSeconds = 7 * 86_400

    /// Maximum total label copies in a single staged job (pages * copies).
    public var maxCopiesPerJob: Int?
    /// Maximum estimated tape length in mm in a single staged job.
    public var maxTapeMMPerJob: Int?
    /// Maximum cumulative label copies a client may consume in one rolling window.
    public var maxCopiesPerClient: Int?
    /// Maximum cumulative tape length in mm a client may consume in one rolling window.
    public var maxTapeMMPerClient: Int?
    /// Rolling window duration in seconds for per-client limits (default 86,400 s = 24 hours).
    public var windowSeconds: Int?

    public init(
        maxCopiesPerJob: Int? = nil,
        maxTapeMMPerJob: Int? = nil,
        maxCopiesPerClient: Int? = nil,
        maxTapeMMPerClient: Int? = nil,
        windowSeconds: Int? = nil
    ) {
        self.maxCopiesPerJob = maxCopiesPerJob
        self.maxTapeMMPerJob = maxTapeMMPerJob
        self.maxCopiesPerClient = maxCopiesPerClient
        self.maxTapeMMPerClient = maxTapeMMPerClient
        self.windowSeconds = windowSeconds
    }

    public var isUnbounded: Bool {
        maxCopiesPerJob == nil && maxTapeMMPerJob == nil && maxCopiesPerClient == nil && maxTapeMMPerClient == nil
    }

    public var effectiveWindowSeconds: Int {
        windowSeconds ?? Self.defaultWindowSeconds
    }

    public func validate() throws {
        if let v = maxCopiesPerJob, v < 1 { throw AgentLimitValidationError("maxCopiesPerJob must be at least 1.") }
        if let v = maxTapeMMPerJob, v < 1 { throw AgentLimitValidationError("maxTapeMMPerJob must be at least 1.") }
        if let v = maxCopiesPerClient, v < 1 { throw AgentLimitValidationError("maxCopiesPerClient must be at least 1.") }
        if let v = maxTapeMMPerClient, v < 1 { throw AgentLimitValidationError("maxTapeMMPerClient must be at least 1.") }
        if let w = windowSeconds, !(1...Self.maxWindowSeconds).contains(w) {
            throw AgentLimitValidationError("windowSeconds must be between 1 and \(Self.maxWindowSeconds).")
        }
    }
}

public struct AgentLimitValidationError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum AgentQuotaError: Error, Equatable, CustomStringConvertible {
    case jobCopiesExceeded(clientID: String, requested: Int, limit: Int)
    case jobTapeExceeded(clientID: String, requestedMM: Int, limitMM: Int)
    case clientCopiesExceeded(clientID: String, requested: Int, remaining: Int, limit: Int, windowSeconds: Int)
    case clientTapeExceeded(clientID: String, requestedMM: Int, remainingMM: Int, limitMM: Int, windowSeconds: Int)

    public var description: String {
        switch self {
        case .jobCopiesExceeded(let client, let requested, let limit):
            return "Client \(client) requested \(requested) label(s) in one job, exceeding the per-job limit of \(limit)."
        case .jobTapeExceeded(let client, let requestedMM, let limitMM):
            return "Client \(client) requested \(requestedMM) mm of tape in one job, exceeding the per-job limit of \(limitMM) mm."
        case .clientCopiesExceeded(let client, let requested, let remaining, let limit, let window):
            return "Client \(client) requested \(requested) label(s), exceeding its remaining allowance of \(remaining) of \(limit) within \(Self.formatWindow(window))."
        case .clientTapeExceeded(let client, let requestedMM, let remainingMM, let limitMM, let window):
            return "Client \(client) requested \(requestedMM) mm of tape, exceeding its remaining allowance of \(remainingMM) of \(limitMM) mm within \(Self.formatWindow(window))."
        }
    }

    private static func formatWindow(_ seconds: Int) -> String {
        if seconds % 3600 == 0 {
            let h = seconds / 3600
            return "\(h) \(h == 1 ? "hour" : "hours")"
        }
        if seconds % 60 == 0 {
            let m = seconds / 60
            return "\(m) \(m == 1 ? "minute" : "minutes")"
        }
        return "\(seconds) s"
    }
}

public struct AgentQuotaUsage: Equatable, Sendable {
    public let clientID: String
    public let copiesUsed: Int
    public let tapeMMUsed: Int
    public let remainingCopies: Int?
    public let remainingTapeMM: Int?
    public let windowSeconds: Int
}

/// Thread-safe per-client rolling-window quota ledger. Stores aggregate counts
/// and timestamps only — never label text, names, field values, QR data, or raster.
public final class AgentQuotaTracker: @unchecked Sendable {
    private struct Event: Codable, Equatable, Sendable {
        let id: UUID
        let timestamp: Date
        let copies: Int
        let tapeMM: Int
    }

    private struct DiskState: Codable, Equatable, Sendable {
        var eventsByClient: [String: [Event]] = [:]
    }

    private let lock = NSLock()
    private let storeDirectory: URL?
    private var eventsByClient: [String: [Event]] = [:]

    /// Pass `directory: nil` for purely in-memory tracking (such as the preview relay),
    /// or a directory to persist aggregate counts across process restarts in `agent-quota.json`.
    public init(directory: URL? = nil) {
        self.storeDirectory = directory
        if let directory {
            self.eventsByClient = (try? Self.loadFromDisk(directory: directory).eventsByClient) ?? [:]
        }
    }

    private static func fileURL(in directory: URL) -> URL {
        directory.appendingPathComponent("agent-quota.json")
    }

    private static func lockURL(in directory: URL) -> URL {
        directory.appendingPathComponent("agent-quota.lock")
    }

    private static func loadFromDisk(directory: URL) throws -> DiskState {
        let url = fileURL(in: directory)
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(DiskState.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return DiskState()
        }
    }

    private static func saveToDisk(_ state: DiskState, directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: fileURL(in: directory), options: .atomic)
    }

    /// Check per-job and per-client limits without recording consumption.
    /// Include `pendingCopies` / `pendingTapeMM` for in-flight staged jobs that have not yet printed.
    public func check(
        clientID: String,
        copies: Int,
        tapeMM: Int,
        pendingCopies: Int = 0,
        pendingTapeMM: Int = 0,
        limits: AgentLimits,
        now: Date = Date()
    ) throws {
        guard !limits.isUnbounded else { return }
        if let maxJobCopies = limits.maxCopiesPerJob, copies > maxJobCopies {
            throw AgentQuotaError.jobCopiesExceeded(clientID: clientID, requested: copies, limit: maxJobCopies)
        }
        if let maxJobTape = limits.maxTapeMMPerJob, tapeMM > maxJobTape {
            throw AgentQuotaError.jobTapeExceeded(clientID: clientID, requestedMM: tapeMM, limitMM: maxJobTape)
        }
        let window = limits.effectiveWindowSeconds
        let current = currentTotals(clientID: clientID, windowSeconds: window, now: now)
        if let maxClientCopies = limits.maxCopiesPerClient {
            let used = current.copies + max(0, pendingCopies)
            if used + copies > maxClientCopies {
                throw AgentQuotaError.clientCopiesExceeded(
                    clientID: clientID,
                    requested: copies,
                    remaining: max(0, maxClientCopies - used),
                    limit: maxClientCopies,
                    windowSeconds: window
                )
            }
        }
        if let maxClientTape = limits.maxTapeMMPerClient {
            let used = current.tapeMM + max(0, pendingTapeMM)
            if used + tapeMM > maxClientTape {
                throw AgentQuotaError.clientTapeExceeded(
                    clientID: clientID,
                    requestedMM: tapeMM,
                    remainingMM: max(0, maxClientTape - used),
                    limitMM: maxClientTape,
                    windowSeconds: window
                )
            }
        }
    }

    /// Atomically validate and reserve quota for a client, returning an event ID
    /// that can be passed to `release(clientID:eventID:)` if the surrounding operation fails.
    @discardableResult
    public func reserve(
        clientID: String,
        copies: Int,
        tapeMM: Int,
        limits: AgentLimits,
        now: Date = Date()
    ) throws -> UUID {
        let id = UUID()
        guard !limits.isUnbounded else { return id }
        if let maxJobCopies = limits.maxCopiesPerJob, copies > maxJobCopies {
            throw AgentQuotaError.jobCopiesExceeded(clientID: clientID, requested: copies, limit: maxJobCopies)
        }
        if let maxJobTape = limits.maxTapeMMPerJob, tapeMM > maxJobTape {
            throw AgentQuotaError.jobTapeExceeded(clientID: clientID, requestedMM: tapeMM, limitMM: maxJobTape)
        }
        let window = limits.effectiveWindowSeconds
        let event = Event(id: id, timestamp: now, copies: max(0, copies), tapeMM: max(0, tapeMM))
        try mutateState(now: now, pruneWindow: window, clientID: clientID) { events in
            let usedCopies = events.reduce(0) { $0 + $1.copies }
            let usedTape = events.reduce(0) { $0 + $1.tapeMM }
            if let maxClientCopies = limits.maxCopiesPerClient, usedCopies + copies > maxClientCopies {
                throw AgentQuotaError.clientCopiesExceeded(
                    clientID: clientID,
                    requested: copies,
                    remaining: max(0, maxClientCopies - usedCopies),
                    limit: maxClientCopies,
                    windowSeconds: window
                )
            }
            if let maxClientTape = limits.maxTapeMMPerClient, usedTape + tapeMM > maxClientTape {
                throw AgentQuotaError.clientTapeExceeded(
                    clientID: clientID,
                    requestedMM: tapeMM,
                    remainingMM: max(0, maxClientTape - usedTape),
                    limitMM: maxClientTape,
                    windowSeconds: window
                )
            }
            events.append(event)
        }
        return id
    }

    /// Roll back a previously reserved quota event (e.g. if ticket insertion fails).
    public func release(clientID: String, eventID: UUID) {
        _ = try? mutateState(now: Date(), pruneWindow: nil, clientID: clientID) { events in
            events.removeAll { $0.id == eventID }
        }
    }

    /// Record confirmed aggregate consumption without re-checking (e.g. after a physical print completes).
    public func record(clientID: String, copies: Int, tapeMM: Int, windowSeconds: Int = AgentLimits.defaultWindowSeconds, now: Date = Date()) throws {
        guard copies > 0 || tapeMM > 0 else { return }
        let event = Event(id: UUID(), timestamp: now, copies: max(0, copies), tapeMM: max(0, tapeMM))
        try mutateState(now: now, pruneWindow: windowSeconds, clientID: clientID) { events in
            events.append(event)
        }
    }

    public func usage(for clientID: String, limits: AgentLimits, now: Date = Date()) -> AgentQuotaUsage {
        let window = limits.effectiveWindowSeconds
        let current = currentTotals(clientID: clientID, windowSeconds: window, now: now)
        return AgentQuotaUsage(
            clientID: clientID,
            copiesUsed: current.copies,
            tapeMMUsed: current.tapeMM,
            remainingCopies: limits.maxCopiesPerClient.map { max(0, $0 - current.copies) },
            remainingTapeMM: limits.maxTapeMMPerClient.map { max(0, $0 - current.tapeMM) },
            windowSeconds: window
        )
    }

    // MARK: Internals

    private func currentTotals(clientID: String, windowSeconds: Int, now: Date) -> (copies: Int, tapeMM: Int) {
        let cutoff = now.addingTimeInterval(-TimeInterval(windowSeconds))
        let events: [Event]
        if let directory = storeDirectory {
            events = (try? withStorageLock(Self.lockURL(in: directory)) {
                let state = try Self.loadFromDisk(directory: directory)
                return state.eventsByClient[clientID] ?? []
            }) ?? []
        } else {
            lock.lock()
            events = eventsByClient[clientID] ?? []
            lock.unlock()
        }
        let active = events.filter { $0.timestamp > cutoff }
        return (active.reduce(0) { $0 + $1.copies }, active.reduce(0) { $0 + $1.tapeMM })
    }

    private func mutateState(
        now: Date,
        pruneWindow: Int?,
        clientID: String,
        _ change: (inout [Event]) throws -> Void
    ) throws {
        if let directory = storeDirectory {
            try withStorageLock(Self.lockURL(in: directory)) {
                var state = try Self.loadFromDisk(directory: directory)
                var events = state.eventsByClient[clientID] ?? []
                if let pruneWindow {
                    let cutoff = now.addingTimeInterval(-TimeInterval(pruneWindow))
                    events.removeAll { $0.timestamp <= cutoff }
                }
                try change(&events)
                if events.isEmpty {
                    state.eventsByClient.removeValue(forKey: clientID)
                } else {
                    state.eventsByClient[clientID] = events
                }
                try Self.saveToDisk(state, directory: directory)
                lock.lock()
                eventsByClient = state.eventsByClient
                lock.unlock()
            }
        } else {
            lock.lock(); defer { lock.unlock() }
            var events = eventsByClient[clientID] ?? []
            if let pruneWindow {
                let cutoff = now.addingTimeInterval(-TimeInterval(pruneWindow))
                events.removeAll { $0.timestamp <= cutoff }
            }
            try change(&events)
            if events.isEmpty {
                eventsByClient.removeValue(forKey: clientID)
            } else {
                eventsByClient[clientID] = events
            }
        }
    }
}
