#if os(macOS)
import Foundation
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMac
@testable import SupvanPrintApp
import XCTest

/// Fixture-only: invented household records in temporary directories, isolated defaults, an
/// inert notification client and no printer connection. Nothing here prints, notifies or
/// touches the real catalogue, queue or settings.
@MainActor
final class HouseholdCatalogueAppTests: XCTestCase {
    private final class CountingClient: ReminderNotificationClient, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        var count: Int { lock.withLock { calls } }
        func requestAuthorization() async -> Bool { lock.withLock { calls += 1 }; return true }
        func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws { lock.withLock { calls += 1 } }
        func cancel(ids: [String]) async { lock.withLock { calls += 1 } }
    }

    private struct Rig {
        let directory: URL
        let defaults: UserDefaults
        let client = CountingClient()
    }

    private func rig() throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-household-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = ThrowawayDefaults.suite("household-catalogue")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            ThrowawayDefaults.remove(name)
            try? FileManager.default.removeItem(at: directory)
        }
        return Rig(directory: directory, defaults: defaults)
    }

    private func app(_ rig: Rig, directory: URL? = nil) -> AppModel {
        let dir = directory ?? rig.directory
        let model = AppModel(persist: true, log: FrameLogFile(url: dir.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: dir), printDefaults: rig.defaults, reminderClient: rig.client,
                             bridgeCredentialStore: InMemoryBridgeCredentialStore())
        model.forceSimulator = true
        return model
    }

    @discardableResult
    private func add(_ app: AppModel, _ name: String, room: String = "Garage", location: String = "Shelf 2",
                     notes: String = "", next: String? = nil, every: Int? = nil) throws -> CatalogueItem {
        let household = app.household
        household.beginNewItem()
        household.draft?.fields = CatalogueDraft(name: name, room: room, location: location, notes: notes,
                                                 nextMaintenance: next, maintenanceEveryDays: every)
        household.save()
        XCTAssertNil(household.problem)
        return try XCTUnwrap(household.selectedItem)
    }

    private func decode(_ bitmap: Bitmap) throws -> [String] {
        try VisionBarcodeScanner.decode(bitmap).filter { $0.symbology == .qr }.map(\.payload)
    }

    private func queueSnapshot(_ app: AppModel) -> [UUID] { app.queue.map(\.id) }

    // MARK: Entry points

    func testHouseholdIsAWorkspacePageReachedFromTheMenuAndFromLinks() throws {
        XCTAssertTrue(WorkspacePage.allCases.contains(.household))
        XCTAssertEqual(WorkspacePage.household.rawValue, "Household")
        let app = AppModel(persist: false)
        app.showWorkspace(.household)
        XCTAssertEqual(app.workspacePage, .household)
        XCTAssertEqual(app.windowRequest?.scene, .workspace)
        app.showWorkspace(.queue)
        app.handle(.item("zzzzzzzz"))
        XCTAssertEqual(app.workspacePage, .household, "a label scan lands on the Household page")
    }

    func testLabelLinkOpensItsRecordAndMovingTheItemKeepsTheLink() throws {
        let app = app(try rig())
        let item = try add(app, "Christmas decorations", room: "Loft", location: "Blue bin", notes: "Fragile")
        let link = CatalogueLabel.link(for: item.id)
        _ = try add(app, "Camping stove", room: "Garage", location: "Shelf 1")   // selection moves away
        app.household.query = "stove"
        app.household.roomFilter = "Garage"

        app.showWorkspace(.queue)
        app.handle(try XCTUnwrap(URL(string: link).flatMap(AppLink.init)))
        XCTAssertEqual(app.workspacePage, .household)
        XCTAssertEqual(app.household.selection, item.id)
        XCTAssertEqual(app.household.query, "", "opening a record clears filters that would hide it")
        XCTAssertNil(app.household.roomFilter)
        XCTAssertEqual(app.household.draft?.fields.name, "Christmas decorations")

        app.household.draft?.fields.room = "Garage"
        app.household.draft?.fields.location = "Top shelf"
        app.household.save()
        XCTAssertEqual(app.household.selection, item.id)
        XCTAssertEqual(app.household.selectedItem?.place, "Garage › Top shelf")
        XCTAssertTrue(app.household.notice?.contains("QR code is unchanged") == true, app.household.notice ?? "")
        XCTAssertEqual(CatalogueLabel.link(for: item.id), link)

        app.household.select(nil)
        app.handle(try XCTUnwrap(URL(string: link).flatMap(AppLink.init)))
        XCTAssertEqual(app.household.selectedItem?.place, "Garage › Top shelf", "the old QR now shows the new place")
    }

    // MARK: Unknown, removed, malformed and stale scans

    func testUnknownRemovedAndMalformedScansExplainThemselvesAndChangeNothing() throws {
        let rig = try rig()
        let app = app(rig)
        let kept = try add(app, "Ladder")
        let gone = try add(app, "Paddling pool", location: "Shelf 3")
        app.household.requestRemove()
        app.household.confirm()
        XCTAssertNil(app.household.book.item(gone.id))
        let before = try Data(contentsOf: HouseholdCatalogueStore(directory: rig.directory).file)

        app.household.select(nil)
        app.handle(.item("zzzzzzzz"))
        XCTAssertTrue(app.household.problem?.contains("No item with code zzzzzzzz") == true, app.household.problem ?? "")
        XCTAssertNil(app.household.selection)

        app.handle(.item(gone.id.rawValue))
        XCTAssertTrue(app.household.problem?.contains("“Paddling pool” was removed on") == true, app.household.problem ?? "")
        XCTAssertNil(app.household.selection)

        app.handle(.item("not-a-code"))
        XCTAssertTrue(app.household.problem?.contains("isn’t a household item link or code") == true, app.household.problem ?? "")

        app.handle(.item(kept.id.rawValue.uppercased()))
        XCTAssertNil(app.household.problem)
        XCTAssertEqual(app.household.selection, kept.id)
        XCTAssertEqual(try Data(contentsOf: HouseholdCatalogueStore(directory: rig.directory).file), before, "scans never write")
    }

    func testScanOfAMovedItemSaysTheLastLabelIsOutOfDate() throws {
        let app = app(try rig())
        let item = try add(app, "Water filter", room: "Kitchen", location: "Under sink")
        app.household.requestLabel()
        XCTAssertEqual(app.household.selectedItem?.labelOutOfDate, false)
        app.household.draft?.fields.location = "Utility cupboard"
        app.household.save()
        XCTAssertEqual(app.household.selectedItem?.labelOutOfDate, true)
        app.household.select(nil)
        app.handle(.item(item.id.rawValue))
        let notice = try XCTUnwrap(app.household.notice)
        XCTAssertTrue(notice.contains("Kitchen › Under sink"), notice)
        XCTAssertTrue(notice.contains("Kitchen › Utility cupboard"), notice)
        XCTAssertTrue(notice.contains("QR still finds it"), notice)
    }

    // MARK: Staging

    func testStagingQueuesTheExactArtworkAndItsQRDecodesToTheLink() async throws {
        let rig = try rig()
        let app = app(rig)
        let item = try add(app, "Spare bulbs", room: "Hall", location: "Drawer 2")
        let plan = try app.household.book.planLabel(item.id)
        let expected = try Renderer.render(CatalogueLabel.template(for: plan))
        XCTAssertTrue(app.queue.isEmpty)

        app.household.requestLabel()   // a first label needs no confirmation
        XCTAssertNil(app.household.pending)
        XCTAssertNil(app.household.problem, app.household.problem ?? "")
        let row = try XCTUnwrap(app.queue.last)
        XCTAssertEqual(app.queue.count, 1)
        XCTAssertEqual(row.image, expected.bitmap, "the queue holds exactly the confirmed dots")
        XCTAssertTrue(row.designed)
        XCTAssertEqual(row.state, .ready)
        XCTAssertEqual(row.requiredTape, .continuous)
        XCTAssertEqual(row.displayName, "Spare bulbs")
        XCTAssertEqual(try decode(row.image), [CatalogueLabel.link(for: item.id)], "Apple Vision reads the staged QR back")

        let staged = try XCTUnwrap(app.household.selectedItem)
        XCTAssertEqual(staged.label?.location, "Drawer 2")
        XCTAssertEqual(staged.log.last?.kind, .labelStaged)
        // Nothing printed, nothing notified, nothing recorded as printed.
        XCTAssertFalse(app.busy)
        XCTAssertFalse(app.connected)
        XCTAssertTrue(app.history.isEmpty)
        XCTAssertEqual(rig.client.count, 0)
    }

    func testAStagedLabelPrintsItsExactDotsOnTheSimulatorAndOnlyWhenTold() async throws {
        let rig = try rig()
        let app = app(rig)
        let item = try add(app, "Fuse box key", room: "Hall", location: "Hook by the door")
        let plan = try app.household.book.planLabel(item.id)
        let expected = try Renderer.render(CatalogueLabel.template(for: plan)).bitmap
        app.household.requestLabel()
        let frames = rig.directory.appendingPathComponent("frames.log")
        let starts = { (try? String(contentsOf: frames, encoding: .utf8))?.components(separatedBy: " TX START_PRINT(").count ?? 1 }
        await app.connect(simulator: SimulatedPrinter())
        defer { app.disconnect() }
        XCTAssertEqual(starts() - 1, 0, "connecting and staging send nothing to print")

        app.copies = 1   // the copies setting lives in the test process's shared defaults
        app.printAll()
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while app.busy || app.queue.first?.state != .done {
            guard clock.now < deadline else { return XCTFail("the simulated print did not finish") }
            try await clock.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(starts() - 1, 1)
        let page = try XCTUnwrap(app.queue.first?.printedPage?.dots.bitmap)
        XCTAssertEqual(try decode(page), [CatalogueLabel.link(for: item.id)], "the printed page still scans back to the item")
        XCTAssertEqual(app.queue.first?.image, expected, "the dots sent are the dots that were confirmed")
        XCTAssertEqual(rig.client.count, 0)
    }

    func testReplacementNeedsConfirmationKeepsTheQRAndIsBlockedWhileOneIsWaiting() async throws {
        let app = app(try rig())
        let item = try add(app, "Camping stove", room: "Garage", location: "Shelf 1")
        app.household.requestLabel()
        let original = try XCTUnwrap(app.queue.last)
        let link = CatalogueLabel.link(for: item.id)

        // One is still waiting: a second tap does not double up.
        app.household.requestLabel()
        XCTAssertNil(app.household.pending)
        XCTAssertTrue(app.household.problem?.contains("already waiting") == true, app.household.problem ?? "")
        XCTAssertEqual(app.queue.count, 1)

        // Printed (or removed) and then the item moves.
        app.queue[0].state = .done
        app.household.draft?.fields.location = "Loft"
        app.household.save()
        let revision = try XCTUnwrap(app.household.selectedItem).revision
        app.household.requestLabel()
        guard case .label(let plan)? = app.household.pending else { return XCTFail("a replacement waits for confirmation") }
        XCTAssertTrue(plan.replacement)
        XCTAssertTrue(app.household.pending?.message.contains("same QR code") == true)
        XCTAssertTrue(app.household.pending?.message.contains("Nothing prints") == true)
        XCTAssertEqual(app.queue.count, 1, "nothing is queued before confirmation")

        app.household.cancel()
        XCTAssertNil(app.household.pending)
        XCTAssertEqual(app.queue.count, 1)
        XCTAssertEqual(app.household.selectedItem?.revision, revision, "declining records nothing")

        app.household.requestLabel()
        app.household.confirm()
        XCTAssertNil(app.household.problem, app.household.problem ?? "")
        XCTAssertEqual(app.queue.count, 2)
        let replacement = try XCTUnwrap(app.queue.last)
        XCTAssertNotEqual(replacement.image, original.image, "the text changed with the move")
        XCTAssertEqual(try decode(replacement.image), [link])
        XCTAssertEqual(try decode(original.image), [link], "the QR is the same one")
        XCTAssertEqual(app.household.selectedItem?.log.last?.kind, .replacementStaged)
        XCTAssertEqual(app.household.selectedItem?.labelOutOfDate, false)
    }

    func testAReplacementReviewedBeforeAnEditIsRefusedAfterIt() async throws {
        let app = app(try rig())
        _ = try add(app, "Smoke alarm", room: "Hall", location: "Ceiling")
        app.household.requestLabel()
        app.queue[0].state = .done
        app.household.draft?.fields.location = "Landing"
        app.household.save()
        app.household.requestLabel()
        XCTAssertNotNil(app.household.pending)
        // Edited again while the confirmation is showing.
        app.household.draft?.fields.location = "Stairwell"
        app.household.save()
        app.household.confirm()
        XCTAssertTrue(app.household.problem?.contains("changed after you reviewed") == true, app.household.problem ?? "")
        XCTAssertEqual(app.queue.count, 1, "stale words are never queued")
        XCTAssertNotEqual(app.household.selectedItem?.label?.location, "Landing")
    }

    // MARK: Maintenance

    func testMaintenanceAndRenewalAreRecordedOnlyAfterConfirmation() throws {
        let app = app(try rig())
        let today = app.household.todayString
        let overdue = try XCTUnwrap(CatalogueDay.adding(-3, to: today))
        let item = try add(app, "Water filter", room: "Kitchen", location: "Under sink", next: overdue, every: 90)
        XCTAssertEqual(app.household.attentionCount, 1)
        XCTAssertEqual(app.household.status(of: item), .overdue(byDays: 3))
        let before = app.household.book

        app.household.requestMaintenance(.maintenance)
        guard case .maintenance(let plan)? = app.household.pending else { return XCTFail() }
        XCTAssertEqual(plan.next, CatalogueDay.adding(90, to: today))
        XCTAssertEqual(app.household.pending?.confirmTitle, "Record Maintenance")
        XCTAssertEqual(app.household.book, before, "asking does not record")
        app.household.cancel()
        XCTAssertEqual(app.household.book, before, "declining does not record")

        app.household.requestMaintenance(.renewal)
        XCTAssertEqual(app.household.pending?.title, "Record renewal?")
        app.household.confirm()
        let after = try XCTUnwrap(app.household.selectedItem)
        XCTAssertEqual(after.nextMaintenance, CatalogueDay.adding(90, to: today))
        XCTAssertEqual(after.log.last?.kind, .renewal)
        XCTAssertEqual(app.household.attentionCount, 0)
        XCTAssertEqual(app.household.draft?.fields.nextMaintenance, after.nextMaintenance, "the form shows the new date")
        XCTAssertTrue(app.household.notice?.contains("Recorded renewal") == true, app.household.notice ?? "")
    }

    func testAttentionCountFollowsRoomAndSearchWithoutDiscardingDraft() throws {
        let app = app(try rig())
        let home = app.household
        try add(app, "Air filter", room: "Garage", next: home.todayString)
        try add(app, "Spice jar", room: "Kitchen")
        home.draft?.fields.notes = "Keep this edit"
        home.attentionOnly = true
        home.roomFilter = "Kitchen"
        XCTAssertEqual(home.attentionCount, 0)
        XCTAssertTrue(home.visibleItems.isEmpty)
        home.roomFilter = nil
        home.query = "filter"
        XCTAssertEqual(home.attentionCount, 1)
        home.clearFilters()
        XCTAssertEqual(home.visibleItems.count, 2)
        XCTAssertEqual(home.draft?.fields.notes, "Keep this edit")
    }

    func testAttentionFilterShowsOnlyDueItems() throws {
        let app = app(try rig())
        let today = app.household.todayString
        try add(app, "Quiet item", location: "A")
        try add(app, "Soon item", location: "B", next: CatalogueDay.adding(5, to: today))
        try add(app, "Later item", location: "C", next: CatalogueDay.adding(60, to: today))
        app.household.select(nil)
        app.household.attentionOnly = true
        XCTAssertEqual(app.household.visibleItems.map(\.name), ["Soon item"])
        app.household.attentionOnly = false
        app.household.query = "item"
        XCTAssertEqual(app.household.visibleItems.count, 3)
    }

    // MARK: Editing guards

    func testDuplicatesAndUnsavedChangesAreHandledInTheForm() throws {
        let app = app(try rig())
        let first = try add(app, "Ladder", location: "Wall")
        let second = try add(app, "Toolbox", location: "Bench")

        app.household.beginNewItem()
        app.household.draft?.fields = CatalogueDraft(name: "ladder", room: "garage", location: "WALL")
        app.household.save()
        XCTAssertTrue(app.household.problem?.contains("already in that room and location") == true, app.household.problem ?? "")
        XCTAssertEqual(app.household.book.items.count, 2)

        app.household.draft?.fields.location = "Roof"
        XCTAssertTrue(app.household.isDirty)
        XCTAssertFalse(app.household.select(first.id), "unsaved changes block moving on")
        XCTAssertTrue(app.household.problem?.contains("Save or revert") == true)
        app.household.revert()
        XCTAssertNil(app.household.draft)
        XCTAssertTrue(app.household.select(second.id))
        XCTAssertEqual(app.household.draft?.fields.name, "Toolbox")

        app.household.draft?.fields.location = "Wall"   // moving onto another item's spot
        app.household.draft?.fields.name = "Ladder"
        app.household.save()
        XCTAssertTrue(app.household.problem?.contains("already in that room and location") == true, app.household.problem ?? "")
        XCTAssertEqual(app.household.book.item(second.id)?.name, "Toolbox")
    }

    func testRemovalNeedsConfirmationAndLeavesATombstone() throws {
        let app = app(try rig())
        let item = try add(app, "Old kettle", room: "Kitchen", location: "Shelf")
        app.household.requestRemove()
        XCTAssertEqual(app.household.pending?.destructive, true)
        app.household.cancel()
        XCTAssertNotNil(app.household.book.item(item.id))
        app.household.requestRemove()
        app.household.confirm()
        XCTAssertNil(app.household.book.item(item.id))
        XCTAssertEqual(app.household.book.retired.map(\.id), [item.id])
        XCTAssertNil(app.household.selection)
    }

    // MARK: Persistence and damage

    func testTheCatalogueSurvivesARelaunch() throws {
        let rig = try rig()
        let first = app(rig)
        let item = try add(first, "Passport folder", room: "Study", location: "Desk drawer", notes: "Renew 2031")
        let second = app(rig)
        second.household.reload()
        XCTAssertEqual(second.household.book.item(item.id)?.notes, "Renew 2031")
        second.handle(.item(item.id.rawValue))
        XCTAssertEqual(second.household.selection, item.id)
    }

    func testAnUnreadableCatalogueIsReportedAndNeverOverwritten() throws {
        let rig = try rig()
        let store = HouseholdCatalogueStore(directory: rig.directory)
        let junk = Data("{ this is not a catalogue".utf8)
        try junk.write(to: store.file)
        let app = app(rig)
        app.household.reload()
        XCTAssertTrue(app.household.problem?.contains("left untouched") == true, app.household.problem ?? "")
        app.household.beginNewItem()
        app.household.draft?.fields = CatalogueDraft(name: "Lamp", room: "Lounge")
        app.household.save()
        XCTAssertTrue(app.household.problem?.contains("left untouched") == true, app.household.problem ?? "")
        XCTAssertEqual(try Data(contentsOf: store.file), junk)
    }

    // MARK: Export and import

    func testExportThenImportOnAnotherMacKeepsIdentifiersAndNeverOverwrites() throws {
        let rigA = try rig(), rigB = try rig()
        let source = app(rigA), target = app(rigB)
        let lights = try add(source, "Café lights", room: "Garage", location: "Shelf 2", notes: "Warm white")
        let tent = try add(source, "Tent", room: "Loft", location: "Corner")
        let file = rigA.directory.appendingPathComponent("export.json")
        source.household.export(to: file)
        XCTAssertNil(source.household.problem)
        XCTAssertTrue(source.household.notice?.contains("Exported 2 items") == true, source.household.notice ?? "")

        target.household.beginImport(from: file)
        guard case .importFile(_, let plan)? = target.household.pending else { return XCTFail(target.household.problem ?? "no plan") }
        XCTAssertEqual(plan.report.added.count, 2)
        XCTAssertTrue(target.household.book.items.isEmpty, "the plan is shown before anything changes")
        target.household.cancel()
        XCTAssertTrue(target.household.book.items.isEmpty)

        target.household.beginImport(from: file)
        XCTAssertEqual(target.household.pending?.confirmTitle, "Import 2")
        target.household.confirm()
        XCTAssertEqual(Set(target.household.book.items.map(\.id)), [lights.id, tent.id])
        target.handle(.item(lights.id.rawValue))
        XCTAssertEqual(target.household.draft?.fields.notes, "Warm white", "a label printed on one Mac resolves on the other")

        // Importing it again changes nothing; a local edit is not overwritten.
        target.household.draft?.fields.location = "Shelf 9"
        target.household.save()
        target.household.beginImport(from: file)
        guard case .importFile(_, let again)? = target.household.pending else { return XCTFail() }
        XCTAssertEqual(again.report.added, [])
        XCTAssertEqual(again.report.unchanged, 1)
        XCTAssertEqual(again.report.skipped.count, 1)
        XCTAssertEqual(target.household.pending?.confirmTitle, "Close")
        let before = target.household.book
        target.household.confirm()
        XCTAssertEqual(target.household.book, before)
        XCTAssertEqual(target.household.book.item(lights.id)?.location, "Shelf 9")
    }

    func testBadImportFilesAreRefusedWithAReason() throws {
        let rig = try rig()
        let app = app(rig)
        let notJSON = rig.directory.appendingPathComponent("notes.json")
        try Data("hello".utf8).write(to: notJSON)
        app.household.beginImport(from: notJSON)
        XCTAssertNil(app.household.pending)
        XCTAssertTrue(app.household.problem?.contains("isn’t a household catalogue export") == true, app.household.problem ?? "")

        let newer = rig.directory.appendingPathComponent("newer.json")
        try Data(#"{"format":"supvan-household-catalogue","version":7,"items":[]}"#.utf8).write(to: newer)
        app.household.beginImport(from: newer)
        XCTAssertNil(app.household.pending)
        XCTAssertTrue(app.household.problem?.contains("newer version") == true, app.household.problem ?? "")

        app.household.beginImport(from: rig.directory.appendingPathComponent("missing.json"))
        XCTAssertNil(app.household.pending)
        XCTAssertNotNil(app.household.problem)
        XCTAssertTrue(app.household.book.items.isEmpty)
    }
}
#endif
