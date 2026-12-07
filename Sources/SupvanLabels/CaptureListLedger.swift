// What this Mac has already staged from capture lists, so the same file twice
// does not stage twice by accident. One JSON file beside the queue; nothing
// leaves the Mac. Like the household catalogue store it never replaces a file it
// could not read. Pure Foundation, tested on Linux.

import Foundation

public struct CaptureListLedger: Sendable {
    public static let fileName = "capture-lists.json"
    public static let schemaVersion = 1
    public static let maxEntries = 200

    public struct Entry: Codable, Equatable, Sendable {
        public var listID: String
        public var digest: String
        public var title: String
        public var labels: Int
        public var stagedAt: Date
    }

    public enum Status: Equatable, Sendable {
        case new
        /// The identical file was staged before.
        case alreadyStaged(Entry)
        /// A list with this identifier was staged, but its content differs now.
        case changedSinceStaged(Entry)
    }

    private struct Book: Codable {
        var version: Int
        var entries: [Entry]
    }

    public let directory: URL
    public var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL) { self.directory = directory }

    public func entries() throws -> [Entry] {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let book = try? decoder.decode(Book.self, from: data) else {
            throw CaptureListError.invalid("The record of staged lists could not be read, so it was left untouched.")
        }
        guard book.version == Self.schemaVersion else {
            throw CaptureListError.invalid("The record of staged lists is version \(book.version); this app understands \(Self.schemaVersion). It was left untouched.")
        }
        return book.entries
    }

    public func status(of request: CaptureList) throws -> Status {
        guard let entry = try entries().last(where: { $0.listID == request.id }) else { return .new }
        return entry.digest == request.digest ? .alreadyStaged(entry) : .changedSinceStaged(entry)
    }

    /// Remember a staging. Call it after the labels reach the queue, not before.
    public func record(_ request: CaptureList, labels: Int, at date: Date = Date()) throws {
        var all = try entries()
        all.append(Entry(listID: request.id, digest: request.digest, title: request.title, labels: labels, stagedAt: date))
        if all.count > Self.maxEntries { all.removeFirst(all.count - Self.maxEntries) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(Book(version: Self.schemaVersion, entries: all)).write(to: file, options: .atomic)
    }
}
