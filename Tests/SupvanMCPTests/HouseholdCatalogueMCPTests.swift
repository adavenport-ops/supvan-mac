import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMCP

/// Fixture-only catalogue in a temporary directory, simulator backend, no Bluetooth.
final class HouseholdCatalogueMCPTests: XCTestCase {
    private var directory: URL!
    private var tools: PrinterTools!
    private var server: MCPServer!
    private var book = HouseholdCatalogue()
    private let today = "2026-12-06"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-mcp-catalogue-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { [directory] in if let directory { try? FileManager.default.removeItem(at: directory) } }
        tools = PrinterTools(backend: SimBackend(), usageStore: PrintUsageStore(directory: directory))
        tools.now = {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .current
            return calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))!
        }
        server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)
        try book.add(CatalogueDraft(name: "Water filter", room: "Kitchen", location: "Under sink", notes: "Alarm code 1234 is on the box",
                                    nextMaintenance: "2026-12-01", maintenanceEveryDays: 180), today: today)
        try book.add(CatalogueDraft(name: "Christmas decorations", room: "Loft", location: "Blue bin"), today: today)
        try book.add(CatalogueDraft(name: "Tent", room: "Garage", location: "Shelf 1", nextMaintenance: "2027-03-01"), today: today)
        let gone = try book.add(CatalogueDraft(name: "Old kettle", room: "Kitchen", location: "Shelf"), today: today)
        try book.remove(gone.id, expectedRevision: gone.revision, today: today)
        _ = try tools.catalogueStore.update { $0 = book }
    }

    private func call(_ name: String, _ args: JSON = .object([:])) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let line = await server.handle(line: req.serialized())
        let raw = try XCTUnwrap(line)
        return try XCTUnwrap(try JSON.parse(raw)["result"])
    }

    private func text(_ r: JSON) -> String { r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? "" }
    private func payload(_ r: JSON) throws -> JSON { try JSON.parse(Data(text(r).utf8)) }

    func testSearchFindsItemsAndNeverReturnsNotesOrLogs() async throws {
        let all = try await call("search_household_catalogue")
        XCTAssertEqual(all["isError"], false, text(all))
        let found = try payload(all)
        XCTAssertEqual(found["total"]?.int, 3)
        XCTAssertEqual(found["rooms"]?.array?.compactMap(\.string), ["Garage", "Kitchen", "Loft"])
        let body = text(all)
        XCTAssertFalse(body.contains("1234"), "notes must not leave the Mac through MCP")
        XCTAssertFalse(body.contains("Alarm code"))
        XCTAssertFalse(body.contains("\"notes\""))
        XCTAssertFalse(body.contains("\"log\""))
        let filter = try XCTUnwrap(found["items"]?.array?.first { $0["name"]?.string == "Water filter" })
        XCTAssertEqual(filter["room"]?.string, "Kitchen")
        XCTAssertEqual(filter["location"]?.string, "Under sink")
        XCTAssertEqual(filter["has_notes"]?.bool, true)
        XCTAssertEqual(filter["next_maintenance"]?.string, "2026-12-01")
        XCTAssertEqual(filter["maintenance"]?.string, "Maintenance 5 days overdue")
        XCTAssertEqual(filter["link"]?.string, "supvanprint://item/\(try XCTUnwrap(filter["id"]?.string))")

        let kitchen = try payload(await call("search_household_catalogue", ["room": "kitchen", "query": "FILTER"]))
        XCTAssertEqual(kitchen["items"]?.array?.count, 1)
        let none = try payload(await call("search_household_catalogue", ["query": "submarine"]))
        XCTAssertEqual(none["total"]?.int, 0)
        let attention = try payload(await call("search_household_catalogue", ["attention_only": true]))
        XCTAssertEqual(attention["items"]?.array?.compactMap { $0["name"]?.string }, ["Water filter"])
        let limited = try payload(await call("search_household_catalogue", ["limit": 1]))
        XCTAssertEqual(limited["total"]?.int, 3)
        XCTAssertEqual(limited["items"]?.array?.count, 1)
    }

    func testLookupResolvesLinksAndExplainsRemovedUnknownAndMalformedCodes() async throws {
        let filter = try XCTUnwrap(book.items.first { $0.name == "Water filter" })
        let gone = try XCTUnwrap(book.retired.first)
        for code in ["supvanprint://item/\(filter.id.rawValue)", filter.id.rawValue.uppercased(), "  \(filter.id.rawValue) "] {
            let found = try await call("lookup_household_item", ["code": .string(code)])
            XCTAssertEqual(found["isError"], false, text(found))
            XCTAssertEqual(try payload(found)["name"]?.string, "Water filter")
            XCTAssertFalse(text(found).contains("1234"))
        }
        let removed = try await call("lookup_household_item", ["code": .string(CatalogueLabel.link(for: gone.id))])
        XCTAssertEqual(removed["isError"], true)
        XCTAssertTrue(text(removed).contains("“Old kettle” was removed on 2026-12-06"), text(removed))
        let unknown = try await call("lookup_household_item", ["code": "zzzzzzzz"])
        XCTAssertEqual(unknown["isError"], true)
        XCTAssertTrue(text(unknown).contains("No item with identifier zzzzzzzz"), text(unknown))
        for bad in ["", "hello", "https://example.com", "supvanprint://item/\(filter.id.rawValue)?x=1"] {
            let result = try await call("lookup_household_item", ["code": .string(bad)])
            XCTAssertEqual(result["isError"], true, bad)
        }
        let missing = try await call("lookup_household_item")
        XCTAssertEqual(missing["isError"], true)
    }

    func testToolsAreReadOnlyAndNeverTouchThePrinterOrTheFile() async throws {
        let file = tools.catalogueStore.file
        let before = try Data(contentsOf: file)
        let filter = try XCTUnwrap(book.items.first)
        _ = try await call("search_household_catalogue", ["query": "tent"])
        _ = try await call("lookup_household_item", ["code": .string(filter.id.rawValue)])
        _ = try await call("lookup_household_item", ["code": "zzzzzzzz"])
        XCTAssertEqual(try Data(contentsOf: file), before)
        XCTAssertEqual(tools.pendingCount, 0, "no job was staged")
        let names = tools.tools.map(\.name).filter { $0.contains("household") || $0.contains("catalogue") }
        XCTAssertEqual(names, ["search_household_catalogue", "lookup_household_item", "build_household_kit"])
        // The two catalogue tools expose no write-shaped argument.
        for tool in tools.tools where tool.name == "search_household_catalogue" || tool.name == "lookup_household_item" {
            let properties = tool.inputSchema["properties"]
            XCTAssertNil(properties?["stage"]); XCTAssertNil(properties?["confirm"]); XCTAssertNil(properties?["notes"])
        }
    }

    func testAnUnreadableCatalogueIsAnErrorNotACrashAndIsLeftAlone() async throws {
        let file = tools.catalogueStore.file
        let junk = Data("{ broken".utf8)
        try junk.write(to: file)
        let search = try await call("search_household_catalogue")
        XCTAssertEqual(search["isError"], true)
        XCTAssertTrue(text(search).contains("left untouched"), text(search))
        let lookup = try await call("lookup_household_item", ["code": "zzzzzzzz"])
        XCTAssertEqual(lookup["isError"], true)
        XCTAssertEqual(try Data(contentsOf: file), junk)
        try FileManager.default.removeItem(at: file)
        let empty = try payload(await call("search_household_catalogue"))
        XCTAssertEqual(empty["total"]?.int, 0, "no catalogue yet is an empty catalogue")
    }
}
