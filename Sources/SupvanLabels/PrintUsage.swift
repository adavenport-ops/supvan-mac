import Foundation
import SupvanCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A tagged roll can be recognised when reinserted. Untagged stock must be reset
/// by the operator when changed, even if another roll is the same kind.
public struct UsageRoll: Equatable, Sendable {
    public let kind: TapeKind
    public let tag: String?

    public init(kind: TapeKind, tag: String?) {
        self.kind = kind
        let value = tag?.uppercased() ?? ""
        self.tag = value.count == 14 && value.allSatisfy(\.isHexDigit)
            && value != "00000000000000" && value != "FFFFFFFFFFFFFF" ? value : nil
    }

    fileprivate var key: String { "\(kind.rawValue)/\(tag ?? "manual")" }
}

/// Counts originate at successful driver completion. A saved queue or retained
/// history batch may describe the same output many times and is never replayed here.
public struct PrintUsage: Codable, Equatable, Sendable {
    private struct Printer: Codable, Equatable, Sendable {
        var confirmed = 0
        var rolls = [String: Int]()
        var confirmedByRun = [String: Int]()
    }
    private var printers = [String: Printer]()

    public init() {}
    public var total: Int { printers.values.reduce(0) { $0 + $1.confirmed } }
    public func confirmed(for printer: UUID) -> Int { printers[printer.uuidString]?.confirmed ?? 0 }
    public func remaining(for roll: UsageRoll, printer: UUID) -> Int? { printers[printer.uuidString]?.rolls[roll.key] }

    /// True if this snapshot includes every previously observed run checkpoint.
    /// Remaining amounts can legitimately change in either direction after calibration.
    public func containsConfirmations(from previous: PrintUsage) -> Bool {
        previous.printers.allSatisfy { key, older in
            guard !older.confirmedByRun.isEmpty else { return true }
            guard let current = printers[key], current.confirmed >= older.confirmed else { return false }
            return older.confirmedByRun.allSatisfy { run, count in
                (current.confirmedByRun[run] ?? 0) >= count
            }
        }
    }

    /// Copies confirmed so far in this execution of one row. A deliberate repeat
    /// gets a new run ID. Duplicate/out-of-order checkpoints have no extra cost.
    public mutating func record(printer: UUID, roll: UsageRoll, run: UUID, completed: Int, lengthMM: Int) {
        var state = printers[printer.uuidString] ?? Printer()
        let previous = state.confirmedByRun[run.uuidString] ?? 0
        guard completed > previous, lengthMM > 0 else { return }
        let additional = completed - previous
        state.confirmed += additional
        state.confirmedByRun[run.uuidString] = completed
        if let remaining = state.rolls[roll.key] {
            let cost = roll.kind == .continuous ? additional * lengthMM : additional
            state.rolls[roll.key] = max(0, remaining - cost)
        }
        printers[printer.uuidString] = state
    }

    public mutating func setRemaining(_ amount: Int, for roll: UsageRoll, printer: UUID) {
        guard amount >= 0 else { return }
        printers[printer.uuidString, default: Printer()].rolls[roll.key] = amount
    }

    /// Forget one slot's balance. Confirmed counts and run checkpoints are untouched.
    public mutating func clearRemaining(for roll: UsageRoll, printer: UUID) {
        printers[printer.uuidString]?.rolls[roll.key] = nil
    }
}

/// Lock a stable sibling before read/modify/atomic replace, so overlapping app
/// instances cannot discard confirmations. A damaged ledger stays on disk.
public struct PrintUsageStore: Sendable {
    public let directory: URL
    private var file: URL { directory.appendingPathComponent("print-usage.json") }
    var lockFile: URL { directory.appendingPathComponent("print-usage.lock") }

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: PrintUsageStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return PrintUsageStore(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    public func load() throws -> PrintUsage {
        try StockDrawerLedger(directory: directory).read { try readUnlocked() }
    }

    func readUnlocked() throws -> PrintUsage {
        do { return try JSONDecoder().decode(PrintUsage.self, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return PrintUsage() }
    }

    @discardableResult
    public func update(_ change: (inout PrintUsage) throws -> Void) throws -> PrintUsage {
        try StockDrawerLedger(directory: directory).withRecoveredState {
            var usage = try readUnlocked()
            try change(&usage)
            try write(usage)
            return usage
        }
    }

    func write(_ usage: PrintUsage) throws { try JSONEncoder().encode(usage).write(to: file, options: .atomic) }
}

func withStorageLock<T>(_ url: URL, perform: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let fd = open(url.path, O_RDWR | O_CREAT, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { _ = close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return try perform()
}
