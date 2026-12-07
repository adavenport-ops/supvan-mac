// The request ledger: every label request this Mac has seen, from the request
// folder or from Shortcuts, and what a person decided about it. It is the one
// place that makes de-duplication durable and keeps "seen" separate from
// "approved": a request waits as `pending` until a person adds it to the queue
// or declines it, and no request, file, link or Shortcut can move it further.
//
// Nothing here knows about a printer. The only way out is `decide`, which the
// app calls when a person chooses Add to Queue or Decline.
//
// Pure Foundation, so it is tested on Linux. The file is JSON in the app's
// support folder, replaced atomically under a lock; a file it cannot read is
// left as it is and every change fails with the reason.

import Foundation

public struct InboxEntry: Codable, Equatable, Sendable, Identifiable {
    /// `folder`: found in the chosen request folder. `shortcut`: a Shortcuts action. `opened`: one file a person opened.
    public enum Source: String, Codable, Sendable { case folder, shortcut, opened }

    public enum Disposition: Codable, Equatable, Sendable {
        /// Seen and valid; waiting for a person.
        case pending
        /// A person added it to the print queue. Still unprinted.
        case staged
        case declined
        /// The folder it came from was changed or stopped before anyone decided.
        case withdrawn(reason: String)
        /// A file that could not be used, kept so the same bytes are not judged again.
        case rejected(reason: String)
    }

    public var id: String { key }
    /// `id:<sender id>`, `file:<sha256 of the file>` or `run:<uuid>`.
    public let key: String
    public var source: Source
    /// Display only; never used to build a path.
    public var fileName: String?
    public var fileDigest: String?
    public let contentDigest: String
    public var requestID: String?
    public var requester: String?
    /// The validated request. Nil for a rejected file.
    public var request: LabelRequest?
    public var summary: String
    public var lengthMM: Int
    public var copies: Int
    /// Digest of the dots shown for approval; staging re-checks it.
    public var proofDigest: String?
    public var warnings: [String]
    public var folderID: String?
    /// A pending folder request whose file is no longer in the folder, so the reviewer knows.
    public var sourceMissing: Bool
    public let firstSeenAt: Date
    public var decidedAt: Date?
    public var disposition: Disposition

    public var isPending: Bool { disposition == .pending }
    public var isDecided: Bool { !isPending }
}

extension InboxEntry {
    /// What to tell someone who sent a request that was already received.
    public var alreadyReceivedNotice: String {
        switch disposition {
        case .pending: return "“\(summary)” was already received and is waiting for review."
        case .staged: return "“\(summary)” was already added to the queue."
        case .declined: return "“\(summary)” was already declined."
        case .withdrawn, .rejected: return "“\(summary)” was already received."
        }
    }
}

public enum InboxSubmission: Equatable, Sendable {
    /// A new request now waits for review.
    case queued(InboxEntry)
    /// The same request was already seen, in any state. Nothing new was created.
    case duplicate(InboxEntry)
    /// The sender reused an id for a different label. The first request stands; this one was refused.
    case conflict(existing: InboxEntry, reason: String)
}

public enum InboxDecision: Equatable, Sendable {
    case staged
    case declined
}

public enum InboxError: Error, Equatable, CustomStringConvertible {
    case unreadable(String)
    case notFound
    case notPending(InboxEntry.Disposition)
    case proofChanged

    public var description: String {
        switch self {
        case .unreadable(let detail): return detail
        case .notFound: return "That request is no longer in the list."
        case .notPending(let d):
            switch d {
            case .staged: return "That request was already added to the queue."
            case .declined: return "That request was already declined."
            case .withdrawn(let reason): return "That request was withdrawn: \(reason)"
            default: return "That request is not waiting for review."
            }
        case .proofChanged: return "The label no longer draws the way it did when it was shown. It was not added."
        }
    }
}

public struct RequestInboxLedger: Codable, Equatable, Sendable {
    public static let schemaVersion = 1
    /// Decided entries beyond this many are forgotten, oldest first. Pending ones never are.
    public static let decidedLimit = 500

    public var version = RequestInboxLedger.schemaVersion
    public var entries: [String: InboxEntry] = [:]

    public init() {}

    public var pending: [InboxEntry] {
        entries.values.filter(\.isPending).sorted { ($0.firstSeenAt, $0.key) < ($1.firstSeenAt, $1.key) }
    }

    /// Newest decisions first, without rejected files.
    public var decided: [InboxEntry] {
        entries.values.filter { $0.isDecided && $0.request != nil }
            .sorted { ($0.decidedAt ?? $0.firstSeenAt, $0.key) > ($1.decidedAt ?? $1.firstSeenAt, $1.key) }
    }

    public var rejected: [InboxEntry] {
        entries.values.filter { if case .rejected = $0.disposition { return true } else { return false } }
            .sorted { ($0.firstSeenAt, $0.key) > ($1.firstSeenAt, $1.key) }
    }

    mutating func prune() {
        let old = entries.values.filter(\.isDecided).sorted { ($0.decidedAt ?? $0.firstSeenAt) > ($1.decidedAt ?? $1.firstSeenAt) }
        guard old.count > Self.decidedLimit else { return }
        for entry in old.dropFirst(Self.decidedLimit) { entries.removeValue(forKey: entry.key) }
    }
}

public struct RequestInboxStore: Sendable {
    public static let fileName = "label-requests.json"
    /// Posted (distributed) after any change so another process, such as the app, reloads.
    public static let changed = Notification.Name("dev.adavenport.supvan-mac.label-requests-changed")

    public let directory: URL
    public var file: URL { directory.appendingPathComponent(Self.fileName) }

    public init(directory: URL) { self.directory = directory }

    public static var applicationDefault: RequestInboxStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return RequestInboxStore(directory: support.appendingPathComponent("SupvanMac", isDirectory: true))
    }

    /// A missing file is an empty ledger. Anything unreadable throws and is left alone.
    public func load() throws -> RequestInboxLedger {
        let data: Data
        do { data = try Data(contentsOf: file) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return RequestInboxLedger()
        }
        catch { throw InboxError.unreadable("The label request list could not be read: \(error.localizedDescription)") }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ledger = try? decoder.decode(RequestInboxLedger.self, from: data) else {
            throw InboxError.unreadable("The label request list is damaged, so it was left untouched.")
        }
        guard ledger.version == RequestInboxLedger.schemaVersion else {
            throw InboxError.unreadable("The label request list is version \(ledger.version); this app understands version \(RequestInboxLedger.schemaVersion). It was left untouched.")
        }
        return ledger
    }

    /// Read the latest file, apply `change`, write atomically. Two processes never overwrite each other.
    @discardableResult
    public func update<T>(_ change: (inout RequestInboxLedger) throws -> T) throws -> (ledger: RequestInboxLedger, result: T) {
        try withStorageLock(directory.appendingPathComponent("label-requests.lock")) {
            let before = try load()
            var ledger = before
            let result = try change(&ledger)
            ledger.prune()
            // A scan that found nothing new writes nothing.
            guard ledger != before else { return (ledger, result) }
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(ledger).write(to: file, options: .atomic)
            return (ledger, result)
        }
    }
}

/// The rules for taking a request in and for deciding it. One instance per store; cheap to make.
public struct RequestInbox: Sendable {
    public let store: RequestInboxStore
    private let now: @Sendable () -> Date

    public init(store: RequestInboxStore, now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        // Whole seconds, which is what the file keeps, so a returned entry equals the one read back later.
        self.now = { Date(timeIntervalSince1970: now().timeIntervalSince1970.rounded(.down)) }
    }

    /// Validate-render-record. The request is drawn first, so one that cannot be drawn is never recorded
    /// as pending. Idempotent: the same request in any state is a duplicate, not a second job.
    ///
    /// Identity, in order:
    /// 1. The same file bytes seen before, whatever the file is now called or where it was copied: duplicate.
    /// 2. A sender's own `id` is the key. Seen before with the same label: duplicate. With a different label: conflict.
    /// 3. With no id, the same label already waiting for review: duplicate.
    public func submit(_ request: LabelRequest, source: InboxEntry.Source, fileName: String? = nil,
                       fileDigest: String? = nil, folderID: String? = nil) throws -> InboxSubmission {
        let request = try request.validated()
        let proof = try request.render()
        let timestamp = now()
        return try store.update { ledger in
            Self.apply(request, proof: proof, source: source, fileName: fileName, fileDigest: fileDigest,
                       folderID: folderID, at: timestamp, to: &ledger)
        }.result
    }

    static func apply(_ request: LabelRequest, proof: LabelRequestProof, source: InboxEntry.Source, fileName: String?,
                      fileDigest: String?, folderID: String?, at timestamp: Date, to ledger: inout RequestInboxLedger) -> InboxSubmission {
        let content = request.contentDigest
        let key = request.id.map { "id:\($0)" } ?? fileDigest.map { "file:\($0)" } ?? "run:\(UUID().uuidString.lowercased())"

        // A folder request set aside when its folder was changed comes back if the same request is
        // found in a folder again. Nobody decided it, so it is not "already handled".
        func revived(_ entry: InboxEntry) -> InboxSubmission? {
            guard source == .folder, entry.source == .folder, case .withdrawn = entry.disposition else { return nil }
            var back = entry
            back.disposition = .pending
            back.decidedAt = nil
            back.folderID = folderID
            back.fileName = fileName ?? back.fileName
            back.sourceMissing = false
            ledger.entries[back.key] = back
            return .queued(back)
        }
        if let fileDigest, var seen = ledger.entries.values.first(where: { $0.fileDigest == fileDigest }) {
            if let back = revived(seen) { return back }
            // The same bytes under a new name or in a new place: note where it is now, nothing else.
            if source == .folder, seen.fileName != fileName || seen.sourceMissing {
                seen.fileName = fileName ?? seen.fileName
                seen.sourceMissing = false
                ledger.entries[seen.key] = seen
            }
            return .duplicate(seen)
        }
        if let existing = ledger.entries[key] {
            guard existing.contentDigest == content else {
                return .conflict(existing: existing,
                                 reason: "The id “\(request.id ?? "")” was already used for a different label, so this request was not added.")
            }
            if let back = revived(existing) { return back }
            return .duplicate(existing)
        }
        if request.id == nil,
           let waiting = ledger.entries.values.first(where: { $0.isPending && $0.contentDigest == content && $0.request?.id == nil }) {
            return .duplicate(waiting)
        }
        let entry = InboxEntry(key: key, source: source, fileName: fileName, fileDigest: fileDigest, contentDigest: content,
                               requestID: request.id, requester: request.requester, request: request, summary: proof.name,
                               lengthMM: proof.lengthMM, copies: request.copies, proofDigest: proof.digest,
                               warnings: proof.warnings, folderID: folderID, sourceMissing: false, firstSeenAt: timestamp,
                               decidedAt: nil, disposition: .pending)
        ledger.entries[key] = entry
        return .queued(entry)
    }

    /// Record a file that could not be used, once per distinct set of bytes. Returns false if it was already recorded.
    @discardableResult
    public func recordRejected(fileDigest: String, fileName: String, reason: String, folderID: String?) throws -> Bool {
        let timestamp = now()
        return try store.update { ledger in
            Self.applyRejected(fileDigest: fileDigest, fileName: fileName, reason: reason, folderID: folderID, at: timestamp, to: &ledger)
        }.result
    }

    static func applyRejected(fileDigest: String, fileName: String, reason: String, folderID: String?, at timestamp: Date,
                              to ledger: inout RequestInboxLedger) -> Bool {
        let key = "file:\(fileDigest)"
        guard ledger.entries[key] == nil, !ledger.entries.values.contains(where: { $0.fileDigest == fileDigest }) else { return false }
        ledger.entries[key] = InboxEntry(key: key, source: .folder, fileName: fileName, fileDigest: fileDigest,
                                         contentDigest: fileDigest, requestID: nil, requester: nil, request: nil,
                                         summary: fileName, lengthMM: 0, copies: 0, proofDigest: nil, warnings: [],
                                         folderID: folderID, sourceMissing: false, firstSeenAt: timestamp, decidedAt: timestamp,
                                         disposition: .rejected(reason: reason))
        return true
    }

    /// What one folder scan found, applied to the ledger in a single locked write.
    enum Intake {
        case request(LabelRequest, LabelRequestProof, fileName: String, fileDigest: String)
        case unusable(fileName: String, fileDigest: String, reason: String)
    }

    struct IngestResult {
        var added: [InboxEntry] = []
        var duplicates = 0
        var rejected: [ScanReport.Skipped] = []
        var conflicts: [ScanReport.Skipped] = []
    }

    /// Apply a scan's findings in one transaction. `present` (file digest to name) is nil when the listing was
    /// incomplete, in which case no request is flagged as missing.
    func ingest(_ items: [Intake], folderID: String, present: [String: String]?) throws -> IngestResult {
        guard !items.isEmpty || present != nil else { return IngestResult() }
        let timestamp = now()
        return try store.update { ledger in
            var result = IngestResult()
            for item in items {
                switch item {
                case .unusable(let name, let digest, let reason):
                    if Self.applyRejected(fileDigest: digest, fileName: name, reason: reason, folderID: folderID, at: timestamp, to: &ledger) {
                        result.rejected.append(.init(fileName: name, reason: reason))
                    }
                case .request(let request, let proof, let name, let digest):
                    switch Self.apply(request, proof: proof, source: .folder, fileName: name, fileDigest: digest,
                                      folderID: folderID, at: timestamp, to: &ledger) {
                    case .queued(let entry): result.added.append(entry)
                    case .duplicate: result.duplicates += 1
                    case .conflict(_, let reason):
                        if Self.applyRejected(fileDigest: digest, fileName: name, reason: reason, folderID: folderID, at: timestamp, to: &ledger) {
                            result.conflicts.append(.init(fileName: name, reason: reason))
                        }
                    }
                }
            }
            if let present { Self.reconcile(&ledger, folderID: folderID, present: present) }
            return result
        }.result
    }

    /// A person's decision. Only a pending request can be decided, and only once: the check and the change
    /// happen under one lock, so two clicks or two processes cannot stage the same request twice.
    /// For `.staged`, `expectedProof` must still match, so what is queued is what was approved.
    @discardableResult
    public func decide(key: String, _ decision: InboxDecision, expectedProof: String? = nil) throws -> InboxEntry {
        let timestamp = now()
        return try store.update { ledger in
            guard var entry = ledger.entries[key], entry.request != nil else { throw InboxError.notFound }
            guard entry.isPending else { throw InboxError.notPending(entry.disposition) }
            if decision == .staged, let expectedProof, entry.proofDigest != expectedProof { throw InboxError.proofChanged }
            entry.disposition = decision == .staged ? .staged : .declined
            entry.decidedAt = timestamp
            ledger.entries[key] = entry
            return entry
        }.result
    }

    /// Set aside pending folder requests that belong to a folder other than `keeping` (nil withdraws all folder requests).
    /// Their keys stay in the ledger, so dropping the same files into a new folder does not bring them back.
    @discardableResult
    public func withdrawFolderRequests(keeping folderID: String?, reason: String) throws -> Int {
        let timestamp = now()
        return try store.update { ledger in
            var count = 0
            for (key, var entry) in ledger.entries where entry.isPending && entry.source == .folder && entry.folderID != folderID {
                entry.disposition = .withdrawn(reason: reason)
                entry.decidedAt = timestamp
                ledger.entries[key] = entry
                count += 1
            }
            return count
        }.result
    }

    /// After a complete listing of a folder: flag pending requests whose file is gone, and unflag any that came back.
    static func reconcile(_ ledger: inout RequestInboxLedger, folderID: String, present: [String: String]) {
        for (key, var entry) in ledger.entries where entry.isPending && entry.source == .folder && entry.folderID == folderID {
            guard let digest = entry.fileDigest else { continue }
            let name = present[digest]
            let missing = name == nil
            if entry.sourceMissing != missing || (name != nil && name != entry.fileName) {
                entry.sourceMissing = missing
                if let name { entry.fileName = name }
                ledger.entries[key] = entry
            }
        }
    }
}
