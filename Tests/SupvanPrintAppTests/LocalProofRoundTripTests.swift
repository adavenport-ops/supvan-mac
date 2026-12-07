#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import SupvanMCP
import SupvanPreview
@testable import SupvanPrintApp
import XCTest

@MainActor
final class LocalProofRoundTripTests: XCTestCase {
    func testPantryProofReachesSimulatorOnlyAfterApprovalAndCannotReplay() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let previewToken = UUID().uuidString, bridgeToken = UUID().uuidString
        let verifier = StaticTokenVerifier(credentials: [
            CredentialRecord(id: "studio", tenant: "kitchen", sha256: PreviewCrypto.sha256Hex(Data(previewToken.utf8)), scopes: [.preview]),
            CredentialRecord(id: "mac", tenant: "kitchen", sha256: PreviewCrypto.sha256Hex(Data(bridgeToken.utf8)), scopes: [.bridge])
        ])
        let service = try PreviewService(config: PreviewConfig(port: 0, verifier: verifier))
        let listener = LoopbackServer(service: service)
        _ = try listener.start()
        defer { listener.stop() }

        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func call(_ name: String, _ args: JSON) async throws -> [JSON] {
            var request = URLRequest(url: try XCTUnwrap(URL(string: service.baseURL + "/mcp")))
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue("Bearer " + previewToken, forHTTPHeaderField: "Authorization")
            let rpc: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call",
                             "params": ["name": .string(name), "arguments": args]]
            request.httpBody = rpc.serialized()
            let (data, response) = try await session.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            let reply = try JSON.parse(data)
            XCTAssertNotEqual(reply["result"]?["isError"], true)
            return try XCTUnwrap(reply["result"]?["content"]?.array)
        }
        let staged = try await call("stage_remote_job", ["description": "A label reading “Red lentils” with “Dry goods” below.", "length_mm": 45])
        let stageInfo = try JSON.parse(Data(try XCTUnwrap(staged.first?["text"]?.string).utf8))
        let id = try XCTUnwrap(stageInfo["jobs"]?.array?.first?["id"]?.string)
        let emulator = SimulatedPrinter()
        let model = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: directory), handover: PrinterHandoverCoordinator(directory: directory),
                             bridgeCredentialStore: InMemoryBridgeCredentialStore(),
                             bridgeJournalStore: BridgeJournalStore(directory: directory))
        model.forceSimulator = true
        try model.configureBridge(urlString: service.baseURL, credential: bridgeToken, save: false)
        await model.pollBridgeNow()
        let job = try XCTUnwrap(stageInfo["jobs"]?.array?.first)
        let url = try XCTUnwrap(URL(string: try XCTUnwrap(job["handoffURL"]?.string)))
        guard case .importProof(let reference, let digest) = AppLink(url) else { return XCTFail("Invalid proof link") }
        await model.openBridgeProof(reference, digest: digest)
        XCTAssertEqual(model.linkedProofID?.uuidString.lowercased(), id)
        let sharing = try await call("create_share_link", ["job_id": .string(id), "kind": "handoff"])
        let share = try JSON.parse(Data(try XCTUnwrap(sharing.first?["text"]?.string).utf8))
        let transferURL = try XCTUnwrap(URL(string: try XCTUnwrap(share["url"]?.string)))
        guard case .importProof(let transfer, let transferDigest) = AppLink(transferURL) else { return XCTFail("Invalid transfer link") }
        await model.openBridgeProof(transfer, digest: String(repeating: "0", count: 64))
        XCTAssertNil(model.linkedProofID)
        await model.openBridgeProof(transfer, digest: transferDigest)
        let ticket = try XCTUnwrap(model.bridgeTickets.first)
        XCTAssertEqual(ticket.id, model.linkedProofID)
        await model.openBridgeProof(transfer, digest: transferDigest)
        XCTAssertNil(model.linkedProofID)
        XCTAssertNotEqual(ticket.id.uuidString.lowercased(), id.lowercased())
        XCTAssertEqual(ticket.lengthMM, 45)
        XCTAssertEqual(ticket.digest, stageInfo["jobs"]?.array?.first?["digest"]?.string)
        XCTAssertTrue(emulator.writes.isEmpty)
        await model.connect(simulator: emulator)
        defer { model.disconnect() }
        let result = await model.approveAndPrintBridgeTicket(ticket)
        guard case .printed(_, let count, let delivered) = result else {
            return XCTFail("Simulation did not receive a completion receipt: " + (model.bridgeError ?? "unknown"))
        }
        XCTAssertEqual(count, 1)
        XCTAssertTrue(delivered)
        let history = try await call("job_status", ["job_id": .string(ticket.id.uuidString)])
        let receipt = try JSON.parse(Data(try XCTUnwrap(history.first?["text"]?.string).utf8))
        XCTAssertEqual(receipt["state"]?.string, "simulated")
        XCTAssertEqual(emulator.writes.filter { $0 == Frames.command(Cmd.startPrint) }.count, 1)
        await model.pollBridgeNow()
        XCTAssertTrue(model.bridgeTickets.isEmpty)
        _ = await model.approveAndPrintBridgeTicket(ticket)
        XCTAssertEqual(emulator.writes.filter { $0 == Frames.command(Cmd.startPrint) }.count, 1)
        XCTAssertTrue(try QueueStore(directory: directory).readHistory().isEmpty)
    }
}
#endif
