#if os(macOS)
import Accessibility
import AppKit
import SupvanLabels
import SwiftUI

/// Batch ID and position distinguish repeated copies of the same source file.
struct HistoryLabel: Identifiable {
    struct ID: Hashable {
        let batch: UUID
        let position: Int
    }

    let id: ID
    let saved: SavedLabel
}

struct HistoryGroup: Identifiable {
    let id: UUID
    let date: Date
    let source: String?
    let labels: [HistoryLabel]

    static func matching(_ batches: [PrintBatch], query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return batches.compactMap { batch in
            let labels = batch.labels.enumerated().compactMap { position, saved -> HistoryLabel? in
                guard term.isEmpty || saved.name.localizedStandardContains(term) || batch.source?.localizedStandardContains(term) == true else { return nil }
                return HistoryLabel(id: .init(batch: batch.id, position: position), saved: saved)
            }
            return labels.isEmpty ? nil : Self(id: batch.id, date: batch.date, source: batch.source, labels: labels)
        }
    }
}

private func historyDate(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .autoupdatingCurrent
    formatter.dateFormat = "yyyy-MM-dd HH:mm z"
    return formatter.string(from: date)
}

struct PrintHistoryMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Button("Browse Print History…") { model.showWorkspace(.history) }
        Button("Export Job Sheet…") { model.showJobSheet() }
        if !model.history.isEmpty {
            Menu("Add Recent Batch to Queue") {
                ForEach(model.history.prefix(15)) { batch in
                    let names = batch.labels.prefix(2).map(\.name).joined(separator: ", ")
                    Button("\(historyDate(batch.date)) · \(batch.count) \(batch.count == 1 ? "label" : "labels") · \(names)\(batch.labels.count > 2 ? "…" : "")") {
                        model.reprint(batch)
                        model.showWorkspace(.queue)
                    }
                }
            }
            .disabled(model.busy)
            Divider()
            Button("Clear History…") {
                let alert = NSAlert()
                alert.messageText = "Clear print history?"
                alert.informativeText = "This removes all saved batches from print history. Labels already in the queue are kept."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Clear History").hasDestructiveAction = true
                if alert.runModal() == .alertSecondButtonReturn { model.clearHistory() }
            }
            .disabled(model.busy)
        }
    }
}

/// Owned by the workspace so a trip to another page keeps the repeat target.
struct HistoryBrowserState {
    var query = ""
    var selection: HistoryLabel.ID? {
        didSet {
            if selection != oldValue { copies = 1 }
        }
    }
    var copies = 1

    /// A notification click selects its label even when a search was filtering it out.
    mutating func focus(_ id: HistoryLabel.ID) {
        query = ""
        selection = id
    }

    mutating func reconcileSelection(with visibleIDs: [HistoryLabel.ID]) {
        if let selection, visibleIDs.contains(selection) { return }
        selection = visibleIDs.first
    }
}

struct PrintHistoryView: View {
    @EnvironmentObject var model: AppModel
    @Binding var browser: HistoryBrowserState
    @State private var feedback: String?

    var body: some View {
        let groups = HistoryGroup.matching(model.history, query: browser.query)
        let entries = groups.flatMap(\.labels)
        let selected = entries.first { $0.id == browser.selection }
        NavigationStack {
            VStack(spacing: 0) {
                if groups.isEmpty {
                    if model.history.isEmpty {
                        ContentUnavailableView("No print history", systemImage: "clock",
                                               description: Text("Completed print batches appear here."))
                    } else {
                        ContentUnavailableView.search(text: browser.query)
                    }
                } else {
                    labelList(groups)
                }

                if let selected {
                    Divider()
                    repeatControls(selected.saved)
                }
            }
            .navigationTitle("Print History")
            .toolbar {
                ToolbarItem {
                    Button { model.jobSheetPresented = true } label: {
                        Label("Job Sheet…", systemImage: "list.clipboard")
                    }
                    .help("Preview and export a local record of staged and printed batches")
                }
            }
            .searchable(text: $browser.query, prompt: "Search names or source")
            .onChange(of: entries.map(\.id), initial: true) { _, ids in
                browser.reconcileSelection(with: ids)
            }
            .onChange(of: browser.selection) { _, _ in feedback = nil }
        }
        .frame(minWidth: 420, minHeight: 300)
    }
    private func labelList(_ groups: [HistoryGroup]) -> some View {
        List(selection: $browser.selection) {
            ForEach(groups) { group in
                Section([historyDate(group.date), group.source].compactMap { $0 }.joined(separator: " · ")) {
                    ForEach(group.labels) { entry in
                        HStack {
                            Text(entry.saved.name)
                                .lineLimit(1).truncationMode(.middle)
                                .help(entry.saved.name)
                            Spacer()
                            if let length = entry.saved.lengthMM {
                                Text("\(length) mm")
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .tag(entry.id)
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private func repeatControls(_ label: SavedLabel) -> some View {
        let reason = model.reprintProblem(for: label.requiredTape)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if let dots = label.dots?.bitmap {
                    DotsImage(bitmap: dots, pointsPerDot: min(1, 128 / CGFloat(dots.width), 36 / CGFloat(dots.height)))
                        .accessibilityHidden(true)
                }
                Text(label.name).font(.headline).lineLimit(1).truncationMode(.middle)
            }
            if let feedback {
                Text(feedback).font(.callout)
            }
            if let selected = browser.selection {
                HistoryReminderRow(label: label, target: ReminderHistoryTarget(batch: selected.batch, position: selected.position))
            }
            HStack {
                Stepper("Copies: \(browser.copies)", value: $browser.copies, in: 1...99)
                    .fixedSize().monospacedDigit()
                Spacer()
                Button("Add to Queue") {
                    let result: String
                    let copies = browser.copies
                    if model.queueHistoryLabel(label, copies: copies) {
                        result = "Added \(copies) \(copies == 1 ? "copy" : "copies") of \(label.name) to the queue."
                    } else {
                        result = "Couldn’t add \(label.name). The source image could not be opened."
                    }
                    feedback = result
                    AccessibilityNotification.Announcement(result).post()
                }
                .keyboardShortcut(.defaultAction)
                Button(browser.copies == 1 ? "Reprint 1 Copy" : "Reprint \(browser.copies) Copies") {
                    if model.reprintLabel(label, copies: browser.copies) {
                        feedback = nil
                    } else {
                        feedback = model.message
                    }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Reprint \(browser.copies) of \(label.name)")
                .disabled(reason != nil)
            }
            .disabled(model.busy)
            if let reason {
                Text(reason).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

}
#endif
