#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

/// Dedicated TSV Table capture view. Parses tab-separated cells copied from
/// Numbers, Excel, Sheets or Notes and shares the existing `BatchRowsView`
/// row review and column mapping without changing its saved mapping storage.
struct TableCaptureView: View {
    @ObservedObject var model: CaptureImportModel
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var isRendering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        model.pasteTSVFromPasteboard()
                    } label: {
                        Label("Paste Table from Clipboard", systemImage: "doc.on.clipboard")
                    }
                    .disabled(isRendering)

                    Button("Clear") {
                        model.parseTSV("")
                    }
                    .disabled(isRendering || model.rawTSVText.isEmpty)

                    Spacer()

                    Text("Template:")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("Target template", selection: Binding(
                        get: { model.selectedTemplateID },
                        set: { model.selectTemplate($0) }
                    )) {
                        ForEach(model.templateChoices) { choice in
                            Text(choice.name).tag(choice.id)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 250)
                    .disabled(isRendering)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Tab-separated rows (first row is headers)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let review = model.tsvReview {
                            Text("\(review.table.rowCount) data \(review.table.rowCount == 1 ? "row" : "rows") · \(review.table.columns.count) columns")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    TextEditor(text: Binding(
                        get: { model.rawTSVText },
                        set: { model.parseTSV($0) }
                    ))
                    .font(.system(.caption, design: .monospaced))
                    .frame(height: 82)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                    .disabled(isRendering)
                    .accessibilityLabel("Tab-separated table text")
                }

                if let error = model.tsvError, !model.rawTSVText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ProblemBar(problems: [error])
                }
            }
            .padding(14)

            Divider()

            if let review = model.tsvReview {
                // Reuse the exact shared row review & column mapping UI.
                BatchRowsView(initial: review, profile: model.profile, gapMM: model.gapMM, isRendering: $isRendering) { labels in
                    app.add(rendered: labels, requiredTape: review.template.tapeHint)
                    app.workspacePage = .queue
                }
                .id(model.tsvReviewID)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "tablecells")
                        .font(.system(size: 32))
                        .foregroundStyle(.secondary)
                    Text("Paste copied table cells")
                        .font(.headline)
                    Text(model.tsvError ?? "Copy rows with headers from Numbers, Excel, Google Sheets or Notes, then click Paste Table from Clipboard.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                Divider()
                HStack {
                    Text("Reuses the spreadsheet column mapper · Nothing prints until confirmed")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
        }
    }
}
#endif
