#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

struct BatchImportView: View {
    let url: URL
    let template: Template
    let values: [String: String]
    let profile: ProtocolProfile
    let enqueue: ([LabelBatch.Label]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var source: SpreadsheetSource?
    @State private var loadError: String?
    @State private var sheet: String?
    @State private var isRendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review batch").font(.headline)
                Text(url.lastPathComponent).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if let source {
                if !source.sheetNames.isEmpty {
                    Picker("Worksheet", selection: $sheet) {
                        ForEach(source.sheetNames, id: \.self) { name in
                            Text(name).tag(Optional(name))
                        }
                    }
                    .disabled(isRendering)
                }
                BatchRowsView(source: source, sheet: sheet, template: template, values: values,
                              profile: profile, isRendering: $isRendering, enqueue: enqueue)
                    .id(sheet)
            } else {
                if let loadError {
                    ProblemBar(problems: [loadError])
                } else {
                    ProgressView("Reading spreadsheet…")
                }
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .interactiveDismissDisabled(isRendering)
        .task {
            do {
                let file = url
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try SpreadsheetSource(contentsOf: file)
                }.value
                guard !Task.isCancelled else { return }
                sheet = loaded.sheetNames.first
                source = loaded
            } catch {
                loadError = String(describing: error)
            }
        }
    }
}

private struct BatchRowsView: View {
    let source: SpreadsheetSource
    let sheet: String?
    let template: Template
    let values: [String: String]
    let profile: ProtocolProfile
    @Binding var isRendering: Bool
    let enqueue: ([LabelBatch.Label]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var batch: LabelBatch?
    @State private var firstRow = "1"
    @State private var lastRow = ""
    @State private var preview: (row: Int, result: Result<LabelBatch.Label, Error>)?
    @State private var problem: String?

    private var selection: ClosedRange<Int>? { batch?.rows(first: firstRow, last: lastRow) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let batch {
                if batch.rowCount > 0 {
                    Text(batch.rowCount == 1 ? "1 data row" : "\(batch.rowCount) data rows")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        LabeledContent("First row") {
                            TextField("First row", text: $firstRow).labelsHidden()
                        }
                        LabeledContent("Last row") {
                            TextField("Last row", text: $lastRow).labelsHidden()
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .disabled(isRendering)

                    if let range = selection {
                        if let preview, preview.row == range.lowerBound {
                            switch preview.result {
                            case .success(let label):
                                labelPreview(label, row: preview.row)
                            case .failure(let error):
                                ProblemBar(problems: [String(describing: error)])
                            }
                        } else {
                            ProgressView("Rendering preview…")
                        }
                    } else {
                        ProblemBar(problems: ["Enter a row range from 1 to \(batch.rowCount)."])
                    }
                } else {
                    Text("This table has a header and no data rows.")
                }
            } else if problem == nil {
                ProgressView("Reading rows…")
            }
            if let problem { ProblemBar(problems: [problem]) }

            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isRendering)
                if let batch, let range = selection,
                   let preview, preview.row == range.lowerBound, case .success = preview.result {
                    Button(isRendering ? "Rendering labels…" : addTitle(count: range.count)) {
                        confirm(batch, range: range)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isRendering)
                }
            }
        }
        .task {
            do {
                let source = source, sheet = sheet, template = template, values = values
                let loaded = try await Task.detached(priority: .userInitiated) {
                    let table = try source.table(sheet: sheet)
                    return LabelBatch(template: template, table: table, values: values)
                }.value
                guard !Task.isCancelled else { return }
                lastRow = String(loaded.rowCount)
                batch = loaded
            } catch {
                problem = String(describing: error)
            }
        }
        .task(id: selection?.lowerBound) {
            guard let batch, let row = selection?.lowerBound else { return }
            let result = await Task.detached(priority: .userInitiated) {
                Result { try batch.render(row: row) }
            }.value
            guard !Task.isCancelled else { return }
            preview = (row, result)
        }
        .onChange(of: selection) { problem = nil }
    }

    private func addTitle(count: Int) -> String {
        count == 1 ? "Add 1 label to queue" : "Add \(count) labels to queue"
    }

    private func labelPreview(_ label: LabelBatch.Label, row: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Preview of data row \(row)").font(.subheadline)
            ScrollView(.horizontal) {
                ZStack(alignment: .topLeading) {
                    DotsImage(bitmap: label.bitmap, pointsPerDot: 1)
                    UnprintableBands(widthDots: label.bitmap.width, profile: profile, zoom: 1)
                }
                .frame(width: CGFloat(label.bitmap.width), height: CGFloat(label.bitmap.height))
                .border(Color.secondary.opacity(0.4))
                .padding(8)
            }
            .background(Color(nsColor: .underPageBackgroundColor))
            let layout = LabelLayout(labelLengthMM: template.lengthMM, profile: profile)
            let warnings = label.warnings + layout.warnings(for: label.bitmap)
            if !warnings.isEmpty { ProblemBar(problems: warnings) }
        }
    }

    private func confirm(_ batch: LabelBatch, range: ClosedRange<Int>) {
        guard !isRendering else { return }
        isRendering = true
        problem = nil
        Task {
            defer { isRendering = false }
            do {
                let labels = try await Task.detached(priority: .userInitiated) {
                    try batch.render(rows: range)
                }.value
                enqueue(labels)
                dismiss()
            } catch {
                problem = String(describing: error)
            }
        }
    }
}
#endif
