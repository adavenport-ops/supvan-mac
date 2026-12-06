// Queue arithmetic for the app (#27): tape used and a time estimate from
// measured print speed. Pure, so it is tested on Linux.

public enum QueuePlan {
    public struct Line: Equatable, Sendable {
        public var lengthMM: Int
        public var copies: Int
        public init(lengthMM: Int, copies: Int) { self.lengthMM = lengthMM; self.copies = copies }
    }

    public struct Estimate: Equatable, Sendable {
        public var labels: Int
        /// Tape pulled through, gaps included.
        public var tapeMM: Int
        /// nil until a print has been timed.
        public var seconds: Int?
    }

    public static func estimate(_ lines: [Line], gapMM: Int = 0, mmPerSecond: Double? = nil) -> Estimate {
        let labels = lines.reduce(0) { $0 + max(0, $1.copies) }
        let tape = lines.reduce(0) { $0 + ($1.lengthMM + max(0, gapMM)) * max(0, $1.copies) }
        let secs = mmPerSecond.flatMap { $0 > 0 ? Int((Double(tape) / $0).rounded(.up)) : nil }
        return Estimate(labels: labels, tapeMM: tape, seconds: secs)
    }

    /// Running speed: the new measurement weighted 0.3 against the old.
    public static func updatedSpeed(old: Double?, mm: Int, seconds: Double) -> Double? {
        guard mm > 0, seconds > 0.05 else { return old }
        let now = Double(mm) / seconds
        guard let old, old > 0 else { return now }
        return old * 0.7 + now * 0.3
    }

    /// "2 min 05 s", "40 s".
    public static func duration(_ s: Int) -> String {
        s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60 < 10 ? "0" : "")\(s % 60) s"
    }
}
