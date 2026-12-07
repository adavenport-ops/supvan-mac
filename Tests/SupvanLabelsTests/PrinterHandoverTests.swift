import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class PrinterHandoverTests: XCTestCase {
    private func makeDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-handover-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testExclusiveLeaseSerialisesAccessAndYieldsIdleHolder() async throws {
        let dir = try makeDirectory()
        let coordinator = PrinterHandoverCoordinator(directory: dir)

        let holderLease = try XCTUnwrap(try coordinator.tryAcquire(owner: "Supvan Print", reason: "interactive"))
        XCTAssertEqual(coordinator.currentOwner()?.owner, "Supvan Print")
        // Second immediate acquisition fails while held.
        XCTAssertNil(try coordinator.tryAcquire(owner: "supvan-mcp", reason: "confirm_print"))

        let yieldExpectation = expectation(description: "Idle holder yields")
        let restoreExpectation = expectation(description: "Holder notified on release")
        let leaseBox = LeaseBox(holderLease)

        coordinator.registerHolder(
            onYieldRequest: { request in
                XCTAssertEqual(request.requester, "supvan-mcp")
                leaseBox.release()
                yieldExpectation.fulfill()
            },
            onHandoverReleased: {
                restoreExpectation.fulfill()
            }
        )

        let mcpLease = try await coordinator.acquire(owner: "supvan-mcp", reason: "confirm_print", timeout: 2)
        await fulfillment(of: [yieldExpectation], timeout: 2)
        XCTAssertEqual(coordinator.currentOwner()?.owner, "supvan-mcp")
        mcpLease.release()
        await fulfillment(of: [restoreExpectation], timeout: 2)
        XCTAssertNil(coordinator.currentOwner())
    }

    func testBusyHolderBlocksSecondOwnerWithoutSimultaneousOwnership() async throws {
        let dir = try makeDirectory()
        let coordinator = PrinterHandoverCoordinator(directory: dir)

        let activeLease = try XCTUnwrap(try coordinator.tryAcquire(owner: "Supvan Print", reason: "printing"))
        defer { activeLease.release() }

        // Holder refuses to yield (actively printing).
        coordinator.registerHolder(onYieldRequest: { _ in }, onHandoverReleased: {})

        do {
            _ = try await coordinator.acquire(owner: "supvan-mcp", reason: "confirm_print", timeout: 0.2, pollIntervalMs: 20)
            XCTFail("Expected PrinterHandoverError.busy")
        } catch let error as PrinterHandoverError {
            XCTAssertEqual(error, .busy(owner: "Supvan Print", reason: "printing"))
        }
        XCTAssertEqual(coordinator.currentOwner()?.owner, "Supvan Print")
    }

    func testCachedTelemetryRoundTripAndFormatting() throws {
        let dir = try makeDirectory()
        let store = PrinterTelemetryStore(directory: dir)
        XCTAssertNil(store.load())

        let observed = Date(timeIntervalSince1970: 1_800_000_000)
        let telemetry = PrinterTelemetry(
            printerName: "E11-001",
            model: "G15",
            firmware: 12,
            tape: CachedTapeTelemetry(kind: .continuous, widthMM: 15, lengthMM: 0, gapMM: 0, labelId: 21930, remaining: 5000),
            batteryLevel: 3,
            batteryVolts: 3.92,
            charging: false,
            errors: [],
            warnings: [],
            connected: true,
            owner: "Supvan Print",
            source: "Supvan Print",
            observedAt: observed
        )
        try store.save(telemetry)
        let loaded = try XCTUnwrap(store.load())
        XCTAssertEqual(loaded, telemetry)

        let summary = loaded.formattedSummary(now: observed.addingTimeInterval(12))
        XCTAssertTrue(summary.contains("last seen 12 s ago"))
        XCTAssertTrue(summary.contains("Model: G15, firmware 12"))
        XCTAssertTrue(summary.contains("continuous 15 x 0 mm"))
        XCTAssertTrue(summary.contains("Battery: 3/4 (3.92 V)"))
    }
}

private final class LeaseBox: @unchecked Sendable {
    private let lock = NSLock()
    private var lease: PrinterLease?
    init(_ lease: PrinterLease) { self.lease = lease }
    func release() {
        lock.lock()
        let current = lease
        lease = nil
        lock.unlock()
        current?.release()
    }
}
