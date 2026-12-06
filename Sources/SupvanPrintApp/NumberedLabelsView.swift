#if os(macOS)
import SwiftUI
import SupvanCore
import SupvanLabels

struct NumberedLabelsView: View {
    let template: Template
    let values: [String: String]
    let profile: ProtocolProfile
    let gapMM: Int
    let enqueue: ([LabelBatch.Label]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var field = ""
    @State private var first = ""
    @State private var quantity = "6"
    @State private var index = 0
    @State private var dateContext = LabelDateContext()
    @State private var rendering = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Numbered series").font(.title2.bold())
            if template.fields.isEmpty {
                Text("Open the Numbered storage starter, or add {{number}} to a text, QR or barcode layer in this design.")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                    GridRow {
                        Text("Field to number")
                        Picker("Field to number", selection: $field) {
                            ForEach(template.fields, id: \.self) { Text($0).tag($0) }
                        }.labelsHidden()
                    }
                    GridRow {
                        Text("First value")
                        TextField("First value", text: $first, prompt: Text("BIN-001"))
                    }
                    GridRow {
                        Text("Label count")
                        TextField("Label count", text: $quantity)
                    }
                }
                seriesReview
                if let failure { ProblemBar(problems: [failure]) }
            }
        }
        .padding(22)
        .frame(width: 480)
        .disabled(rendering)
        .interactiveDismissDisabled(rendering)
        .onAppear {
            field = ["number", "asset", "id"].first(where: template.fields.contains) ?? template.fields.first ?? ""
        }
        .onChange(of: field) { _, selected in
            let value = values[selected] ?? ""
            first = value.last.map { $0.isASCII && $0.isNumber } == true ? value : "001"
        }
        .onChange(of: [field, first, quantity]) { _, _ in index = 0; failure = nil }
    }

    @ViewBuilder private var seriesReview: some View {
        let series = Result {
            try NumberedLabelSeries(template: template, field: field, first: first,
                                    count: Int(quantity) ?? 0, values: values, dateContext: dateContext)
        }
        switch series {
        case .failure(let error):
            ProblemBar(problems: [String(describing: error)])
            footer(nil)
        case .success(let run):
            let i = min(index, run.identifiers.count - 1)
            let estimate = QueuePlan.estimate([.init(lengthMM: template.lengthMM, copies: run.identifiers.count)], gapMM: gapMM)
            Text("\(run.identifiers[0]) through \(run.identifiers[run.identifiers.count - 1])")
                .font(.headline).textSelection(.enabled)
            let label = Result { try run.render(at: i) }
            switch label {
            case .success(let label):
                let proof = label.preview(for: profile)
                DotsImage(bitmap: proof.page, printed: proof.printed,
                          pointsPerDot: min(1, 420 / CGFloat(proof.page.width)))
                    .frame(maxWidth: .infinity, minHeight: 100)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Preview of \(label.name)")
                if !proof.warnings.isEmpty { ProblemBar(problems: proof.warnings) }
            case .failure(let error):
                ProblemBar(problems: [String(describing: error)])
            }
            HStack {
                Stepper("Preview \(i + 1) of \(estimate.labels)", value: $index, in: 0...(estimate.labels - 1))
                Button("First") { index = 0 }.disabled(i == 0)
                Button("Last") { index = estimate.labels - 1 }.disabled(i == estimate.labels - 1)
            }
            Text("\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels") · estimated tape \(estimate.tapeMM) mm")
                .foregroundStyle(.secondary)
            footer((try? label.get()) == nil ? nil : run)
        }
    }

    private func footer(_ run: NumberedLabelSeries?) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(rendering ? "Preparing…" : "Add to Queue") {
                guard let run, !rendering else { return }
                rendering = true
                Task {
                    defer { rendering = false }
                    do {
                        let labels = try await Task.detached(priority: .userInitiated) { try run.renderAll() }.value
                        enqueue(labels)
                        dismiss()
                    } catch { failure = String(describing: error) }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(run == nil || rendering)
        }
    }
}
#endif
