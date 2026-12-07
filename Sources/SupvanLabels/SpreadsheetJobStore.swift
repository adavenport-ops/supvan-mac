// Spreadsheet jobs on disk: one JSON file per job under a local directory, written
// atomically under an advisory lock. A file that cannot be read, or that a newer
// version wrote, is reported and left exactly as it is, never overwritten.

import Foundation
import SupvanCore

public struct SpreadsheetJobStore: Sendable {
    public struct Listing: Sendable {
        public let jobs: [SpreadsheetJob]
        /// Plain-language notes about files that were skipped.
        public let problems: [String]
    }

    public let directory: URL

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: SpreadsheetJobStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share", isDirectory: true)
        return SpreadsheetJobStore(directory: base.appendingPathComponent("SupvanMac", isDirectory: true)
            .appendingPathComponent("SpreadsheetJobs", isDirectory: true))
    }

    private var lockURL: URL { directory.appendingPathComponent(".jobs.lock") }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString.lowercased()).json") }

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Newest-used first. Missing directory is simply no jobs.
    public func list() -> Listing {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        var jobs: [SpreadsheetJob] = []
        var problems: [String] = []
        for name in names.sorted() where name.hasSuffix(".json") {
            do { jobs.append(try read(directory.appendingPathComponent(name))) }
            catch let error as StoreError { problems.append("\(name): \(error.description)") }
            catch { problems.append("\(name) could not be read (\(error.localizedDescription)). It was left as it is.") }
        }
        jobs.sort { ($0.lastImport ?? $0.updated, $0.name) > ($1.lastImport ?? $1.updated, $1.name) }
        return Listing(jobs: jobs, problems: problems)
    }

    public func load(_ id: UUID) throws -> SpreadsheetJob { try read(file(id)) }

    /// Create or replace a job. Another job may not take the same name, whatever its case.
    public func save(_ job: SpreadsheetJob) throws {
        try withStorageLock(lockURL) { try write(job) }
    }

    /// Read, change and write one job under the lock, so two windows cannot overwrite each other's decisions.
    @discardableResult
    public func update(_ id: UUID, _ change: (SpreadsheetJob) throws -> SpreadsheetJob) throws -> SpreadsheetJob {
        try withStorageLock(lockURL) {
            let updated = try change(try read(file(id)))
            try write(updated)
            return updated
        }
    }

    public func delete(_ id: UUID) throws {
        try withStorageLock(lockURL) {
            let url = file(id)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    // MARK: Internals

    struct StoreError: Error, CustomStringConvertible {
        let description: String
    }

    private func read(_ url: URL) throws -> SpreadsheetJob {
        let data = try Data(contentsOf: url)
        let job: SpreadsheetJob
        do { job = try Self.decoder.decode(SpreadsheetJob.self, from: data) }
        catch { throw StoreError(description: "could not be read, so it was left as it is. \(Self.reason(error))") }
        guard job.version <= SpreadsheetJob.currentVersion else {
            throw StoreError(description: "was saved by a newer version of the app. Update the app to use this job; the file was left as it is.")
        }
        return job
    }

    private static func reason(_ error: Error) -> String {
        if let decoding = error as? DecodingError {
            switch decoding {
            case .keyNotFound(let key, _): return "A field named “\(key.stringValue)” is missing."
            case .dataCorrupted: return "The file is not valid JSON."
            default: return "It does not look like a job file."
            }
        }
        return error.localizedDescription
    }

    private func write(_ job: SpreadsheetJob) throws {
        guard job.version <= SpreadsheetJob.currentVersion else {
            throw LabelError.template("This job was made by a newer version of the app and will not be changed.")
        }
        let name = job.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw LabelError.template("Give the job a name.") }
        for other in list().jobs where other.id != job.id
            && other.name.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(name) == .orderedSame {
            throw LabelError.template("A job called “\(other.name)” already exists. Pick another name, or open that job.")
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Self.encoder.encode(job).write(to: file(job.id), options: .atomic)
    }
}
