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
    public var format: Format
    public var daysOffset: Int

    public init(format: Format = .isoDate, daysOffset: Int = 0) {
        self.format = format
        self.daysOffset = daysOffset
    }

    func validate() throws {
        guard Self.allowedDayOffsets.contains(daysOffset) else {
            throw LabelError.template("Date offset must be between \(Self.allowedDayOffsets.lowerBound) and \(Self.allowedDayOffsets.upperBound) days")
        }
    }

    public func value(in context: LabelDateContext) throws -> String {
        try validate()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = context.timeZone
        guard let date = calendar.date(byAdding: .day, value: daysOffset, to: context.instant) else {
            throw LabelError.template("The date field could not be resolved")
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = context.timeZone
        formatter.dateFormat = format.rawValue
        return formatter.string(from: date)
    }
}
