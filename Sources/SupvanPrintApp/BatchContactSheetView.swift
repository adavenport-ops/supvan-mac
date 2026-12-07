#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI
import UniformTypeIdentifiers

/// Builds a bounded, paginated whole-batch contact sheet from the pending Queue rows.
/// Never silently omits labels: every non-skipped pending row appears in `manifest`
/// and across pages `1...totalPages`.
enum QueueContactSheetBuilder {
    @MainActor
    static func build(from model: AppModel,
                      page: Int = 1,
                      pageSize: Int = BatchContactSheet.defaultPageSize) throws -> BatchContactSheet.Sheet {
        let items = model.pending
        let entries: [BatchContactSheet.Entry] = items.enumerated().map { offset, item in
            let layout = model.layout(for: item)
            let artwork = item.sensitive
                ? Bitmap(width: item.image.width, height: item.image.height) { _, _ in false }
                : item.image
            let pageBitmap = layout.page(for: artwork)
            let printed = (try? layout.printedDots(for: artwork)) ?? pageBitmap
            let warnings = item.sensitive ? ["Private artwork hidden"] : item.warnings + layout.warnings(for: artwork)
            return BatchContactSheet.Entry(
                index: offset + 1,
                identifier: item.displayName,
                page: pageBitmap,
                printed: printed,
                lengthMM: layout.labelLengthMM,
                copies: model.copies(for: item),
                warnings: warnings,
                tape: item.requiredTape ?? model.tapeKind
            )
        }
        let remaining: Int?
        if model.usageError == nil, let printer = model.usagePrinter, let roll = model.usageRoll {
            remaining = model.printUsage.remaining(for: roll, printer: printer)
        } else {
            remaining = nil
        }
        return try BatchContactSheet.render(
            entries,
            options: .init(page: page, pageSize: pageSize, scale: 2,
                           gapMM: model.estimatedGapMM, remainingRollAmount: remaining)
        )
    }
}

/// Queue sheet showing a paginated 1-bit contact sheet alongside the complete numbered
/// batch manifest (identifier, quantity, length and tape total).
struct BatchContactSheetView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var page = 1
    @State private var zoom: CGFloat = 0
    @State private var saveError: String?
    @State private var showNestedStrip = false

    var body: some View {
        let totalPending = m.pending.count
        let totalPages = max(1, (totalPending + BatchContactSheet.defaultPageSize - 1) / BatchContactSheet.defaultPageSize)
        let currentPage = min(max(1, page), totalPages)
        let built = Result { try QueueContactSheetBuilder.build(from: m, page: currentPage) }

        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Batch Contact Sheet").font(.title2.bold())
                    if case .success(let sheet) = built {
                        Text(summaryLine(sheet))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Picker("Zoom", selection: $zoom) {
                    Text("Fit").tag(CGFloat(0))
                    Text("0.5×").tag(CGFloat(0.5))
                    Text("1×").tag(CGFloat(1.0))
                    Text("2×").tag(CGFloat(2.0))
                }
                .pickerStyle(.segmented).frame(width: 175).labelsHidden()
                .accessibilityLabel("Contact sheet zoom")
            }
            .padding(16)

            Divider()

            switch built {
            case .failure(let error):
                VStack {
                    Spacer()
                    ProblemBar(problems: [String(describing: error)])
                    Spacer()
                }
                .frame(maxWidth: .infinity)

            case .success(let sheet):
                if sheet.totalPages > 1 {
                    HStack(spacing: 12) {
                        Button("Previous") { page = max(1, currentPage - 1) }
                            .disabled(currentPage <= 1)
                        Text("Page \(sheet.pageNumber) of \(sheet.totalPages) · showing #\(sheet.startIndex)–#\(sheet.endIndex) of \(sheet.totalEntries) labels")
                            .font(.callout.monospacedDigit())
                        Button("Next") { page = min(sheet.totalPages, currentPage + 1) }
                            .disabled(currentPage >= sheet.totalPages)
                        Spacer()
                        Text("No labels omitted")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                    Divider()
                }

                HSplitView {
                    GeometryReader { viewport in
                        let fit = max(0.05, min(1, (viewport.size.width - 64) / CGFloat(sheet.bitmap.width)))
                        ScrollView([.horizontal, .vertical]) {
                            DotsImage(bitmap: sheet.bitmap, pointsPerDot: zoom == 0 ? fit : zoom)
                                .padding(16)
                                .background(Color.white)
                                .cornerRadius(6)
                                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                                .padding(16)
                        }
                    }
                    .background(Color(nsColor: .underPageBackgroundColor))
                    .frame(minWidth: 420)

                    VStack(alignment: .leading, spacing: 0) {
                        Text("All \(sheet.totalEntries) \(sheet.totalEntries == 1 ? "label" : "labels") in batch")
                            .font(.headline)
                            .padding(12)
                        Divider()
                        List(sheet.manifest) { row in
                            HStack(spacing: 8) {
                                Text("#\(row.index)")
                                    .font(.caption.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 34, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(row.identifier)
                                        .lineLimit(1).truncationMode(.middle)
                                        .help(row.identifier)
                                    Text("\(row.lengthMM) mm · \(TapePreflight.name(of: row.tape))")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("×\(row.copies)")
                                    .font(.caption.monospacedDigit())
                                if row.warningCount > 0 {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .help(row.warnings.joined(separator: "\n"))
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .frame(minWidth: 250, idealWidth: 280, maxWidth: 340)
                }

                if let shortage = sheet.rollShortage {
                    Divider()
                    ProblemBar(problems: ["Estimated roll shortage: \(shortage) \(sheet.rollUnit) beyond tracked roll balance."])
                }
                if let saveError {
                    Divider()
                    ProblemBar(problems: [saveError])
                }

                Divider()
                HStack {
                    Button("Save Contact Sheet PNG…") {
                        savePNG(sheet)
                    }
                    Button("Nested Strip…") {
                        showNestedStrip = true
                    }
                    .help("Plan an opt-in continuous strip with cut marks and two-up rows where native dots fit.")
                    .sheet(isPresented: $showNestedStrip) {
                        NestedStripSheetView(source: .queue)
                    }
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
        }
        .frame(width: 860, height: 600)
        .onChange(of: m.pending.count) { _, newCount in
            let maxPage = max(1, (newCount + BatchContactSheet.defaultPageSize - 1) / BatchContactSheet.defaultPageSize)
            if page > maxPage { page = maxPage }
        }
    }

    private func summaryLine(_ sheet: BatchContactSheet.Sheet) -> String {
        var parts = [
            "\(sheet.totalEntries) unique",
            "\(sheet.totalCopies) total \(sheet.totalCopies == 1 ? "copy" : "copies")",
            "\(sheet.totalTapeMM) mm tape",
        ]
        if let pct = sheet.rollUsagePercent, let remaining = sheet.remainingRollAmount {
            parts.append("\(String(format: "%.1f", pct))% of \(remaining) \(sheet.rollUnit) roll")
        }
        return parts.joined(separator: " · ")
    }

    private func savePNG(_ sheet: BatchContactSheet.Sheet) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = sheet.totalPages > 1
            ? "contact-sheet-page-\(sheet.pageNumber)-of-\(sheet.totalPages).png"
            : "contact-sheet.png"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try sheet.pngData().write(to: url, options: .atomic)
            saveError = nil
        } catch {
            saveError = "Could not save contact sheet: \(error.localizedDescription)"
        }
    }
}
#endif
