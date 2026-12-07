// Request/response channel over the BLE byte stream (khromov FrameChannel,
// families/t5080-bt.ts). Replies are reassembled from the length field and
// matched to their request by the echoed command byte at [7]. Input left over
// from earlier exchanges is dropped before each write, like the vendor app.

import Foundation

/// Something that carries bytes to and from the printer: CoreBluetooth on the
/// Mac, an emulator in tests. Received bytes go to `onReceive`, from any thread.
public protocol ByteTransport: AnyObject {
    var onReceive: (([UInt8]) -> Void)? { get set }
    func write(_ data: [UInt8]) async throws
    /// True when the transport itself logs raw transmitted bytes outside `FrameChannel.logger`.
    var logsUnredactedPayloads: Bool { get }
}

public extension ByteTransport {
    var logsUnredactedPayloads: Bool { false }
}

public enum FrameDirection: String, Sendable { case tx = "TX", rx = "RX", note = "--" }

/// Called for every frame written and received, and for notes. Must be cheap.
public typealias FrameLogger = @Sendable (FrameDirection, [UInt8], String) -> Void

public final class FrameChannel: @unchecked Sendable {
    public let transport: ByteTransport
    public var commandTimeoutMs: Int
    public var ackTimeoutMs: Int
    public var logger: FrameLogger?
    /// Whether this channel's logging path can redact sensitive payloads at source.
    /// Set false when sharing an external logging path that cannot guarantee redaction.
    public var canRedactPayloadsAtSource: Bool = true
    /// Pacing sleeps the protocol needs (tests pass a no-op).
    public var sleep: @Sendable (Int) async throws -> Void

    private let lock = NSLock()
    private var reader = FrameReader()
    private var frames: [[UInt8]] = []
    private var received = 0
    private var payloadRedactionDepth = 0

    public init(transport: ByteTransport, commandTimeoutMs: Int = 4000, ackTimeoutMs: Int = 40000,
                sleep: @escaping @Sendable (Int) async throws -> Void = FrameChannel.realSleep) {
        self.transport = transport
        self.commandTimeoutMs = commandTimeoutMs
        self.ackTimeoutMs = ackTimeoutMs
        self.sleep = sleep
        transport.onReceive = { [weak self] chunk in self?.receive(chunk) }
    }

    public static let realSleep: @Sendable (Int) async throws -> Void = { ms in
        if ms > 0 { try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
        if Task.isCancelled { throw E11Error.cancelled }
    }

    private func receive(_ chunk: [UInt8]) {
        lock.lock()
        received += chunk.count
        let got = reader.push(chunk)
        frames += got
        lock.unlock()
        if let logger { for f in got { logger(.rx, f, Cmd.name(f.count > 7 ? f[7] : 0)) } }
    }

    private func clear() {
        lock.lock(); frames.removeAll(); reader.clear(); lock.unlock()
    }

    private func take(_ match: ([UInt8]) -> Bool) -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        while !frames.isEmpty {
            let f = frames.removeFirst()
            if match(f) { return f }
        }
        return nil
    }

    private var receivedCount: Int { lock.lock(); defer { lock.unlock() }; return received }

    public var isRedactingPayloads: Bool {
        lock.lock(); defer { lock.unlock() }
        return payloadRedactionDepth > 0
    }

    public var supportsSensitivePayloadRedaction: Bool {
        canRedactPayloadsAtSource && !transport.logsUnredactedPayloads
    }

    private func adjustPayloadRedaction(_ delta: Int) {
        lock.lock()
        payloadRedactionDepth = max(0, payloadRedactionDepth + delta)
        lock.unlock()
    }

    /// Execute an async operation with source-level payload redaction enabled.
    /// Withholds execution before any frame is sent if this logging path cannot redact at source.
    public func withPayloadRedaction<T>(_ body: () async throws -> T) async throws -> T {
        guard supportsSensitivePayloadRedaction else {
            throw E11Error.device("Sensitive label printing is withheld because this logging path cannot redact payloads at source.")
        }
        adjustPayloadRedaction(1)
        defer { adjustPayloadRedaction(-1) }
        return try await body()
    }

    public func write(_ data: [UInt8], label: String = "", redactLog: Bool = false) async throws {
        if redactLog {
            logger?(.tx, [], label)
        } else {
            logger?(.tx, data, label)
        }
        try await transport.write(data)
    }

    /// Wait for the first frame accepted by `match` (others are dropped); nil on timeout.
    private func next(timeoutMs: Int, _ match: ([UInt8]) -> Bool) async throws -> [UInt8]? {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while true {
            if let f = take(match) { return f }
            if Date() >= deadline { return nil }
            try await Task.sleep(nanoseconds: 1_000_000)
            if Task.isCancelled { throw E11Error.cancelled }
        }
    }

    /// Send a command and wait for the reply echoing it. `retry` sends it once more on a timeout.
    @discardableResult
    public func command(_ cmd: UInt8, _ a: Int = 0, _ b: Int = 0, timeoutMs: Int? = nil, retry: Bool = false) async throws -> [UInt8] {
        for _ in 0..<(retry ? 2 : 1) {
            clear()
            try await write(Frames.command(cmd, a, b), label: "\(Cmd.name(cmd))(\(a), \(b))")
            try await sleep(10)
            if let reply = try await next(timeoutMs: timeoutMs ?? commandTimeoutMs, { $0.count > 7 && $0[7] == cmd }) {
                return reply
            }
        }
        throw E11Error.noResponse(Cmd.name(cmd))
    }

    /// Like `command` but nil instead of throwing on a timeout (marco308's style).
    public func tryCommand(_ cmd: UInt8, _ a: Int = 0, _ b: Int = 0, timeoutMs: Int? = nil) async throws -> [UInt8]? {
        do { return try await command(cmd, a, b, timeoutMs: timeoutMs) } catch E11Error.noResponse { return nil }
    }

    /// Send announced data frames as `pieceSize` writes, 10 ms after each and
    /// `pauseMs` before every piece after the first. With `waitForAck`, any input
    /// after a frame counts as its reply (G15Print), and none within
    /// `ackTimeoutMs` fails the transfer, unless `strictAck` is false (T50/E12
    /// FrameChannel), when a missing reply only costs the wait.
    public func sendFrames(_ frames: [[UInt8]], pieceSize: Int, pauseMs: Int, waitForAck: Bool, strictAck: Bool = true) async throws {
        for (n, f) in frames.enumerated() {
            if Task.isCancelled { throw E11Error.cancelled }
            clear()
            let before = receivedCount
            var o = 0
            while o < f.count {
                if o > 0 && pauseMs > 0 { try await sleep(pauseMs) }
                let redact = isRedactingPayloads
                let label = redact ? "DATA \(n + 1)/\(frames.count) [redacted]" : "DATA \(n + 1)/\(frames.count) @\(o)"
                try await write(Array(f[o..<min(f.count, o + pieceSize)]), label: label, redactLog: redact)
                try await sleep(10)
                o += pieceSize
            }
            if waitForAck {
                let deadline = Date().addingTimeInterval(Double(ackTimeoutMs) / 1000)
                while receivedCount <= before {
                    if Date() >= deadline {
                        if strictAck { throw E11Error.notAcknowledged }
                        break
                    }
                    try await Task.sleep(nanoseconds: 1_000_000)
                    if Task.isCancelled { throw E11Error.cancelled }
                }
            }
        }
    }

    public func note(_ s: String) { logger?(.note, [], s) }
}
