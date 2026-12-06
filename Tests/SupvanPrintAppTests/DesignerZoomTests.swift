#if os(macOS)
import Foundation
import XCTest
@testable import SupvanPrintApp

final class DesignerZoomTests: XCTestCase {
    func testNewAndExistingPreferences() {
        XCTAssertEqual(DesignerZoom(savedValue: 0), .fit)
        XCTAssertEqual(DesignerZoom(savedValue: 13), .fit)
        XCTAssertEqual(DesignerZoom.fit.savedValue, 0)
        for level in 1...12 {
            let existing = DesignerZoom(savedValue: level)
            XCTAssertEqual(existing, .multiple(level))
            XCTAssertEqual(existing.savedValue, level)
            XCTAssertEqual(existing.pointsPerDot(width: 400, height: 96, viewport: .zero), CGFloat(level))
        }
    }

    func testFitAdaptsToWidthAndHeightAndKeepsRoomAroundLabel() {
        let compact = CGSize(width: 520, height: 300)
        let wide = CGSize(width: 1200, height: 480)
        let shallow = CGSize(width: 800, height: 120)
        let fit = DesignerZoom.fit
        XCTAssertEqual(fit.pointsPerDot(width: 400, height: 96, viewport: compact), 472 / 400.0, accuracy: 0.0001)
        XCTAssertEqual(fit.pointsPerDot(width: 400, height: 96, viewport: wide), 1152 / 400.0, accuracy: 0.0001)
        XCTAssertEqual(fit.pointsPerDot(width: 400, height: 96, viewport: shallow), 72 / 96.0, accuracy: 0.0001)
    }

    func testLongestLabelCanFitBelowOnePointPerDotAndInitialLayoutIsPositive() {
        let fit = DesignerZoom.fit
        let scale = fit.pointsPerDot(width: 2400, height: 96, viewport: CGSize(width: 520, height: 300))
        XCTAssertEqual(2400 * scale + 2 * DesignerZoom.canvasPadding, 520, accuracy: 0.0001)
        XCTAssertGreaterThan(fit.pointsPerDot(width: 2400, height: 96, viewport: .zero), 0)
    }
}
#endif
