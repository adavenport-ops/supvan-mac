import Foundation
import SupvanCore
@testable import SupvanLabels
import XCTest

final class PhysicalScaleTests: XCTestCase {
    /// Published panel sizes, in points and millimetres, as macOS would report them.
    /// 14-inch MacBook Pro default mode: 1512 x 982 points on a 302 x 196 mm panel.
    private let macbook14 = DisplayIdentity(hardwareKey: "610-40000-0", pointsWide: 1512, pointsHigh: 982, name: "Built-in")
    /// 27-inch 2560 x 1440 monitor, 597 x 336 mm.
    private let monitor27 = DisplayIdentity(hardwareKey: "1234-5678-9", pointsWide: 2560, pointsHigh: 1440, name: "External")

    func testPointsPerMillimetreAcrossKnownDisplays() throws {
        let a = try XCTUnwrap(PhysicalScale.resolve(display: macbook14, reportedWidthMM: 302, calibration: nil))
        XCTAssertEqual(a.pointsPerMillimetre, 1512.0 / 302, accuracy: 1e-9)
        XCTAssertEqual(a.pointsPerInch, 127.2, accuracy: 0.1)
        XCTAssertEqual(a.pointsPerDot, 1512.0 / 302 / 8, accuracy: 1e-9)
        let b = try XCTUnwrap(PhysicalScale.resolve(display: monitor27, reportedWidthMM: 597, calibration: nil))
        XCTAssertEqual(b.pointsPerInch, 108.9, accuracy: 0.1)
        // A 35 mm label is 280 dots; at true size it spans 35 mm of screen.
        XCTAssertEqual(280 * a.pointsPerDot, a.points(forMillimetres: 35), accuracy: 1e-9)
        XCTAssertEqual(a.millimetres(forPoints: a.points(forMillimetres: 20)), 20, accuracy: 1e-9)
        XCTAssertEqual(a.basis, .reported)
        XCTAssertFalse(a.isUserMeasured)
    }

    func testReportedSizeIsNeverCalledVerified() throws {
        let s = try XCTUnwrap(PhysicalScale.resolve(display: macbook14, reportedWidthMM: 302, calibration: nil))
        let text = s.statusLine().lowercased()
        XCTAssertTrue(text.contains("not verified"))
        XCTAssertFalse(text.replacingOccurrences(of: "not verified", with: "").contains("verified"))
    }

    func testImplausibleOrMissingReportsGiveNoScale() {
        for mm in [nil, 0, -5, Double.nan, Double.infinity, 10_000, 5] as [Double?] {
            XCTAssertNil(PhysicalScale.resolve(display: monitor27, reportedWidthMM: mm, calibration: nil), "\(String(describing: mm))")
        }
        // The common bogus EDID answer 160 x 90 mm on a 2560-point display is 16 points per mm.
        XCTAssertNil(PhysicalScale.resolve(display: monitor27, reportedWidthMM: 160, calibration: nil))
        XCTAssertTrue(PhysicalScale.unavailableStatus.contains("Calibrate"))
    }

    func testCalibrationFromReferenceAndMatchedWidth() throws {
        let date = Date(timeIntervalSince1970: 1_796_558_400)
        let cal = try XCTUnwrap(DisplayCalibration(reference: .bankCard, matchedPoints: 428, at: date))
        XCTAssertEqual(cal.pointsPerMillimetre, 428 / 85.60, accuracy: 1e-9)
        XCTAssertEqual(cal.pointsPerMillimetre, 5.0, accuracy: 1e-9)
        let ruler = try XCTUnwrap(DisplayCalibration(reference: .ruler100, matchedPoints: 500))
        XCTAssertEqual(ruler.pointsPerMillimetre, 5.0, accuracy: 1e-9)
        let custom = try XCTUnwrap(DisplayCalibration(reference: .custom(millimetres: 150), matchedPoints: 645))
        XCTAssertEqual(custom.pointsPerMillimetre, 4.3, accuracy: 1e-9)

        // Calibration wins over a (wrong) report and is labelled as the user's own.
        let s = try XCTUnwrap(PhysicalScale.resolve(display: monitor27, reportedWidthMM: 160, calibration: cal))
        XCTAssertEqual(s.basis, .calibrated(.bankCard, date))
        XCTAssertTrue(s.isUserMeasured)
        let status = s.statusLine(in: TimeZone(identifier: "UTC")!)
        XCTAssertTrue(status.contains("2026-12-06"), status)
        XCTAssertTrue(status.contains("85.60 mm"), status)
        XCTAssertTrue(status.contains("not independently verified"), status)
    }

    func testCalibrationRejectsSlips() {
        XCTAssertNil(DisplayCalibration(reference: .bankCard, matchedPoints: 0))
        XCTAssertNil(DisplayCalibration(reference: .bankCard, matchedPoints: .nan))
        XCTAssertNil(DisplayCalibration(reference: .bankCard, matchedPoints: 20), "0.2 points per mm is not a computer display")
        XCTAssertNil(DisplayCalibration(reference: .bankCard, matchedPoints: 5_000))
        XCTAssertNil(DisplayCalibration(reference: .custom(millimetres: 0), matchedPoints: 100))
        XCTAssertNil(DisplayCalibration(reference: .custom(millimetres: 5), matchedPoints: 50), "below the shortest accepted reference")
        XCTAssertNil(DisplayCalibration(reference: .custom(millimetres: .infinity), matchedPoints: 100))
    }

    func testBookKeepsCalibrationsPerDisplayModeAndSurvivesRoundTrip() throws {
        var book = DisplayCalibrationBook()
        let cal = try XCTUnwrap(DisplayCalibration(reference: .ruler100, matchedPoints: 497, at: Date(timeIntervalSince1970: 1_796_558_400)))
        book.set(cal, for: macbook14)
        XCTAssertEqual(book.calibration(for: macbook14), cal)
        XCTAssertNil(book.calibration(for: monitor27))
        // The same panel in another "looks like" mode is a different display mode.
        let scaled = DisplayIdentity(hardwareKey: macbook14.hardwareKey, pointsWide: 1728, pointsHigh: 1117, name: "Built-in")
        XCTAssertNil(book.calibration(for: scaled))
        // A rename alone must not lose the calibration.
        let renamed = DisplayIdentity(hardwareKey: macbook14.hardwareKey, pointsWide: 1512, pointsHigh: 982, name: "Renamed")
        XCTAssertEqual(book.calibration(for: renamed), cal)

        let data = try XCTUnwrap(book.encoded())
        XCTAssertEqual(DisplayCalibrationBook.decoded(data), book)
        book.remove(for: macbook14)
        XCTAssertNil(book.calibration(for: macbook14))
    }

    func testCorruptOrTamperedStorageNeverProducesANonsenseScale() throws {
        XCTAssertEqual(DisplayCalibrationBook.decoded(nil), DisplayCalibrationBook())
        XCTAssertEqual(DisplayCalibrationBook.decoded(Data("not json".utf8)), DisplayCalibrationBook())
        let tampered = """
        {"entries":{"\(macbook14.key)":{"pointsPerMillimetre":0.01,"reference":{"bankCard":{}},"calibratedAt":"2026-12-06T10:00:00Z"}}}
        """
        let book = DisplayCalibrationBook.decoded(Data(tampered.utf8))
        XCTAssertNil(book.calibration(for: macbook14), "a stored scale outside the plausible range is ignored")
    }

    func testBookIsCapped() throws {
        var book = DisplayCalibrationBook()
        for i in 0..<(DisplayCalibrationBook.capacity + 5) {
            let id = DisplayIdentity(hardwareKey: "k\(i)", pointsWide: 1000, pointsHigh: 800, name: "d")
            book.set(try XCTUnwrap(DisplayCalibration(reference: .ruler100, matchedPoints: 500, at: Date(timeIntervalSince1970: Double(1000 + i)))), for: id)
        }
        XCTAssertEqual(book.entries.count, DisplayCalibrationBook.capacity)
        XCTAssertNil(book.calibration(for: DisplayIdentity(hardwareKey: "k0", pointsWide: 1000, pointsHigh: 800, name: "")), "the oldest goes first")
    }

    func testFormattingHelpers() {
        XCTAssertEqual(PhysicalScale.format(20), "20")
        XCTAssertEqual(PhysicalScale.format(85.6), "85.6")
        XCTAssertEqual(PhysicalScale.format(12.34), "12.3")
        XCTAssertEqual(PhysicalScale.isoDay(Date(timeIntervalSince1970: 1_796_558_400), in: TimeZone(identifier: "UTC")!), "2026-12-06")
    }
}
