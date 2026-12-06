// Debug log of every frame sent and received, full hex, one line each:
//   2026-12-06T06:10:00.123Z TX START_PRINT(0, 0) 7e5a0c001001aa13...
// Default location: ~/Library/Logs/SupvanMac/frames-YYYY-MM-DD.log

import SupvanCore
import Foundation

public final class FrameLogFile: @unchecked Sendable {
    public let url: URL
    private let handle: FileHandle?
    private let lock = NSLock()
    private let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    /// Lines kept in memory for the app's debug panel.
    public private(set) var recent: [String] = []
    public var onLine: ((String) -> Void)?

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/SupvanMac", isDirectory: true)
    }

    public init(url: URL? = nil) {
        // Local calendar day, so an evening run in Seattle lands in today's file.
        let dayFormat = DateFormatter()
        dayFormat.locale = Locale(identifier: "en_US_POSIX")
        dayFormat.dateFormat = "yyyy-MM-dd"
        let day = dayFormat.string(from: Date())
        let u = url ?? Self.defaultDirectory.appendingPathComponent("frames-\(day).log")
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: u.path) { _ = FileManager.default.createFile(atPath: u.path, contents: nil) }
        self.url = u
        handle = try? FileHandle(forWritingTo: u)
        _ = try? handle?.seekToEnd()
    }

    deinit { try? handle?.close() }

    /// Captures `self` strongly on purpose: whoever holds the logger keeps the
    /// file open. A weak capture let the CLI's log file be freed on return from
    /// `makeChannel`, so every frame was dropped and the log stayed empty.
    public var logger: FrameLogger {
        { dir, bytes, label in self.write(dir, bytes, label) }
    }

    public func write(_ dir: FrameDirection, _ bytes: [UInt8], _ label: String) {
        let line = "\(iso.string(from: Date())) \(dir.rawValue) \(label)\(bytes.isEmpty ? "" : " " + hex(bytes))"
        lock.lock()
        handle?.write(Data((line + "\n").utf8))
        recent.append(line)
        if recent.count > 2000 { recent.removeFirst(recent.count - 2000) }
        let cb = onLine
        lock.unlock()
        cb?(line)
    }
}
