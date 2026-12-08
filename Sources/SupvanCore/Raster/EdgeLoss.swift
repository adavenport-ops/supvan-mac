// Dots at each edge of the 96-dot head that do not reach the tape, per profile.
// g15 comes from the profile itself (middle 88 rows, 2 mm end trim). eSeries
// comes from the E11 bring-up (ADR 0004): the encoder sends all 96 rows, but
// edge strips showed the top rows and the outermost columns blank. The top was
// 2 rows on 2026-12-06 and 3 on the 2026-12-07 600 dpi scan; the larger count
// stands. Warnings only: the bytes sent are unchanged.

import Foundation

public struct EdgeLoss: Sendable, Equatable {
    /// Rows from the top (row 0) and bottom (row 95) that do not print.
    public var top: Int, bottom: Int
    /// Columns from the leading (x = 0) and trailing end that do not print.
    public var left: Int, right: Int

    public init(top: Int, bottom: Int, left: Int, right: Int) {
        self.top = top; self.bottom = bottom; self.left = left; self.right = right
    }
}

extension ProtocolProfile {
    public var edgeLoss: EdgeLoss {
        switch self {
        case .g15:
            let rows = (headDots - inkRows) / 2
            return EdgeLoss(top: rows, bottom: rows, left: endTrimDots, right: endTrimDots)
        case .eSeries:
            // Frame log frames-2026-12-06.log lines 339-411, edge strip photo IMG 20261206_173415;
            // top from frame log refstrip-20261207.log and its 600 dpi scan (ADR 0004 addendum).
            return EdgeLoss(top: 3, bottom: 0, left: ESeriesEncoder.marginDots + 1, right: ESeriesEncoder.marginDots)
        }
    }
}
