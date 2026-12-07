#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Re-usable spreadsheet jobs: pick a saved job or start one from a sheet, compare a newer copy of the sheet
/// with what was already printed, review each row's exact proof, quantity and tape, then add to the queue.
struct SpreadsheetJobView: View {
    @StateObject private var model: SpreadsheetJobModel
    let profile: ProtocolProfile
    let chooseFile: () -> URL?
    let enqueue: ([LabelBatch.Label]) -> Void
    /// A sheet the person already chose (from the plain spreadsheet import): start a new job from it.
    var initialFile: URL?
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: SpreadsheetJob?

    init(context: SpreadsheetJobModel.Context, profile: ProtocolProfile, store: SpreadsheetJobStore = .applicationDefault,
         history: @escaping () -> [PrintBatch], initialFile: URL? = nil, chooseFile: @escaping () -> URL?,
         enqueue: @escaping ([LabelBatch.Label]) -> Void) {
        _model = StateObject(wrappedValue: SpreadsheetJobModel(context: context, store: store, history: history))
        self.profile = profile
        self.initialFile = initialFile
        self.chooseFile = chooseFile
        self.enqueue = enqueue
    }

    /// For snapshots and previews: start from an already prepared model.
    init(model: SpreadsheetJobModel, profile: ProtocolProfile) {
        _model = StateObject(wrappedValue: model)
        self.profile = profile
        chooseFile = { nil }
        enqueue = { _ in }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                switch model.stage {
                case .jobs: JobListView(model: model, chooseFile: chooseFile, deleting: $deleting)
                case .setup: JobSetupView(model: model)
                case .reconnect: JobReconnectView(model: model)
                case .review: JobReviewView(model: model, profile: profile)
                case .ledger: JobLedgerView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 860, height: 560)
        .interactiveDismissDisabled(model.isBusy)
        .task {
            if let initialFile, model.stage == .jobs, model.job == nil { await model.startNewJob(file: initialFile) }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Job and Its Record", role: .destructive) {
                if let deleting { model.delete(deleting) }
                deleting = nil
            }
        } message: {
            Text("This removes the saved columns and the record of what was printed. Labels already printed or queued are not affected, and a later sheet would be treated as all new.")
        }
    }

    private var title: String {
        switch model.stage {
        case .jobs: return "Spreadsheet jobs"
        case .setup: return "New job"
        case .reconnect: return model.job?.name ?? "Reconnect columns"
        case .review: return model.job?.name ?? "Review"
        case .ledger: return model.job.map { "\($0.name) · record" } ?? "Record"
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold()).lineLimit(1)
                Text(subtitle).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if model.isBusy { ProgressView().controlSize(.small) }
        }
        .padding(16)
    }

    private var subtitle: String {
        switch model.stage {
        case .jobs: return "A job remembers its key column, matches and what has been printed for each key."
        case .setup: return model.fileName ?? ""
        case .reconnect, .review: return [model.fileName, model.sheet].compactMap { $0 }.joined(separator: " · ")
        case .ledger: return "Every run, with its date and the exact text it used."
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            switch model.stage {
            case .jobs:
                Button("New Job from a Sheet…") { start() }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            case .setup:
                Button("Back") { model.showJobs() }
                Spacer()
                Button("Create Job and Compare") { model.createJob() }
                    .keyboardShortcut(.defaultAction)
                    .disabled((try? model.setupResult.get()) == nil || model.isBusy)
            case .reconnect:
                Button("Back") { model.showJobs() }
                Button("Choose Another File…") { reopen() }
                Spacer()
                Button("Use These Columns") { model.applyReconnect() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canApplyReconnect)
            case .review:
                Button("Back") { model.showJobs() }.disabled(model.isBusy)
                Button("Choose Another File…") { reopen() }.disabled(model.isBusy)
                if model.job?.rows.isEmpty == true && (model.comparison?.rows.contains { $0.fulfilled == 0 } ?? false) {
                    Button("Mark All as Already Printed") { model.declareAllAlreadyPrinted() }
                        .help("Use when the labels in this sheet were printed before the job existed. Nothing is queued.")
                }
                Spacer()
                reviewSummary
                Button(commitTitle) { commit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canCommit)
            case .ledger:
                Button("Back") { model.showJobs() }
                Button("Check Print History") { model.checkHistory() }
                    .help("Count labels that print history confirms were printed.")
                Spacer()
                Button("Import a Sheet…") {
                    guard let job = model.job else { return }
                    open(job)
                }
            }
        }
        .padding(12)
    }

    private var commitTitle: String {
        let count = model.labelsToQueue
        if count > 0 { return "Add \(count) \(count == 1 ? "Label" : "Labels") to Queue" }
        return model.declaredCount > 0 ? "Record as Printed" : "Save Job Updates"
    }

    @ViewBuilder private var reviewSummary: some View {
        let estimate = model.estimate
        VStack(alignment: .trailing, spacing: 1) {
            Text("\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels") · est. \(estimate.tapeMM) mm of tape").monospacedDigit()
            Text(SpreadsheetJobModel.tapeDescription(model.context.template.tapeHint)
                 + (model.declaredCount > 0 ? " · \(model.declaredCount) recorded as already printed" : ""))
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private func start() {
        guard let url = chooseFile() else { return }
        Task { await model.startNewJob(file: url) }
    }

    private func open(_ job: SpreadsheetJob) {
        guard let url = chooseFile() else { return }
        Task { await model.openJob(job, file: url) }
    }

    private func reopen() {
        guard let job = model.job, let url = chooseFile() else { return }
        Task { await model.openJob(job, file: url) }
    }

    private func commit() {
        do {
            try model.commit(enqueue: enqueue)
            dismiss()
        } catch { model.message = String(describing: error) }
    }
}

// MARK: Job list

private struct JobListView: View {
    @ObservedObject var model: SpreadsheetJobModel
    let chooseFile: () -> URL?
    @Binding var deleting: SpreadsheetJob?

    var body: some View {
        VStack(spacing: 0) {
            if !model.storeProblems.isEmpty { ProblemBar(problems: model.storeProblems) }
            if let message = model.message { ProblemBar(problems: [message]) }
            if model.jobs.isEmpty {
                ContentUnavailableView {
                    Label("No jobs yet", systemImage: "tablecells.badge.ellipsis")
                } description: {
                    Text("Choose a CSV or Excel sheet, name its key column and match the columns once. Next time, choose the newer sheet and see only what is new, changed or missing.")
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(model.jobs) { job in row(job) }
                    }
                    .padding(16)
                }
            }
        }
    }

    private func row(_ job: SpreadsheetJob) -> some View {
        let waiting = Set(job.openRuns.map(\.key)).count
        return HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).font(.headline)
                Text("\(job.templateName) · key “\(job.keyHeader)” · \(job.rows.values.filter { !$0.runs.isEmpty }.count) rows tracked")
                    .foregroundStyle(.secondary)
                Text(job.lastImport.map { "Last sheet \(job.lastFileName.map { "“\($0)” " } ?? "")\(SpreadsheetJobModel.timestamp($0))" } ?? "Not imported yet")
                    .font(.caption).foregroundStyle(.secondary)
                if waiting > 0 {
                    Label("\(waiting) \(waiting == 1 ? "row is" : "rows are") waiting for you to say whether queued labels were printed",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer()
            Button("Record") { model.showLedger(for: job) }
            Button("Import a Sheet…") {
                guard let url = chooseFile() else { return }
                Task { await model.openJob(job, file: url) }
            }
            .buttonStyle(.borderedProminent)
            Menu {
                Button("Delete…", role: .destructive) { deleting = job }
            } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("More for \(job.name)")
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
    }
}

// MARK: Setup

private struct JobSetupView: View {
    @ObservedObject var model: SpreadsheetJobModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Job name")
                    TextField("Workshop tools", text: $model.name).textFieldStyle(.roundedBorder).accessibilityLabel("Job name")
                }
                if !model.sheetNames.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Worksheet")
                        Picker("Worksheet", selection: Binding(get: { model.sheet }, set: { name in Task { await model.selectSheetForSetup(name) } })) {
                            ForEach(model.sheetNames, id: \.self) { Text($0).tag(Optional($0)) }
                        }.labelsHidden().fixedSize()
                    }
                }
                if let table = model.table {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Key column").font(.headline)
                        Picker("Key column", selection: $model.keyColumn) {
                            Text("Choose a column").tag(Int?.none)
                            ForEach(table.columns, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                        }.labelsHidden().fixedSize()
                        Text("Each row needs a value here that never repeats and does not change, such as an SKU or asset tag. The job finds each label again by it, wherever the row moves.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Divider()
                    Text("Match columns").font(.headline)
                    ForEach(model.context.template.fields, id: \.self) { field in mappingPicker(field, table: table) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Copies per row")
                        Picker("Quantity column", selection: $model.quantityColumn) {
                            Text("Same number for every row").tag(Int?.none)
                            ForEach(table.columns, id: \.id) { Text($0.title).tag(Optional($0.id)) }
                        }.labelsHidden().fixedSize()
                        if model.quantityColumn == nil {
                            Stepper("\(model.defaultCopies) \(model.defaultCopies == 1 ? "copy" : "copies") per row",
                                    value: $model.defaultCopies, in: 1...SpreadsheetJob.maximumCopies)
                        }
                    }
                    if !model.setupDiagnostics.isEmpty { DiagnosticsView(diagnostics: model.setupDiagnostics) }
                }
                if case .failure(let error) = model.setupResult, model.table != nil {
                    Text(String(describing: error)).font(.callout).foregroundStyle(.secondary)
                }
                if let message = model.message { ProblemBar(problems: [message]) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    private func mappingPicker(_ field: String, table: SpreadsheetTable) -> some View {
        let fallback = model.context.values[field] ?? model.context.template.savedValues?[field]
        return VStack(alignment: .leading, spacing: 3) {
            Text(field).lineLimit(2)
            Picker(field, selection: Binding(get: { model.mapping.bindings[field] }, set: { model.bind(field, to: $0) })) {
                Text("Choose a column").tag(Optional<SpreadsheetMapping.Binding>.none)
                if let fallback {
                    Text(fallback.isEmpty ? "Label value (blank)" : "Label value · \(fallback)")
                        .tag(Optional(SpreadsheetMapping.Binding.defaultValue))
                }
                ForEach(table.columns, id: \.id) { Text($0.title).tag(Optional(SpreadsheetMapping.Binding.column($0.id))) }
            }.labelsHidden().fixedSize()
        }
    }
}

// MARK: Renamed columns

private struct JobReconnectView: View {
    @ObservedObject var model: SpreadsheetJobModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("Some columns this job relies on are not in this sheet", systemImage: "arrow.triangle.2.circlepath")
                    .font(.headline)
                Text("Columns are found by name, so a renamed or missing column needs your say-so. Nothing is printed and nothing is changed until you confirm, and the key column decides which labels count as already printed.")
                    .foregroundStyle(.secondary)
                if let message = model.message { ProblemBar(problems: [message]) }
                ForEach(model.gaps) { gap in GapPicker(model: model, gap: gap) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }
}

private struct GapPicker: View {
    @ObservedObject var model: SpreadsheetJobModel
    let gap: SpreadsheetJob.ColumnGap
    typealias Choice = SpreadsheetJob.ColumnChoice

    private var allowsDefault: Bool {
        if gap.role == .quantity { return true }
        if case .field = gap.role { return true }
        return false
    }

    private var defaultLabel: String {
        gap.role == .quantity ? "No quantity column: use the default copies" : "Use the label's own value"
    }

    private func title(_ column: SpreadsheetTable.Column) -> String {
        gap.suggested == column.id ? "\(column.title) · suggested" : column.title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(gap.message).fixedSize(horizontal: false, vertical: true)
            Picker(gap.roleTitle, selection: Binding<Choice?>(get: { model.choices[gap.role] }, set: { model.choices[gap.role] = $0 })) {
                Text("Choose a column").tag(Choice?.none)
                ForEach(gap.candidates, id: \.id) { column in
                    Text(title(column)).tag(Choice?.some(.column(column.id)))
                }
                if allowsDefault { Text(defaultLabel).tag(Choice?.some(.defaultValue)) }
            }
            .labelsHidden().fixedSize()
            .accessibilityLabel(gap.roleTitle)
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
    }
}

// MARK: Review

private struct JobReviewView: View {
    @ObservedObject var model: SpreadsheetJobModel
    let profile: ProtocolProfile
    @State private var filter = Filter.toPrint

    enum Filter: String, CaseIterable, Identifiable {
        case toPrint = "To print", added = "Added", changed = "Changed", quantity = "Quantity", unchanged = "Unchanged"
        case removed = "Removed", held = "Left out"
        var id: Self { self }
    }

    var body: some View {
        if let comparison = model.comparison {
            HStack(spacing: 0) {
                sidebar(comparison)
                Divider()
                content(comparison)
            }
        } else {
            ProgressView("Comparing…")
        }
    }

    private func count(_ filter: Filter, _ comparison: SpreadsheetJobComparison) -> Int {
        switch filter {
        case .toPrint: return visible(comparison, for: .toPrint).count
        case .added: return comparison.added.count
        case .changed: return comparison.changed.count
        case .quantity: return comparison.quantityDifferences.count
        case .unchanged: return comparison.unchanged.count
        case .removed: return comparison.removed.count
        case .held: return comparison.held.count
        }
    }

    private func sidebar(_ comparison: SpreadsheetJobComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Compared with the record").font(.headline)
            if !model.sheetNames.isEmpty {
                Picker("Worksheet", selection: Binding(get: { model.sheet }, set: { name in Task { await model.selectSheetForReview(name) } })) {
                    ForEach(model.sheetNames, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .labelsHidden()
            }
            VStack(spacing: 2) {
                ForEach(Filter.allCases) { item in
                    Button { filter = item } label: {
                        HStack {
                            Text(item.rawValue)
                            Spacer()
                            Text("\(count(item, comparison))").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .padding(.vertical, 4).padding(.horizontal, 8)
                        .background(filter == item ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(item.rawValue), \(count(item, comparison))")
                    .accessibilityAddTraits(filter == item ? .isSelected : [])
                }
            }
            Divider()
            Text("Key “\(comparison.job.keyHeader)”. Nothing is printed until you add rows to the queue and press Print there.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(14)
        .frame(width: 220)
    }

    @ViewBuilder private func content(_ comparison: SpreadsheetJobComparison) -> some View {
        VStack(spacing: 0) {
            banners(comparison)
            switch filter {
            case .removed: removedList(comparison)
            case .held: heldList(comparison)
            default:
                let rows = visible(comparison)
                if rows.isEmpty {
                    VStack(spacing: 6) {
                        Text("Nothing here").font(.headline)
                        Text(emptyDetail).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    .padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 10) {
                            ForEach(rows) { row in JobRowCard(model: model, comparison: comparison, row: row, profile: profile) }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(14)
                    }
                }
            }
        }
    }

    private var emptyDetail: String {
        switch filter {
        case .toPrint: return "No row is proposed. Look under Changed or Quantity to print something anyway."
        case .unchanged: return "No row matches what was already printed."
        default: return "No rows in this group."
        }
    }

    private func visible(_ comparison: SpreadsheetJobComparison) -> [SpreadsheetJobComparison.Row] {
        visible(comparison, for: filter)
    }

    /// "To print" lists every row the person is printing or recording, and every row waiting on a decision.
    private func visible(_ comparison: SpreadsheetJobComparison, for filter: Filter) -> [SpreadsheetJobComparison.Row] {
        switch filter {
        case .toPrint: return comparison.rows.filter { model.decision(for: $0.key) != .skip || $0.isBlocked }
        case .added: return comparison.added
        case .changed: return comparison.changed
        case .quantity: return comparison.quantityDifferences
        case .unchanged: return comparison.unchanged
        case .removed, .held: return []
        }
    }

    @ViewBuilder private func banners(_ comparison: SpreadsheetJobComparison) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let message = model.message { ProblemBar(problems: [message]) }
            if !comparison.diagnostics.isEmpty { DiagnosticsView(diagnostics: comparison.diagnostics) }
            if !model.warningsToConfirm.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(model.warningsToConfirm, id: \.self) { Text($0).font(.callout) }
                    Toggle("I have checked this is the right sheet and key column", isOn: $model.confirmedWarnings)
                        .toggleStyle(.checkbox)
                }
                .padding(10)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6))
                .padding(.horizontal, 14).padding(.top, 8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func removedList(_ comparison: SpreadsheetJobComparison) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if comparison.removed.isEmpty { Text("Every key the job knows is still in the sheet.").foregroundStyle(.secondary) }
                ForEach(comparison.removed) { removed in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(removed.key).font(.headline.monospaced())
                            Spacer()
                            Text("\(removed.fulfilled) made").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(removed.fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        ForEach(removed.notes, id: \.self) { Text($0).font(.caption) }
                    }
                    .padding(10)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
        }
    }

    private func heldList(_ comparison: SpreadsheetJobComparison) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                if comparison.held.isEmpty { Text("Every row in the sheet could be read.").foregroundStyle(.secondary) }
                ForEach(comparison.held) { held in
                    HStack(alignment: .top) {
                        Text("Row \(held.sheetRow)").font(.headline).frame(width: 64, alignment: .leading)
                        Text(held.reason).foregroundStyle(.secondary)
                        Spacer()
                    }
                    .padding(10)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                }
            }
            .padding(14)
        }
    }
}

private struct DiagnosticsView: View {
    let diagnostics: [JobDiagnostic]
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(diagnostics) { item in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: item.severity == .blocking ? "exclamationmark.octagon" : "exclamationmark.triangle")
                        .foregroundStyle(item.severity == .blocking ? Color.red : Color.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.callout.bold())
                        Text(item.detail).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 14).padding(.top, 8)
    }
}

private struct JobRowCard: View {
    @ObservedObject var model: SpreadsheetJobModel
    let comparison: SpreadsheetJobComparison
    let row: SpreadsheetJobComparison.Row
    let profile: ProtocolProfile
    @State private var rendered: Result<LabelBatch.Label, Error>?

    private var decision: JobRowDecision { model.decision(for: row.key) }

    private var badge: (String, String, Color) {
        if row.isBlocked { return ("Queued earlier", "clock", .orange) }
        switch row.kind {
        case .added: return ("New", "plus.circle", .blue)
        case .changed: return ("Text changed", "pencil.circle", .orange)
        case .quantity: return ("Quantity changed", "number.circle", .purple)
        case .incomplete: return ("Not all made", "exclamationmark.circle", .orange)
        case .unchanged: return ("Unchanged", "checkmark.circle", .secondary)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(badge.0, systemImage: badge.1).foregroundStyle(badge.2).font(.callout.bold())
                Text(row.key).font(.headline.monospaced()).lineLimit(1)
                Text("row \(row.sheetRow)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(quantityLine).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    proof
                    Text("\(model.context.template.lengthMM) mm · \(SpreadsheetJobModel.tapeDescription(model.context.template.tapeHint))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 250, alignment: .leading)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(row.fieldChanges, id: \.field) { Text($0.summary).font(.callout).textSelection(.enabled) }
                    ForEach(row.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    if row.possibleRenameOf != nil {
                        Button("Same label, new key") { model.treatAsRenamed(newKey: row.key) }
                            .help("Move the old key's record to this key so its printed labels still count.")
                    }
                    if row.isBlocked { openRunControls }
                    else { choice }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
        .task(id: row.fields.description + "\(row.sheetRow)") {
            let comparison = comparison, row = row
            let result = await Task.detached(priority: .userInitiated) { Result { try comparison.proof(for: row) } }.value
            guard !Task.isCancelled else { return }
            rendered = result
        }
    }

    private var quantityLine: String {
        var parts = ["sheet \(row.target)"]
        if let change = row.quantityChange { parts[0] = "sheet \(change.old) → \(change.new)" }
        parts.append("made \(row.fulfilled)")
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var proof: some View {
        switch rendered {
        case .success(let label):
            let preview = label.preview(for: profile)
            GeometryReader { geometry in
                DotsImage(bitmap: preview.page, printed: preview.printed,
                          pointsPerDot: min(1, geometry.size.width / CGFloat(preview.page.width), 70 / CGFloat(preview.page.height)))
                    .accessibilityLabel("Print preview of \(row.key)")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: 74)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
            .opacity(decision == .skip ? 0.55 : 1)
            if !preview.warnings.isEmpty { ProblemBar(problems: preview.warnings) }
        case .failure(let error):
            ProblemBar(problems: [String(describing: error)])
        case nil:
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 74)
        }
    }

    private var openRunControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(row.openRuns) { run in
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(run.unaccounted) of \(run.copies) not confirmed. Check the strip, then say:").font(.callout)
                    HStack {
                        Button("They were printed") { model.markPrinted(run: run.id) }
                            .help("You checked the strip: these labels exist. They will count as made.")
                        Button("They were not") { model.markNotPrinted(run: run.id) }
                            .help("You checked the strip: these labels do not exist. Confirmed ones still count.")
                    }
                }
            }
        }
    }

    private var choice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Action for \(row.key)", selection: Binding(get: { kindOf(decision) }, set: { set($0) })) {
                Text("Print").tag(Choice.print)
                Text("Already printed").tag(Choice.printed)
                Text("Skip").tag(Choice.skip)
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
            if case .print(let copies) = decision {
                HStack {
                    Stepper("\(copies) \(copies == 1 ? "copy" : "copies")", value: Binding(get: { copies }, set: {
                        model.setDecision(.print($0), for: row.key)
                    }), in: 1...SpreadsheetJob.maximumCopies)
                    .monospacedDigit()
                    if copies > max(1, row.proposed) {
                        Text("More than the sheet needs").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    private enum Choice { case print, printed, skip }

    private func kindOf(_ decision: JobRowDecision) -> Choice {
        switch decision {
        case .print: return .print
        case .alreadyPrinted: return .printed
        case .skip: return .skip
        }
    }

    private func set(_ choice: Choice) {
        let suggested = max(1, row.proposed == 0 ? row.target : row.proposed)
        switch choice {
        case .print: model.setDecision(.print(suggested), for: row.key)
        case .printed: model.setDecision(.alreadyPrinted(row.target), for: row.key)
        case .skip: model.setDecision(.skip, for: row.key)
        }
    }
}

// MARK: Record

private struct JobLedgerView: View {
    @ObservedObject var model: SpreadsheetJobModel

    var body: some View {
        if let job = model.job {
            let rows = job.rowsInKeyOrder.filter { !$0.runs.isEmpty }
            if rows.isEmpty {
                ContentUnavailableView("Nothing recorded yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Import a sheet and add rows to the queue. Every run is recorded here with its date and exact text."))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let message = model.message { ProblemBar(problems: [message]) }
                        ForEach(rows, id: \.key) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(row.key).font(.headline.monospaced())
                                    if let removed = row.removedDate {
                                        Text("not in the sheet since \(SpreadsheetJobModel.timestamp(removed))").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("\(row.totalFulfilled) made").font(.caption).foregroundStyle(.secondary)
                                }
                                ForEach(row.runs) { run in runLine(run) }
                            }
                            .padding(10)
                            .background(.background, in: RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
                        }
                    }
                    .padding(14)
                }
            }
        }
    }

    private func runLine(_ run: JobRun) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(SpreadsheetJobModel.timestamp(run.date)).monospacedDigit().font(.callout)
                Text(run.origin == .queued ? "Queued \(run.copies)" : "Recorded \(run.copies) as already printed").font(.callout)
                Spacer()
                status(run)
            }
            Text(run.fields.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            if let digest = run.proofDigest {
                Text("Proof \(digest.prefix(12))").font(.caption2.monospaced()).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder private func status(_ run: JobRun) -> some View {
        if run.isOpen {
            HStack {
                Text("\(run.confirmed) confirmed · \(run.unaccounted) not confirmed").font(.caption).foregroundStyle(.orange)
                Button("They were printed") { model.markPrinted(run: run.id) }
                Button("They were not") { model.markNotPrinted(run: run.id) }
            }
        } else {
            Text(detail(run)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func detail(_ run: JobRun) -> String {
        var parts: [String] = []
        if run.confirmed > 0 { parts.append("\(run.confirmed) confirmed by the printer") }
        if run.markedFulfilled > 0 && run.origin == .queued { parts.append("\(run.markedFulfilled) marked printed") }
        if run.releasedDate != nil { parts.append("the rest not printed") }
        return parts.isEmpty ? "complete" : parts.joined(separator: ", ")
    }
}
#endif
