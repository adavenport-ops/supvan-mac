import Foundation
import XCTest
@testable import SupvanCore

private final class LoggingSpyTransport: ByteTransport, @unchecked Sendable {
    let inner = SimulatedPrinter()
    let logsUnredactedPayloads: Bool

    init(logsUnredactedPayloads: Bool) {
        self.logsUnredactedPayloads = logsUnredactedPayloads
    }

    var onReceive: (([UInt8]) -> Void)? {
        get { inner.onReceive }
        set { inner.onReceive = newValue }
    }

    func write(_ data: [UInt8]) async throws {
        try await inner.write(data)
    }
}

final class SensitiveFrameRedactionTests: XCTestCase {
    private func sampleBitmap(lengthMM: Int = 30) -> Bitmap {
        TestPattern.borderAndGrid(lengthMM: lengthMM)
    }

    func testSensitiveJobSendsIdenticalWireBytesAndRedactsLogPayloadsOnESeriesAndG15() async throws {
        for profile in [ProtocolProfile.eSeries, ProtocolProfile.g15] {
            let normalSim = SimulatedPrinter()
            let normalChannel = FrameChannel(transport: normalSim, sleep: { _ in })
            var normalLogs: [(FrameDirection, [UInt8], String)] = []
            normalChannel.logger = { dir, bytes, label in normalLogs.append((dir, bytes, label)) }
            let normalDriver = E11Driver(channel: normalChannel, profile: profile)
            _ = try await normalDriver.handshake()

            let privateSim = SimulatedPrinter()
            let privateChannel = FrameChannel(transport: privateSim, sleep: { _ in })
            var privateLogs: [(FrameDirection, [UInt8], String)] = []
            privateChannel.logger = { dir, bytes, label in privateLogs.append((dir, bytes, label)) }
            let privateDriver = E11Driver(channel: privateChannel, profile: profile)
            _ = try await privateDriver.handshake()

            let bitmap = sampleBitmap(lengthMM: 25)
            let normalJob = PrintJob(pages: [bitmap], copies: 1, density: 5, tape: .continuous, labelLengthMM: 25, sensitive: false)
            let privateJob = PrintJob(pages: [bitmap], copies: 1, density: 5, tape: .continuous, labelLengthMM: 25, sensitive: true)

            try await normalDriver.print(normalJob)
            try await privateDriver.print(privateJob)

            XCTAssertEqual(privateSim.writes, normalSim.writes, "wire bytes must stay bit-for-bit identical for \(profile)")
            XCTAssertEqual(privateSim.buffers, normalSim.buffers, "decoded printer buffers must match for \(profile)")

            // Normal job logs DATA frames with non-empty payload bytes.
            let normalDataLogs = normalLogs.filter { $0.0 == .tx && $0.2.hasPrefix("DATA ") }
            XCTAssertFalse(normalDataLogs.isEmpty)
            XCTAssertTrue(normalDataLogs.allSatisfy { !$0.1.isEmpty })

            // Sensitive job logs DATA entries as redacted with zero bytes.
            let privateDataLogs = privateLogs.filter { $0.0 == .tx && $0.2.hasPrefix("DATA ") }
            XCTAssertEqual(privateDataLogs.count, normalDataLogs.count)
            for entry in privateDataLogs {
                XCTAssertTrue(entry.1.isEmpty, "sensitive DATA log must carry zero bytes for \(profile)")
                XCTAssertTrue(entry.2.contains("[redacted]"), "expected redacted DATA marker: \(entry.2)")
            }

            // Ensure no raw LZMA block sizes or frame payload bytes appear in notes or TX logs.
            let privateNotes = privateLogs.filter { $0.0 == .note }.map(\.2)
            for note in privateNotes {
                XCTAssertFalse(note.contains("blocks ["), "sensitive note must not leak compressed block sizes: \(note)")
            }
            for chunk in normalDataLogs.map(\.1) where chunk.count >= 16 {
                XCTAssertFalse(privateLogs.contains(where: { $0.1 == chunk }), "payload chunk leaked into sensitive log")
            }
            XCTAssertFalse(privateChannel.isRedactingPayloads, "redaction guard must reset after print")
        }
    }

    func testUnredactedSharedLoggingPathWithholdsSensitivePrintBeforeAnyFrame() async throws {
        // Case 1: FrameChannel explicitly marked unable to redact at source.
        let sim1 = SimulatedPrinter()
        let ch1 = FrameChannel(transport: sim1, sleep: { _ in })
        ch1.canRedactPayloadsAtSource = false
        let driver1 = E11Driver(channel: ch1, profile: .eSeries)
        let privateJob = PrintJob(pages: [sampleBitmap(lengthMM: 20)], copies: 1, density: 5, tape: .continuous, labelLengthMM: 20, sensitive: true)
        do {
            try await driver1.print(privateJob)
            XCTFail("Expected sensitive print to be withheld when source redaction is unavailable")
        } catch {
            XCTAssertTrue("\(error)".lowercased().contains("withheld"))
        }
        XCTAssertTrue(sim1.writes.isEmpty, "Zero frames may be sent when redaction is unavailable")

        // Ordinary non-sensitive print still succeeds on that channel.
        let normalJob = PrintJob(pages: [sampleBitmap(lengthMM: 20)], copies: 1, density: 5, tape: .continuous, labelLengthMM: 20, sensitive: false)
        try await driver1.print(normalJob)
        XCTAssertFalse(sim1.writes.isEmpty)

        // Case 2: Transport itself logs raw unredacted payloads outside FrameChannel.
        let leakyTransport = LoggingSpyTransport(logsUnredactedPayloads: true)
        let ch2 = FrameChannel(transport: leakyTransport, sleep: { _ in })
        let driver2 = E11Driver(channel: ch2, profile: .g15)
        do {
            try await driver2.print(privateJob)
            XCTFail("Expected sensitive print to be withheld on a transport with unredacted payload logging")
        } catch {
            XCTAssertTrue("\(error)".lowercased().contains("withheld"))
        }
        XCTAssertTrue(leakyTransport.inner.writes.isEmpty)
    }

    func testSensitiveRedactionRestoresCleanlyAfterCancellationAndReconnect() async throws {
        let sim1 = SimulatedPrinter()
        let lock = NSLock()
        var recorded: [(FrameDirection, [UInt8], String)] = []
        var sleepCalls = 0
        var cancelHandle: Task<Void, Error>?

        let ch1 = FrameChannel(transport: sim1) { _ in
            lock.lock()
            sleepCalls += 1
            let shouldCancel = sleepCalls == 4
            lock.unlock()
            if shouldCancel {
                cancelHandle?.cancel()
                throw E11Error.cancelled
            }
        }
        ch1.logger = { dir, bytes, label in
            lock.lock()
            recorded.append((dir, bytes, label))
            lock.unlock()
        }
        let driver1 = E11Driver(channel: ch1, profile: .eSeries)
        let privateJob = PrintJob(pages: [sampleBitmap(lengthMM: 25)], copies: 1, density: 5, tape: .continuous, labelLengthMM: 25, sensitive: true)

        let task = Task {
            try await driver1.print(privateJob)
        }
        cancelHandle = task
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch {}

        // Redaction guard must have unwound via defer, and zero DATA bytes may have leaked.
        XCTAssertFalse(ch1.isRedactingPayloads)
        lock.lock()
        let snapshot1 = recorded
        lock.unlock()
        for entry in snapshot1 where entry.0 == .tx && entry.2.hasPrefix("DATA ") {
            XCTAssertTrue(entry.1.isEmpty)
            XCTAssertTrue(entry.2.contains("[redacted]"))
        }

        // Simulate disconnect and reconnect with a brand-new FrameChannel & driver.
        let sim2 = SimulatedPrinter()
        let ch2 = FrameChannel(transport: sim2, sleep: { _ in })
        var logs2: [(FrameDirection, [UInt8], String)] = []
        ch2.logger = { dir, bytes, label in logs2.append((dir, bytes, label)) }
        let driver2 = E11Driver(channel: ch2, profile: .eSeries)
        _ = try await driver2.handshake()

        // Print sensitive after reconnect -> still redacted.
        try await driver2.print(privateJob)
        let sensitiveData = logs2.filter { $0.0 == .tx && $0.2.hasPrefix("DATA ") }
        XCTAssertFalse(sensitiveData.isEmpty)
        XCTAssertTrue(sensitiveData.allSatisfy { $0.1.isEmpty && $0.2.contains("[redacted]") })

        // Ordinary print afterward -> normal frame logging works again.
        logs2.removeAll()
        let normalJob = PrintJob(pages: [sampleBitmap(lengthMM: 25)], copies: 1, density: 5, tape: .continuous, labelLengthMM: 25, sensitive: false)
        try await driver2.print(normalJob)
        let normalData = logs2.filter { $0.0 == .tx && $0.2.hasPrefix("DATA ") }
        XCTAssertFalse(normalData.isEmpty)
        XCTAssertTrue(normalData.allSatisfy { !$0.1.isEmpty && !$0.2.contains("[redacted]") })
    }
}
