// The print queue on disk (#27): it survives a restart, and finished batches
// go into a short history that can be reprinted. Files are re-read from their
// path (so a threshold change still applies); labels made in the app, which
// have no file, keep their dots. Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

public struct SavedLabel: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    /// Dots for labels with no file (designer, Quick Label, paste of text); nil for files.
    public var dots: PackedBitmap?
    public var lengthMM: Int?
    public var requiredTape: TapeKind?
    public var edits: ImageEdits
    public var copies: Int?
    public var skip: Bool
    public var done: Bool

    public init(path: String, name: String, dots: Bitmap? = nil, lengthMM: Int? = nil, requiredTape: TapeKind? = nil,
                edits: ImageEdits = ImageEdits(),
                copies: Int? = nil, skip: Bool = false, done: Bool = false) {
        self.path = path
        self.name = name
        self.dots = dots.map(PackedBitmap.init)
        self.lengthMM = lengthMM
        self.requiredTape = requiredTape
        self.edits = edits
        self.copies = copies
        self.skip = skip
        self.done = done
    }
}

/// A bitmap as width, height and base64 of 1 bit per dot, row-major, MSB first.
public struct PackedBitmap: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var bits: String

    public init(width: Int, height: Int, bits: String) {
        self.width = width
        self.height = height
        self.bits = bits
    }

    public init(_ b: Bitmap) {
        width = b.width
        height = b.height
        var bytes = [UInt8](repeating: 0, count: (b.width * b.height + 7) / 8)
        for i in 0..<(b.width * b.height) where b.data[i] != 0 { bytes[i / 8] |= 0x80 >> UInt8(i % 8) }
        bits = Data(bytes).base64EncodedString()
    }

    public var bitmap: Bitmap? {
        guard width > 0, height > 0, let d = Data(base64Encoded: bits), d.count == (width * height + 7) / 8 else { return nil }
        let bytes = [UInt8](d)
        return Bitmap(width: width, height: height, data: (0..<(width * height)).map { bytes[$0 / 8] & (0x80 >> UInt8($0 % 8)) != 0 ? 1 : 0 })
    }
}

public struct PrintBatch: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var labels: [SavedLabel]
    public init(id: UUID = UUID(), date: Date = Date(), labels: [SavedLabel]) {
        self.id = id
        self.date = date
        self.labels = labels
    }
    public var count: Int { labels.reduce(0) { $0 + max(1, $1.copies ?? 1) } }
}

public struct QueueStore: Sendable {
    public let directory: URL
    public static let historyLimit = 30

    public init(directory: URL) { self.directory = directory }

    var queueURL: URL { directory.appendingPathComponent("queue.json") }
    var historyURL: URL { directory.appendingPathComponent("history.json") }

    public func loadQueue() -> [SavedLabel] { read([SavedLabel].self, queueURL) ?? [] }
    public func saveQueue(_ q: [SavedLabel]) throws { try write(q, queueURL) }

    public func loadHistory() -> [PrintBatch] { read([PrintBatch].self, historyURL) ?? [] }

    /// Newest first, at most `historyLimit` batches.
    @discardableResult
    public func record(_ b: PrintBatch) throws -> [PrintBatch] {
        var h = loadHistory()
        h.insert(b, at: 0)
        if h.count > Self.historyLimit { h.removeLast(h.count - Self.historyLimit) }
        try write(h, historyURL)
        return h
    }

    public func clearHistory() throws { try write([PrintBatch](), historyURL) }

    private func read<T: Decodable>(_ t: T.Type, _ u: URL) -> T? {
        guard let d = try? Data(contentsOf: u) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(t, from: d)
    }

    private func write<T: Encodable>(_ v: T, _ u: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(v).write(to: u, options: .atomic)
    }
}
