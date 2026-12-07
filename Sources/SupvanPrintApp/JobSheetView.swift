#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Preview and export of the job sheet. Entry points: History → Job Sheet…, and History menu → Export Job Sheet….
/// Read-only: it lists what the app already recorded, and the file it saves is the text shown here.
struct JobSheetView: View {
    @ObservedObject var model: JobSheetModel
    @Environment(\.dismiss) private var dismiss
    @State private var showFileText = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                choices
                    .frame(width: 270)
                Divider()
                preview
            }
            Divider()
            footer
        }
        .frame(minWidth: 860, idealWidth: 920, minHeight: 560, idealHeight: 660)
    }

    // MARK: Choices

    private var choices: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Job Sheet").font(.title2.bold())
                    Text("A local record of what was staged and printed. Choose what goes in, check the preview, then save it.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                TextField("Title", text: $model.title)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Job sheet title")
                group("Records to read") {
                    toggle("Print history", $model.options.printHistory, "Batches the printer completed, newest 30.")
                    toggle("Spreadsheet job runs", $model.options.spreadsheetRuns, "Staged, printed and declared runs, with any hand count.")
                    toggle("Open copy counts", $model.options.openCounts, "Queue rows waiting for you to count usable copies.")
                }
                group("Information to include") {
                    toggle("Label names and keys", $model.options.labels, "Can hold private text. Leave out to share the counts only.")
                    toggle("Batch, run and ticket IDs", $model.options.identifiers)
                    toggle("Source and dot digest", $model.options.digests, "Matches an output to its exact dots.")
                    toggle("Requested and confirmed copies", $model.options.counts)
                    toggle("Uncertain copies", $model.options.uncertainty, "Copies nobody has accounted for.")
                    toggle("Quantities corrected by hand", $model.options.corrections, "Only where you marked copies printed or released a remainder.")
                    toggle("Earlier runs and matching output", $model.options.lineage)
                    toggle("Stock and label length", $model.options.stock)
                    toggle("Dates", $model.options.dates)
                    toggle("Target recommendation", $model.options.target, "Which printer and profile suit this stock, and what has been proved.")
                }
                Text("File paths, printer and roll IDs, and spreadsheet contents are never included.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            content()
        }
    }

    private func toggle(_ title: String, _ value: Binding<Bool>, _ help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Toggle(title, isOn: value)
            if let help {
                Text(help).font(.caption).foregroundStyle(.secondary).padding(.leading, 20)
            }
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(model.title.isEmpty ? "Job sheet" : model.title).font(.headline)
                Text(model.sheet.summary).font(.callout).monospacedDigit()
                Text("Made \(JobSheetModel.timestamp(model.sheet.generated)) · manifest \(model.sheet.manifestDigest.prefix(12))")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let targets = model.sheet.targets, !targets.isEmpty { targetsSection(targets) }
                    entriesSection
                    limitsSection
                    DisclosureGroup("File text (\(model.format.title))", isExpanded: $showFileText) {
                        Text(model.previewText)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("Text of the file that will be saved")
                    }
                }
                .padding(16)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func targetsSection(_ targets: [TargetRecommendation]) -> some View {
        var needs: [String] = []
        for target in targets where !needs.contains(target.need.title) { needs.append(target.need.title) }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Suggested target").font(.headline)
            ForEach(needs, id: \.self) { need in
                VStack(alignment: .leading, spacing: 6) {
                    Text("For \(need)").font(.subheadline).foregroundStyle(.secondary)
                    ForEach(targets.filter { $0.need.title == need }) { targetRow($0) }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func targetRow(_ target: TargetRecommendation) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(target.evidenceNote)").font(.caption).foregroundStyle(.secondary)
                ForEach(target.caveats, id: \.self) { Text("• \($0)").font(.caption).foregroundStyle(.secondary) }
                ForEach(target.planningFacts, id: \.self) { Text("• \($0)").font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Image(systemName: Self.symbol(for: target)).foregroundStyle(Self.tint(for: target)).accessibilityHidden(true)
                    Text(target.headline).fontWeight(.medium)
                    Spacer(minLength: 8)
                    Text(Self.shortVerdict(for: target)).font(.callout).foregroundStyle(.secondary)
                }
                if let preset = target.preset {
                    Text("Stock preset: \(preset)").font(.caption).foregroundStyle(.secondary).padding(.leading, 22)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(target.headline) for \(target.need.title). \(Self.verdict(for: target))")
    }

    static func shortVerdict(for target: TargetRecommendation) -> String {
        switch target.action {
        case .printVerified: return "Verified on hardware"
        case .printUnverified: return "Not verified on hardware"
        case .planOnly: return "Plan only, no writes"
        }
    }

    static func symbol(for target: TargetRecommendation) -> String {
        switch target.action {
        case .printVerified: return "checkmark.seal.fill"
        case .printUnverified: return "questionmark.diamond"
        case .planOnly: return "lock.fill"
        }
    }

    static func tint(for target: TargetRecommendation) -> Color {
        switch target.action {
        case .printVerified: return .green
        case .printUnverified: return .orange
        case .planOnly: return .secondary
        }
    }

    static func verdict(for target: TargetRecommendation) -> String {
        switch target.action {
        case .printVerified: return "\(target.evidence.title). The app prints with its normal confirmation."
        case .printUnverified: return "\(target.evidence.title), not on hardware. The app can print; check the first label."
        case .planOnly: return "\(target.evidence.title). Plan only: nothing is sent to this printer."
        }
    }

    @ViewBuilder private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Entries").font(.headline)
            if model.isEmpty {
                ContentUnavailableView("Nothing to list yet", systemImage: "list.bullet.rectangle",
                                       description: Text("Print history, spreadsheet job runs and open copy counts appear here once they exist, or switch a record source back on."))
                    .frame(maxWidth: .infinity)
            } else {
                ForEach(model.sheet.entries, id: \.row) { entry in entryRow(entry) }
            }
        }
    }

    private func entryRow(_ entry: JobSheetEntry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text("\(entry.row)").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 22, alignment: .trailing)
                Text(entry.name ?? Self.originTitle(entry.origin)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 8)
                HStack(spacing: 4) {
                    Image(systemName: Self.statusSymbol(entry.status)).foregroundStyle(Self.statusTint(entry.status)).accessibilityHidden(true)
                    Text(Self.statusTitle(entry.status)).foregroundStyle(.secondary)
                }
                .font(.caption)
            }
            Text(Self.detailLine(entry)).font(.caption).foregroundStyle(.secondary).padding(.leading, 30)
            if let line = Self.recordLine(entry) {
                Text(line).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary).padding(.leading, 30)
                    .lineLimit(1).truncationMode(.middle)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    static func originTitle(_ origin: JobSheetEntry.Origin) -> String {
        switch origin {
        case .printHistory: return "Print history"
        case .spreadsheetRun: return "Spreadsheet run"
        case .openCount: return "Open copy count"
        }
    }

    static func statusTitle(_ status: JobSheetEntry.Status) -> String {
        switch status {
        case .confirmed: return "Confirmed"
        case .operatorCounted: return "Counted by hand"
        case .open: return "Needs a count"
        case .released: return "Remainder released"
        }
    }

    static func statusSymbol(_ status: JobSheetEntry.Status) -> String {
        switch status {
        case .confirmed: return "checkmark.circle.fill"
        case .operatorCounted: return "hand.raised.fill"
        case .open: return "exclamationmark.triangle.fill"
        case .released: return "minus.circle"
        }
    }

    static func statusTint(_ status: JobSheetEntry.Status) -> Color {
        switch status {
        case .confirmed: return .green
        case .operatorCounted: return .blue
        case .open: return .orange
        case .released: return .secondary
        }
    }

    /// Only the groups that were chosen produce text, so the row shows what the file will carry.
    static func detailLine(_ entry: JobSheetEntry) -> String {
        var parts: [String] = []
        if let date = entry.date { parts.append(JobSheetModel.timestamp(date)) }
        if entry.name != nil || entry.job != nil { parts.append(originTitle(entry.origin)) }
        if let confirmed = entry.confirmed {
            if let requested = entry.requested {
                parts.append("\(confirmed) of \(requested) confirmed")
            } else {
                parts.append("\(confirmed) confirmed")
            }
        } else if let requested = entry.requested {
            parts.append("\(requested) requested")
        }
        if let owner = entry.countedInRow { parts.append("already counted in row \(owner)") }
        if let uncertain = entry.uncertain, uncertain > 0 { parts.append("\(uncertain) uncertain") }
        if let corrected = entry.correctedQuantity {
            parts.append("corrected to \(corrected)" + (entry.correctionNote.map { " (\($0))" } ?? ""))
        }
        if let follows = entry.followsRow { parts.append("follows row \(follows)") }
        if let same = entry.sameDotsAsRows, !same.isEmpty {
            parts.append("same dots as row \(same.map(String.init).joined(separator: ", "))")
        }
        if let tape = entry.tape {
            parts.append((tape == .dieCut ? "die-cut" : "continuous") + (entry.lengthMM.map { " \($0) mm" } ?? ""))
        }
        return parts.isEmpty ? "No details chosen" : parts.joined(separator: " · ")
    }

    static func recordLine(_ entry: JobSheetEntry) -> String? {
        var parts: [String] = []
        if let id = entry.id { parts.append(id.count > 28 ? String(id.prefix(28)) + "…" : id) }
        if let digest = entry.digest { parts.append("\(entry.digestKind ?? "digest") \(digest.prefix(12))…") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder private var limitsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("What these records cannot say").font(.headline)
            ForEach(model.sheet.limitations, id: \.self) { note in
                Text("• \(note)").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Picker("Format", selection: $model.format) {
                    ForEach(JobSheetModel.Format.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).fixedSize()
                .accessibilityLabel("File format")
                Button("Refresh", systemImage: "arrow.clockwise") { model.refresh() }
                    .help("Read History, spreadsheet jobs and the queue again")
                Spacer()
                Button("Copy") { model.copyToPasteboard() }
                Button("Export…") { model.save() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isEmpty)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            HStack {
                Text(model.format.detail).font(.caption).foregroundStyle(.secondary)
                if let notice = model.notice {
                    Spacer()
                    Text(notice).font(.caption)
                }
            }
        }
        .padding(12)
    }
}
#endif
