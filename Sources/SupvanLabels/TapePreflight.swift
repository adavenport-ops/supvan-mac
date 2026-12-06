import SupvanCore

public struct TapePreflight {
    public let selected: TapeKind
    public let detected: TapeKind?
    public let needsRecheck: Bool

    public init(selected: TapeKind, detected: TapeKind?, needsRecheck: Bool = false) {
        self.selected = selected
        self.detected = detected
        self.needsRecheck = needsRecheck
    }

    public func problem(for required: TapeKind?) -> String? {
        guard let required else { return nil }
        let wanted = Self.name(of: required)
        if needsRecheck {
            return "Requires \(wanted) tape. Load the matching roll and choose Recheck tape, or skip incompatible rows."
        }
        let active = detected ?? selected
        guard required != active else { return nil }
        if detected != nil {
            return "Requires \(wanted) tape. The printer detected \(Self.name(of: active)) tape. Swap the roll and choose Recheck tape, or skip incompatible rows."
        }
        return "Requires \(wanted) tape. Selected tape is \(Self.name(of: active)). Load matching tape and update Selected tape, or skip incompatible rows."
    }

    public static func name(of kind: TapeKind) -> String {
        kind == .dieCut ? "die-cut" : "continuous"
    }

    /// Use the driver's existing material and status queries without printing or feeding.
    public static func read(using driver: E11Driver) async throws -> (tape: TapeInfo?, status: PrinterStatus) {
        let tape = try await driver.readTape()
        let status = try await driver.status()
        return (tape, status)
    }
}
