#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels

/// State and decisions behind the re-usable spreadsheet job window. All ledger rules live in
/// `SupvanLabels` (SpreadsheetJob, SpreadsheetJobComparison); this model reads a file, walks the
/// person through the steps and does the two writes, ledger first and queue second.
@MainActor
final class SpreadsheetJobModel: ObservableObject {
    enum Stage: Equatable { case jobs, setup, reconnect, review, ledger }

    struct Context {
        let templateID: String
        let template: Template
        let values: [String: String]
        let dateContext: LabelDateContext
        let defaultCopies: Int
        let gapMM: Int
    }

    struct Committed: Equatable {
        let queued: Int
        let declared: Int
    }

    let context: Context
    let store: SpreadsheetJobStore
    private let history: () -> [PrintBatch]
    private let now: () -> Date

    @Published private(set) var stage: Stage = .jobs
    @Published private(set) var jobs: [SpreadsheetJob] = []
    @Published private(set) var storeProblems: [String] = []
    /// A problem or note for the current step, in plain language.
    @Published var message: String?

    // The chosen file.
    @Published private(set) var fileName: String?
    @Published private(set) var sheetNames: [String] = []
    @Published private(set) var sheet: String?
    @Published private(set) var table: SpreadsheetTable?
    private var source: SpreadsheetSource?

    // New job.
    @Published var name = ""
    @Published var keyColumn: Int?
    /// nil uses the default copies.
    @Published var quantityColumn: Int?
    @Published var mapping = SpreadsheetMapping()
    @Published var defaultCopies: Int

    // The open job. `job` is as stored (the baseline a commit must still match); `workingJob` has any column repairs.
    @Published private(set) var job: SpreadsheetJob?
    @Published private(set) var workingJob: SpreadsheetJob?
    @Published private(set) var gaps: [SpreadsheetJob.ColumnGap] = []
    @Published var choices: [JobColumnRole: SpreadsheetJob.ColumnChoice] = [:]
    /// The repairs the person confirmed, re-applied if the stored job changes underneath the review.
    private var appliedChoices: [JobColumnRole: SpreadsheetJob.ColumnChoice] = [:]

    // Review.
    @Published private(set) var comparison: SpreadsheetJobComparison?
    @Published private(set) var decisions: [String: JobRowDecision] = [:]
    /// The person confirmed the sheet-wide warnings (wrong key column, different worksheet).
    @Published var confirmedWarnings = false
    @Published private(set) var worksheetNotice: String?
    @Published private(set) var isBusy = false

    init(context: Context, store: SpreadsheetJobStore = .applicationDefault, history: @escaping () -> [PrintBatch],
         now: @escaping () -> Date = Date.init) {
        self.context = context
        self.store = store
        self.history = history
        self.now = now
        defaultCopies = context.defaultCopies
        refresh()
    }

    // MARK: Jobs

    /// Reload the list, folding print-history confirmations into each job's open runs and saving what changed.
    func refresh() {
        let listing = store.list()
        var current: [SpreadsheetJob] = []
        let printed = history()
        for job in listing.jobs {
            let reconciled = job.reconciled(with: printed)
            if reconciled != job, let saved = try? store.update(job.id, { $0.reconciled(with: printed) }) {
                current.append(saved)
            } else {
                current.append(job)
            }
        }
        jobs = current
        storeProblems = listing.problems
        if let open = job, let latest = current.first(where: { $0.id == open.id }) {
            job = latest
        }
    }

    func showJobs() {
        stage = .jobs
        message = nil
        comparison = nil
        workingJob = nil
        gaps = []
        refresh()
    }

    func delete(_ job: SpreadsheetJob) {
        do { try store.delete(job.id); refresh() }
        catch { message = "Could not delete the job. \(error.localizedDescription)" }
    }

    // MARK: File

    /// Read a user-chosen CSV, TSV or XLSX. Nothing is stored.
    @discardableResult
    func loadFile(_ url: URL) async -> Bool {
        isBusy = true
        defer { isBusy = false }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try SpreadsheetSource(contentsOf: url) }.value
            source = loaded
            fileName = url.lastPathComponent
            sheetNames = loaded.sheetNames
            return true
        } catch {
            message = "Could not read “\(url.lastPathComponent)”. \(error)"
            return false
        }
    }

    private func readTable(sheet wanted: String?) async -> Bool {
        guard let source else { return false }
        isBusy = true
        defer { isBusy = false }
        do {
            let loaded = try await Task.detached(priority: .userInitiated) { try source.mappingTable(sheet: wanted) }.value
            table = loaded
            sheet = wanted
            return true
        } catch {
            table = nil
            message = "Could not read the worksheet. \(error)"
            return false
        }
    }

    // MARK: New job

    func startNewJob(file url: URL) async {
        message = nil
        job = nil
        guard await loadFile(url), await readTable(sheet: sheetNames.first) else { return }
        name = Self.suggestedName(from: url)
        defaultCopies = context.defaultCopies
        resetSetup()
        stage = .setup
    }

    func selectSheetForSetup(_ name: String?) async {
        message = nil
        guard await readTable(sheet: name) else { return }
        resetSetup()
    }

    private func resetSetup() {
        guard let table else { return }
        mapping = .suggested(template: context.template, table: table, values: context.values)
        keyColumn = Self.guessColumn(in: table, among: ["id", "sku", "key", "code", "assetid", "assettag", "itemid", "barcode", "partnumber", "number"]) ?? 0
        quantityColumn = Self.guessColumn(in: table, among: ["qty", "quantity", "count", "copies", "labels", "numberoflabels"])
    }

    func bind(_ field: String, to binding: SpreadsheetMapping.Binding?) {
        mapping.bindings[field] = binding
    }

    /// What the new job would be, or why it cannot be made yet.
    var setupResult: Result<SpreadsheetJob, Error> {
        Result {
            guard let table, let keyColumn else { throw LabelError.template("Choose the key column.") }
            return try SpreadsheetJob.make(name: name, templateID: context.templateID, template: context.template, table: table,
                                           mapping: mapping, keyColumn: keyColumn, quantityColumn: quantityColumn,
                                           defaultCopies: defaultCopies, values: context.values, sheet: sheet, now: now())
        }
    }

    /// Problems the key column has in the sample sheet, shown before the job is created.
    var setupDiagnostics: [JobDiagnostic] {
        guard let table, case .success(let draft) = setupResult else { return [] }
        return (try? SpreadsheetJobComparison.make(job: draft, template: context.template, table: table, values: context.values,
                                                   dateContext: context.dateContext))?.diagnostics ?? []
    }

    func createJob() {
        message = nil
        switch setupResult {
        case .failure(let error): message = String(describing: error)
        case .success(let created):
            do {
                try store.save(created)
                job = created
                refresh()
                prepareReview()
            } catch { message = String(describing: error) }
        }
    }

    // MARK: Existing job

    func openJob(_ job: SpreadsheetJob, file url: URL) async {
        message = nil
        worksheetNotice = nil
        guard await loadFile(url) else { return }
        let stored = (try? store.load(job.id)) ?? job
        let reconciled = stored.reconciled(with: history())
        self.job = (try? store.update(stored.id) { $0.reconciled(with: self.history()) }) ?? reconciled
        var wanted = sheetNames.first
        if let remembered = stored.sheet, !sheetNames.isEmpty {
            if sheetNames.contains(remembered) { wanted = remembered } else {
                worksheetNotice = "This job was made from the worksheet “\(remembered)”, which this file does not have. Showing “\(sheetNames[0])” instead. Pick the right worksheet, or confirm this one."
            }
        } else if stored.sheet != nil, sheetNames.isEmpty {
            worksheetNotice = "This job was made from a workbook sheet; this file is a plain CSV. Confirm it is the right data."
        }
        guard await readTable(sheet: wanted) else { return }
        prepareReview()
    }

    func selectSheetForReview(_ name: String?) async {
        message = nil
        worksheetNotice = nil
        guard await readTable(sheet: name) else { return }
        prepareReview()
    }

    /// Check the columns, offer repairs when a column was renamed, otherwise compare.
    func prepareReview() {
        guard let job, let table else { return }
        workingJob = job
        appliedChoices = [:]
        confirmedWarnings = false
        let found = job.columnGaps(template: context.template, table: table)
        gaps = found
        guard found.isEmpty else {
            choices = Dictionary(uniqueKeysWithValues: found.compactMap { gap in
                gap.suggested.map { (gap.role, SpreadsheetJob.ColumnChoice.column($0)) }
            })
            comparison = nil
            stage = .reconnect
            return
        }
        compare(keeping: [:])
    }

    var canApplyReconnect: Bool { gaps.allSatisfy { choices[$0.role] != nil } }

    func applyReconnect() {
        guard let job, let table else { return }
        do {
            workingJob = try job.reconnected(choices, template: context.template, table: table, values: context.values)
            appliedChoices = choices
            gaps = []
            compare(keeping: [:])
        } catch { message = String(describing: error) }
    }

    private func compare(keeping previous: [String: JobRowDecision]) {
        guard let working = workingJob, let table else { return }
        do {
            let made = try SpreadsheetJobComparison.make(job: working, template: context.template, table: table,
                                                         values: context.values, dateContext: context.dateContext)
            comparison = made
            var fresh = made.defaultDecisions()
            for (key, decision) in previous where fresh[key] != nil && made.row(key)?.isBlocked == false { fresh[key] = decision }
            decisions = fresh
            message = nil
            stage = .review
        } catch let error as SpreadsheetJobComparison.CompareError {
            message = String(describing: error)
            gaps = working.columnGaps(template: context.template, table: table)
            stage = gaps.isEmpty ? .jobs : .reconnect
        } catch { message = String(describing: error) }
    }

    // MARK: Review decisions

    func decision(for key: String) -> JobRowDecision { decisions[key] ?? .skip }

    func setDecision(_ decision: JobRowDecision, for key: String) {
        guard let row = comparison?.row(key), !row.isBlocked else { return }
        decisions[key] = decision
    }

    /// Copies the row would queue, or 0.
    func copies(for key: String) -> Int {
        if case .print(let copies) = decision(for: key) { return copies }
        return 0
    }

    var labelsToQueue: Int { decisions.values.reduce(0) { total, decision in
        if case .print(let copies) = decision { return total + copies }
        return total
    } }

    var declaredCount: Int { decisions.values.reduce(0) { total, decision in
        if case .alreadyPrinted(let copies) = decision { return total + copies }
        return total
    } }

    var estimate: QueuePlan.Estimate {
        QueuePlan.estimate([.init(lengthMM: context.template.lengthMM, copies: labelsToQueue)], gapMM: context.gapMM)
    }

    /// Warnings that must be confirmed before anything is added.
    var warningsToConfirm: [String] {
        var items: [String] = []
        if let notice = worksheetNotice { items.append(notice) }
        if let comparison, let overlap = comparison.keyOverlapWarning {
            items.append("Only \(overlap.found) of \(overlap.known) keys this job knows are in the sheet.")
        }
        return items
    }

    var canCommit: Bool {
        guard stage == .review, comparison != nil, !isBusy else { return false }
        return warningsToConfirm.isEmpty || confirmedWarnings
    }

    /// Mark every row as already printed (first import of a sheet whose labels exist).
    func declareAllAlreadyPrinted() {
        guard let comparison else { return }
        for row in comparison.rows where !row.isBlocked && row.fulfilled == 0 { decisions[row.key] = .alreadyPrinted(row.target) }
    }

    func resetDecisions() {
        decisions = comparison?.defaultDecisions() ?? [:]
    }

    /// Keep the history of a key that was only retyped: the old record moves to the new key.
    func treatAsRenamed(newKey: String) {
        guard let old = comparison?.row(newKey)?.possibleRenameOf else { return }
        change { try $0.renamingKey(from: old, to: newKey) }
    }

    // MARK: Commit

    /// Record the runs in the ledger, then hand the labels to the queue. The ledger goes first: if the app stops
    /// between the two, the next compare finds the open runs and asks, instead of printing twice.
    @discardableResult
    func commit(enqueue: ([LabelBatch.Label]) -> Void) throws -> Committed {
        guard let comparison, let baseline = job else { throw LabelError.template("Open a sheet first.") }
        guard warningsToConfirm.isEmpty || confirmedWarnings else {
            throw LabelError.template("Confirm that this is the right sheet and key column first.")
        }
        let plan = try comparison.plan(decisions: decisions, acknowledgedKeyMismatch: confirmedWarnings,
                                       fileName: fileName, sheet: sheet, now: now())
        try store.update(baseline.id) { stored in
            guard stored == baseline else {
                throw LabelError.template("This job changed since you opened the sheet, perhaps in another window. Close this window and open the job again so nothing is counted twice.")
            }
            return plan.job
        }
        job = plan.job
        refresh()
        if !plan.labels.isEmpty { enqueue(plan.labels) }
        return Committed(queued: plan.labels.reduce(0) { $0 + $1.copies }, declared: plan.declared)
    }

    // MARK: Ledger decisions

    func markPrinted(run id: UUID) { change { $0.markingFulfilled(run: id, now: self.now()) } }

    func markNotPrinted(run id: UUID) { change { $0.releasing(run: id, now: self.now()) } }

    func checkHistory() { change { $0.reconciled(with: self.history()) } }

    /// Store a ledger decision, then compare again. Rows the person already decided keep that decision; a row that
    /// was blocked and is not any more starts from its fresh proposal.
    private func change(_ edit: (SpreadsheetJob) throws -> SpreadsheetJob) {
        guard let current = job else { return }
        let kept = decisions.filter { comparison?.row($0.key)?.isBlocked == false }
        do {
            job = try store.update(current.id, edit)
            workingJob = nil
            refresh()
            if stage == .review, let table, let stored = job {
                workingJob = appliedChoices.isEmpty ? stored
                    : try stored.reconnected(appliedChoices, template: context.template, table: table, values: context.values)
                compare(keeping: kept)
            }
        } catch { message = String(describing: error) }
    }

    func showLedger(for job: SpreadsheetJob) {
        message = nil
        self.job = job
        stage = .ledger
        checkHistory()
    }

    // MARK: Helpers

    static func suggestedName(from url: URL) -> String {
        url.deletingPathExtension().lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func guessColumn(in table: SpreadsheetTable, among names: [String]) -> Int? {
        func loose(_ s: String) -> String { String(s.lowercased().filter { $0.isLetter || $0.isNumber }) }
        let named = table.columns.filter { !$0.header.isEmpty }
        for wanted in names {
            let matches = named.filter { loose($0.header) == wanted }
            if matches.count == 1 { return matches[0].id }
        }
        return nil
    }

    static func tapeDescription(_ tape: TapeKind?) -> String {
        switch tape {
        case .continuous: return "Continuous tape"
        case .dieCut: return "Die-cut labels"
        case nil: return "Whatever tape is loaded"
        }
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }
}
#endif
