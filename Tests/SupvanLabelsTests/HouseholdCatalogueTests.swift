import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

/// Fixture-only: every record here is invented, and every file lives in a temporary directory.
final class HouseholdCatalogueTests: XCTestCase {
    let today = "2026-12-06"

    private func draft(_ name: String, room: String = "Garage", location: String = "Shelf 2", notes: String = "",
                       next: String? = nil, every: Int? = nil) -> CatalogueDraft {
        CatalogueDraft(name: name, room: room, location: location, notes: notes, nextMaintenance: next, maintenanceEveryDays: every)
    }

    private func sample() throws -> HouseholdCatalogue {
        var book = HouseholdCatalogue()
        try book.add(draft("Water filter", room: "Kitchen", location: "Under sink", notes: "Spare in loft", next: "2026-12-20", every: 180), today: today)
        try book.add(draft("Christmas decorations", room: "Loft", location: "Blue bin", notes: "Fragile baubles on top"), today: today)
        try book.add(draft("Café lights", room: "Garage", location: "Shelf 2"), today: today)
        try book.add(draft("Smoke alarm battery", room: "Hall", location: "", next: "2026-12-01", every: 365), today: today)
        return book
    }

    private func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-catalogue-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: Identifiers

    func testIdentifiersAreShortStableAndForgiving() throws {
        var generator = SystemRandomNumberGenerator()
        let id = CatalogueItemID.random(using: &generator)
        XCTAssertEqual(id.rawValue.count, 8)
        XCTAssertEqual(CatalogueItemID(id.rawValue.uppercased()), id)
        XCTAssertEqual(CatalogueItemID("  a1b2c3d4 "), CatalogueItemID("A1B2C3D4"))
        XCTAssertEqual(CatalogueItemID("ILo0ILo0"), CatalogueItemID("11001100"))
        for bad in ["", "abc", "a1b2c3d4e", "a1b2c3u4", "a1b2 3d4", "a1b2-3d4", "ａ1b2c3d4"] { XCTAssertNil(CatalogueItemID(bad), bad) }
        // Decoding is strict about spelling so a stored file never holds a look-alike.
        XCTAssertThrowsError(try JSONDecoder().decode([CatalogueItemID].self, from: Data(#"["A1B2C3D4"]"#.utf8)))
        XCTAssertEqual(try JSONDecoder().decode([CatalogueItemID].self, from: Data(#"["a1b2c3d4"]"#.utf8)).first?.rawValue, "a1b2c3d4")
    }

    func testLinkIsShortEnoughForAVersionTwoQR() throws {
        let book = try sample()
        let link = CatalogueLabel.link(for: book.items[0].id)
        XCTAssertEqual(link, "supvanprint://item/\(book.items[0].id.rawValue)")
        XCTAssertLessThanOrEqual(link.utf8.count, 32)
        guard case .item(let raw)? = URL(string: link).flatMap(AppLink.init) else { return XCTFail() }
        XCTAssertEqual(CatalogueItemID(raw), book.items[0].id)
    }

    // MARK: Validation and duplicates

    func testValidationExplainsEachProblem() throws {
        var book = HouseholdCatalogue()
        func reject(_ d: CatalogueDraft, _ fragment: String, line: UInt = #line) {
            XCTAssertThrowsError(try book.add(d, today: today), file: #filePath, line: line) { error in
                XCTAssertTrue(error.localizedDescription.contains(fragment), "\(error.localizedDescription) vs \(fragment)", file: #filePath, line: line)
            }
        }
        reject(draft("  "), "name")
        reject(draft("Lamp", room: " \n"), "room")
        reject(draft(String(repeating: "x", count: 61)), "name is limited")
        reject(draft("Lamp", room: String(repeating: "r", count: 41)), "room is limited")
        reject(draft("Lamp", location: String(repeating: "l", count: 61)), "location is limited")
        reject(draft("Lamp", notes: String(repeating: "n", count: 1001)), "Notes are limited")
        reject(draft("La\u{0007}mp"), "control characters")
        reject(draft("Lamp", next: "2026-02-30"), "not a valid maintenance date")
        reject(draft("Lamp", next: "06/12/2026"), "not a valid maintenance date")
        reject(draft("Lamp", every: 0), "Repeat maintenance")
        reject(draft("Lamp", every: 4000), "Repeat maintenance")
        XCTAssertTrue(book.items.isEmpty)
        let ok = try book.add(draft("  Table\n lamp ", room: " Lounge ", location: "", notes: " warm bulb\r\nE14 "), today: today)
        XCTAssertEqual(ok.name, "Table lamp")
        XCTAssertEqual(ok.room, "Lounge")
        XCTAssertEqual(ok.notes, "warm bulb\nE14")
        XCTAssertEqual(ok.place, "Lounge")
    }

    func testDuplicatePlaceAndNameIsRefusedIgnoringCaseAccentsAndSpacing() throws {
        var book = try sample()
        let before = book
        XCTAssertThrowsError(try book.add(draft("cafe  LIGHTS", room: "garage", location: "shelf 2"), today: today)) { error in
            guard case CatalogueError.duplicate(let existing, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(existing, before.items[2].id)
        }
        XCTAssertEqual(book, before)
        // Same name elsewhere is a different thing.
        XCTAssertNoThrow(try book.add(draft("Café lights", room: "Garage", location: "Shelf 3"), today: today))
        XCTAssertNoThrow(try book.add(draft("Café lights", room: "Loft", location: "Shelf 2"), today: today))
    }

    func testIdentifiersAreUniqueAcrossLiveAndRemovedItems() throws {
        var book = try sample()
        let first = book.items[0]
        XCTAssertThrowsError(try book.add(draft("Twin"), today: today, id: first.id))
        try book.remove(first.id, expectedRevision: first.revision, today: today)
        XCTAssertThrowsError(try book.add(draft("Twin"), today: today, id: first.id), "a removed item's identifier is not reused")
        XCTAssertEqual(Set(book.items.map(\.id)).count, book.items.count)
    }

    // MARK: Moving keeps the QR

    func testMovingAnItemKeepsItsIdentifierAndQRLinkAndFlagsTheLabel() throws {
        var book = try sample()
        let original = try XCTUnwrap(book.items.first { $0.name == "Christmas decorations" })
        let plan = try book.planLabel(original.id)
        XCTAssertFalse(plan.replacement)
        let before = CatalogueLabel.template(for: plan)
        try book.recordStaged(plan, today: today)
        XCTAssertFalse(try XCTUnwrap(book.item(original.id)).labelOutOfDate)

        let staged = try XCTUnwrap(book.item(original.id))
        let moved = try book.update(original.id, to: draft(staged.name, room: "Garage", location: "Top shelf", notes: staged.notes),
                                    expectedRevision: staged.revision, today: "2026-12-07")
        XCTAssertEqual(moved.id, original.id)
        XCTAssertEqual(moved.revision, staged.revision + 1)
        XCTAssertEqual(moved.log.last?.kind, .moved)
        XCTAssertEqual(moved.log.last?.detail, "Loft › Blue bin → Garage › Top shelf")
        XCTAssertTrue(moved.labelOutOfDate, "the printed text now says the old place")
        XCTAssertEqual(moved.label?.room, "Loft")

        let replacement = try book.planLabel(original.id)
        XCTAssertTrue(replacement.replacement)
        let after = CatalogueLabel.template(for: replacement)
        func qrData(_ t: Template) -> [String] { t.elements.compactMap { if case .qr(let q) = $0 { return q.data } else { return nil } } }
        XCTAssertEqual(qrData(before), [CatalogueLabel.link(for: original.id)])
        XCTAssertEqual(qrData(after), qrData(before), "the replacement carries the same QR as the label already on the bin")
        XCTAssertNotEqual(before, after)
    }

    func testEditsToAStaleRecordAreRefusedAndMovesCannotCollide() throws {
        var book = try sample()
        let item = book.items[2]   // Café lights, Garage / Shelf 2
        _ = try book.update(item.id, to: draft("Café lights", location: "Shelf 4"), expectedRevision: item.revision, today: today)
        XCTAssertThrowsError(try book.update(item.id, to: draft("Café lights", location: "Shelf 5"), expectedRevision: item.revision, today: today)) { error in
            guard case CatalogueError.stale = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try XCTUnwrap(book.item(item.id)).location, "Shelf 4")
        // Moving onto another item's exact place is a duplicate.
        let lights = try XCTUnwrap(book.item(item.id))
        let other = try book.add(draft("Café lights", room: "Garage", location: "Shelf 9"), today: today)
        XCTAssertThrowsError(try book.update(other.id, to: draft("Café lights", location: "Shelf 4"), expectedRevision: other.revision, today: today)) { error in
            guard case CatalogueError.duplicate(let id, _) = error else { return XCTFail("\(error)") }
            XCTAssertEqual(id, lights.id)
        }
        // A save that changes nothing leaves revision and log alone.
        let same = try book.update(other.id, to: CatalogueDraft(other), expectedRevision: other.revision, today: today)
        XCTAssertEqual(same, other)
    }

    // MARK: Lookup, unknown IDs, stale scans

    func testLookupDistinguishesFoundRemovedUnknownAndMalformed() throws {
        var book = try sample()
        let kept = book.items[0], gone = book.items[1]
        try book.remove(gone.id, expectedRevision: gone.revision, today: "2026-12-08")

        XCTAssertEqual(book.lookup(CatalogueLabel.link(for: kept.id)), .found(kept))
        XCTAssertEqual(book.lookup(kept.id.rawValue.uppercased()), .found(kept))
        XCTAssertEqual(book.lookup("  supvanprint://item/\(kept.id.rawValue.uppercased())\n"), .found(kept))
        XCTAssertEqual(book.lookup("supvanprint://item/\(gone.id.rawValue)"), .retired(RetiredItem(id: gone.id, name: gone.name, day: "2026-12-08")))
        let stranger = CatalogueItemID("zzzzzzzz")!
        XCTAssertEqual(book.lookup(CatalogueLabel.link(for: stranger)), .unknown(stranger))
        for bad in ["", "hello", "https://example.com/item/\(kept.id.rawValue)", "supvanprint://item/", "supvanprint://item/\(kept.id.rawValue)/extra",
                    "supvanprint://item/\(kept.id.rawValue)?x=1", "supvanprint://item/short", "supvanprint://quick?text=x", "supvanprint://item/\(kept.id.rawValue)#f"] {
            guard case .malformed = book.lookup(bad) else { return XCTFail("\(bad) -> \(book.lookup(bad))") }
        }
        XCTAssertEqual(book.items.count, 3, "a lookup never creates or changes anything")
    }

    func testRemovingRequiresTheCurrentRevision() throws {
        var book = try sample()
        let item = book.items[0]
        XCTAssertThrowsError(try book.remove(item.id, expectedRevision: item.revision + 1, today: today))
        XCTAssertThrowsError(try book.remove(CatalogueItemID("zzzzzzzz")!, expectedRevision: 1, today: today))
        XCTAssertEqual(book.items.count, 4)
        XCTAssertTrue(book.retired.isEmpty)
    }

    // MARK: Search

    func testSearchMatchesEveryWordIgnoringCaseAndAccentsAndRanksNames() throws {
        let book = try sample()
        XCTAssertEqual(book.search("cafe").map(\.name), ["Café lights"])
        XCTAssertEqual(book.search("BLUE bin").map(\.name), ["Christmas decorations"])
        XCTAssertEqual(book.search("loft").map(\.name), ["Christmas decorations", "Water filter"], "room match, then a note that mentions the loft")
        XCTAssertEqual(book.search("garage shelf").map(\.name), ["Café lights"])
        XCTAssertTrue(book.search("garage submarine").isEmpty)
        XCTAssertEqual(book.search("fragile").map(\.name), ["Christmas decorations"], "notes are searchable")
        XCTAssertEqual(book.search("", room: "garage").map(\.name), ["Café lights"])
        XCTAssertEqual(book.search("", limit: 2).count, 2)
        XCTAssertEqual(book.search("").map(\.room), ["Garage", "Hall", "Kitchen", "Loft"], "no query lists by room")
        XCTAssertEqual(book.search(book.items[0].id.rawValue).map(\.name), [book.items[0].name], "an identifier finds its item")
        XCTAssertEqual(book.rooms, ["Garage", "Hall", "Kitchen", "Loft"])
    }

    // MARK: Maintenance

    func testMaintenanceStatusBoundaries() throws {
        var book = HouseholdCatalogue()
        func status(_ next: String?) throws -> MaintenanceStatus {
            let item = try book.add(draft("Thing \(book.items.count)", next: next), today: today)
            return book.status(of: item, today: today)
        }
        XCTAssertEqual(try status(nil), .none)
        XCTAssertEqual(try status("2026-12-05"), .overdue(byDays: 1))
        XCTAssertEqual(try status("2026-12-06"), .dueSoon(inDays: 0))
        XCTAssertEqual(try status("2026-12-20"), .dueSoon(inDays: 14))
        XCTAssertEqual(try status("2026-12-21"), .scheduled(inDays: 15))
        XCTAssertEqual(MaintenanceStatus.overdue(byDays: 1).summary, "Maintenance 1 day overdue")
        XCTAssertEqual(MaintenanceStatus.dueSoon(inDays: 0).summary, "Maintenance due today")
        XCTAssertEqual(try sample().needingAttention(today: today).map(\.name), ["Smoke alarm battery", "Water filter"])
    }

    func testDayArithmeticAcrossYearAndLeapDay() {
        XCTAssertEqual(CatalogueDay.adding(180, to: "2026-12-06"), "2027-06-04")
        XCTAssertEqual(CatalogueDay.adding(1, to: "2028-02-28"), "2028-02-29")
        XCTAssertEqual(CatalogueDay.adding(365, to: "2026-12-31"), "2027-12-31")
        XCTAssertEqual(CatalogueDay.days(from: "2026-12-06", to: "2027-01-05"), 30)
        XCTAssertFalse(CatalogueDay.isValid("2027-02-29"))
        XCTAssertFalse(CatalogueDay.isValid("2026-1-5"))
        XCTAssertFalse(CatalogueDay.isValid("2026-12-06T00:00"))
        XCTAssertFalse(CatalogueDay.isValid("٢٠٢٦-١٢-٠٦"))
        XCTAssertEqual(CatalogueDay.string(from: Date(timeIntervalSince1970: 1_796_558_400), timeZone: TimeZone(identifier: "UTC")!), "2026-12-06")
    }

    func testMaintenancePlanChangesNothingUntilAppliedAndRefusesStalePlans() throws {
        var book = try sample()
        let filter = try XCTUnwrap(book.items.first { $0.name == "Water filter" })
        let snapshot = book
        let plan = try book.planMaintenance(filter.id, kind: .renewal, on: today, today: today)
        XCTAssertEqual(book, snapshot, "planning is not recording")
        XCTAssertEqual(plan.next, "2027-06-04")
        XCTAssertEqual(plan.summary, "Record renewal of “Water filter” on 2026-12-06. The next one will be planned for 2027-06-04.")

        // The item is edited after the person reviewed the plan.
        _ = try book.update(filter.id, to: draft("Water filter", room: "Kitchen", location: "Pantry", notes: filter.notes, next: filter.nextMaintenance, every: 180),
                            expectedRevision: filter.revision, today: today)
        XCTAssertThrowsError(try book.apply(plan, today: today)) { error in
            guard case CatalogueError.stale = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try XCTUnwrap(book.item(filter.id)).nextMaintenance, "2026-12-20")

        let fresh = try book.planMaintenance(filter.id, kind: .renewal, on: today, today: today)
        let done = try book.apply(fresh, today: today)
        XCTAssertEqual(done.nextMaintenance, "2027-06-04")
        XCTAssertEqual(done.log.last?.kind, .renewal)
        XCTAssertEqual(done.revision, fresh.revision + 1)
        XCTAssertThrowsError(try book.apply(fresh, today: today), "the same confirmation cannot be applied twice")
    }

    func testMaintenanceWithoutAnIntervalClearsTheDateAndRejectsBadDays() throws {
        var book = try sample()
        let hall = try XCTUnwrap(book.items.first { $0.name == "Christmas decorations" })
        let plan = try book.planMaintenance(hall.id, kind: .maintenance, on: "2026-12-01", today: today)
        XCTAssertNil(plan.next)
        XCTAssertTrue(plan.summary.hasSuffix("The planned date will be cleared."))
        XCTAssertThrowsError(try book.planMaintenance(hall.id, kind: .maintenance, on: "2026-12-07", today: today), "future")
        XCTAssertThrowsError(try book.planMaintenance(hall.id, kind: .maintenance, on: "2026-13-01", today: today))
        XCTAssertThrowsError(try book.planMaintenance(hall.id, kind: .labelStaged, on: today, today: today))
        XCTAssertThrowsError(try book.planMaintenance(CatalogueItemID("zzzzzzzz")!, kind: .maintenance, on: today, today: today)) { error in
            guard case CatalogueError.unknownItem = error else { return XCTFail("\(error)") }
        }
        let done = try book.apply(plan, today: today)
        XCTAssertNil(done.nextMaintenance)
        XCTAssertEqual(done.log.last?.day, "2026-12-01", "the record carries the day it happened, not the day it was typed")
    }

    // MARK: Label artwork

    func testLabelArtworkIsDeterministicCleanAndCarriesTheLink() throws {
        let book = try sample()
        for item in book.items {
            let plan = try book.planLabel(item.id)
            let template = CatalogueLabel.template(for: plan)
            let first = try Renderer.render(template), second = try Renderer.render(template)
            XCTAssertEqual(first.bitmap, second.bitmap, "the same plan always renders the same dots")
            XCTAssertTrue(first.warnings.isEmpty, "\(item.name): \(first.warnings)")
            XCTAssertEqual(first.bitmap.height, 96)
            XCTAssertTrue(template.elements.contains { if case .qr(let q) = $0 { return q.data == plan.link } else { return false } })
            XCTAssertEqual(template.name, item.name)
        }
        let long = try HouseholdCatalogue.validated(draft(String(repeating: "W", count: 60), location: String(repeating: "L", count: 60)))
        var big = HouseholdCatalogue()
        let item = try big.add(long, today: today)
        let plan = try big.planLabel(item.id)
        XCTAssertNoThrow(try Renderer.render(CatalogueLabel.template(for: plan)))
    }

    func testStagingIsRecordedOnlyForTheReviewedWordsAndStalePlansAreRefused() throws {
        var book = try sample()
        let item = book.items[2]
        let plan = try book.planLabel(item.id)
        _ = try book.update(item.id, to: draft("Café lights", location: "Shelf 7"), expectedRevision: item.revision, today: today)
        XCTAssertThrowsError(try book.recordStaged(plan, today: today)) { error in
            guard case CatalogueError.stale = error else { return XCTFail("\(error)") }
        }
        XCTAssertNil(try XCTUnwrap(book.item(item.id)).label)
        let fresh = try book.planLabel(item.id)
        XCTAssertEqual(fresh.location, "Shelf 7")
        let staged = try book.recordStaged(fresh, today: today)
        XCTAssertEqual(staged.label, .init(name: "Café lights", room: "Garage", location: "Shelf 7", day: today))
        XCTAssertEqual(staged.log.last?.kind, .labelStaged)
        XCTAssertTrue(try book.planLabel(item.id).replacement)
        XCTAssertThrowsError(try book.planLabel(CatalogueItemID("zzzzzzzz")!))
    }

    func testLogIsCapped() throws {
        var book = HouseholdCatalogue()
        var item = try book.add(draft("Counter"), today: today)
        for index in 0..<80 {
            item = try book.update(item.id, to: draft("Counter", location: "Spot \(index)"), expectedRevision: item.revision, today: today)
        }
        XCTAssertEqual(item.log.count, CatalogueItem.logLimit)
        XCTAssertEqual(item.log.last?.detail.hasSuffix("Spot 79"), true)
    }

    // MARK: Store

    func testStoreRoundTripsAndStartsEmpty() throws {
        let store = HouseholdCatalogueStore(directory: tempDirectory())
        XCTAssertEqual(try store.load(), HouseholdCatalogue())
        let (book, _) = try store.update { try $0.add(draft("Ladder"), today: today) }
        XCTAssertEqual(try store.load(), book)
        XCTAssertEqual(try store.load().items.first?.name, "Ladder")
    }

    func testUpdatesApplyToWhatIsOnDiskNow() throws {
        let store = HouseholdCatalogueStore(directory: tempDirectory())
        let a = HouseholdCatalogueStore(directory: store.directory), b = HouseholdCatalogueStore(directory: store.directory)
        _ = try a.update { try $0.add(draft("Ladder"), today: today) }
        _ = try b.update { try $0.add(draft("Toolbox"), today: today) }
        XCTAssertEqual(Set(try store.load().items.map(\.name)), ["Ladder", "Toolbox"])
        XCTAssertThrowsError(try a.update { try $0.add(draft("ladder"), today: today) }, "a duplicate made elsewhere is still seen")
    }

    func testDamagedNewerOrDuplicatedFilesAreNeverOverwritten() throws {
        let directory = tempDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = HouseholdCatalogueStore(directory: directory)
        let book = try sample()
        let good = try HouseholdCatalogueStore.encoder.encode(book)
        let id = book.items[0].id.rawValue
        let bad: [(String, Data)] = [
            ("garbage", Data("{not json".utf8)),
            ("newer", Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: "\"version\" : 1", with: "\"version\" : 9").utf8)),
            ("badID", Data(String(decoding: good, as: UTF8.self).replacingOccurrences(of: id, with: "NOT-AN-ID").utf8)),
            ("twice", Data(String(decoding: good, as: UTF8.self).replacingOccurrences(
                of: book.items[1].id.rawValue, with: id).utf8)),
        ]
        for (label, data) in bad {
            try data.write(to: store.file)
            XCTAssertThrowsError(try store.load(), label)
            XCTAssertThrowsError(try store.update { try $0.add(draft("Something new"), today: today) }, label)
            XCTAssertEqual(try Data(contentsOf: store.file), data, "\(label): the file must be left exactly as found")
        }
    }

    // MARK: Export and import

    func testExportImportRoundTripsEverythingOnAFreshCatalogue() throws {
        var book = try sample()
        let item = book.items[2]
        try book.recordStaged(try book.planLabel(item.id), today: today)
        let gone = book.items[1]
        try book.remove(gone.id, expectedRevision: gone.revision, today: today)
        let data = try CatalogueExchange.export(book, now: Date(timeIntervalSince1970: 1_796_558_400))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\"exported\" : \"2026-12-06T12:00:00Z\""))

        let plan = try CatalogueExchange.plan(data, into: HouseholdCatalogue())
        XCTAssertEqual(plan.report.added.count, 3)
        XCTAssertEqual(plan.report.summary, "3 to add")
        var restored = HouseholdCatalogue()
        let report = plan.apply(to: &restored)
        XCTAssertEqual(report.added.count, 3)
        XCTAssertEqual(restored.items.map(\.id), book.items.map(\.id), "identifiers survive, so printed QR codes still resolve")
        XCTAssertEqual(restored.items.map(\.log), book.items.map(\.log))
        XCTAssertEqual(restored.items.map(\.label), book.items.map(\.label))
        XCTAssertEqual(restored.retired, book.retired)
        XCTAssertEqual(restored.lookup(CatalogueLabel.link(for: gone.id)), book.lookup(CatalogueLabel.link(for: gone.id)))
    }

    func testImportNeverOverwritesAndReportsEverySkip() throws {
        var source = try sample()
        let data = try CatalogueExchange.export(source)
        // Same file twice: everything is already here.
        var local = source
        let again = try CatalogueExchange.plan(data, into: local)
        XCTAssertEqual(again.report.added, [])
        XCTAssertEqual(again.report.unchanged, 4)
        XCTAssertEqual(again.apply(to: &local).added, [])
        XCTAssertEqual(local, source)

        // Local copy edited since: the existing record wins and the clash is listed.
        let item = local.items[0]
        _ = try local.update(item.id, to: draft(item.name, room: "Utility", location: "Cupboard", notes: item.notes, next: item.nextMaintenance, every: item.maintenanceEveryDays),
                             expectedRevision: item.revision, today: today)
        let conflict = try CatalogueExchange.plan(data, into: local)
        XCTAssertEqual(conflict.report.skipped.count, 1)
        XCTAssertTrue(conflict.report.skipped[0].reason.contains("existing record was kept"))
        XCTAssertEqual(conflict.report.summary, "0 to add, 3 already here, 1 skipped")

        // An item removed here is not silently resurrected by an old export.
        let gone = source.items[1]
        try source.remove(gone.id, expectedRevision: gone.revision, today: today)
        var other = HouseholdCatalogue()
        _ = try CatalogueExchange.plan(data, into: other).apply(to: &other)
        let removedLocally = try CatalogueExchange.plan(data, into: source)
        XCTAssertEqual(removedLocally.report.skipped.map(\.name), [gone.name])
        XCTAssertTrue(removedLocally.report.skipped[0].reason.contains("was removed on"))

        // A different item already in the same place under a different identifier is a duplicate.
        var rival = HouseholdCatalogue()
        try rival.add(draft("Café Lights", room: "garage", location: "shelf 2"), today: today)
        let clash = try CatalogueExchange.plan(data, into: rival)
        XCTAssertEqual(clash.report.added.count, 3)
        XCTAssertEqual(clash.report.skipped.count, 1)
        XCTAssertTrue(clash.report.skipped[0].reason.contains("already in that room and location"))
    }

    func testImportSkipsBadItemsButKeepsTheRestAndRefusesBadFiles() throws {
        let book = try sample()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: try CatalogueExchange.export(book)) as? [String: Any])
        var items = try XCTUnwrap(json["items"] as? [[String: Any]])
        items[0]["id"] = "NOT-AN-ID"                      // unknown/invalid identifier
        items[1]["room"] = ""                              // fails validation
        items[2]["id"] = items[3]["id"]                    // identifier repeated within the file
        items.append(["name": "Truncated"])                // missing fields
        json["items"] = items
        let data = try JSONSerialization.data(withJSONObject: json)
        let plan = try CatalogueExchange.plan(data, into: HouseholdCatalogue())
        XCTAssertEqual(plan.report.added.count, 1)
        XCTAssertEqual(plan.report.skipped.count, 4)
        XCTAssertTrue(plan.report.skipped.contains { $0.reason.contains("more than once") })
        XCTAssertTrue(plan.report.skipped.contains { $0.reason.contains("not a household item identifier") })
        XCTAssertTrue(plan.report.skipped.contains { $0.reason.contains("room") })
        XCTAssertTrue(plan.report.skipped.contains { $0.name == "Item 5" })

        func refused(_ data: Data, _ fragment: String, line: UInt = #line) {
            XCTAssertThrowsError(try CatalogueExchange.plan(data, into: HouseholdCatalogue()), file: #filePath, line: line) {
                XCTAssertTrue($0.localizedDescription.contains(fragment), $0.localizedDescription, file: #filePath, line: line)
            }
        }
        refused(Data("[1,2]".utf8), "isn’t a household catalogue export")
        refused(Data(#"{"format":"something-else","version":1,"items":[]}"#.utf8), "isn’t a household catalogue export")
        refused(Data(#"{"format":"supvan-household-catalogue","version":2,"items":[]}"#.utf8), "newer version")
        refused(Data(#"{"format":"supvan-household-catalogue","version":0,"items":[]}"#.utf8), "unsupported format version")
        refused(Data(count: CatalogueExchange.maximumBytes + 1), "larger than")
    }

    func testImportApplyRechecksAgainstTheCatalogueAsItIsNow() throws {
        let data = try CatalogueExchange.export(try sample())
        let plan = try CatalogueExchange.plan(data, into: HouseholdCatalogue())
        var changed = HouseholdCatalogue()
        try changed.add(draft("Water filter", room: "Kitchen", location: "Under sink"), today: today)   // appeared after the file was read
        let report = plan.apply(to: &changed)
        XCTAssertEqual(report.added.count, 3)
        XCTAssertEqual(report.skipped.count, 1)
        XCTAssertEqual(changed.items.count, 4)
    }

    func testImportIsAtomicOnDiskThroughTheStore() throws {
        let store = HouseholdCatalogueStore(directory: tempDirectory())
        let data = try CatalogueExchange.export(try sample())
        let plan = try CatalogueExchange.plan(data, into: try store.load())
        let (book, report) = try store.update { plan.apply(to: &$0) }
        XCTAssertEqual(report.added.count, 4)
        XCTAssertEqual(try store.load(), book)
    }
}

final class HouseholdCatalogueLinkTests: XCTestCase {
    private func link(_ s: String) -> AppLink? { URL(string: s).flatMap(AppLink.init) }

    func testItemLinksParseStrictlyAndRoundTrip() {
        XCTAssertEqual(link("supvanprint://item/a1b2c3d4"), .item("a1b2c3d4"))
        XCTAssertEqual(link("SUPVANPRINT://ITEM/A1B2C3D4"), .item("A1B2C3D4"))
        XCTAssertEqual(AppLink(AppLink.item("a1b2c3d4").url), .item("a1b2c3d4"))
        XCTAssertEqual(AppLink.item("a1b2c3d4").url.absoluteString, "supvanprint://item/a1b2c3d4")
        for bad in ["supvanprint://item", "supvanprint://item/", "supvanprint://item/a/b", "supvanprint://item/a1b2c3d4?x=1",
                    "supvanprint://item/a1b2c3d4#x", "supvanprint://user@item/a1b2c3d4", "supvanprint://item:80/a1b2c3d4",
                    "supvanprint://item/" + String(repeating: "a", count: 65)] {
            XCTAssertNil(link(bad), bad)
        }
        XCTAssertEqual(link("supvanprint://setup"), .setup)
    }
}
