// Opt-in expiry reminders for labelled food (#21). A Date layer can ask to be
// reminded N days before the date it prints. The reminder is keyed by what the
// label says and the day it expires, so printing the same label again, from the
// queue or from History, finds the same reminder instead of adding another.
//
// Delivery sits behind `ReminderNotificationClient`: the app adapts it to the
// system notification centre, and tests use an in-memory client. Nothing in
// this file touches the real notification centre.

import Foundation

/// What a printed label asked for. Stored with the queue row and print history.
public struct ExpiryReminderRequest: Codable, Equatable, Sendable {
    public var title: String
    /// Local calendar day printed on the label, `yyyy-MM-dd`.
    public var expiry: String
    public var daysBefore: Int

    public init(title: String, expiry: String, daysBefore: Int) {
        self.title = title
        self.expiry = expiry
        self.daysBefore = daysBefore
    }
}

/// A concrete notification: fires at `hour:minute` local time on the given day.
public struct ExpiryReminder: Equatable, Sendable {
    public static let identifierPrefix = "dev.adavenport.supvan-mac.expiry."
    public static let fireHour = 9
    public static let fireMinute = 0

    public let id: String
    public let title: String
    public let expiry: String
    public let daysBefore: Int
    /// Local year, month, day, hour and minute. No instant: a time-zone or DST
    /// change keeps the reminder at 09:00 on the same calendar day.
    public let fire: DateComponents
    public let body: String

    /// Stable across launches. FNV-1a over the normalised title and expiry day, so
    /// the same label text and expiry day always give the same identifier,
    /// whatever the lead time. Changing the lead reschedules the one reminder.
    public static func identifier(title: String, expiry: String) -> String {
        let normalised = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in "\(normalised)\n\(expiry)".utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return identifierPrefix + String(format: "%016llx", hash)
    }

    public var fireDescription: String {
        String(format: "%04d-%02d-%02d %02d:%02d", fire.year ?? 0, fire.month ?? 0, fire.day ?? 0, fire.hour ?? 0, fire.minute ?? 0)
    }

    public enum Plan: Equatable, Sendable {
        case upcoming(ExpiryReminder)
        /// The reminder moment is not in the future. Nothing is scheduled.
        case pastDue(ExpiryReminder)

        public var reminder: ExpiryReminder {
            switch self {
            case .upcoming(let reminder), .pastDue(let reminder): return reminder
            }
        }
    }

    public static func plan(_ request: ExpiryReminderRequest, now: Date = Date(), timeZone: TimeZone = .current) throws -> Plan {
        guard ExpiryReminderRequest.leadRange.contains(request.daysBefore) else {
            throw LabelError.template("Reminder lead must be between 0 and \(LabelDateField.allowedReminderLeads.upperBound) days")
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = request.expiry.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, request.expiry.count == 10,
              let noon = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              case let check = calendar.dateComponents([.year, .month, .day], from: noon),
              check.year == parts[0], check.month == parts[1], check.day == parts[2],
              let reminderDay = calendar.date(byAdding: .day, value: -request.daysBefore, to: noon) else {
            throw LabelError.template("The expiry date “\(request.expiry)” is not a valid day")
        }
        let day = calendar.dateComponents([.year, .month, .day], from: reminderDay)
        let fire = DateComponents(year: day.year, month: day.month, day: day.day, hour: fireHour, minute: fireMinute)
        let body: String
        switch request.daysBefore {
        case 0: body = "\(request.title) expires today"
        case 1: body = "\(request.title) expires tomorrow"
        default: body = "\(request.title) expires in \(request.daysBefore) days"
        }
        let reminder = ExpiryReminder(id: identifier(title: request.title, expiry: request.expiry), title: request.title,
                                      expiry: request.expiry, daysBefore: request.daysBefore, fire: fire, body: body)
        guard let moment = calendar.date(from: fire), moment > now else { return .pastDue(reminder) }
        return .upcoming(reminder)
    }
}

extension ExpiryReminderRequest {
    static let leadRange = LabelDateField.allowedReminderLeads
}

extension Template {
    /// The reminder this label asks for, or nil when no Date layer opted in.
    /// With several opted-in dates the earliest reminder wins, so one label
    /// never produces more than one notification. The title is the first line
    /// of non-date text, falling back to the template name.
    public func expiryReminder(record: [String: String] = [:], dateContext: LabelDateContext = .init()) throws -> ExpiryReminderRequest? {
        var earliest: (day: String, lead: Int, fire: String)?
        for element in elements {
            guard case .text(let text) = element, let field = text.dateField, let lead = field.remindDaysBefore else { continue }
            let day = try field.day(in: dateContext)
            let plan = try ExpiryReminder.plan(ExpiryReminderRequest(title: "x", expiry: day, daysBefore: lead),
                                               now: .distantPast, timeZone: dateContext.timeZone)
            let key = plan.reminder.fireDescription
            if earliest == nil || key < earliest!.fire { earliest = (day, lead, key) }
        }
        guard let earliest else { return nil }
        var title = name
        for element in elements {
            guard case .text(let text) = element, text.dateField == nil else { continue }
            let line = Self.fill(text.text, record).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !line.isEmpty { title = line; break }
        }
        if title.count > 60 { title = String(title.prefix(59)) + "…" }
        return ExpiryReminderRequest(title: title, expiry: earliest.day, daysBefore: earliest.lead)
    }
}

// MARK: Delivery

public protocol ReminderNotificationClient: Sendable {
    /// True when the system allows alerts. May prompt the operator the first time.
    func requestAuthorization() async -> Bool
    /// Adding a reminder whose identifier is already pending replaces it.
    func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws
    func cancel(ids: [String]) async
}

/// The History row a notification opens.
public struct ReminderHistoryTarget: Codable, Equatable, Sendable {
    public var batch: UUID
    public var position: Int

    public init(batch: UUID, position: Int) {
        self.batch = batch
        self.position = position
    }
}

/// Makes no system calls. Used for the simulator, snapshots and tests.
public struct DisabledReminderClient: ReminderNotificationClient {
    public init() {}
    public func requestAuthorization() async -> Bool { false }
    public func schedule(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?) async throws {}
    public func cancel(ids: [String]) async {}
}

public struct ReminderLedger: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public enum State: String, Codable, Sendable { case scheduled, cancelled }

        public var id: String
        public var title: String
        public var expiry: String
        public var daysBefore: Int
        public var fire: String
        public var state: State
        public var history: ReminderHistoryTarget?
    }

    public private(set) var entries: [Entry] = []
    public init() {}

    public func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }
    public var scheduled: [Entry] { entries.filter { $0.state == .scheduled }.sorted { ($0.fire, $0.id) < ($1.fire, $1.id) } }

    mutating func set(_ entry: Entry) {
        if let index = entries.firstIndex(where: { $0.id == entry.id }) { entries[index] = entry } else { entries.append(entry) }
    }

    mutating func remove(_ id: String) { entries.removeAll { $0.id == id } }

    /// Forget reminders that ended more than 30 days ago, including their
    /// cancellation records. A reprint that late may remind again.
    mutating func prune(now: Date, timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let cutoff = calendar.date(byAdding: .day, value: -30, to: now) else { return }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        entries.removeAll { entry in formatter.date(from: entry.expiry).map { $0 < cutoff } ?? false }
    }
}

public struct ReminderLedgerStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("expiry-reminders.json") }

    public init(directory: URL) { self.directory = directory }

    public func load() throws -> ReminderLedger {
        do { return try JSONDecoder().decode(ReminderLedger.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return ReminderLedger() }
    }

    @discardableResult
    public func update<T>(_ change: (inout ReminderLedger) throws -> T) throws -> T {
        try withStorageLock(directory.appendingPathComponent("expiry-reminders.lock")) {
            var ledger = try load()
            let result = try change(&ledger)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try encoder.encode(ledger).write(to: file, options: .atomic)
            return result
        }
    }
}

public enum ReminderOutcome: Equatable, Sendable {
    case scheduled(ExpiryReminder)
    /// Same label and day were already scheduled, for example by a reprint.
    case alreadyScheduled(ExpiryReminder)
    /// The operator moved the lead time; the one reminder was replaced.
    case rescheduled(ExpiryReminder)
    /// The operator cancelled this reminder earlier. A reprint does not revive it.
    case previouslyCancelled(ExpiryReminder)
    case pastDue(ExpiryReminder)
    case notAuthorised
    case failed(String)

    public var message: String? {
        switch self {
        case .scheduled(let r), .rescheduled(let r): return "Reminder set for \(r.fireDescription): \(r.body)."
        case .alreadyScheduled, .previouslyCancelled: return nil
        case .pastDue(let r): return "No reminder set: \(r.fireDescription) has already passed."
        case .notAuthorised: return "Expiry reminder not set. Allow notifications for Supvan Print in System Settings."
        case .failed(let reason): return "Could not set the expiry reminder. \(reason)"
        }
    }
}

public struct ReminderScheduler: Sendable {
    public let store: ReminderLedgerStore
    public let client: any ReminderNotificationClient
    private let now: @Sendable () -> Date
    private let timeZone: @Sendable () -> TimeZone

    public init(store: ReminderLedgerStore, client: any ReminderNotificationClient,
                now: @escaping @Sendable () -> Date = { Date() },
                timeZone: @escaping @Sendable () -> TimeZone = { .current }) {
        self.store = store
        self.client = client
        self.now = now
        self.timeZone = timeZone
    }

    /// Schedule once for a printed label. Safe to call again for the same label,
    /// for example on a reprint: it neither adds a second notification nor revives
    /// one the operator cancelled.
    public func schedule(_ request: ExpiryReminderRequest, history: ReminderHistoryTarget? = nil) async -> ReminderOutcome {
        do {
            let plan = try ExpiryReminder.plan(request, now: now(), timeZone: timeZone())
            let reminder = plan.reminder
            let existing = try store.load().entry(reminder.id)
            if let existing {
                if existing.state == .cancelled { return .previouslyCancelled(reminder) }
                if existing.daysBefore == request.daysBefore, existing.fire == reminder.fireDescription {
                    return .alreadyScheduled(reminder)
                }
            }
            guard case .upcoming = plan else { return .pastDue(reminder) }
            return try await commit(reminder, history: existing?.history ?? history, replacing: existing != nil)
        } catch {
            return .failed("\(error)")
        }
    }

    /// Operator action: change the lead time of a scheduled reminder, or switch a
    /// cancelled one back on.
    public func reschedule(id: String, daysBefore: Int) async -> ReminderOutcome {
        do {
            guard let entry = try store.load().entry(id) else { return .failed("That reminder no longer exists.") }
            let plan = try ExpiryReminder.plan(ExpiryReminderRequest(title: entry.title, expiry: entry.expiry, daysBefore: daysBefore),
                                               now: now(), timeZone: timeZone())
            guard case .upcoming(let reminder) = plan else { return .pastDue(plan.reminder) }
            return try await commit(reminder, history: entry.history, replacing: true)
        } catch {
            return .failed("\(error)")
        }
    }

    /// Operator action. The record stays so a later reprint does not schedule it again.
    public func cancel(id: String) async {
        await client.cancel(ids: [id])
        _ = try? store.update { ledger in
            guard var entry = ledger.entry(id) else { return }
            entry.state = .cancelled
            ledger.set(entry)
        }
    }

    /// Drop expired records at launch so the ledger stays small.
    public func prune() {
        _ = try? store.update { $0.prune(now: now(), timeZone: timeZone()) }
    }

    private func commit(_ reminder: ExpiryReminder, history: ReminderHistoryTarget?, replacing: Bool) async throws -> ReminderOutcome {
        guard await client.requestAuthorization() else { return .notAuthorised }
        try await client.schedule(reminder, history: history)
        let entry = ReminderLedger.Entry(id: reminder.id, title: reminder.title, expiry: reminder.expiry, daysBefore: reminder.daysBefore,
                                         fire: reminder.fireDescription, state: .scheduled, history: history)
        do {
            try store.update { $0.set(entry) }
        } catch {
            await client.cancel(ids: [reminder.id])
            throw error
        }
        return replacing ? .rescheduled(reminder) : .scheduled(reminder)
    }
}
