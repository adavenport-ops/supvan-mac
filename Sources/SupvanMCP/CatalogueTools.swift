// Read-only discovery of the household catalogue. These tools cannot add,
// change, move, stage or print anything: a client that wants a label has to go
// through the normal staging tools and the person's confirmation.
//
// Notes and activity logs are never returned, since people keep things like
// alarm codes or where a spare key lives in notes. A client gets the name,
// place, maintenance date and label link, which is enough to find a thing.

import Foundation
import SupvanLabels

extension PrinterTools {
    var catalogueTools: [Tool] { [searchCatalogueTool, lookupCatalogueTool] }

    private func readCatalogue() throws -> HouseholdCatalogue {
        do { return try catalogueStore.load() }
        catch { throw ToolError("\(error.localizedDescription)") }
    }

    static func catalogueJSON(_ item: CatalogueItem, book: HouseholdCatalogue, today: String) -> JSON {
        var fields: [String: JSON] = [
            "id": .string(item.id.rawValue),
            "name": .string(item.name),
            "room": .string(item.room),
            "location": .string(item.location),
            "maintenance": .string(book.status(of: item, today: today).summary),
            "label_out_of_date": .bool(item.labelOutOfDate),
            "has_notes": .bool(!item.notes.isEmpty),
            "link": .string(CatalogueLabel.link(for: item.id)),
        ]
        if let next = item.nextMaintenance { fields["next_maintenance"] = .string(next) }
        return .object(fields)
    }

    private var searchCatalogueTool: Tool {
        Tool(name: "search_household_catalogue",
             description: "Find household items by name, room or location, with each item's maintenance date and QR link. Read-only: never changes the catalogue, stages or prints. Notes are not returned.",
             inputSchema: ["type": "object", "properties": [
                "query": ["type": "string", "description": "Words to find in the name, room, location or notes. Every word must match. Omit to list items."],
                "room": ["type": "string", "description": "Only items in this room."],
                "attention_only": ["type": "boolean", "description": "Only items whose maintenance is due within 14 days or overdue."],
                "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "Default 20."],
             ]]) { [self] args in
            let book = try readCatalogue()
            let today = CatalogueDay.string(from: now())
            let limit = min(50, max(1, args["limit"]?.int ?? 20))
            var found = book.search(args["query"]?.string ?? "", room: args["room"]?.string)
            if args["attention_only"]?.bool == true {
                found = found.filter { book.status(of: $0, today: today).needsAttention }
            }
            let payload: JSON = .object([
                "total": .number(Double(found.count)),
                "rooms": .array(book.rooms.map { .string($0) }),
                "items": .array(found.prefix(limit).map { Self.catalogueJSON($0, book: book, today: today) }),
            ])
            return .text(String(decoding: payload.serialized(), as: UTF8.self))
        }
    }

    private var lookupCatalogueTool: Tool {
        Tool(name: "lookup_household_item",
             description: "Resolve a scanned label link (supvanprint://item/<id>) or an item identifier to its current record. Reports removed items and unknown codes plainly. Read-only.",
             inputSchema: ["type": "object", "required": ["code"], "properties": [
                "code": ["type": "string", "description": "A supvanprint://item/<id> link or the 8-character identifier."],
             ]]) { [self] args in
            guard let code = args["code"]?.string, code.utf8.count <= 200 else { throw ToolError("Give the scanned link or identifier.") }
            let book = try readCatalogue()
            let today = CatalogueDay.string(from: now())
            switch book.lookup(code) {
            case .found(let item):
                return .text(String(decoding: Self.catalogueJSON(item, book: book, today: today).serialized(), as: UTF8.self))
            case .retired(let gone):
                return .error("“\(gone.name)” was removed on \(gone.day). The label is out of date.")
            case .unknown(let id):
                return .error("No item with identifier \(id) is in this catalogue.")
            case .malformed:
                return .error("That is not a household item link or identifier.")
            }
        }
    }
}
