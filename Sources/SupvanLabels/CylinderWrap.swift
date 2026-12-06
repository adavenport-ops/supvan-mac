import Foundation
import SupvanCore

/// Orthographic view of tape wrapped around a straight cylindrical wall. Zero degrees faces the
/// middle of the flat strip. Where tape overlaps itself, its trailing end is on the outside.
public struct CylinderWrap: Sendable {
    public let circumferenceMM: Double
    public let lengthMM: Int
    public let tapeWidthMM: Double
    public let wallHeightMM: Double?

    public var diameterMM: Double { circumferenceMM / .pi }
    public var shownHeightMM: Double { wallHeightMM ?? tapeWidthMM }

    public init?(circumferenceMM: Double, lengthMM: Int, tapeWidthMM: Double, wallHeightMM: Double?) {
        let dotMM = 1 / Double(dotsPerMM)
        guard circumferenceMM.isFinite, circumferenceMM / .pi >= dotMM,
              (5...Template.maximumLengthMM).contains(lengthMM),
              tapeWidthMM.isFinite, tapeWidthMM >= dotMM else { return nil }
        if let wallHeightMM, !wallHeightMM.isFinite || wallHeightMM < dotMM { return nil }
        self.circumferenceMM = circumferenceMM
        self.lengthMM = lengthMM
        self.tapeWidthMM = tapeWidthMM
        self.wallHeightMM = wallHeightMM
    }

    public struct TapeColumn: Equatable, Sendable {
        public let distanceMM: Double
        public let overlaps: Bool
    }

    /// Invert x = radius × sin(angle) on the visible half of the cylinder. Screen x ranges
    /// from -1 at the left silhouette to +1 at the right. An uncovered point returns nil.
    public func tapeColumn(at normalisedX: Double, rotationDegrees: Double) -> TapeColumn? {
        guard (-1...1).contains(normalisedX), rotationDegrees.isFinite else { return nil }
        let length = Double(lengthMM)
        let turn = rotationDegrees.truncatingRemainder(dividingBy: 360) / 360
        let angle = turn + asin(normalisedX) / (2 * .pi)
        // Only the final turn can be visible on a wrap longer than the circumference.
        let start = max(0, length - circumferenceMM)
        let offset = length / 2 - start + angle.truncatingRemainder(dividingBy: 1) * circumferenceMM
        let remainder = offset.truncatingRemainder(dividingBy: circumferenceMM)
        let position = start + (remainder < 0 ? remainder + circumferenceMM : remainder)
        guard position < length else { return nil }
        return TapeColumn(distanceMM: position, overlaps: position >= circumferenceMM)
    }
}
