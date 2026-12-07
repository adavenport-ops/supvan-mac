// How large a label looks on one particular display, for the Designer's
// Actual Size proof. Pure arithmetic and stored data; no AppKit, so it builds
// and tests on Linux. The Mac app supplies the display identity and the size
// macOS reports.
//
// Honesty rules: a size reported by macOS (EDID) is only a report, and this
// code never calls it verified. A size is "measured" only when the user matched
// an on-screen reference against a physical object themselves, and even then it
// is their measurement, not ours. The label's own length is exact (8 dots per
// mm); what is uncertain is the screen.

import Foundation
import SupvanCore

/// One display in one resolution mode. A calibration made in one "looks like"
/// resolution does not apply to another, because points per millimetre change.
public struct DisplayIdentity: Hashable, Codable, Sendable {
    /// Vendor, model and serial numbers as the display reports them (zero when it reports none).
    public var hardwareKey: String
    /// The display's size in points in its current mode.
    public var pointsWide: Int
    public var pointsHigh: Int
    /// For the user's eyes. Not part of identity: renaming a display must not lose its calibration.
    public var name: String

    public init(hardwareKey: String, pointsWide: Int, pointsHigh: Int, name: String) {
        self.hardwareKey = hardwareKey; self.pointsWide = pointsWide; self.pointsHigh = pointsHigh; self.name = name
    }

    public var key: String { "\(hardwareKey)@\(pointsWide)x\(pointsHigh)" }

    public static func == (a: Self, b: Self) -> Bool { a.key == b.key }
    public func hash(into h: inout Hasher) { h.combine(key) }
}

/// A physical object the user holds against the screen.
public enum ScaleReference: Hashable, Codable, Sendable {
    /// Width of an ISO/IEC 7810 ID-1 card (bank card, driving licence): 85.60 mm.
    case bankCard
    /// 100 mm of a ruler.
    case ruler100
    /// Any other length the user can measure, in millimetres.
    case custom(millimetres: Double)

    public static let bankCardWidthMM = 85.60
    public static let bankCardHeightMM = 53.98

    public var lengthMM: Double {
        switch self {
        case .bankCard: return Self.bankCardWidthMM
        case .ruler100: return 100
        case .custom(let mm): return mm
        }
    }

    public var title: String {
        switch self {
        case .bankCard: return "Bank card width (85.60 mm)"
        case .ruler100: return "100 mm on a ruler"
        case .custom(let mm): return "\(PhysicalScale.format(mm)) mm measured length"
        }
    }

    /// The reference lengths the calibration sheet accepts.
    public static let customRange = 10.0...300.0
    var isValid: Bool {
        if case .custom(let mm) = self { return mm.isFinite && Self.customRange.contains(mm) }
        return true
    }
}

/// The user's own measurement for one display mode.
public struct DisplayCalibration: Codable, Equatable, Sendable {
    public let pointsPerMillimetre: Double
    public let reference: ScaleReference
    public let calibratedAt: Date

    /// `matchedPoints` is how many points wide the on-screen reference was when
    /// the user judged it equal to the physical `reference`. Nil for a value that
    /// is not finite, not positive or implausible for a computer display.
    public init?(reference: ScaleReference, matchedPoints: Double, at date: Date = Date()) {
        guard reference.isValid, reference.lengthMM > 0, matchedPoints.isFinite, matchedPoints > 0 else { return nil }
        let scale = matchedPoints / reference.lengthMM
        guard PhysicalScale.plausible.contains(scale) else { return nil }
        pointsPerMillimetre = scale; self.reference = reference; calibratedAt = date
    }

    /// A stored value is re-validated on load: a hand-edited or corrupt file must not produce a nonsense scale.
    var isUsable: Bool {
        pointsPerMillimetre.isFinite && PhysicalScale.plausible.contains(pointsPerMillimetre) && reference.isValid
    }
}

/// Calibrations by display mode, saved as one small JSON value.
public struct DisplayCalibrationBook: Codable, Equatable, Sendable {
    public static let capacity = 32
    public private(set) var entries: [String: DisplayCalibration] = [:]

    public init() {}

    public func calibration(for display: DisplayIdentity) -> DisplayCalibration? {
        entries[display.key].flatMap { $0.isUsable ? $0 : nil }
    }

    public mutating func set(_ calibration: DisplayCalibration, for display: DisplayIdentity) {
        entries[display.key] = calibration
        while entries.count > Self.capacity, let oldest = entries.min(by: { $0.value.calibratedAt < $1.value.calibratedAt })?.key {
            entries[oldest] = nil
        }
    }

    public mutating func remove(for display: DisplayIdentity) { entries[display.key] = nil }

    public func encoded() -> Data? {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(self)
    }

    /// Unreadable data yields an empty book rather than an error: calibration is a convenience, never a gate.
    public static func decoded(_ data: Data?) -> DisplayCalibrationBook {
        guard let data else { return DisplayCalibrationBook() }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(DisplayCalibrationBook.self, from: data)) ?? DisplayCalibrationBook()
    }
}

/// Points per millimetre on one display, and where that number came from.
public struct PhysicalScale: Equatable, Sendable {
    public enum Basis: Equatable, Sendable {
        /// From the size macOS reports for the display. Not verified.
        case reported
        /// From the user's own comparison with a physical reference.
        case calibrated(ScaleReference, Date)
    }

    public let pointsPerMillimetre: Double
    public let basis: Basis

    /// Points per millimetre that any computer display could plausibly have (about 50 to 300 points per inch).
    /// Outside this range a report is treated as broken and a calibration as a slip.
    public static let plausible = 2.0...12.0

    public init(pointsPerMillimetre: Double, basis: Basis) {
        self.pointsPerMillimetre = pointsPerMillimetre; self.basis = basis
    }

    /// The scale to use: the user's calibration when there is one, otherwise the
    /// reported physical width when it is plausible, otherwise nil. A nil scale
    /// means Actual Size must not be offered until the user calibrates.
    public static func resolve(display: DisplayIdentity, reportedWidthMM: Double?, calibration: DisplayCalibration?) -> PhysicalScale? {
        if let calibration, calibration.isUsable {
            return PhysicalScale(pointsPerMillimetre: calibration.pointsPerMillimetre,
                                 basis: .calibrated(calibration.reference, calibration.calibratedAt))
        }
        guard let reportedWidthMM, reportedWidthMM.isFinite, reportedWidthMM > 0, display.pointsWide > 0 else { return nil }
        let scale = Double(display.pointsWide) / reportedWidthMM
        return plausible.contains(scale) ? PhysicalScale(pointsPerMillimetre: scale, basis: .reported) : nil
    }

    public var isUserMeasured: Bool {
        if case .calibrated = basis { return true }
        return false
    }

    public var pointsPerInch: Double { pointsPerMillimetre * 25.4 }

    /// On-screen points per printer dot at true size.
    public var pointsPerDot: Double { pointsPerMillimetre / Double(dotsPerMM) }

    public func points(forMillimetres mm: Double) -> Double { mm * pointsPerMillimetre }
    public func millimetres(forPoints points: Double) -> Double { points / pointsPerMillimetre }

    /// What the proof may say about its own accuracy.
    public func statusLine(in zone: TimeZone = .current) -> String {
        switch basis {
        case .reported:
            return "Size reported by macOS for this display. Not verified: check with a ruler or calibrate."
        case .calibrated(let reference, let date):
            return "Calibrated against \(reference.title) on \(Self.isoDay(date, in: zone)). This is your measurement; it is not independently verified."
        }
    }

    public static let unavailableStatus = "macOS did not report a usable size for this display. Calibrate it with a ruler or bank card to use Actual Size."

    /// "YYYY-MM-DD" in `zone`.
    public static func isoDay(_ date: Date, in zone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// One decimal place, no trailing ".0" for whole numbers.
    public static func format(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
    }
}
