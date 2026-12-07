import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

/// In-memory stand-in for the notification centre. Keyed by identifier like the real one,
/// so adding the same identifier replaces the pending request.
final class RecordingReminderClient: ReminderNotificationClient, @unchecked Sendable {
    private let lock = NSLock()
    private var _pending: [String: ExpiryReminder] = [:]
    private var _scheduleCalls = 0
    private var _cancelled: [String] = []
    var authorised = true
    var failure: Error?

    var pending: [String: ExpiryReminder] { lock.withLock { _pending } }
    var scheduleCalls: Int { lock.withLock { _scheduleCalls } }
    var cancelled: [String] { lock.withLock { _cancelled } }

    func requestAuthorization() async -> Bool { authorised }

    func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws {
        if let failure { throw failure }
        lock.withLock { _scheduleCalls += 1; _pending[reminder.id] = reminder }
    }

    func cancel(ids: [String]) async {
        lock.withLock { _cancelled += ids; for id in ids { _pending[id] = nil } }
    }
}

final class ExpiryReminderTests: XCTestCase {
    private let pacific = TimeZone(identifier: "America/Los_Angeles")!

    private func instant(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func plan(_ expiry: String, lead: Int, now: String, zone: TimeZone? = nil) throws -> ExpiryReminder.Plan {
        try ExpiryReminder.plan(.init(title: "Soup", expiry: expiry, daysBefore: lead), now: instant(now), timeZone: zone ?? pacific)
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    // MARK: Identity

    func testIdentifierIsDeterministicAndIgnoresCaseSpacingAndLead() {
        let id = ExpiryReminder.identifier(title: "Tomato soup", expiry: "2026-12-20")
        XCTAssertEqual(id, ExpiryReminder.identifier(title: "  tomato   SOUP ", expiry: "2026-12-20"))
        XCTAssertNotEqual(id, ExpiryReminder.identifier(title: "Tomato soup", expiry: "2026-12-21"))
        XCTAssertNotEqual(id, ExpiryReminder.identifier(title: "Pea soup", expiry: "2026-12-20"))
        // Pinned: changing the hash would orphan reminders already scheduled by an earlier launch.
        XCTAssertEqual(id, "dev.adavenport.supvan-mac.expiry.fc1fa25f9fcb80f3")
    }

    // MARK: Fire dates

    func testFiresAtNineLocalTwoDaysBeforeAndBodyReadsNaturally() throws {
        let result = try plan("2026-12-20", lead: 2, now: "2026-12-17T23:59:00-08:00")
        guard case .upcoming(let reminder) = result else { return XCTFail("\(result)") }
        XCTAssertEqual(reminder.fire, DateComponents(year: 2026, month: 12, day: 18, hour: 9, minute: 0))
        XCTAssertEqual(reminder.body, "Soup expires in 2 days")
        XCTAssertEqual(reminder.fireDescription, "2026-12-18 09:00")
        XCTAssertEqual(try plan("2026-12-20", lead: 1, now: "2026-12-01T00:00:00Z").reminder.body, "Soup expires tomorrow")
        XCTAssertEqual(try plan("2026-12-20", lead: 0, now: "2026-12-01T00:00:00Z").reminder.body, "Soup expires today")
    }

    func testReminderMomentMustBeStrictlyInTheFuture() throws {
        // 2026-12-18 09:00 PST is 17:00Z.
        XCTAssertEqual(try plan("2026-12-20", lead: 2, now: "2026-12-18T16:59:59Z").reminder.fireDescription, "2026-12-18 09:00")
        if case .upcoming = try plan("2026-12-20", lead: 2, now: "2026-12-18T16:59:59Z") {} else { XCTFail("one second before") }
        if case .pastDue = try plan("2026-12-20", lead: 2, now: "2026-12-18T17:00:00Z") {} else { XCTFail("at the moment") }
        if case .pastDue = try plan("2026-12-20", lead: 2, now: "2026-12-19T08:00:00Z") {} else { XCTFail("after") }
        // Local midnight: 23:59 on the 17th is still before the 18th at 09:00 in Los Angeles but already the 18th in UTC.
        if case .upcoming = try plan("2026-12-20", lead: 2, now: "2026-12-18T07:59:00Z") {} else { XCTFail("local midnight") }
    }

    func testCalendarArithmeticAcrossMonthYearAndLeapDay() throws {
        XCTAssertEqual(try plan("2027-01-02", lead: 5, now: "2026-01-01T00:00:00Z").reminder.fire.day, 28)
        XCTAssertEqual(try plan("2027-01-02", lead: 5, now: "2026-01-01T00:00:00Z").reminder.fire.year, 2026)
        XCTAssertEqual(try plan("2028-03-01", lead: 1, now: "2028-01-01T00:00:00Z").reminder.fireDescription, "2028-02-29 09:00")
        XCTAssertEqual(try plan("2027-03-01", lead: 1, now: "2027-01-01T00:00:00Z").reminder.fireDescription, "2027-02-28 09:00")
        XCTAssertThrowsError(try plan("2026-02-30", lead: 1, now: "2026-01-01T00:00:00Z"))
        XCTAssertThrowsError(try plan("20261220", lead: 1, now: "2026-01-01T00:00:00Z"))
        XCTAssertThrowsError(try plan("2026-12-20", lead: 366, now: "2026-01-01T00:00:00Z"))
        XCTAssertThrowsError(try plan("2026-12-20", lead: -1, now: "2026-01-01T00:00:00Z"))
    }

    func testDaylightSavingKeepsNineLocalWithoutDriftingAnHour() throws {
        // Spring forward 2027-03-14 02:00 PST -> PDT. 09:00 is PST (17:00Z) before it and PDT (16:00Z) after.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = pacific
        let before = try plan("2027-03-15", lead: 3, now: "2027-03-01T00:00:00Z").reminder
        let after = try plan("2027-03-15", lead: 1, now: "2027-03-01T00:00:00Z").reminder
        XCTAssertEqual(before.fireDescription, "2027-03-12 09:00")
        XCTAssertEqual(after.fireDescription, "2027-03-14 09:00")
        XCTAssertEqual(calendar.date(from: before.fire), instant("2027-03-12T17:00:00Z"))
        XCTAssertEqual(calendar.date(from: after.fire), instant("2027-03-14T16:00:00Z"))
        // Fall back 2026-11-01 02:00 PDT -> PST.
        let fall = try plan("2026-11-02", lead: 1, now: "2026-10-01T00:00:00Z").reminder
        XCTAssertEqual(fall.fireDescription, "2026-11-01 09:00")
        XCTAssertEqual(calendar.date(from: fall.fire), instant("2026-11-01T17:00:00Z"))
        // Lead measured in whole calendar days across the change, not 24-hour blocks.
        XCTAssertEqual(try plan("2026-11-02", lead: 2, now: "2026-10-01T00:00:00Z").reminder.fireDescription, "2026-10-31 09:00")
    }

    func testOtherTimeZoneStillMeansNineLocal() throws {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tokyo
        let reminder = try plan("2026-12-20", lead: 2, now: "2026-12-01T00:00:00Z", zone: tokyo).reminder
        XCTAssertEqual(calendar.date(from: reminder.fire), instant("2026-12-18T00:00:00Z"))
    }

    // MARK: Template opt-in

    private func dateElement(_ field: LabelDateField, y: Int = 40) -> Template.Element {
        .text(.init(x: 8, y: y, w: 320, h: 24, text: "", size: 16, dateField: field))
    }

    private func context(_ text: String) -> LabelDateContext { LabelDateContext(instant: instant(text), timeZone: pacific) }

    func testOnlyOptedInDateLayersProduceAReminderAndTitleComesFromLabelText() throws {
        let off = Template(name: "Freezer", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 320, h: 24, text: "Tomato soup", size: 16)),
            dateElement(.init(daysOffset: 14)),
        ])
        XCTAssertNil(try off.expiryReminder(dateContext: context("2026-12-06T18:00:00Z")))
        var on = off
        on.elements[1] = dateElement(.init(daysOffset: 14, remindDaysBefore: 2))
        let request = try XCTUnwrap(on.expiryReminder(dateContext: context("2026-12-06T18:00:00Z")))
        XCTAssertEqual(request, .init(title: "Tomato soup", expiry: "2026-12-20", daysBefore: 2))
        // Template with no text at all falls back to its name; fields are filled before use.
        let named = Template(name: "Pantry jar", lengthMM: 50, elements: [dateElement(.init(daysOffset: 1, remindDaysBefore: 0))])
        XCTAssertEqual(try named.expiryReminder(dateContext: context("2026-12-06T18:00:00Z"))?.title, "Pantry jar")
        let field = Template(name: "Jar", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 320, h: 24, text: "{{item}}  jam", size: 16)),
            dateElement(.init(daysOffset: 1, remindDaysBefore: 0)),
        ])
        XCTAssertEqual(try field.expiryReminder(record: ["item": "Plum"], dateContext: context("2026-12-06T18:00:00Z"))?.title, "Plum jam")
    }

    func testSeveralOptedInDatesYieldOnlyTheEarliestReminder() throws {
        let template = Template(name: "Two", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 320, h: 24, text: "Yoghurt", size: 16)),
            dateElement(.init(daysOffset: 30, remindDaysBefore: 1), y: 32),
            dateElement(.init(daysOffset: 10, remindDaysBefore: 3), y: 56),
        ])
        let request = try XCTUnwrap(template.expiryReminder(dateContext: context("2026-12-06T18:00:00Z")))
        XCTAssertEqual(request.expiry, "2026-12-16")
        XCTAssertEqual(request.daysBefore, 3)
    }

    func testExistingTemplatesAndSavedFilesKeepWorkingAndOmitTheNewKey() throws {
        // A file written before reminders existed has no key at all and still opens.
        let old = Template(name: "Old", lengthMM: 50, elements: [dateElement(.init(daysOffset: 3))])
        let legacy = try old.encoded()
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("remindDaysBefore"))
        let template = try Template.decode(legacy)
        guard case .text(let text) = template.elements[0] else { return XCTFail() }
        XCTAssertNil(text.dateField?.remindDaysBefore)
        XCTAssertEqual(template, old)
        let withLead = Template(name: "New", lengthMM: 50, elements: [dateElement(.init(remindDaysBefore: 4))])
        XCTAssertEqual(try Template.decode(withLead.encoded()), withLead)
        let bad = Template(name: "Bad", lengthMM: 50, elements: [dateElement(.init(remindDaysBefore: 366))])
        XCTAssertThrowsError(try Template.decode(bad.encoded()))
        // A queue row or history label saved before reminders existed still decodes.
        let oldLabel = #"{"path":"/x","name":"X","edits":{"crop":false,"dilate":false,"invert":false,"scale":1},"skip":false,"done":true}"#
        XCTAssertNil(try JSONDecoder().decode(SavedLabel.self, from: Data(oldLabel.utf8)).reminder)
    }

    func testBatchAndSeriesRowsEachCarryTheirOwnReminder() throws {
        let template = Template(name: "Jars", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 320, h: 24, text: "{{item}}", size: 16)),
            dateElement(.init(daysOffset: 10, remindDaysBefore: 2)),
        ])
        let day = context("2026-12-06T18:00:00Z")
        let table = try CSVTable.parse("item\nJam\nChutney\n")
        let batch = LabelBatch(template: template, table: table, values: [:], dateContext: day)
        XCTAssertEqual(try batch.render(rows: 1...2).map { $0.reminder?.title }, ["Jam", "Chutney"])
        XCTAssertEqual(try batch.render(row: 1).reminder?.expiry, "2026-12-16")
        let series = try NumberedLabelSeries(template: template, field: "item", first: "BIN-001", count: 3, values: [:], dateContext: day)
        XCTAssertEqual(try series.renderAll().map { $0.reminder?.title }, ["BIN-001", "BIN-002", "BIN-003"])
    }

    // MARK: Scheduling

    private func scheduler(_ directory: URL, _ client: RecordingReminderClient, now: String = "2026-12-06T18:00:00Z") -> ReminderScheduler {
        let moment = instant(now)
        let zone = pacific
        return ReminderScheduler(store: ReminderLedgerStore(directory: directory), client: client, now: { moment }, timeZone: { zone })
    }

    private let soup = ExpiryReminderRequest(title: "Tomato soup", expiry: "2026-12-20", daysBefore: 2)

    func testFirstPrintSchedulesOneReminderAndReprintsNeverAddAnother() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        let batch = UUID()
        let first = await scheduler(directory, client).schedule(soup, history: .init(batch: batch, position: 0))
        guard case .scheduled(let reminder) = first else { return XCTFail("\(first)") }
        XCTAssertEqual(client.pending.keys.sorted(), [reminder.id])
        XCTAssertEqual(client.scheduleCalls, 1)
        // A reprint, even from a relaunched app with a fresh scheduler, finds the reminder.
        for position in 1...3 {
            let again = await scheduler(directory, client).schedule(soup, history: .init(batch: UUID(), position: position))
            XCTAssertEqual(again, .alreadyScheduled(reminder))
        }
        XCTAssertEqual(client.scheduleCalls, 1)
        let entries = try ReminderLedgerStore(directory: directory).load().entries
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].history, .init(batch: batch, position: 0), "The first print remains the notification's target")
        XCTAssertEqual(entries[0].fire, "2026-12-18 09:00")
    }

    func testChangingTheLeadReschedulesTheSameNotification() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        let sut = scheduler(directory, client)
        guard case .scheduled(let first) = await sut.schedule(soup) else { return XCTFail() }
        var earlier = soup
        earlier.daysBefore = 4
        guard case .rescheduled(let second) = await sut.schedule(earlier) else { return XCTFail() }
        XCTAssertEqual(first.id, second.id)
        XCTAssertEqual(client.pending.count, 1)
        XCTAssertEqual(client.pending[first.id]?.fireDescription, "2026-12-16 09:00")
        guard case .rescheduled(let third) = await sut.reschedule(id: first.id, daysBefore: 1) else { return XCTFail() }
        XCTAssertEqual(third.fireDescription, "2026-12-19 09:00")
        XCTAssertEqual(try ReminderLedgerStore(directory: directory).load().entries.map(\.daysBefore), [1])
        // Reschedule into the past refuses and leaves the existing reminder alone.
        let late = scheduler(directory, client, now: "2026-12-19T17:30:00Z")
        guard case .pastDue = await late.reschedule(id: first.id, daysBefore: 2) else { return XCTFail() }
        XCTAssertEqual(client.pending[first.id]?.fireDescription, "2026-12-19 09:00")
    }

    func testCancelledReminderStaysCancelledOnReprintUntilExplicitlyRestored() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        let sut = scheduler(directory, client)
        guard case .scheduled(let reminder) = await sut.schedule(soup) else { return XCTFail() }
        await sut.cancel(id: reminder.id)
        XCTAssertTrue(client.pending.isEmpty)
        XCTAssertEqual(client.cancelled, [reminder.id])
        XCTAssertTrue(try ReminderLedgerStore(directory: directory).load().scheduled.isEmpty)
        let reprint = await sut.schedule(soup)
        XCTAssertEqual(reprint, .previouslyCancelled(reminder))
        XCTAssertNil(reprint.message)
        XCTAssertEqual(client.scheduleCalls, 1)
        guard case .rescheduled = await sut.reschedule(id: reminder.id, daysBefore: 2) else { return XCTFail() }
        XCTAssertEqual(client.pending.count, 1)
        XCTAssertEqual(try ReminderLedgerStore(directory: directory).load().scheduled.count, 1)
    }

    func testPastDueDeniedAndFailedSchedulesLeaveNothingBehind() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        let past = await scheduler(directory, client, now: "2026-12-19T00:00:00Z").schedule(soup)
        guard case .pastDue = past else { return XCTFail("\(past)") }
        XCTAssertEqual(past.message, "No reminder set: 2026-12-18 09:00 has already passed.")

        client.authorised = false
        let denied = await scheduler(directory, client).schedule(soup)
        XCTAssertEqual(denied, .notAuthorised)

        client.authorised = true
        client.failure = NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "no"])
        let failed = await scheduler(directory, client).schedule(soup)
        guard case .failed = failed else { return XCTFail("\(failed)") }

        XCTAssertEqual(client.scheduleCalls, 0)
        XCTAssertTrue(try ReminderLedgerStore(directory: directory).load().entries.isEmpty)
        client.failure = nil
        guard case .scheduled = await scheduler(directory, client).schedule(soup) else { return XCTFail("a later try works") }
    }

    func testDifferentLabelsAndDatesKeepSeparateReminders() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        let sut = scheduler(directory, client)
        _ = await sut.schedule(soup)
        _ = await sut.schedule(.init(title: "Pea soup", expiry: "2026-12-20", daysBefore: 2))
        _ = await sut.schedule(.init(title: "Tomato soup", expiry: "2026-12-25", daysBefore: 2))
        XCTAssertEqual(client.pending.count, 3)
        XCTAssertEqual(try ReminderLedgerStore(directory: directory).load().scheduled.map(\.fire),
                       ["2026-12-18 09:00", "2026-12-18 09:00", "2026-12-23 09:00"])
    }

    func testOldRecordsArePrunedAndDamagedLedgerIsNotOverwritten() async throws {
        let directory = try temporaryDirectory()
        let client = RecordingReminderClient()
        _ = await scheduler(directory, client).schedule(soup)
        scheduler(directory, client, now: "2027-01-25T00:00:00Z").prune()
        XCTAssertTrue(try ReminderLedgerStore(directory: directory).load().entries.isEmpty)

        let file = directory.appendingPathComponent("expiry-reminders.json")
        try Data("{not json".utf8).write(to: file)
        let outcome = await scheduler(directory, client).schedule(soup)
        guard case .failed = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(try Data(contentsOf: file), Data("{not json".utf8))
    }
}
