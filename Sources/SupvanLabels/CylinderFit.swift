import Foundation

/// A wrap calculated from the outside of a cylindrical container, in millimetres.
public struct CylinderFit {
    public enum Measurement {
        case diameter, circumference
    }

    public let circumferenceMM: Double
    private let seamGapMM: Double

    public init?(measurement: Measurement, millimetres: Double, seamGapMM: Double) {
        guard millimetres.isFinite, millimetres > 0, seamGapMM.isFinite, seamGapMM >= 0 else { return nil }
        let circumference = measurement == .diameter ? millimetres * .pi : millimetres
        guard circumference.isFinite else { return nil }
        self.circumferenceMM = circumference
        self.seamGapMM = seamGapMM
    }

    /// Largest supported whole-mm canvas leaving at least the requested gap.
    public var maximumLabelLengthMM: Int? {
        let length = min(Double(Template.maximumLengthMM), floor(circumferenceMM - seamGapMM))
        return length >= 5 ? Int(length) : nil
    }

    /// Negative values indicate an overlap.
    public func seamClearanceMM(labelLengthMM: Int) -> Double {
        circumferenceMM - Double(labelLengthMM)
    }

    /// Compare physical stock to the measured straight wall, including any unprinted edges.
    public static func wallClearanceMM(straightWallMM: Double, tapeWidthMM: Double) -> Double? {
        guard straightWallMM.isFinite, straightWallMM > 0, tapeWidthMM.isFinite, tapeWidthMM > 0 else { return nil }
        return straightWallMM - tapeWidthMM
    }
}
