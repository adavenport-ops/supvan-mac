import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

final class SensitiveAndAgentLimitsTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-sensitive-labels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testSensitivePatternDetectionFlagsFakeCanariesAndIgnoresOrdinaryLabels() {
        XCTAssertNotNil(SensitiveLabel.detectSensitivePattern(
            qr: "WIFI:T:WPA;S:FAKE_NET_42;P:FAKE_WIFI_PASS_9xK2;;"
        ))
        XCTAssertNotNil(SensitiveLabel.detectSensitivePattern(
            fields: ["ssid": "FAKE_NET_42", "password": "FAKE_WIFI_PASS_9xK2"],
            templateName: "Wi-Fi QR"
        ))
        XCTAssertNotNil(SensitiveLabel.detectSensitivePattern(
            text: "Safe PIN: 482910"
        ))
        XCTAssertNotNil(SensitiveLabel.detectSensitivePattern(
            qr: "otpauth://totp/Example:fake?secret=FAKEBASE32KEY"
        ))

        XCTAssertNil(SensitiveLabel.detectSensitivePattern(text: "Red lentils\nPantry"))
        XCTAssertNil(SensitiveLabel.detectSensitivePattern(
            text: "HDMI 1",
            fields: ["name": "HDMI 1", "owner": "Desk"],
            templateName: "Asset tag"
        ))
    }

    func testRendererAndScanPreflightRedactPrivateTextGlyphsAndQRPayloads() throws {
        let canaryText = "FAKE_SECRET_TEXT_8qR4_OVERFLOW_CANARY"
        let canaryGlyph = "☆"
        let canaryQR = "WIFI:T:WPA;S:FAKE_NET_42;P:FAKE_QR_SECRET_7mQ9;;"

        let template = Template(name: "Sensitive test", lengthMM: 40, elements: [
            .text(.init(x: 4, y: 4, w: 60, h: 20, text: "\(canaryGlyph)\(canaryText)", size: 24, fit: false)),
            .qr(.init(x: 100, y: 4, size: 88, data: canaryQR, ecc: "L")),
        ])

        let redactedRender = try Renderer.render(template, redactWarnings: true)
        XCTAssertFalse(redactedRender.warnings.isEmpty)
        for warning in redactedRender.warnings {
            XCTAssertFalse(warning.contains(canaryText), "redacted warning leaked text: \(warning)")
            XCTAssertFalse(warning.contains("FAKE_SECRET"), "redacted warning leaked prefix: \(warning)")
            XCTAssertFalse(warning.contains(canaryGlyph), "redacted warning leaked glyph: \(warning)")
            XCTAssertTrue(warning.contains("redacted"), "expected redacted notice: \(warning)")
        }

        let decoder = ClosureBarcodeDecoder(engineName: "MockDecoder") { _ in
            [ScanPreflight.DecodedCode(kind: .qr, payload: canaryQR)]
        }
        let report = try ScanPreflight.evaluate(template: template, profile: .eSeries, decoder: decoder, redacted: true)
        XCTAssertTrue(report.hasCodes)
        XCTAssertFalse(report.summary.contains(canaryQR))
        for warning in report.warnings {
            XCTAssertFalse(warning.contains(canaryQR))
            XCTAssertFalse(warning.contains("FAKE_QR_SECRET"))
        }
        for finding in report.findings {
            XCTAssertFalse(finding.detail.contains(canaryQR))
            XCTAssertNil(finding.expectedPayload)
            XCTAssertNil(finding.rawDecodedPayload)
            XCTAssertNil(finding.bloomDecodedPayload)
        }
        for expected in report.expectedCodes {
            XCTAssertEqual(expected.payload, "[redacted]")
        }
        for decoded in report.evidence?.rawDecoded ?? [] {
            XCTAssertEqual(decoded.payload, "[redacted]")
        }

        // Also test mismatch branch with redaction.
        let mismatchDecoder = ClosureBarcodeDecoder(engineName: "MockDecoder") { _ in
            [ScanPreflight.DecodedCode(kind: .qr, payload: "FAKE_WRONG_DECODE_1zX3")]
        }
        let mismatchReport = try ScanPreflight.evaluate(template: template, profile: .eSeries, decoder: mismatchDecoder, redacted: true)
        XCTAssertEqual(mismatchReport.status, .fail)
        for finding in mismatchReport.findings {
            XCTAssertFalse(finding.detail.contains(canaryQR))
            XCTAssertFalse(finding.detail.contains("FAKE_WRONG_DECODE_1zX3"))
        }
    }

    func testAgentLimitsValidationAndScopedQuotasAcrossClientsAndRestart() throws {
        XCTAssertThrowsError(try AgentLimits(maxCopiesPerJob: 0).validate())
        XCTAssertThrowsError(try AgentLimits(maxTapeMMPerJob: -1).validate())
        XCTAssertThrowsError(try AgentLimits(maxCopiesPerClient: 0).validate())
        XCTAssertThrowsError(try AgentLimits(maxTapeMMPerClient: 0).validate())
        XCTAssertThrowsError(try AgentLimits(windowSeconds: 0).validate())
        XCTAssertThrowsError(try AgentLimits(windowSeconds: AgentLimits.maxWindowSeconds + 1).validate())
        XCTAssertNoThrow(try AgentLimits(maxCopiesPerJob: 5, maxTapeMMPerJob: 300, maxCopiesPerClient: 10, maxTapeMMPerClient: 600, windowSeconds: 3600).validate())

        let dir = try makeTempDir()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let limits = AgentLimits(maxCopiesPerJob: 4, maxTapeMMPerJob: 200, maxCopiesPerClient: 6, maxTapeMMPerClient: 300, windowSeconds: 3600)
        let tracker = AgentQuotaTracker(directory: dir)

        // Per-job caps reject immediately without consuming client allowance.
        XCTAssertThrowsError(try tracker.reserve(clientID: "agent-a", copies: 5, tapeMM: 100, limits: limits, now: t0)) { err in
            XCTAssertEqual(err as? AgentQuotaError, .jobCopiesExceeded(clientID: "agent-a", requested: 5, limit: 4))
        }
        XCTAssertThrowsError(try tracker.reserve(clientID: "agent-a", copies: 2, tapeMM: 250, limits: limits, now: t0)) { err in
            XCTAssertEqual(err as? AgentQuotaError, .jobTapeExceeded(clientID: "agent-a", requestedMM: 250, limitMM: 200))
        }
        XCTAssertEqual(tracker.usage(for: "agent-a", limits: limits, now: t0).copiesUsed, 0)

        // Reserve within cap, then test rollback.
        let rolledBack = try tracker.reserve(clientID: "agent-a", copies: 3, tapeMM: 150, limits: limits, now: t0)
        XCTAssertEqual(tracker.usage(for: "agent-a", limits: limits, now: t0).copiesUsed, 3)
        tracker.release(clientID: "agent-a", eventID: rolledBack)
        XCTAssertEqual(tracker.usage(for: "agent-a", limits: limits, now: t0).copiesUsed, 0)

        // Reserve 4 copies / 200 mm for agent-a.
        _ = try tracker.reserve(clientID: "agent-a", copies: 4, tapeMM: 200, limits: limits, now: t0)
        // Next request of 3 copies exceeds remaining 2 copies for agent-a.
        XCTAssertThrowsError(try tracker.reserve(clientID: "agent-a", copies: 3, tapeMM: 90, limits: limits, now: t0)) { err in
            XCTAssertEqual(err as? AgentQuotaError, .clientCopiesExceeded(clientID: "agent-a", requested: 3, remaining: 2, limit: 6, windowSeconds: 3600))
        }
        // Request of 2 copies / 120 mm exceeds remaining 100 mm tape for agent-a.
        XCTAssertThrowsError(try tracker.reserve(clientID: "agent-a", copies: 2, tapeMM: 120, limits: limits, now: t0)) { err in
            XCTAssertEqual(err as? AgentQuotaError, .clientTapeExceeded(clientID: "agent-a", requestedMM: 120, remainingMM: 100, limitMM: 300, windowSeconds: 3600))
        }

        // Client B is completely isolated from Client A.
        _ = try tracker.reserve(clientID: "agent-b", copies: 4, tapeMM: 200, limits: limits, now: t0)
        XCTAssertEqual(tracker.usage(for: "agent-b", limits: limits, now: t0).copiesUsed, 4)

        // Persistence across restart: a fresh tracker on the same directory remembers consumption.
        let restarted = AgentQuotaTracker(directory: dir)
        XCTAssertEqual(restarted.usage(for: "agent-a", limits: limits, now: t0.addingTimeInterval(60)).copiesUsed, 4)
        XCTAssertEqual(restarted.usage(for: "agent-a", limits: limits, now: t0.addingTimeInterval(60)).tapeMMUsed, 200)

        // Window expiry frees the allowance cleanly.
        let afterWindow = t0.addingTimeInterval(3601)
        XCTAssertEqual(restarted.usage(for: "agent-a", limits: limits, now: afterWindow).copiesUsed, 0)
        _ = try restarted.reserve(clientID: "agent-a", copies: 4, tapeMM: 200, limits: limits, now: afterWindow)
    }

    func testBridgeContractSensitiveImmutabilityAndRedactedJournal() throws {
        let dir = try makeTempDir()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let bitmap = TestPattern.borderAndGrid(lengthMM: 30)
        let canary = "FAKE_BRIDGE_SECRET_4pL8"

        let sensitiveTicket = try BridgeTicket.make(
            name: canary,
            lengthMM: 30,
            copies: 2,
            tape: .continuous,
            expiresAt: now.addingTimeInterval(600),
            bitmap: bitmap,
            sensitive: true
        )
        XCTAssertTrue(sensitiveTicket.sensitive)
        XCTAssertEqual(sensitiveTicket.name, SensitiveLabel.redactedDisplayName)
        XCTAssertFalse(sensitiveTicket.wireRepresentation().name.contains(canary))
        XCTAssertEqual(sensitiveTicket.wireRepresentation().sensitive, true)

        // Flipping sensitive flag fails immutable field comparison.
        let mutated = BridgeTicket(
            id: sensitiveTicket.id,
            name: sensitiveTicket.name,
            lengthMM: sensitiveTicket.lengthMM,
            copies: sensitiveTicket.copies,
            tape: sensitiveTicket.tape,
            expiresAt: sensitiveTicket.expiresAt,
            dots: sensitiveTicket.dots,
            bitmap: sensitiveTicket.bitmap,
            digest: sensitiveTicket.digest,
            sensitive: false
        )
        XCTAssertFalse(sensitiveTicket.matchesImmutableFields(of: mutated))

        // Journal persists zero canary text and zero raster bits.
        let store = BridgeJournalStore(directory: dir)
        try store.update { journal in
            journal[sensitiveTicket.id] = BridgeJournalEntry(ticket: sensitiveTicket, phase: .claimed(completedCopies: 0), updatedAt: now)
        }
        let rawJournal = try String(contentsOf: dir.appendingPathComponent("bridge-journal.json"), encoding: .utf8)
        XCTAssertFalse(rawJournal.contains(canary))
        XCTAssertFalse(rawJournal.contains(sensitiveTicket.dots.bits))
        XCTAssertTrue(rawJournal.contains(SensitiveLabel.redactedDisplayName))
    }
}
