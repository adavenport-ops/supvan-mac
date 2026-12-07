#if os(macOS)
import AppKit
import Foundation
import SupvanCore
import SupvanLabels

/// State and actions behind Label Requests: an optional folder a person chose, the requests waiting
/// for review (from that folder, from Shortcuts, or from a file opened by hand) and what became of
/// earlier ones. The rules live in `RequestInbox` and `RequestFolderWatcher`; this class adds the
/// folder bookmark, the periodic check and the two actions a person can take.
///
/// It never prints and never touches the printer. "Add to Queue" puts the exact approved dots in the
/// normal print queue, where they wait like any other label until a person chooses Print.
@MainActor
final class RequestInboxModel: ObservableObject {
    enum FolderState: Equatable {
        case none
        case ready(URL)
        /// Chosen once, unreachable now. `path` is where it was last known.
        case unavailable(path: String, problem: FolderProblem)
    }

    /// What is remembered about the chosen folder. The bookmark lets it be found again if it is moved.
    struct SavedFolder: Codable, Equatable {
        var id: String
        var path: String
        var bookmark: Data?
    }

    static let folderKey = "requestFolder"
    static let watchingKey = "requestFolderWatching"
    static let proofsKey = "requestFolderWritesProofs"
    static let pollSeconds: UInt64 = 5

    let inbox: RequestInbox
    private let watcher: RequestFolderWatcher
    private let defaults: UserDefaults?
    private let stage: (LabelRequest, LabelRequestProof) -> UUID?
    private let chooser: () -> URL?
    private let now: () -> Date

    @Published private(set) var folder: FolderState = .none
    @Published private(set) var pending: [InboxEntry] = []
    @Published private(set) var recent: [InboxEntry] = []
    @Published private(set) var unusable: [InboxEntry] = []
    @Published private(set) var lastReport: ScanReport?
    @Published private(set) var lastScanAt: Date?
    @Published private(set) var scanning = false
    @Published private(set) var notice: String?
    @Published private(set) var problem: String?
    @Published private(set) var proofProblem: String?
    @Published var watching: Bool {
        didSet {
            defaults?.set(watching, forKey: Self.watchingKey)
            watching ? startWatching() : stopWatching()
        }
    }
    @Published var writesProofs: Bool {
        didSet { defaults?.set(writesProofs, forKey: Self.proofsKey) }
    }

    private var saved: SavedFolder?
    private var watchTask: Task<Void, Never>?

    /// `defaults: nil` neither reads nor remembers a folder (snapshots and previews).
    init(inbox: RequestInbox, defaults: UserDefaults?, now: @escaping () -> Date = { Date() },
         chooser: @escaping () -> URL? = RequestInboxModel.openPanel,
         stage: @escaping (LabelRequest, LabelRequestProof) -> UUID?) {
        self.inbox = inbox
        self.watcher = RequestFolderWatcher(inbox: inbox, now: now)
        self.defaults = defaults
        self.now = now
        self.chooser = chooser
        self.stage = stage
        watching = defaults?.object(forKey: Self.watchingKey) as? Bool ?? true
        writesProofs = defaults?.object(forKey: Self.proofsKey) as? Bool ?? true
        if let data = defaults?.data(forKey: Self.folderKey), let folder = try? JSONDecoder().decode(SavedFolder.self, from: data) {
            saved = folder
        }
        refreshFolderState()
        reload()
    }

    deinit { watchTask?.cancel() }

    var pendingCount: Int { pending.count }
    var hasFolder: Bool { saved != nil }

    // MARK: Folder

    /// Ask for a folder and start using it. Nothing is read until it is chosen.
    func chooseFolder() {
        guard let url = chooser() else { return }
        use(folder: url)
        Task { await scanNow() }
    }

    /// Remember `url` as the request folder. Requests waiting from a different folder are set aside, not lost.
    func use(folder url: URL) {
        problem = nil
        notice = nil
        let url = url.standardizedFileURL
        if let why = RequestFolderWatcher.check(url) { problem = why.description; return }
        let previous = saved
        let id = previous?.path == url.path ? previous?.id ?? UUID().uuidString : UUID().uuidString
        let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        do {
            try inbox.withdrawFolderRequests(keeping: id, reason: "The request folder was changed.")
        } catch {
            problem = "\(error)"
            return
        }
        remember(SavedFolder(id: id, path: url.path, bookmark: bookmark))
        watcher.reset()
        lastReport = nil
        folder = .ready(url)
        notice = "Using “\(url.lastPathComponent)” for label requests."
        reload()
        if watching { startWatching() }
    }

    /// Stop reading the folder. Its files are left exactly as they are.
    func stopUsingFolder() {
        problem = nil
        do { try inbox.withdrawFolderRequests(keeping: nil, reason: "The request folder was stopped.") }
        catch { problem = "\(error)" }
        stopWatching()
        remember(nil)
        watcher.reset()
        lastReport = nil
        folder = .none
        notice = "Label requests are no longer read from a folder. Files in it were not changed."
        reload()
    }

    private func remember(_ folder: SavedFolder?) {
        saved = folder
        guard let defaults else { return }
        if let folder, let data = try? JSONEncoder().encode(folder) { defaults.set(data, forKey: Self.folderKey) }
        else { defaults.removeObject(forKey: Self.folderKey) }
    }

    /// Find the folder again: through its bookmark if it was moved, otherwise by path.
    func refreshFolderState() {
        guard var current = saved else { folder = .none; return }
        var url: URL?
        if let data = current.bookmark {
            var stale = false
            if let resolved = try? URL(resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                       bookmarkDataIsStale: &stale) {
                url = resolved.standardizedFileURL
                if stale || resolved.standardizedFileURL.path != current.path {
                    current.path = resolved.standardizedFileURL.path
                    if stale { current.bookmark = (try? resolved.bookmarkData()) ?? data }
                    remember(current)
                }
            }
        }
        let target = url ?? URL(fileURLWithPath: current.path, isDirectory: true)
        if let why = RequestFolderWatcher.check(target) { folder = .unavailable(path: target.path, problem: why) }
        else { folder = .ready(target) }
    }

    // MARK: Checking

    func startWatching() {
        guard defaults != nil, watching, saved != nil, watchTask == nil else { return }
        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanNow()
                try? await Task.sleep(nanoseconds: Self.pollSeconds * 1_000_000_000)
            }
        }
    }

    func stopWatching() {
        watchTask?.cancel()
        watchTask = nil
    }

    /// Look at the folder once. Safe to call at any time; only records requests as pending.
    func scanNow() async {
        guard !scanning, let current = saved else { return }
        refreshFolderState()
        guard case .ready(let url) = folder else { reload(); return }
        scanning = true
        defer { scanning = false }
        let watcher = self.watcher
        let id = current.id
        let report = await Task.detached(priority: .utility) { watcher.scan(folder: url, folderID: id) }.value
        guard saved?.id == id else { return }                // the folder was changed or stopped meanwhile
        lastReport = report
        lastScanAt = now()
        if let why = report.folderProblem { folder = .unavailable(path: url.path, problem: why) }
        problem = report.ledgerProblem
        if !report.added.isEmpty {
            notice = report.added.count == 1 ? "1 new label request is ready to review."
                                             : "\(report.added.count) new label requests are ready to review."
        }
        reload()
        if writesProofs, !report.added.isEmpty { publishProofs(for: report.added, in: url) }
    }

    /// Reload the lists from the ledger, which a Shortcut or another copy of the app may have changed.
    func reload() {
        do {
            let ledger = try inbox.store.load()
            pending = ledger.pending
            recent = Array(ledger.decided.prefix(20))
            unusable = Array(ledger.rejected.prefix(20))
            if problem?.contains("label request list") == true { problem = nil }
        } catch {
            problem = "\(error)"
        }
    }

    // MARK: Review

    /// The dots a person is asked to approve. Drawn from the stored request, so it is what Add to Queue stages.
    func proof(for entry: InboxEntry) -> LabelRequestProof? {
        guard let request = entry.request, let proof = try? request.render() else { return nil }
        return proof
    }

    /// Why this request cannot be added right now, or nil.
    func addProblem(for entry: InboxEntry) -> String? {
        guard entry.isPending else { return "This request has already been dealt with." }
        guard entry.source == .folder else { return nil }
        switch folder {
        case .ready: return nil
        case .none: return "The request folder is no longer in use."
        case .unavailable(_, let why): return "Reconnect the request folder first. \(why.description)"
        }
    }

    /// Add the exact proof to the print queue. Nothing prints. Only a pending request can be added, and only once.
    @discardableResult
    func addToQueue(_ entry: InboxEntry) -> Bool {
        problem = nil
        notice = nil
        if let why = addProblem(for: entry) { problem = why; return false }
        guard let request = entry.request else { return false }
        do {
            let proof = try request.render()
            let decided = try inbox.decide(key: entry.key, .staged, expectedProof: proof.digest)
            _ = stage(request, proof)
            notice = "“\(proof.name)” was added to the queue. Nothing has printed."
            reload()
            publishStatus(decided)
            return true
        } catch {
            problem = "\(error)"
            reload()
            return false
        }
    }

    @discardableResult
    func decline(_ entry: InboxEntry) -> Bool {
        problem = nil
        notice = nil
        do {
            let decided = try inbox.decide(key: entry.key, .declined)
            notice = "“\(entry.summary)” was declined."
            reload()
            publishStatus(decided)
            return true
        } catch {
            problem = "\(error)"
            reload()
            return false
        }
    }

    /// A request file opened from Finder or the Dock. It joins the list for review; nothing else happens.
    func open(requestFile url: URL) {
        problem = nil
        notice = nil
        do {
            switch try inbox.submitOpenedFile(at: url) {
            case .queued(let entry): notice = "“\(entry.summary)” is ready to review."
            case .duplicate(let entry): notice = entry.alreadyReceivedNotice
            case .conflict(_, let reason): problem = reason
            }
        } catch {
            problem = "“\(url.lastPathComponent)” could not be used. \((error as? LabelRequestError)?.description ?? "\(error)")"
        }
        reload()
    }

    // MARK: Writing proofs back

    private func publishProofs(for entries: [InboxEntry], in folder: URL) {
        let outbox = RequestProofOutbox(folder: folder)
        let when = now()
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) { entries.compactMap { outbox.write($0, now: when) }.first }.value
            self?.proofProblem = result
        }
    }

    /// Keep the status file next to a request's proof current after a decision.
    private func publishStatus(_ entry: InboxEntry) {
        guard writesProofs, entry.source == .folder, case .ready(let url) = folder else { return }
        proofProblem = RequestProofOutbox(folder: url).write(entry, now: now())
    }

    // MARK: Panel

    static func openPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose a Folder for Label Requests"
        panel.message = "Supvan Print reads label requests (.supvanrequest files) in this folder and shows each one for your review. Nothing is added to the queue or printed until you decide."
        panel.prompt = "Use Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
#endif
