// Reads label requests from one folder a person chose. It lists that folder
// and nothing else: no subfolders, no symbolic links, no other paths, and a
// request file cannot point anywhere. Each read is bounded, and a file that is
// still being written is left until it has stopped changing.
//
// Scanning only ever *records* requests as pending (RequestInbox). It has no
// way to print, and a file that is opened, copied, renamed, edited or dropped
// again cannot move a request past "waiting for review".
//
// Writing back is limited to `Proofs/` inside the same folder: a PNG of the
// exact dots and a small status file per request, named from a digest, never
// from request text. `Proofs/` is never read, so output cannot loop back in.
//
// Pure Foundation plus POSIX, so the whole thing is tested on Linux.

import Foundation
import SupvanCore
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public enum FolderProblem: Equatable, Sendable, CustomStringConvertible {
    case missing
    case notADirectory
    case noPermission
    case unreadable(String)

    public var description: String {
        switch self {
        case .missing: return "The folder is missing, was moved to the Bin or its disk is not connected."
        case .notADirectory: return "That path is no longer a folder."
        case .noPermission: return "This app no longer has permission to read the folder."
        case .unreadable(let detail): return "The folder could not be read: \(detail)"
        }
    }
}

public struct FileSignature: Equatable, Sendable {
    public var size: Int
    public var modified: Date
    public var inode: UInt64
}

public struct ScanReport: Equatable, Sendable {
    public struct Skipped: Equatable, Sendable {
        public var fileName: String
        public var reason: String
    }

    public var folderProblem: FolderProblem?
    /// Requests recorded as pending by this scan.
    public var added: [InboxEntry] = []
    /// Files already known (copied, renamed, re-saved identically) or the same label sent again.
    public var duplicates = 0
    /// Files judged unusable by this scan, with the reason a requester can act on.
    public var rejected: [Skipped] = []
    /// Files not yet judged because they are new, still changing, empty or locked by their writer.
    public var waiting: [String] = []
    /// Files this scan could not or would not read, such as a link, an oversize file or a read error.
    public var skipped: [Skipped] = []
    /// More request files than a scan will look at; the rest wait for the next scan.
    public var truncated = false
    /// A ledger problem, such as a damaged request list; nothing was recorded.
    public var ledgerProblem: String?
    /// Pending requests set aside because a file changed under an id already used.
    public var conflicts: [Skipped] = []

    public init() {}
}

public final class RequestFolderWatcher: @unchecked Sendable {
    public static let maxEntriesPerScan = 500
    /// A file younger than this is assumed to be mid-write.
    public static let settleSeconds: TimeInterval = 2
    /// A file at least this old needs no second look to be trusted as finished.
    public static let quietSeconds: TimeInterval = 30
    public static let proofsFolderName = "Proofs"

    private let inbox: RequestInbox
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    /// Last signature seen per file name, to tell "finished" from "still changing".
    private var observed: [String: FileSignature] = [:]
    /// What a signature already produced, so an unchanged file is not read again every few seconds.
    private var done: [String: (signature: FileSignature, digest: String)] = [:]
    private var scanned: String?

    public init(inbox: RequestInbox, now: @escaping @Sendable () -> Date = { Date() }) {
        self.inbox = inbox
        self.now = now
    }

    /// Forget what was seen about files, for example when another folder is chosen.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        observed = [:]
        done = [:]
        scanned = nil
    }

    public func scan(folder: URL, folderID: String) -> ScanReport {
        lock.lock(); defer { lock.unlock() }
        var report = ScanReport()
        // A different folder, or the same one chosen again, starts from nothing remembered.
        let identity = "\(folderID)\u{0}\(folder.standardizedFileURL.path)"
        if scanned != identity { observed = [:]; done = [:]; scanned = identity }
        if let problem = Self.check(folder) { report.folderProblem = problem; return report }

        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        catch { report.folderProblem = Self.problem(from: error); return report }
        let candidates = names.filter(Self.isRequestFileName).sorted()
        report.truncated = candidates.count > Self.maxEntriesPerScan
        let current = now()

        var present: [String: String] = [:]    // file digest -> file name, for files read this or an earlier scan
        var intake: [RequestInbox.Intake] = []
        var examinedAll = !report.truncated
        for name in candidates.prefix(Self.maxEntriesPerScan) {
            guard let meta = Self.lstatFile(folder.appendingPathComponent(name).path) else { continue }   // vanished
            switch meta.kind {
            case .link:
                report.skipped.append(.init(fileName: name, reason: "Links are not followed. Copy the file itself into the folder."))
                continue
            case .other:
                continue
            case .regular:
                break
            }
            if meta.signature.size == 0 { report.waiting.append(name); examinedAll = false; observed[name] = meta.signature; continue }
            if meta.signature.size > LabelRequest.maxBytes {
                report.skipped.append(.init(fileName: name, reason: LabelRequestError.tooLarge(bytes: meta.signature.size, limit: LabelRequest.maxBytes).description))
                continue
            }
            if let known = done[name], known.signature == meta.signature {
                present[known.digest] = name
                continue
            }
            // Still being written? New or changed within the settle window: look again next scan.
            let age = current.timeIntervalSince(meta.signature.modified)
            let unchangedSinceLastScan = observed[name] == meta.signature
            observed[name] = meta.signature
            if (age >= 0 && age < Self.settleSeconds) || (!unchangedSinceLastScan && age < Self.quietSeconds) {
                report.waiting.append(name)
                examinedAll = false
                continue
            }

            switch Self.readBounded(folder.appendingPathComponent(name).path, expecting: meta.signature) {
            case .changed:
                report.waiting.append(name); examinedAll = false
            case .failed(let reason):
                report.skipped.append(.init(fileName: name, reason: reason)); examinedAll = false
            case .data(let data):
                let digest = BridgeDigest.sha256Hex(data)
                done[name] = (meta.signature, digest)
                present[digest] = name
                do {
                    let request = try LabelRequest.parse(data)
                    intake.append(.request(request, try request.render(), fileName: name, fileDigest: digest))
                } catch {
                    let reason = (error as? LabelRequestError)?.description ?? "\(error)"
                    intake.append(.unusable(fileName: name, fileDigest: digest, reason: reason))
                }
            }
        }
        do {
            let result = try inbox.ingest(intake, folderID: folderID, present: examinedAll ? present : nil)
            report.added = result.added
            report.duplicates = result.duplicates
            report.rejected = result.rejected
            report.conflicts = result.conflicts
        } catch {
            report.ledgerProblem = (error as? InboxError)?.description ?? "\(error)"
            // Nothing was recorded, so forget these files and look at them again next scan.
            for case .request(_, _, let name, _) in intake { done.removeValue(forKey: name) }
            for case .unusable(let name, _, _) in intake { done.removeValue(forKey: name) }
        }
        // Names that left the folder no longer need remembering.
        let live = Set(candidates)
        observed = observed.filter { live.contains($0.key) }
        done = done.filter { live.contains($0.key) }
        return report
    }

    // MARK: Files

    static func isRequestFileName(_ name: String) -> Bool {
        guard !name.hasPrefix("."), !name.hasPrefix("~") else { return false }
        return (name as NSString).pathExtension.lowercased() == LabelRequest.fileExtension
            && !(name as NSString).deletingPathExtension.isEmpty
    }

    /// Whether `folder` can be listed right now, and if not, why.
    public static func check(_ folder: URL) -> FolderProblem? {
        if folder.path.contains("/.Trash/") { return .missing }
        var info = stat()
        guard stat(folder.path, &info) == 0 else {
            switch errno {
            case ENOENT: return .missing
            case EACCES, EPERM: return .noPermission
            case ENOTDIR: return .notADirectory
            default: return .unreadable(String(cString: strerror(errno)))
            }
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return .notADirectory }
        return access(folder.path, R_OK | X_OK) == 0 ? nil : .noPermission
    }

    static func problem(from error: Error) -> FolderProblem {
        let ns = error as NSError
        switch ns.code {
        case NSFileReadNoPermissionError: return .noPermission
        case NSFileReadNoSuchFileError, NSFileNoSuchFileError: return .missing
        default:
            if let posix = ns.userInfo[NSUnderlyingErrorKey] as? NSError, posix.domain == NSPOSIXErrorDomain {
                if posix.code == Int(EACCES) || posix.code == Int(EPERM) { return .noPermission }
                if posix.code == Int(ENOENT) { return .missing }
            }
            return .unreadable(ns.localizedDescription)
        }
    }

    enum Kind { case regular, link, other }

    static func signature(of info: stat) -> FileSignature {
        #if canImport(Darwin)
        let t = info.st_mtimespec
        #else
        let t = info.st_mtim
        #endif
        return FileSignature(size: Int(info.st_size),
                             modified: Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1_000_000_000),
                             inode: UInt64(info.st_ino))
    }

    static func lstatFile(_ path: String) -> (kind: Kind, signature: FileSignature)? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let kind: Kind
        switch info.st_mode & S_IFMT {
        case S_IFREG: kind = .regular
        case S_IFLNK: kind = .link
        default: kind = .other
        }
        return (kind, signature(of: info))
    }

    enum ReadOutcome { case data(Data), changed, failed(String) }

    /// Open without following a link, refuse anything but a regular file, read at most one byte past
    /// the limit, and confirm the file did not change while it was read.
    static func readBounded(_ path: String, expecting expected: FileSignature) -> ReadOutcome {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            switch errno {
            case ENOENT: return .changed
            case ELOOP: return .failed("Links are not followed. Copy the file itself into the folder.")
            case EACCES, EPERM: return .failed("This app cannot read the file.")
            default: return .failed("The file could not be opened.")
            }
        }
        defer { close(fd) }
        var before = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { return .failed("Only regular files are read.") }
        guard signature(of: before) == expected else { return .changed }
        let limit = LabelRequest.maxBytes
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count <= limit {
            let n = read(fd, &buffer, min(buffer.count, limit + 1 - data.count))
            if n < 0 { return errno == EINTR ? .changed : .failed("The file could not be read.") }
            if n == 0 { break }
            data.append(contentsOf: buffer[0..<n])
        }
        guard data.count <= limit else { return .failed(LabelRequestError.tooLarge(bytes: data.count, limit: limit).description) }
        var after = stat()
        guard fstat(fd, &after) == 0, signature(of: after) == expected, data.count == expected.size else { return .changed }
        return .data(data)
    }
}

// MARK: - One opened file

extension RequestInbox {
    /// A request file a person opened by hand (Finder, the Dock, Open With). It is read once, bounded and without
    /// following a link, and recorded like any other request: as pending, de-duplicated by its bytes and id.
    /// Opening a file never decides or prints anything.
    public func submitOpenedFile(at url: URL) throws -> InboxSubmission {
        guard let meta = RequestFolderWatcher.lstatFile(url.path) else {
            throw LabelRequestError.invalid(field: "file", reason: "could not be found.")
        }
        guard meta.kind == .regular else {
            throw LabelRequestError.invalid(field: "file", reason: "is not an ordinary file. Links are not followed.")
        }
        guard meta.signature.size <= LabelRequest.maxBytes else {
            throw LabelRequestError.tooLarge(bytes: meta.signature.size, limit: LabelRequest.maxBytes)
        }
        let data: Data
        switch RequestFolderWatcher.readBounded(url.path, expecting: meta.signature) {
        case .data(let bytes): data = bytes
        case .changed: throw LabelRequestError.invalid(field: "file", reason: "changed while it was being read. Try again once it has finished saving.")
        case .failed(let reason): throw LabelRequestError.invalid(field: "file", reason: reason)
        }
        let request = try LabelRequest.parse(data)
        return try submit(request, source: .opened, fileName: url.lastPathComponent, fileDigest: BridgeDigest.sha256Hex(data))
    }
}

// MARK: - Proofs written back

/// The files a requester can look at: what the label will look like and what became of the request.
/// Confined to `Proofs/` inside the chosen folder.
public struct RequestProofOutbox: Sendable {
    public let folder: URL

    public init(folder: URL) { self.folder = folder }

    public struct Status: Codable, Equatable, Sendable {
        public var format = "supvan-request-status"
        public var version = 1
        public var id: String?
        public var status: String
        public var contentDigest: String
        public var proofDigest: String?
        public var updated: String
    }

    var directory: URL { folder.appendingPathComponent(RequestFolderWatcher.proofsFolderName, isDirectory: true) }

    /// `<id or label>-<8 hex>`, characters `a-z 0-9 - _ .` only. Derived from the key, never from free text.
    static func baseName(for entry: InboxEntry) -> String {
        let tag = String(BridgeDigest.sha256Hex(Data(entry.key.utf8)).prefix(8))
        let stem = (entry.requestID ?? "request").lowercased().unicodeScalars.map { u -> Character in
            (u >= "a" && u <= "z") || (u >= "0" && u <= "9") || u == "-" || u == "_" ? Character(u) : "-"
        }
        return String(String(stem).prefix(32)) + "-" + tag
    }

    /// Write the proof image and a status file. Best effort: returns the problem, never throws into the caller's flow.
    @discardableResult
    public func write(_ entry: InboxEntry, now: Date = Date()) -> String? {
        guard let request = entry.request else { return nil }
        do {
            try prepareDirectory()
            let proof = try request.render()
            let base = Self.baseName(for: entry)
            try PNG.encode(proof.bitmap, scale: 2).write(to: directory.appendingPathComponent(base + ".png"), options: .atomic)
            let status: String
            switch entry.disposition {
            case .pending: status = "waiting-for-review"
            case .staged: status = "added-to-queue"
            case .declined: status = "declined"
            case .withdrawn: status = "withdrawn"
            case .rejected: status = "rejected"
            }
            let formatter = ISO8601DateFormatter()
            let body = Status(id: entry.requestID, status: status, contentDigest: entry.contentDigest,
                              proofDigest: entry.proofDigest, updated: formatter.string(from: now))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(body).write(to: directory.appendingPathComponent(base + ".status.json"), options: .atomic)
            return nil
        } catch {
            return "Proofs could not be written to the folder: \(error.localizedDescription)"
        }
    }

    private func prepareDirectory() throws {
        var info = stat()
        if lstat(directory.path, &info) == 0 {
            // Never write through a link that someone placed where Proofs should be.
            guard info.st_mode & S_IFMT == S_IFDIR else {
                throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSLocalizedDescriptionKey: "“Proofs” in the folder is not an ordinary folder."])
            }
        } else {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
    }
}
