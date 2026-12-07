#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

struct BatchImportView: View {
    let url: URL
    let templateID: String
    let template: Template
    let values: [String: String]
    let profile: ProtocolProfile
    let dateContext: LabelDateContext
    var defaultCopies = 1
    var gapMM = 0
    /// Offered when set: leave this one-off review and start a re-usable job from the same file.
    var reuseAsJob: ((URL) -> Void)?
    let enqueue: ([LabelBatch.Label]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source: SpreadsheetSource?
    @State private var sheet: String?
    @State private var review: BatchReviewModel?
    @State private var loadError: String?
    @State private var isRendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Review spreadsheet").font(.title2.bold())
                    Text(url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let reuseAsJob {
                    Button("Track as Reusable Job…") { dismiss(); reuseAsJob(url) }
                        .help("Remember a key column and what was printed, so a newer copy of this sheet only proposes what is new or missing.")
                        .disabled(isRendering)
                }
                if let source, !source.sheetNames.isEmpty {
                    Picker("Worksheet", selection: $sheet) {
                        ForEach(source.sheetNames, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .fixedSize()
                    .disabled(isRendering)
                }
            }
            .padding(16)
            Divider()
            if let review {
                BatchRowsView(initial: review, profile: profile, gapMM: gapMM, isRendering: $isRendering, enqueue: enqueue)
                    .id(sheet)
            } else {
                VStack {
                    Spacer()
                    if let loadError { ProblemBar(problems: [loadError]) }
                    else { ProgressView("Reading spreadsheet…") }
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                Divider()
                HStack { Spacer(); Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }.padding(12)
            }
        }
        .frame(width: 740, height: 470)
        .interactiveDismissDisabled(isRendering)
        .task {
            do {
                let loaded = try await Task.detached(priority: .userInitiated) { try SpreadsheetSource(contentsOf: url) }.value
                guard !Task.isCancelled else { return }
                source = loaded
                sheet = loaded.sheetNames.first
                if sheet == nil { await readTable(loaded, sheet: nil) }
            } catch {
                if !Task.isCancelled { loadError = String(describing: error) }
            }
        }
        .onChange(of: sheet) { _, _ in
            review = nil
            loadError = nil
        }
        .task(id: sheet) {
            if let sheet, let source { await readTable(source, sheet: sheet) }
        }
    }

    private func readTable(_ source: SpreadsheetSource, sheet: String?) async {
        do {
            let table = try await Task.detached(priority: .userInitiated) { try source.mappingTable(sheet: sheet) }.value
            guard !Task.isCancelled, self.sheet == sheet else { return }
            review = BatchReviewModel(template: template, table: table, values: values, templateID: templateID, dateContext: dateContext, defaultCopies: defaultCopies)
        } catch {
            if !Task.isCancelled, self.sheet == sheet { loadError = String(describing: error) }
        }
    }
}

struct BatchRowsView: View {
    @State private var model: BatchReviewModel
    let profile: ProtocolProfile
    let gapMM: Int
    @Binding var isRendering: Bool
    let enqueue: ([LabelBatch.Label]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var remember = true
    @State private var errorMessage: String?
    @State private var failedRow: Int?

    init(initial: BatchReviewModel, profile: ProtocolProfile, gapMM: Int, isRendering: Binding<Bool>, enqueue: @escaping ([LabelBatch.Label]) -> Void) {
        _model = State(initialValue: initial)
        self.gapMM = gapMM
        self.profile = profile
        _isRendering = isRendering
        self.enqueue = enqueue
    }

    var body: some View {
        let totals = Result { try model.estimate(gapMM: gapMM) }
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if !model.template.fields.isEmpty {
                            Text("Match columns").font(.headline)
                            ForEach(model.template.fields, id: \.self) { field in mappingPicker(field) }
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Copies per row")
                            Picker("Quantity column", selection: $model.quantityColumn) {
                                Text("Default (\(model.defaultCopies))").tag(Int?.none)
                                ForEach(model.table.columns, id: \.id) { column in
                                    Text(column.title).tag(Optional(column.id))
                                }
                            }.labelsHidden()
                        }
                        if !model.template.fields.isEmpty || model.quantityColumn != nil {
                            if model.batch.missingBindings.isEmpty {
                                if model.reusableMapping != nil {
                                    Toggle("Remember these matches", isOn: $remember)
                                        .toggleStyle(.checkbox)
                                        .help("Reuse these matches for this template when a spreadsheet has the same headers.")
                                } else {
                                    Text("Name columns uniquely to reuse these matches.")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Divider()
                        }
                        Text("Data rows").font(.headline)
                        HStack {
                            TextField("First", text: $model.firstRow).accessibilityLabel("First data row")
                            Text("to").foregroundStyle(.secondary)
                            TextField("Last", text: $model.lastRow).accessibilityLabel("Last data row")
                        }
                        .textFieldStyle(.roundedBorder)
                        .disabled(model.table.rowCount == 0)
                        Text("\(model.table.rowCount) data \(model.table.rowCount == 1 ? "row" : "rows") after the header")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                }
                .frame(width: 252)
                Divider()
                proofs
            }
            .disabled(isRendering)
            if let errorMessage {
                ProblemBar(problems: [errorMessage]).frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if isRendering { ProgressView().controlSize(.small) }
                switch totals {
                case .success(let estimate):
                    Text("\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels") · est. \(estimate.tapeMM) mm of tape")
                        .monospacedDigit()
                case .failure(let error):
                    Text((error as? BatchReviewModel.RowProblem)?.detail ?? error.localizedDescription)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).disabled(isRendering)
                Button(isRendering ? "Preparing labels…" : "Add to Queue") {
                    confirm()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(isRendering || ((try? totals.get().labels) ?? 0) == 0 || !model.batch.missingBindings.isEmpty)
            }
            .padding(12)
        }
        .onChange(of: model.mapping) { _, _ in clearError() }
        .onChange(of: model.range) { _, _ in clearError() }
    }

    private func mappingPicker(_ field: String) -> some View {
        let fieldDefault = model.values[field] ?? model.template.savedValues?[field]
        return VStack(alignment: .leading, spacing: 3) {
            Text(field).lineLimit(2).help(field)
            Picker(field, selection: Binding(get: { model.mapping.bindings[field] }, set: { model.bind(field, to: $0) })) {
                Text("Choose a column").tag(Optional<SpreadsheetMapping.Binding>.none)
                if let fieldDefault {
                    Text(fieldDefault.isEmpty ? "Label value (blank)" : "Label value · \(fieldDefault)")
                        .tag(Optional(SpreadsheetMapping.Binding.defaultValue))
                }
                ForEach(model.table.columns, id: \.id) { column in
                    Text(column.title).tag(Optional(SpreadsheetMapping.Binding.column(column.id)))
                }
            }
            .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder private var proofs: some View {
        if model.table.rowCount == 0 {
            placeholder("No data rows", detail: "This sheet contains only headers.")
        } else if model.range == nil {
            placeholder("Check the row range", detail: "Choose a first and last row between 1 and \(model.table.rowCount).")
        } else if !model.batch.missingBindings.isEmpty {
            placeholder("Match the remaining fields", detail: model.batch.missingBindings.joined(separator: ", "))
        } else if let range = model.range {
            VStack(alignment: .leading, spacing: 0) {
                Text("Row previews").font(.headline).padding(.horizontal, 16).padding(.top, 14)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(range, id: \.self) { row in
                                SpreadsheetRowProof(batch: model.batch, row: row, mapping: model.mapping, profile: profile,
                                                    summary: model.rowSummary(row), copies: try? model.copies(for: row), included: Binding(get: {
                                    !model.excluded.contains(row)
                                }, set: { included in
                                    if included { model.excluded.remove(row) } else { model.excluded.insert(row) }
                                    clearError()
                                }))
                                .id(row)
                            }
                        }
                        .padding(14)
                    }
                    .onChange(of: failedRow) { _, row in
                        if let row { proxy.scrollTo(row, anchor: .top) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func placeholder(_ title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Text(title).font(.headline)
            Text(detail).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clearError() {
        errorMessage = nil
        failedRow = nil
    }

    private func confirm() {
        guard !isRendering, model.selectedCount > 0, model.batch.missingBindings.isEmpty else { return }
        clearError()
        isRendering = true
        let approved = model
        Task {
            defer { isRendering = false }
            do {
                let labels = try await Task.detached(priority: .userInitiated) { try approved.labels() }.value
                approved.rememberMapping(remember)
                enqueue(labels)
                dismiss()
            } catch let error as BatchReviewModel.RowProblem {
                failedRow = error.row
                errorMessage = error.detail
            } catch {
                errorMessage = String(describing: error)
            }
        }
    }
}

private struct SpreadsheetRowProof: View {
    let batch: LabelBatch
    let row: Int
    let mapping: SpreadsheetMapping
    let profile: ProtocolProfile
    let summary: String
    let copies: Int?
    @Binding var included: Bool
    @State private var rendered: (mapping: SpreadsheetMapping, result: Result<LabelBatch.Label, Error>)?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("Row \(row)", isOn: $included).toggleStyle(.checkbox)
                    .accessibilityLabel("Include data row \(row)")
                Text(summary).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                if let copies {
                    Text("\(copies) \(copies == 1 ? "copy" : "copies")").font(.caption)
                } else {
                    Text("Invalid quantity").font(.caption).foregroundStyle(.orange)
                }
            }
            if let rendered, rendered.mapping == mapping {
                switch rendered.result {
                case .success(let label):
                    let proof = label.preview(for: profile)
                    GeometryReader { geometry in
                        DotsImage(bitmap: proof.page, printed: proof.printed,
                                  pointsPerDot: min(1, geometry.size.width / CGFloat(proof.page.width), 90 / CGFloat(proof.page.height)))
                            .accessibilityLabel("Print preview of data row \(row)")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(height: 94)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
                    .opacity(included ? 1 : 0.5)
                    if !proof.warnings.isEmpty { ProblemBar(problems: proof.warnings) }
                case .failure(let error):
                    ProblemBar(problems: [String(describing: error)])
                }
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 94)
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary) }
        .task(id: mapping) {
            let result = await Task.detached(priority: .userInitiated) { Result { try batch.render(row: row) } }.value
            guard !Task.isCancelled else { return }
            rendered = (mapping, result)
        }
    }
}
#endif
