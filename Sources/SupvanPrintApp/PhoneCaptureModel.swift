#if os(macOS)
import AppKit
import Foundation
import SupvanCore
import SupvanLabels

/// What the Mac does with a list from a phone: read it, show it, and stage labels only on the person's say.
/// Nothing here prints, listens or reaches the network. Behaviour is tested in PhoneCaptureTests.
@MainActor
final class PhoneCaptureModel: ObservableObject {
    enum Phase: Equatable {
        case start
        case failed(String)
        case review
    }

    enum LengthChoice: Hashable { case automatic, fixed }

    @Published private(set) var phase: Phase = .start
    @Published private(set) var request: CaptureList?
    @Published private(set) var fileName: String?
    @Published private(set) var notices: [String] = []
    @Published private(set) var ledgerStatus: CaptureListLedger.Status = .new
    @Published private(set) var ledgerWarning: String?
    @Published var lengthChoice: LengthChoice = .automatic
    @Published var fixedLengthMM = 40
    @Published var stageAgain = false
    @Published var previewIndex = 0

    private let ledger: CaptureListLedger
    private let now: () -> Date

    init(ledger: CaptureListLedger, now: @escaping () -> Date = Date.init) {
        self.ledger = ledger
        self.now = now
    }

    // MARK: Reading

    /// Reads at most the size limit, so a huge file is refused before it is held in memory.
    func load(url: URL) {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: CaptureList.Limits.maxFileBytes + 1) ?? Data()
            load(data: data, fileName: url.lastPathComponent)
        } catch {
            fail("“\(url.lastPathComponent)” could not be read: \(error.localizedDescription)")
        }
    }

    func load(data: Data, fileName: String) {
        do {
            let read = try CaptureList.read(data, fileName: fileName, now: now())
            request = read.request
            notices = read.notices
            self.fileName = fileName
            previewIndex = 0
            stageAgain = false
            refreshLedger()
            phase = .review
        } catch {
            fail(String(describing: error))
        }
    }

    private func fail(_ message: String) {
        request = nil
        notices = []
        phase = .failed(message)
    }

    func startOver() {
        request = nil
        notices = []
        fileName = nil
        phase = .start
    }

    private func refreshLedger() {
        guard let request else { return }
        do {
            ledgerStatus = try ledger.status(of: request)
            ledgerWarning = nil
        } catch {
            ledgerStatus = .new
            ledgerWarning = "\(error) Repeat staging cannot be checked for this list."
        }
    }

    // MARK: Review

    var plan: HouseholdKitPlan? {
        request?.plan(lengthMM: lengthChoice == .fixed ? fixedLengthMM : nil)
    }

    /// True when this exact list was staged before and the person has not asked to stage it again.
    var blockedAsRepeat: Bool {
        if case .alreadyStaged = ledgerStatus { return !stageAgain }
        return false
    }

    var canStage: Bool { request != nil && !blockedAsRepeat }

    var stagedBeforeText: String? {
        switch ledgerStatus {
        case .new: return nil
        case .alreadyStaged(let entry):
            return "This exact list was staged on \(Self.display(entry.stagedAt)) (\(entry.labels) labels)."
        case .changedSinceStaged(let entry):
            return "An earlier version of this list was staged on \(Self.display(entry.stagedAt)) (\(entry.labels) labels). This one differs; staging it adds its labels again."
        }
    }

    /// Local time, 24-hour, with the zone name, like the print history.
    static func display(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm z"
        return formatter.string(from: date)
    }

    /// When the phone wrote the file, shown in this Mac's time zone.
    var createdText: String? {
        guard let request else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "UTC")
        parser.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return parser.date(from: request.createdAt).map(Self.display) ?? request.createdAt
    }

    // MARK: Staging

    enum StagingError: Error, CustomStringConvertible {
        case nothingToStage, repeatBlocked, render(String)
        var description: String {
            switch self {
            case .nothingToStage: return "There is no list to stage."
            case .repeatBlocked: return "This list was already staged. Tick “Stage again” to add its labels once more."
            case .render(let why): return why
            }
        }
    }

    /// Renders every label first; only when all of them render does anything reach the queue, so a bad
    /// entry never leaves half a list behind. Then records the staging. Returns a note when the record
    /// could not be saved (the labels are staged either way).
    @discardableResult
    func stage(into enqueue: ([LabelBatch.Label], TapeKind) -> Void) async throws -> String? {
        guard let request, let plan else { throw StagingError.nothingToStage }
        guard canStage else { throw StagingError.repeatBlocked }
        let labels: [LabelBatch.Label]
        do { labels = try await Task.detached(priority: .userInitiated) { try plan.renderAll() }.value }
        catch { throw StagingError.render(String(describing: error)) }
        enqueue(labels, plan.requiredTape)
        do {
            try ledger.record(request, labels: request.totalLabels, at: now())
            return nil
        } catch {
            return "The labels are in the queue, but this Mac could not save a record of the staging: \(error)"
        }
    }

    // MARK: Files

    static let capturePageName = "Supvan label capture.html"

    /// The bundled capture page, exactly as a phone should receive it.
    static func capturePageData() throws -> Data {
        guard let data = CaptureListPage.data else { throw CaptureListError.invalid("The capture page is missing from this build.") }
        return data
    }
}
#endif

#if os(macOS)
/// Presents the phone-capture sheet; `file` is a list file to open straight to review.
struct PhoneCaptureSheet: Identifiable {
    let id = UUID()
    var file: URL?
}
#endif
