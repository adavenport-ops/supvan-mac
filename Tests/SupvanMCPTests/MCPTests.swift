import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanMCP
@testable import SupvanLabels

final class SimBackend: PrinterBackend, @unchecked Sendable {
    let simulated = true
    let printer = SimulatedPrinter()
    lazy var channel = FrameChannel(transport: printer, sleep: { _ in })
    var connects = 0
    var frameLogPath: String { "memory" }
    func driver(profile: ProtocolProfile) async throws -> E11Driver {
        connects += 1
        let d = E11Driver(channel: channel, profile: profile)
        _ = try await d.handshake()
        return d
    }
    func loadImage(path: String, threshold: UInt8) throws -> (Bitmap, [String]) { throw ToolError("no images in tests") }
    func images(inFolder path: String) throws -> [String] { [] }
}

final class MCPTests: XCTestCase {
    var backend: SimBackend!
    var tools: PrinterTools!
    var server: MCPServer!

    override func setUp() {
        backend = SimBackend()
        tools = PrinterTools(backend: backend)
        server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)
    }

    func rpc(_ method: String, _ params: JSON = .object([:]), id: Int = 1) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params]
        let line = await server.handle(line: req.serialized())
        let out = try XCTUnwrap(line)
        return try JSON.parse(out)
    }

    func call(_ name: String, _ args: JSON = .object([:])) async throws -> JSON {
        let r = try await rpc("tools/call", ["name": .string(name), "arguments": args])
        return try XCTUnwrap(r["result"])
    }

    func text(_ r: JSON) -> String { r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? "" }

    func testInitializeAndErrors() async throws {
        let r = try await rpc("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "t", "version": "1"]])
        XCTAssertEqual(r["result"]?["protocolVersion"], "2025-06-18")
        XCTAssertEqual(r["result"]?["serverInfo"]?["name"], "supvan-mcp")
        XCTAssertNotNil(r["result"]?["capabilities"]?["tools"])
        let unknownVersion = try await rpc("initialize", ["protocolVersion": "1999-01-01"])
        XCTAssertEqual(unknownVersion["result"]?["protocolVersion"]?.string, MCPServer.supportedVersions[0])
        let note: JSON = ["jsonrpc": "2.0", "method": "notifications/initialized"]
        let silent = await server.handle(line: note.serialized())
        XCTAssertNil(silent)
        let missing = try await rpc("resources/list")
        XCTAssertEqual(missing["error"]?["code"]?.int, -32601)
        let garbageLine = await server.handle(line: Data("{nope".utf8))
        let garbage = try JSON.parse(try XCTUnwrap(garbageLine))
        XCTAssertEqual(garbage["error"]?["code"]?.int, -32700)
        let ping = try await rpc("ping")
        XCTAssertEqual(ping["result"], .object([:]))
    }

    func testToolList() async throws {
        let r = try await rpc("tools/list")
        let names = r["result"]?["tools"]?.array?.compactMap { $0["name"]?.string }
        XCTAssertEqual(names, ["list_templates", "search_icons", "printer_status", "preview_label", "print_labels", "test_pattern", "confirm_print"])
    }

    func testPreviewNeverPrints() async throws {
        let r = try await call("test_pattern")
        XCTAssertEqual(r["isError"], false)
        let img = try XCTUnwrap(r["content"]?.array?.first { $0["type"] == "image" })
        XCTAssertEqual(img["mimeType"], "image/png")
        let png = try XCTUnwrap(Data(base64Encoded: img["data"]?.string ?? ""))
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(tools.pendingCount, 0)
        XCTAssertTrue(backend.printer.writes.isEmpty, "a preview must not talk to the printer")
    }

    func testPrintNeedsTwoCallsAndConfirm() async throws {
        let staged = try await call("test_pattern", ["print": true, "length_mm": 40])
        let t = text(staged)
        XCTAssertTrue(t.contains("Not printed yet"))
        XCTAssertTrue(backend.printer.writes.isEmpty, "staging must not talk to the printer")
        let id = try XCTUnwrap(t.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(t[$0].dropFirst(8).dropLast()) })

        let refused = try await call("confirm_print", ["job_id": .string(id), "confirm": false])
        XCTAssertEqual(refused["isError"], true)
        XCTAssertTrue(backend.printer.writes.isEmpty)

        let done = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(done["isError"], false, text(done))
        XCTAssertFalse(backend.printer.buffers.isEmpty, "the simulated printer decoded the label")
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)

        let again = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(again["isError"], true, "a job prints once")
    }

    func testJobsExpire() async throws {
        let start = Date()
        tools.now = { start }
        let t = text(try await call("test_pattern", ["print": true]))
        let id = String(t[t.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)!].dropFirst(8).dropLast())
        tools.now = { start.addingTimeInterval(PrinterTools.jobLifetime + 1) }
        let r = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(r["isError"], true)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testArgumentValidation() async throws {
        let bad = try await call("test_pattern", ["density": 30])
        XCTAssertEqual(bad["isError"], true)
        XCTAssertTrue(text(bad).contains("density"))
        let badTape = try await call("test_pattern", ["tape": "glitter"])
        XCTAssertEqual(badTape["isError"], true)
        let unknown = try await rpc("tools/call", ["name": "format_disk"])
        XCTAssertEqual(unknown["error"]?["code"]?.int, -32602)
    }

    func testSearchIcons() async throws {
        let r = try await call("search_icons", ["query": "guitar"])
        XCTAssertEqual(r["isError"], false, text(r))
        XCTAssertTrue(text(r).hasPrefix("guitar"), text(r))
        XCTAssertEqual(r["content"]?.array?.filter { $0["type"] == "image" }.count, 1)
        let none = try await call("search_icons", ["query": "zzzz-nothing"])
        XCTAssertTrue(text(none).contains("No icons match"))
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testStarterTemplates() async throws {
        let list = try await call("list_templates")
        let items = try JSON.parse(Data(text(list).utf8)).array ?? []
        XCTAssertGreaterThanOrEqual(items.count, 10)
        XCTAssertTrue(items.contains { $0["id"] == "wifi-qr" && $0["fields"] == ["ssid", "password"] })

        // A preview with no values shows the sample.
        let preview = try await call("preview_label", ["template": "wifi-qr"])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertEqual(preview["content"]?.array?.filter { $0["type"] == "image" }.count, 1)

        // Staging a print never falls back to sample values.
        let bare = try await call("print_labels", ["template": "wifi-qr"])
        XCTAssertEqual(bare["isError"], true)
        XCTAssertTrue(text(bare).contains("Missing fields"), text(bare))

        // A die-cut starter stages on die-cut tape unless told otherwise.
        let die = try await call("print_labels", ["template": "die-cut-40x12", "fields": ["text": "Flour"]])
        XCTAssertEqual(die["isError"], false, text(die))
        XCTAssertTrue(text(die).contains("die-cut tape"), text(die))
        XCTAssertTrue(backend.printer.writes.isEmpty, "staging must not talk to the printer")

        let unknown = try await call("preview_label", ["template": "no-such-template"])
        XCTAssertEqual(unknown["isError"], true)
        XCTAssertTrue(text(unknown).contains("Starters:"), text(unknown))
    }

    func testTemplateWithRecordsAndCSV() async throws {
        let template: JSON = ["version": 1, "name": "Bin", "lengthMM": 30, "heightDots": 96, "elements": [
            ["type": "text", "x": 0, "y": 0, "w": 240, "h": 60, "text": "{{item}}", "size": 40, "fit": true],
            ["type": "barcode", "x": 0, "y": 64, "w": 240, "h": 30, "data": "{{sku}}"],
        ]]
        let preview = try await call("preview_label", ["template_json": template, "records": [["item": "M3 screws", "sku": 1042], ["item": "M4 nuts", "sku": "1043"]]])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertEqual(preview["content"]?.array?.filter { $0["type"] == "image" }.count, 2)
        XCTAssertTrue(text(preview).contains("Bin row 2"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let csv = dir.appendingPathComponent("rows.csv")
        try "item,sku\nWashers,2001\nSpacers,2002\nRivets,2003\n".write(to: csv, atomically: true, encoding: .utf8)
        let staged = try await call("print_labels", ["template_json": template, "data": .string(csv.path), "copies": 2])
        let t = text(staged)
        XCTAssertTrue(t.contains("6 label(s)"), t)
        let id = String(t[t.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)!].dropFirst(8).dropLast())
        let done = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(done["isError"], false, text(done))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 6, "one START per label in the e-series flow")

        let missing = try await call("preview_label", ["template_json": template, "fields": ["item": "x"]])
        XCTAssertEqual(missing["isError"], true)
        XCTAssertTrue(text(missing).contains("sku"))
    }

    func testPNGStructure() {
        let b = Bitmap(width: 3, height: 2) { x, y in x == y }
        let png = [UInt8](PNG.encode(b, scale: 2))
        XCTAssertEqual(Array(png[12..<16]), Array("IHDR".utf8))
        XCTAssertEqual(Array(png[16..<24]), [0, 0, 0, 6, 0, 0, 0, 4])
        XCTAssertEqual(Array(png.suffix(12)), [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82], "IEND with its standard CRC")
        XCTAssertEqual(PNG.crc32(Array("IEND".utf8)), 0xAE42_6082)
    }
}
