#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Export and restore for My Templates and My Stamps. The file format, validation and restore rules are
/// in SupvanLabels (LibraryBackup, LibraryRestore); this model connects them to the two stores the app uses
/// and holds the state of the restore sheet. Nothing here touches the queue, history or settings.
@MainActor
final class LibraryBackupModel: ObservableObject {
    let templates: PersonalTemplateStore
    let stamps: StampEditorModel

    @Published private(set) var backup: LibraryBackup?
    @Published private(set) var preview: LibraryRestorePreview?
    @Published var selection: Set<String> = []
    @Published private(set) var result: LibraryRestoreResult?
    @Published private(set) var message: String?

    init(templates: PersonalTemplateStore, stamps: StampEditorModel) {
        self.templates = templates
        self.stamps = stamps
    }

    static func describe(_ error: Error) -> String {
        (error as? LabelError)?.description ?? error.localizedDescription
    }

    static func suggestedFileName(now: Date = Date()) -> String {
        "Supvan Library Backup \(dayStamp(now)).json"
    }

    private static func dayStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// `2026-12-06 17:40 PST`, in this Mac's time zone.
    static func timestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }

    // MARK: Export

    /// Write the current templates, pins, tags and stamps to `url` as one file.
    @discardableResult
    func export(to url: URL, includeSavedValues: Bool, now: Date = Date()) throws -> LibraryBackup.Counts {
        let file = try LibraryBackup.make(templates: templates.library.list(), stamps: stamps.library,
                                          includeSavedValues: includeSavedValues, now: now)
        try file.encoded().write(to: url, options: .atomic)
        return file.counts
    }

    // MARK: Restore

    /// Read and validate a backup and preview it against the libraries. Nothing is changed.
    @discardableResult
    func load(from url: URL) -> Bool {
        do {
            adopt(try LibraryBackup.read(from: url))
            return true
        } catch {
            backup = nil; preview = nil; result = nil; selection = []
            message = Self.describe(error)
            return false
        }
    }

    func adopt(_ file: LibraryBackup) {
        backup = file
        result = nil
        message = nil
        let next = LibraryRestore.preview(file, templates: templates.library, stamps: stamps.library)
        preview = next
        selection = next.defaultSelection
    }

    func stamp(slug: String) -> PersonalStamp? { backup?.stamps.first { $0.slug == slug } }

    func isSelected(_ id: String) -> Bool { selection.contains(id) }

    func setSelected(_ id: String, _ on: Bool) {
        guard let item = preview?.items.first(where: { $0.id == id }), item.isRestorable else { return }
        if on { selection.insert(id) } else { selection.remove(id) }
    }

    func selectAllRestorable() { selection = preview?.defaultSelection ?? [] }
    func selectNone() { selection = [] }

    var selectedCount: Int { selection.intersection(preview?.defaultSelection ?? []).count }

    /// Add the selected items. Stamps are saved first and the stamp file is written once; a stamp file that
    /// cannot be written leaves the stamp library as it was. Existing items are never replaced.
    func restoreSelected() {
        guard let backup, result == nil else { return }
        let chosen = selection
        var combined = LibraryRestoreResult()

        var nextStamps = stamps.library
        let stampResult = LibraryRestore.restoreStamps(backup, selection: chosen, into: &nextStamps)
        combined.skippedDuplicates += stampResult.skippedDuplicates
        combined.failures += stampResult.failures
        if !stampResult.added.isEmpty {
            do {
                try stamps.adoptRestored(nextStamps)
                combined.added += stampResult.added
            } catch {
                combined.failures.append("The stamps could not be saved: \(Self.describe(error))")
            }
        }

        let templateResult = LibraryRestore.restoreTemplates(backup, selection: chosen, into: templates.library)
        templates.refresh()
        combined.added += templateResult.added
        combined.skippedDuplicates += templateResult.skippedDuplicates
        combined.failures += templateResult.failures

        result = combined
        message = nil
    }
}

extension LibraryRestorePreview.Item {
    /// One line on what restoring this item does.
    var detail: String {
        let matchText = [matchName.map { "“\($0)”" }, matchID.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ")
        switch status {
        case .duplicate:
            return "Identical to \(matchText) already in your library. Skipped."
        case .conflict:
            return "Different from \(matchText) in your library. Both are kept; this one is added as “\(restoredName)”."
        case .new:
            switch kind {
            case .template:
                var parts = ["my:\(slug)", "\(lengthMM ?? 0) mm", tape ?? "continuous"]
                if !tags.isEmpty { parts.append(tags.joined(separator: ", ")) }
                if pinned { parts.append("pinned") }
                if embeddedImages > 0 { parts.append("\(embeddedImages) embedded image\(embeddedImages == 1 ? "" : "s")") }
                return parts.joined(separator: " · ")
            case .stamp:
                return "custom:\(slug) · \(dotsWidth ?? 0) × \(dotsHeight ?? 0) dots"
            }
        }
    }

    var statusTitle: String {
        switch status {
        case .new: return "New"
        case .duplicate: return "Already here"
        case .conflict: return "Differs"
        }
    }

    var statusSymbol: String {
        switch status {
        case .new: return "plus.circle"
        case .duplicate: return "checkmark.circle"
        case .conflict: return "exclamationmark.triangle"
        }
    }
}

private func plural(_ count: Int, _ noun: String) -> String { "\(count) \(noun)\(count == 1 ? "" : "s")" }

/// Preview and selective restore. Opened from the Template Library's Backup menu.
struct LibraryRestoreSheet: View {
    @ObservedObject var model: LibraryBackupModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Restore from Backup").font(.title2.bold())

            if let backup = model.backup, let preview = model.preview {
                Text("Made \(LibraryBackupModel.timestamp(backup.exportedAt)) · \(plural(backup.counts.templates, "template")) · \(plural(backup.counts.stamps, "stamp"))")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("Restoring only adds items. Nothing in your library is replaced or deleted. An item that clashes with one of yours is kept as a copy named “… (imported)”.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let result = model.result {
                    resultView(result, alreadyHere: preview.count(.duplicate))
                } else {
                    summary(preview)
                    itemList(preview)
                }
            } else {
                Text(model.message ?? "No backup is open.").foregroundStyle(.red)
                Spacer()
            }

            HStack {
                if model.result == nil, model.preview != nil {
                    Button("Select All New") { model.selectAllRestorable() }
                    Button("Select None") { model.selectNone() }
                }
                Spacer()
                if model.result == nil, model.preview != nil {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Restore Selected (\(model.selectedCount))") { model.restoreSelected() }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.selectedCount == 0)
                } else {
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(18)
        .frame(width: 640, height: 560)
    }

    private func summary(_ preview: LibraryRestorePreview) -> some View {
        HStack(spacing: 14) {
            Label("\(preview.count(.new)) new", systemImage: "plus.circle")
            Label("\(preview.count(.duplicate)) already here", systemImage: "checkmark.circle")
            Label("\(preview.count(.conflict)) differ", systemImage: "exclamationmark.triangle")
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }

    private func itemList(_ preview: LibraryRestorePreview) -> some View {
        List {
            if !preview.templates.isEmpty {
                Section("Templates (\(preview.templates.count))") {
                    ForEach(preview.templates) { row($0) }
                }
            }
            if !preview.stamps.isEmpty {
                Section("Stamps (\(preview.stamps.count))") {
                    ForEach(preview.stamps) { row($0) }
                }
            }
            if preview.items.isEmpty {
                Text("This backup has no templates or stamps.").foregroundStyle(.secondary)
            }
        }
        .listStyle(.inset)
        .frame(minHeight: 300)
    }

    private func row(_ item: LibraryRestorePreview.Item) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Toggle("Restore \(item.name)", isOn: Binding(
                get: { model.isSelected(item.id) },
                set: { model.setSelected(item.id, $0) }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!item.isRestorable)

            if item.kind == .stamp, let dots = model.stamp(slug: item.slug)?.dots {
                DotsImage(bitmap: dots, pointsPerDot: min(2, 32 / CGFloat(max(dots.width, dots.height))))
                    .frame(width: 36, height: 36)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(item.name).font(.headline).lineLimit(1)
                    Label(item.statusTitle, systemImage: item.statusSymbol)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(item.status == .conflict ? Color.orange : item.status == .duplicate ? Color.secondary : Color.accentColor)
                }
                Text(item.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.kind == .stamp ? "Stamp" : "Template") \(item.name), \(item.statusTitle). \(item.detail)")
    }

    private func resultView(_ result: LibraryRestoreResult, alreadyHere: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Restore finished", systemImage: result.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.headline)
            Text("Added \(plural(result.addedCount(.template), "template")) and \(plural(result.addedCount(.stamp), "stamp")).")
            if alreadyHere > 0 {
                Text("\(plural(alreadyHere, "item")) already in your library \(alreadyHere == 1 ? "was" : "were") left as \(alreadyHere == 1 ? "it is" : "they are").").foregroundStyle(.secondary)
            }
            let copies = result.added.filter(\.keptBoth)
            if !copies.isEmpty {
                Text("Kept alongside yours: \(copies.map { "“\($0.name)”" }.joined(separator: ", ")).").foregroundStyle(.secondary)
            }
            ForEach(result.failures, id: \.self) { Text($0).foregroundStyle(.red) }
            Spacer(minLength: 0)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .topLeading)
    }
}
#endif
