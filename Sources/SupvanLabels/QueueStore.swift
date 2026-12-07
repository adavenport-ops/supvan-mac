// The print queue on disk (#27): it survives a restart, and finished batches
// go into a short history that can be reprinted. Files are re-read from their
// path (so a threshold change still applies); labels made in the app, which
// have no file, keep their dots. Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

/// The page a completed queue row actually sent. The editable source may change later.
public struct PrintedPage: Codable, Equatable, Sendable {
    public let dots: PackedBitmap
    public let lengthMM: Int
    public let tape: TapeKind

    public init(dots: PackedBitmap, lengthMM: Int, tape: TapeKind) {
        self.dots = dots
        self.lengthMM = lengthMM
        self.tape = tape
    }
}

public struct CopyReview: Codable, Equatable, Sendable {
    public var requested: Int
    public var confirmed: Int

    public init(requested: Int, confirmed: Int) {
        self.requested = requested
        self.confirmed = confirmed
    }

    public var valid: Bool { requested > 0 && (0...requested).contains(confirmed) }
}

public struct SavedLabel: Codable, Equatable, Sendable {
    public var path: String
    public var name: String
    /// Embedded artwork for design or prepared queue rows, and the approved page for new print history.
    public var dots: PackedBitmap?
    public var lengthMM: Int?
    public var requiredTape: TapeKind?
    public var edits: ImageEdits
    public var copies: Int?
    public var skip: Bool
    public var done: Bool
    public var copyReview: CopyReview?
    public var printedPage: PrintedPage?
    /// Opt-in expiry reminder chosen on a Date layer. Reprints keep it so the
    /// scheduler can recognise the label, but never add a second notification.
    public var reminder: ExpiryReminderRequest?

    public init(path: String, name: String, dots: Bitmap? = nil, lengthMM: Int? = nil, requiredTape: TapeKind? = nil,
                edits: ImageEdits = ImageEdits(),
                copies: Int? = nil, skip: Bool = false, done: Bool = false, reminder: ExpiryReminderRequest? = nil) {
        self.path = path
        self.name = name
        self.dots = dots.map(PackedBitmap.init)
        self.lengthMM = lengthMM
        self.requiredTape = requiredTape
        self.edits = edits
        self.copies = copies
        self.skip = skip
        self.done = done
        self.reminder = reminder
    }
}

/// A bitmap as width, height and base64 of 1 bit per dot, row-major, MSB first.
public struct PackedBitmap: Codable, Equatable, Sendable {
    private static let maximumDots = 16 * 1024 * 1024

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
        var bytes = [UInt8](repeating: 0, count: (b.data.count + 7) / 8)
        for i in b.data.indices where b.data[i] != 0 { bytes[i / 8] |= 0x80 >> UInt8(i % 8) }
        bits = Data(bytes).base64EncodedString()
    }

    /// Validate the size and encoded length before allocating or decoding pixels.
    var packedData: (bytes: Data, dots: Int)? {
        guard width > 0, height > 0, width <= Self.maximumDots / height else { return nil }
        let dots = width * height
        let byteCount = (dots + 7) / 8
        let encodedCount = ((byteCount + 2) / 3) * 4
        guard bits.utf8.count == encodedCount, let bytes = Data(base64Encoded: bits), bytes.count == byteCount else { return nil }
        return (bytes, dots)
    }

    /// The validated packed 1-bit row-major bytes (MSB first), or nil if malformed.
    public var decodedPackedBytes: Data? { packedData?.bytes }

    public var bitmap: Bitmap? {
        guard let (bytes, dots) = packedData else { return nil }
        return Bitmap(width: width, height: height, data: (0..<dots).map { bytes[$0 / 8] & (0x80 >> UInt8($0 % 8)) != 0 ? 1 : 0 })
    }
}

public struct PrintBatch: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var date: Date
    public var source: String?
    public var lastLabelIndex: Int?
    public var lastPrintedLabel: SavedLabel? {
        if let lastLabelIndex, labels.indices.contains(lastLabelIndex) { return labels[lastLabelIndex] }
        return labels.last
    }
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

    public static let historyChanged = Notification.Name("dev.adavenport.supvan-mac.historyChanged")

    public func loadHistory() -> [PrintBatch] { (try? readHistory()) ?? [] }

    public func readHistory() throws -> [PrintBatch] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode([PrintBatch].self, from: Data(contentsOf: historyURL)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [] }
    }

    /// Newest first, at most `historyLimit` batches.
    @discardableResult
    public func record(_ b: PrintBatch) throws -> [PrintBatch] {
        try withStorageLock(directory.appendingPathComponent("history.lock")) {
            var h = try readHistory()
            h.removeAll { $0.id == b.id }
            h.insert(b, at: 0)
            if h.count > Self.historyLimit { h.removeLast(h.count - Self.historyLimit) }
            try write(h, historyURL)
            return h
        }
    }

    public func clearHistory() throws {
        try withStorageLock(directory.appendingPathComponent("history.lock")) { try write([PrintBatch](), historyURL) }
    }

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
