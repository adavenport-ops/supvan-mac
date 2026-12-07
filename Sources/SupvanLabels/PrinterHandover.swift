// Local Bluetooth contention arbiter and read-only cached printer telemetry.
// Coordinates exclusive printer ownership between Supvan Print, supvan-mcp and
// CLI/bridge callers without simultaneous BLE connections. Pure Foundation +
// POSIX flock so it compiles and tests on both macOS and Linux.

import Foundation
import SupvanCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

// MARK: - Cached Read-Only Telemetry

public struct CachedTapeTelemetry: Codable, Equatable, Sendable {
    public let kind: TapeKind
    public let widthMM: Int
    public let lengthMM: Int
    public let gapMM: Int
    public let labelId: Int
    public let remaining: Int?

    public init(kind: TapeKind, widthMM: Int, lengthMM: Int, gapMM: Int, labelId: Int, remaining: Int? = nil) {
        self.kind = kind
        self.widthMM = widthMM
        self.lengthMM = lengthMM
        self.gapMM = gapMM
        self.labelId = labelId
        self.remaining = remaining
    }

    public init(_ info: TapeInfo) {
        self.init(kind: info.kind, widthMM: info.widthMM, lengthMM: info.lengthMM,
                  gapMM: info.gapMM, labelId: info.labelId, remaining: info.remaining)
    }
}

/// Read-only cached status snapshot published whenever a client talks to the printer.
/// Contains no credentials or print artwork.
public struct PrinterTelemetry: Codable, Equatable, Sendable {
    public let printerName: String?
    public let model: String?
    public let firmware: Int?
    public let tape: CachedTapeTelemetry?
    public let batteryLevel: Int?
    public let batteryVolts: Double?
    public let charging: Bool
    public let errors: [String]
    public let warnings: [String]
    public let connected: Bool
    public let owner: String?
    public let source: String
    public let observedAt: Date

    public init(printerName: String?,
                model: String?,
                firmware: Int?,
                tape: CachedTapeTelemetry?,
                batteryLevel: Int?,
                batteryVolts: Double?,
                charging: Bool,
                errors: [String],
                warnings: [String],
                connected: Bool,
                owner: String?,
                source: String,
                observedAt: Date = Date()) {
        self.printerName = printerName
        self.model = model
        self.firmware = firmware
        self.tape = tape
        self.batteryLevel = batteryLevel
        self.batteryVolts = batteryVolts
        self.charging = charging
        self.errors = errors
        self.warnings = warnings
        self.connected = connected
        self.owner = owner
        self.source = source
        self.observedAt = observedAt
    }

    public static func from(printerName: String?,
                            info: PrinterInfo?,
                            status: PrinterStatus?,
                            tape: TapeInfo?,
                            connected: Bool,
                            owner: String?,
                            source: String,
                            observedAt: Date = Date()) -> PrinterTelemetry {
        let effectiveStatus = status ?? info?.status
        let effectiveTape = tape ?? info?.tape
        return PrinterTelemetry(
            printerName: printerName,
            model: info?.deviceName,
            firmware: info?.firmware,
            tape: effectiveTape.map(CachedTapeTelemetry.init),
            batteryLevel: effectiveStatus?.batteryLevel,
            batteryVolts: effectiveStatus?.batteryVolts,
            charging: effectiveStatus?.charging ?? false,
            errors: effectiveStatus?.errors ?? [],
            warnings: effectiveStatus?.displayWarnings ?? [],
            connected: connected,
            owner: owner,
            source: source,
            observedAt: observedAt
        )
    }

    public func formattedSummary(now: Date = Date()) -> String {
        let ageSeconds = max(0, Int(now.timeIntervalSince(observedAt).rounded()))
        var lines: [String] = []
        lines.append("Cached printer telemetry (read-only, last seen \(ageSeconds) s ago via \(source))")
        lines.append("Model: \(model ?? printerName ?? "unknown"), firmware \(firmware.map(String.init) ?? "unknown")")
        lines.append("Connection: \(connected ? "active" : "idle/disconnected")\(owner.map { " (owner: \($0))" } ?? "")")
        if let t = tape {
            lines.append("Tape: \(t.kind.rawValue) \(t.widthMM) x \(t.lengthMM) mm, gap \(t.gapMM) mm, id \(t.labelId)")
        } else {
            lines.append("Tape: not reported")
        }
        lines.append("Battery: \(batteryLevel.map { "\($0)/4" } ?? "unknown")\(batteryVolts.map { String(format: " (%.2f V)", $0) } ?? "")\(charging ? ", charging" : "")")
        lines += errors.map { "Error: \($0)" }
        lines += warnings.map { "Warning: \($0)" }
        lines.append("Observed at: \(BridgeISO8601.format(observedAt))")
        return lines.joined(separator: "\n")
    }
}

public struct PrinterTelemetryStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("printer-telemetry.json") }
    private var lockFile: URL { directory.appendingPathComponent("printer-telemetry.lock") }

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: PrinterTelemetryStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PrinterTelemetryStore(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    public func load() -> PrinterTelemetry? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PrinterTelemetry.self, from: data)
    }

    public func save(_ telemetry: PrinterTelemetry) throws {
        try withStorageLock(lockFile) {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(telemetry).write(to: file, options: .atomic)
        }
    }
}

// MARK: - Local Exclusive Printer Lease & Handover Arbiter

public enum PrinterHandoverError: Error, Equatable, CustomStringConvertible {
    case busy(owner: String?, reason: String?)
    case lockFailed(String)

    public var description: String {
        switch self {
        case .busy(let owner, let reason):
            let holder = owner ?? "another local client"
            if let reason, !reason.isEmpty {
                return "Printer is currently in use by \(holder) (\(reason)). Wait for it to finish and try again."
            }
            return "Printer is currently in use by \(holder). Wait for it to finish and try again."
        case .lockFailed(let detail):
            return "Could not coordinate exclusive printer access: \(detail)"
        }
    }
}

public struct PrinterLeaseOwner: Codable, Equatable, Sendable {
    public let token: UUID
    public let owner: String
    public let reason: String
    public let pid: Int32
    public let acquiredAt: Date

    public init(token: UUID = UUID(), owner: String, reason: String, pid: Int32 = ProcessInfo.processInfo.processIdentifier, acquiredAt: Date = Date()) {
        self.token = token
        self.owner = owner
        self.reason = reason
        self.pid = pid
        self.acquiredAt = acquiredAt
    }
}

public struct PrinterYieldRequest: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let requester: String
    public let reason: String
    public let requestedAt: Date
    public let expiresAt: Date

    public init(requestID: UUID = UUID(), requester: String, reason: String, requestedAt: Date, expiresAt: Date) {
        self.requestID = requestID
        self.requester = requester
        self.reason = reason
        self.requestedAt = requestedAt
        self.expiresAt = expiresAt
    }

    public func isActive(at now: Date) -> Bool {
        expiresAt > now
    }
}

/// Exclusive handle on the local printer link. Releasing unlocks the POSIX flock
/// immediately; `deinit` also guarantees release if dropped.
public final class PrinterLease: @unchecked Sendable {
    public let owner: PrinterLeaseOwner
    private let lock = NSLock()
    private var fd: Int32
    private var released = false
    private let onBeforeUnlock: @Sendable (UUID) -> Void
    private let onAfterUnlock: @Sendable () -> Void

    init(owner: PrinterLeaseOwner,
         fd: Int32,
         onBeforeUnlock: @escaping @Sendable (UUID) -> Void,
         onAfterUnlock: @escaping @Sendable () -> Void) {
        self.owner = owner
        self.fd = fd
        self.onBeforeUnlock = onBeforeUnlock
        self.onAfterUnlock = onAfterUnlock
    }

    public func release() {
        lock.lock()
        guard !released else { lock.unlock(); return }
        released = true
        let descriptor = fd
        fd = -1
        lock.unlock()

        if descriptor >= 0 {
            onBeforeUnlock(owner.token)
            _ = flock(descriptor, LOCK_UN)
            _ = close(descriptor)
        }
        onAfterUnlock()
    }

    deinit {
        release()
    }
}

/// Serialises Bluetooth / printer ownership across Supvan Print, local `supvan-mcp`,
/// CLI and approved bridge prints using POSIX `flock` + yield-request handover.
public final class PrinterHandoverCoordinator: @unchecked Sendable {
    public static let handoverRequestedNotification = Notification.Name("dev.adavenport.supvan-mac.handoverRequested")
    public static let handoverReleasedNotification = Notification.Name("dev.adavenport.supvan-mac.handoverReleased")

    public let directory: URL
    public let telemetryStore: PrinterTelemetryStore
    private let lockFile: URL
    private let ownerFile: URL
    private let yieldFile: URL

    private struct YieldHook {
        let holderID: UUID
        let onYieldRequest: @Sendable (PrinterYieldRequest) async -> Void
        let onHandoverReleased: @Sendable () async -> Void
    }

    private static let registryLock = NSLock()
    private static var holdersByDirectory: [String: [UUID: YieldHook]] = [:]

    private let holderID = UUID()
    private var directoryKey: String { directory.standardizedFileURL.path }

    public init(directory: URL) {
        self.directory = directory
        self.telemetryStore = PrinterTelemetryStore(directory: directory)
        self.lockFile = directory.appendingPathComponent("ble-handover.lock")
        self.ownerFile = directory.appendingPathComponent("ble-owner.json")
        self.yieldFile = directory.appendingPathComponent("ble-yield-request.json")
    }

    deinit {
        unregisterHolder()
    }

    public static var applicationDefault: PrinterHandoverCoordinator {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PrinterHandoverCoordinator(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    /// Register an active holder (such as `AppModel`) so in-process and cross-process
    /// peers using the same coordination directory can politely ask an idle connection
    /// to yield, and restore once released.
    public func registerHolder(onYieldRequest: @escaping @Sendable (PrinterYieldRequest) async -> Void,
                               onHandoverReleased: @escaping @Sendable () async -> Void) {
        Self.registryLock.lock()
        Self.holdersByDirectory[directoryKey, default: [:]][holderID] = YieldHook(
            holderID: holderID,
            onYieldRequest: onYieldRequest,
            onHandoverReleased: onHandoverReleased
        )
        Self.registryLock.unlock()
    }

    public func unregisterHolder() {
        Self.registryLock.lock()
        Self.holdersByDirectory[directoryKey]?.removeValue(forKey: holderID)
        if Self.holdersByDirectory[directoryKey]?.isEmpty == true {
            Self.holdersByDirectory.removeValue(forKey: directoryKey)
        }
        Self.registryLock.unlock()
    }

    /// Attempt a non-blocking exclusive lease immediately. Returns nil if another client currently holds the printer.
    public func tryAcquire(owner: String, reason: String) throws -> PrinterLease? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(lockFile.path, O_RDWR | O_CREAT, 0o600)
        guard fd >= 0 else {
            throw PrinterHandoverError.lockFailed(String(cString: strerror(errno)))
        }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            _ = close(fd)
            if err == EWOULDBLOCK || err == EAGAIN {
                return nil
            }
            throw PrinterHandoverError.lockFailed(String(cString: strerror(err)))
        }
        let record = PrinterLeaseOwner(owner: owner, reason: reason)
        writeOwner(record)
        return makeLease(record: record, fd: fd)
    }

    /// Acquire exclusive printer access, asking any idle holder to yield first.
    /// Waits up to `timeout` seconds with short backoff; never allows simultaneous ownership.
    public func acquire(owner: String, reason: String, timeout: TimeInterval = 10, pollIntervalMs: UInt64 = 30) async throws -> PrinterLease {
        if let immediate = try tryAcquire(owner: owner, reason: reason) {
            return immediate
        }

        let now = Date()
        let deadline = now.addingTimeInterval(max(0.1, timeout))
        let request = PrinterYieldRequest(requester: owner, reason: reason, requestedAt: now, expiresAt: deadline)
        writeYieldRequest(request)
        postDistributedNotification(Self.handoverRequestedNotification)

        let hooks = registeredHooks()
        for hook in hooks {
            Task { await hook.onYieldRequest(request) }
        }

        defer { clearYieldRequest(ifMatches: request.requestID) }

        while Date() < deadline {
            try Task.checkCancellation()
            if let lease = try tryAcquire(owner: owner, reason: reason) {
                return lease
            }
            try await Task.sleep(nanoseconds: max(5, pollIntervalMs) * 1_000_000)
        }

        if let lease = try tryAcquire(owner: owner, reason: reason) {
            return lease
        }
        let active = currentOwner()
        throw PrinterHandoverError.busy(owner: active?.owner, reason: active?.reason)
    }

    /// Run an exclusive printer operation and guarantee lease release on both completion and error.
    public func withExclusiveAccess<T>(owner: String, reason: String, timeout: TimeInterval = 10,
                                       operation: () async throws -> T) async throws -> T {
        let lease = try await acquire(owner: owner, reason: reason, timeout: timeout)
        defer { lease.release() }
        return try await operation()
    }

    /// Returns the active owner if the lock is genuinely held right now (crash-safe: stale files return nil).
    public func currentOwner() -> PrinterLeaseOwner? {
        guard isLockedByAnyHolder() else { return nil }
        guard let data = try? Data(contentsOf: ownerFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(PrinterLeaseOwner.self, from: data)
    }

    /// Returns an active cross-process yield request if another client is waiting for the printer.
    public func pendingYieldRequest(now: Date = Date()) -> PrinterYieldRequest? {
        guard let data = try? Data(contentsOf: yieldFile) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let request = try? decoder.decode(PrinterYieldRequest.self, from: data),
              request.isActive(at: now) else { return nil }
        return request
    }

    private func isLockedByAnyHolder() -> Bool {
        let fd = open(lockFile.path, O_RDWR)
        guard fd >= 0 else { return false }
        defer { _ = close(fd) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 {
            _ = flock(fd, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK || errno == EAGAIN
    }

    private func makeLease(record: PrinterLeaseOwner, fd: Int32) -> PrinterLease {
        PrinterLease(
            owner: record,
            fd: fd,
            onBeforeUnlock: { [weak self] token in
                self?.clearOwner(ifMatches: token)
            },
            onAfterUnlock: { [weak self] in
                guard let self else { return }
                guard self.pendingYieldRequest() == nil else { return }
                self.postDistributedNotification(Self.handoverReleasedNotification)
                for hook in self.registeredHooks() {
                    Task { await hook.onHandoverReleased() }
                }
            }
        )
    }

    private func registeredHooks(excluding excludedHolderID: UUID? = nil) -> [YieldHook] {
        Self.registryLock.lock()
        defer { Self.registryLock.unlock() }
        let all = Array(Self.holdersByDirectory[directoryKey]?.values ?? [:].values)
        guard let excludedHolderID else { return all }
        return all.filter { $0.holderID != excludedHolderID }
    }

    private func writeOwner(_ record: PrinterLeaseOwner) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try? encoder.encode(record).write(to: ownerFile, options: .atomic)
    }

    private func clearOwner(ifMatches token: UUID) {
        if let data = try? Data(contentsOf: ownerFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let existing = try? decoder.decode(PrinterLeaseOwner.self, from: data), existing.token != token {
                return
            }
        }
        try? FileManager.default.removeItem(at: ownerFile)
    }

    private func writeYieldRequest(_ request: PrinterYieldRequest) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? encoder.encode(request).write(to: yieldFile, options: .atomic)
    }

    private func clearYieldRequest(ifMatches id: UUID) {
        if let data = try? Data(contentsOf: yieldFile) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            if let existing = try? decoder.decode(PrinterYieldRequest.self, from: data), existing.requestID != id {
                return
            }
        }
        try? FileManager.default.removeItem(at: yieldFile)
    }

    private func postDistributedNotification(_ name: Notification.Name) {
        #if os(macOS)
        DistributedNotificationCenter.default().postNotificationName(
            name, object: directory.path, userInfo: nil, deliverImmediately: true
        )
        #endif
    }
}
