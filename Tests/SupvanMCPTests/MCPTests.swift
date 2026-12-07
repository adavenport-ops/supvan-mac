import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanMCP
@testable import SupvanLabels

/// The physical-backend integration tests use this in-memory link and an isolated usage store.
private final class TestPeripheralLink: ByteTransport {
    let device: SimulatedPrinter
    init(_ device: SimulatedPrinter) { self.device = device }
    var onReceive: (([UInt8]) -> Void)? {
        get { device.onReceive }
        set { device.onReceive = newValue }
    }
    func write(_ data: [UInt8]) async throws { try await device.write(data) }
}

final class SimBackend: PrinterBackend, @unchecked Sendable {
    var simulated = true
    let peripheralID = UUID()
    var identityReads = 0
    func physicalPrinterID(for driver: E11Driver) throws -> UUID? {
        identityReads += 1
        XCTAssertTrue(driver.channel === channel)
        return peripheralID
    }
    let printer = SimulatedPrinter()
    lazy var channel = FrameChannel(transport: simulated ? printer : TestPeripheralLink(printer), sleep: { _ in })
    var releases = 0
    func releaseConnection() { releases += 1 }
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
    var store: PrintUsageStore!

    override func setUp() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        }
        store = PrintUsageStore(directory: directory)
        backend = SimBackend()
        tools = PrinterTools(backend: backend, usageStore: store)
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

    func testNumberedSeriesPreviewsStagesAndPrintsInSimulator() async throws {
        let args: JSON = ["template": "numbered-storage", "series": ["field": "number", "first": "BIN-009", "count": 3]]
        let preview = try await call("preview_label", args)
        let staged = try await call("print_labels", args)
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(text(staged).contains("Estimated tape: 135 mm"))
        for id in ["BIN-009", "BIN-010", "BIN-011"] { XCTAssertTrue(text(staged).contains(id)) }
        let images = preview["content"]?.array?.filter { $0["type"] == "image" }
        XCTAssertEqual(images?.count, 3)
        XCTAssertEqual(images, staged["content"]?.array?.filter { $0["type"] == "image" })
        XCTAssertTrue(backend.printer.writes.isEmpty)
        let id = try XCTUnwrap(text(staged).range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(text(staged)[$0].dropFirst(8).dropLast()) })
        let printed = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(printed["isError"], false, text(printed))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 3)
    }

    func testInvalidNumberedSeriesDoesNotStage() async throws {
        let series: JSON = ["field": "number", "first": "BIN-001", "count": 2]
        for args: JSON in [
            ["series": series, "path": "file.png"],
            ["series": series, "template": "numbered-storage", "records": []],
            ["series": ["field": "number", "first": "001", "count": .number(1.5)], "template": "numbered-storage"],
            ["series": series, "template": "asset-tag-qr"]
        ] {
            let result = try await call("print_labels", args)
            XCTAssertEqual(result["isError"], true, text(result))
        }
        XCTAssertEqual(tools.pendingCount, 0)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testProjectSetPreviewEditAndConfirmUseReviewedCopies() async throws {
        let args: [String: JSON] = ["project": "organising my pantry", "items": [
            ["name": "Flour", "copies": 2], ["name": " flour "], ["name": "Tea", "include": false]
        ]]
        let preview = try await call("build_project_label_set", .object(args))
        let plan = try JSON.parse(Data(text(preview).utf8))
        XCTAssertEqual(plan["label_count"], 2)
        XCTAssertEqual(plan["tape_mm"], 90)
        XCTAssertEqual(plan["items"]?.array?[1]["duplicate_of"], 1)
        XCTAssertEqual(plan["proof_order"], [1])
        XCTAssertEqual(preview["content"]?.array?.last?["type"], "image")
        XCTAssertEqual(tools.pendingCount, 0)

        let receipt = try XCTUnwrap(plan["review_id"])
        var edited = args
        edited["items"] = [["name": "Tea", "copies": 3]]
        edited["stage"] = true
        edited["review_id"] = receipt
        let stale = try await call("build_project_label_set", .object(edited))
        XCTAssertEqual(stale["isError"], true)
        var approval = args
        approval["stage"] = true
        approval["review_id"] = receipt
        let staged = try await call("build_project_label_set", .object(approval))
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertEqual(tools.pendingCount, 1)
        XCTAssertTrue(backend.printer.writes.isEmpty)

        let message = text(staged)
        let range = try XCTUnwrap(message.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression))
        let job = String(message[range].dropFirst(8).dropLast())
        let confirmed = try await call("confirm_print", ["job_id": .string(job), "confirm": true])
        XCTAssertEqual(confirmed["isError"], false, text(confirmed))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 2)
    }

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
        XCTAssertEqual(names, ["list_templates", "inspect_template", "patch_template", "search_household_catalogue", "lookup_household_item", "fill_template_form", "build_patch_panel_strip", "suggest_label_project", "suggest_label_ideas", "build_project_label_set", "build_household_kit", "search_icons", "printer_status", "preview_label", "batch_contact_sheet", "print_labels", "test_pattern", "confirm_print"])
    }

    func testLabelIdeasRenderWithoutStaging() async throws {
        let r = try await call("suggest_label_ideas", ["description": "smoked paprika, opened today", "length_mm": 40, "limit": 3])
        XCTAssertEqual(r["isError"], false, text(r))
        let body = try JSON.parse(Data(text(r).utf8))
        let ideas = try XCTUnwrap(body["ideas"]?.array)
        XCTAssertFalse(ideas.isEmpty)
        XCTAssertLessThanOrEqual(ideas.count, 3)
        XCTAssertEqual(ideas.first?["title"]?.string, "Smoked paprika")
        XCTAssertNotNil(ideas.first?["template_json"]?["elements"]?.array)
        XCTAssertEqual(r["content"]?.array?.filter { $0["type"]?.string == "image" }.count, ideas.count)
        let bad = try await call("suggest_label_ideas", ["description": "keys", "length_mm": 2])
        XCTAssertEqual(bad["isError"], true)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testDescribedHouseholdLabelMatchesStagedProofAndConfirmsOnce() async throws {
        let args: JSON = ["description": "A label reading “M4 screws” with “Drawer 3” below and a QR code for “parts:M4”.", "copies": 2]
        let preview = try await call("preview_label", args)
        XCTAssertEqual(preview["isError"], false, text(preview))
        let staged = try await call("print_labels", args)
        XCTAssertEqual(preview["content"]?.array?.last, staged["content"]?.array?.last)
        XCTAssertTrue(text(staged).contains("Estimated tape: 100 mm"))
        XCTAssertTrue(backend.printer.writes.isEmpty)
        let id = try XCTUnwrap(text(staged).range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(text(staged)[$0].dropFirst(8).dropLast()) })
        let printed = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(printed["isError"], false, text(printed))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 2)
        XCTAssertTrue(try QueueStore(directory: store.directory).readHistory().isEmpty)
        let mixed = try await call("print_labels", ["description": "label for Towels", "template": "food-date"])
        XCTAssertEqual(mixed["isError"], true)
        XCTAssertEqual(tools.pendingCount, 0)
    }

    func testFieldsWithLiteralBracesSurvivePreviewAndStaging() async throws {
        let args: JSON = ["template": "numbered-storage", "fields": ["number": "BIN-{{A}}"]]
        let preview = try await call("preview_label", args)
        let staged = try await call("print_labels", args)
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertEqual(preview["content"]?.array?.last, staged["content"]?.array?.last)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testHouseholdKitProofAndStageShareOrderedPages() async throws {
        let items: JSON = [["end_a": "Desk", "end_b": "Switch", "id": "ETH"]]
        let proof = try await call("build_household_kit", ["kit": "cable_pairs", "items": items, "copies": 3])
        XCTAssertEqual(proof["isError"], false, text(proof))
        XCTAssertTrue(text(proof).contains("6 label(s)"))
        XCTAssertTrue(text(proof).contains("Estimated tape: 420 mm"))
        XCTAssertEqual(tools.pendingCount, 0)
        let staged = try await call("build_household_kit", ["kit": "cable_pairs", "items": items, "copies": 3, "stage": true])
        XCTAssertEqual(proof["content"]?.array?.dropFirst(), staged["content"]?.array?.dropFirst())
        XCTAssertEqual(tools.pendingCount, 1)
        XCTAssertTrue(backend.printer.writes.isEmpty)
        let invalid = try await call("build_household_kit", ["kit": "spice_rack", "items": ["Cumin", " "], "stage": true])
        XCTAssertEqual(invalid["isError"], true)
        XCTAssertEqual(tools.pendingCount, 1)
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
        XCTAssertTrue(try QueueStore(directory: store.directory).readHistory().isEmpty)
        XCTAssertEqual(backend.identityReads, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory.path), "simulation must leave the ledger untouched")
    }

    func testPhysicalConfirmationUpdatesOnlyConnectedPrinterAndDetectedRoll() async throws {
        // Exercise the physical-host path using a simulated transport and an isolated ledger.
        backend.simulated = false
        var chip = [UInt8](repeating: 0, count: 37)
        chip.replaceSubrange(12..<19, with: [1, 2, 3, 4, 5, 6, 7])
        chip[19] = 0x80
        chip[30] = 15
        backend.printer.material = chip
        let roll = UsageRoll(kind: .continuous, tag: "01020304050607")
        let other = UUID()
        let before = try store.update {
            $0.setRemaining(250, for: roll, printer: backend.peripheralID)
            $0.setRemaining(80, for: roll, printer: other)
        }
        let preview = try await call("test_pattern", ["length_mm": 25])
        XCTAssertEqual(preview["isError"], false, text(preview))
        let staged = text(try await call("test_pattern", ["print": true, "length_mm": 25, "copies": 2]))
        let id = try XCTUnwrap(staged.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)
            .map { String(staged[$0].dropFirst(8).dropLast()) })
        let refused = try await call("confirm_print", ["job_id": .string(id), "confirm": false])
        XCTAssertEqual(refused["isError"], true)
        XCTAssertEqual(backend.connects, 0)
        XCTAssertEqual(backend.identityReads, 0)
        XCTAssertEqual(try store.load(), before)

        let confirmed = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(confirmed["isError"], false, text(confirmed))
        let history = try QueueStore(directory: store.directory).readHistory()
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.source, "MCP")
        let label = try XCTUnwrap(history.first?.lastPrintedLabel)
        XCTAssertEqual(label.copies, 2)
        XCTAssertEqual(label.lengthMM, 25)
        XCTAssertEqual(label.requiredTape, .continuous)
        XCTAssertEqual(label.dots?.bitmap, TestPattern.borderAndGrid(lengthMM: 25))
        XCTAssertEqual(backend.identityReads, 1)
        XCTAssertEqual(backend.releases, 1)
        let usage = try store.load()
        XCTAssertEqual(usage.confirmed(for: backend.peripheralID), 2)
        XCTAssertEqual(usage.remaining(for: roll, printer: backend.peripheralID), 200)
        XCTAssertEqual(usage.confirmed(for: other), 0)
        XCTAssertEqual(usage.remaining(for: roll, printer: other), 80)
        let replay = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(replay["isError"], true)
        XCTAssertEqual(try store.load(), usage)
    }

    func testPersistenceWarningKeepsConfirmedPhysicalJobSuccessful() async throws {
        backend.simulated = false
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        let ledger = store.directory.appendingPathComponent("print-usage.json")
        let damaged = Data("invalid ledger".utf8)
        try damaged.write(to: ledger)
        let staged = text(try await call("test_pattern", ["print": true]))
        let id = try XCTUnwrap(staged.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)
            .map { String(staged[$0].dropFirst(8).dropLast()) })
        let result = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(result["isError"], false, text(result))
        XCTAssertTrue(text(result).contains("usage ledger"), text(result))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)
        XCTAssertEqual(try Data(contentsOf: ledger), damaged)
    }

    func testPartiallyConfirmedCollatedPagesRetainActualLastLabel() throws {
        let pages = [20, 30, 40].map { TestPattern.borderAndGrid(lengthMM: $0) }
        let job = PrintJob(pages: pages, copies: 3, density: 5, tape: .continuous, labelLengthMM: 40)
        let staged = PendingJob(id: "abc", created: Date(), job: job, profile: .eSeries,
                                names: ["A", "B", "C"], summary: "")
        XCTAssertNil(staged.historyBatch(confirmed: 0, date: Date()))
        let batch = try XCTUnwrap(staged.historyBatch(confirmed: 5, date: Date()))
        XCTAssertEqual(batch.labels.map(\.copies), [2, 2, 1])
        XCTAssertEqual(batch.lastPrintedLabel?.name, "B")
        XCTAssertEqual(batch.lastPrintedLabel?.dots?.bitmap, pages[1])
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

    func testHouseholdIconDiscoveryAndDescribedLabel() async throws {
        let names = try await call("search_icons", ["set": "home", "preview": false])
        XCTAssertEqual(names["content"]?.array?.count, 1)
        XCTAssertEqual(text(names).split(separator: "\n").count, 16)
        XCTAssertTrue(text(names).contains("home:pantry-jar"))
        XCTAssertTrue(text(names).contains("home:dishwasher-top-rack"))
        XCTAssertTrue(text(names).contains("home:nut-free"))
        let care = try await call("search_icons", ["set": "home", "query": "care", "preview": false])
        XCTAssertTrue(text(care).contains("home:hand-wash"))
        XCTAssertTrue(text(care).contains("home:microwave-safe"))
        let searched = try await call("search_icons", ["set": "home", "query": "bathroom"])
        XCTAssertTrue(text(searched).hasPrefix("home:linen-stack"))
        XCTAssertEqual(searched["content"]?.array?.last?["type"], "image")
        let invalid = try await call("search_icons", ["set": "missing"])
        XCTAssertEqual(invalid["isError"], true)
        let draft = try await call("preview_label", ["description": "A label reading “Oats” with a pantry-jar icon."])
        XCTAssertEqual(draft["isError"], false, text(draft))
        XCTAssertEqual(draft["content"]?.array?.last?["type"], "image")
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
        defer { try? FileManager.default.removeItem(at: dir) }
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

    func testFrameAndStampLayersPreviewAndStageFromTemplateJSON() async throws {
        let stamp = PackedBitmap(Bitmap(width: 16, height: 16) { x, y in x == y || x + y == 15 })
        let encoded = try JSONEncoder().encode(stamp)
        let bitmap = try JSON.parse(encoded)
        for mm in [35, 55] {
            let template: JSON = ["version": 1, "name": "Jar", "lengthMM": .number(Double(mm)), "heightDots": 96, "elements": [
                ["type": "frame", "x": 2, "y": 3, "w": .number(Double(mm * 8 - 4)), "h": 92, "style": "notched", "followsLabel": true],
                ["type": "text", "x": 40, "y": 24, "w": .number(Double(mm * 8 - 120)), "h": 48, "text": "{{item}}", "size": 32, "fit": true],
                ["type": "image", "x": 12, "y": 40, "bitmap": bitmap],
            ]]
            let preview = try await call("preview_label", ["template_json": template, "fields": ["item": "Jam"]])
            XCTAssertEqual(preview["isError"], false, text(preview))
            XCTAssertEqual(preview["content"]?.array?.filter { $0["type"] == "image" }.count, 1)
            XCTAssertFalse(text(preview).contains("warning"), text(preview))
            let staged = try await call("print_labels", ["template_json": template, "fields": ["item": "Jam"]])
            XCTAssertEqual(staged["isError"], false, text(staged))
        }
        XCTAssertTrue(backend.printer.writes.isEmpty, "staging never prints")
        let bad: JSON = ["version": 1, "name": "Bad", "lengthMM": 30, "heightDots": 96, "elements": [
            ["type": "frame", "x": 0, "y": 0, "w": 100, "h": 50, "style": "zigzag"]]]
        let refused = try await call("preview_label", ["template_json": bad])
        XCTAssertEqual(refused["isError"], true)
    }

    func testPNGStructure() {
        let b = Bitmap(width: 3, height: 2) { x, y in x == y }
        let png = [UInt8](PNG.encode(b, scale: 2))
        XCTAssertEqual(Array(png[12..<16]), Array("IHDR".utf8))
        XCTAssertEqual(Array(png[16..<24]), [0, 0, 0, 6, 0, 0, 0, 4])
        XCTAssertEqual(Array(png.suffix(12)), [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82], "IEND with its standard CRC")
        XCTAssertEqual(PNG.crc32(Array("IEND".utf8)), 0xAE42_6082)
    }

    func testBatchContactSheetFor1And6And24And50LabelsAndRollUsage() async throws {
        // 1, 6, and 24 labels fit on 1 page and stay within InkPreview.pixelBudget.
        for count in [1, 6, 24] {
            let res = try await call("batch_contact_sheet", [
                "template": "numbered-storage",
                "series": ["field": "number", "first": "GARAGE-01", "count": .number(Double(count))],
            ])
            XCTAssertEqual(res["isError"], false, text(res))
            let img = try XCTUnwrap(res["content"]?.array?.first { $0["type"] == "image" })
            let png = try XCTUnwrap(Data(base64Encoded: img["data"]?.string ?? ""))
            XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            let width = Int(UInt32(png[16]) << 24 | UInt32(png[17]) << 16 | UInt32(png[18]) << 8 | UInt32(png[19]))
            let height = Int(UInt32(png[20]) << 24 | UInt32(png[21]) << 16 | UInt32(png[22]) << 8 | UInt32(png[23]))
            XCTAssertLessThanOrEqual(width * height, InkPreview.pixelBudget)
            XCTAssertTrue(text(res).contains("estimated tape \(count * 45) mm"))
            XCTAssertTrue(text(res).contains(String(format: "#%d GARAGE-%02d", count, count)))
        }

        // Roll percentage lookup directly from PrintUsageStore (18 x 45 mm = 810 mm = 20.0% of 4050 mm).
        let printer = UUID()
        let tag = "01020304050607"
        try store.update { $0.setRemaining(4050, for: UsageRoll(kind: .continuous, tag: tag), printer: printer) }
        let withRoll = try await call("batch_contact_sheet", [
            "template": "numbered-storage",
            "series": ["field": "number", "first": "GARAGE-01", "count": 18],
            "printer_id": .string(printer.uuidString),
            "roll_tag": .string(tag),
        ])
        XCTAssertEqual(withRoll["isError"], false, text(withRoll))
        XCTAssertTrue(text(withRoll).contains("810 mm"))
        XCTAssertTrue(text(withRoll).contains("20.0%"))

        // Large batch (50 labels) paginates into 3 pages and lists all 50 identifiers without omitting any.
        let page1 = try await call("batch_contact_sheet", [
            "template": "numbered-storage",
            "series": ["field": "number", "first": "BIN-001", "count": 50],
            "copies": 2,
            "page": 1,
        ])
        XCTAssertEqual(page1["isError"], false, text(page1))
        let body1 = text(page1)
        XCTAssertTrue(body1.contains("page 1 of 3"))
        XCTAssertTrue(body1.contains("100 total copies"))
        XCTAssertTrue(body1.contains("estimated tape 4500 mm"))
        XCTAssertTrue(body1.contains("#1 BIN-001  x2"))
        XCTAssertTrue(body1.contains("#50 BIN-050  x2"))

        let page3 = try await call("batch_contact_sheet", [
            "template": "numbered-storage",
            "series": ["field": "number", "first": "BIN-001", "count": 50],
            "copies": 2,
            "page": 3,
        ])
        XCTAssertEqual(page3["isError"], false, text(page3))
        XCTAssertTrue(text(page3).contains("page 3 of 3 (showing labels #49-#50 of 50)"))

        let outOfRange = try await call("batch_contact_sheet", [
            "template": "numbered-storage",
            "series": ["field": "number", "first": "BIN-001", "count": 50],
            "page": 4,
        ])
        XCTAssertEqual(outOfRange["isError"], true)
        XCTAssertEqual(tools.pendingCount, 0)
        XCTAssertTrue(backend.printer.writes.isEmpty, "batch_contact_sheet must never print")
    }

    func testMCPScanPreflightFlagsBadPayloadsAndAllowsSimulatorStaging() async throws {
        let longURL = "https://example.com/household/inventory/item/2026/bin/kitchen-pantry/extra-long-url-parameter-to-force-dense-version-qr-code-over-180-characters-0123456789abcdefghijklmnopqrstuvwxyz"
        let preview = try await call("preview_label", [
            "template": "url-qr",
            "fields": ["title": "Too long", "url": .string(longURL)],
        ])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertTrue(text(preview).contains("scan preflight:"), text(preview))
        XCTAssertTrue(text(preview).contains("1-dot"), text(preview))

        // Clean asset-tag-qr stages and prints in simulator cleanly.
        let staged = try await call("print_labels", [
            "template": "asset-tag-qr",
            "fields": ["name": "MacBook", "asset": "A-0042", "owner": "Ops"],
        ])
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(text(staged).contains("scan preflight: Pass"), text(staged))
        let id = try XCTUnwrap(text(staged).range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression).map { String(text(staged)[$0].dropFirst(8).dropLast()) })
        let printed = try await call("confirm_print", ["job_id": .string(id), "confirm": true])
        XCTAssertEqual(printed["isError"], false, text(printed))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)
    }
}
