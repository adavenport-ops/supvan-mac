import Foundation

/// The same instant and local time zone for every field in a preview or batch.
public struct LabelDateContext: Sendable {
    public let instant: Date
    public let timeZone: TimeZone

    public init(instant: Date = Date(), timeZone: TimeZone = .current) {
        self.instant = instant
        self.timeZone = timeZone
    }
}

public struct LabelDateField: Codable, Equatable, Sendable {
    public enum Format: String, Codable, CaseIterable, Sendable {
        case isoDate = "yyyy-MM-dd"
        case dayFirst = "dd/MM/yyyy"
        case monthFirst = "MM/dd/yyyy"
        case isoDateTime = "yyyy-MM-dd HH:mm z"
    }

    public static let allowedDayOffsets = -3660...3660
    public static let allowedReminderLeads = 0...365
    public var format: Format
    public var daysOffset: Int
    /// Opt-in expiry reminder, in whole days before this date. Absent in every
    /// template saved before reminders existed, and nil means no reminder.
    public var remindDaysBefore: Int?

    public init(format: Format = .isoDate, daysOffset: Int = 0, remindDaysBefore: Int? = nil) {
        self.format = format
        self.daysOffset = daysOffset
        self.remindDaysBefore = remindDaysBefore
    }

    func validate() throws {
        guard Self.allowedDayOffsets.contains(daysOffset) else {
            throw LabelError.template("Date offset must be between \(Self.allowedDayOffsets.lowerBound) and \(Self.allowedDayOffsets.upperBound) days")
        }
        if let remindDaysBefore, !Self.allowedReminderLeads.contains(remindDaysBefore) {
            throw LabelError.template("Reminder lead must be between \(Self.allowedReminderLeads.lowerBound) and \(Self.allowedReminderLeads.upperBound) days")
        }
    }

    /// The calendar day this field shows, as `yyyy-MM-dd` in the context's time zone.
    public func day(in context: LabelDateContext) throws -> String {
        try validate()
        let (calendar, date) = try resolved(in: context)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    private func resolved(in context: LabelDateContext) throws -> (Calendar, Date) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        guard let date = calendar.date(byAdding: .day, value: daysOffset, to: context.instant) else {
            throw LabelError.template("The date field could not be resolved")
        }
        return (calendar, date)
    }

    public func value(in context: LabelDateContext) throws -> String {
        try validate()
        let (calendar, date) = try resolved(in: context)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = context.timeZone
        formatter.dateFormat = format.rawValue
        return formatter.string(from: date)
    }
}
