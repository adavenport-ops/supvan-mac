#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

struct ProjectLabelSetView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var project: String
    @State private var list = ""
    @State private var items: [ProjectLabelSet.Item] = []
    @State private var review: ProjectLabelSet.Review?
    @State private var reviewedInput: Input?
    @State private var problem: String?

    private struct Input: Equatable, Sendable {
        let project: String
        let items: [ProjectLabelSet.Item]
        let existing: [String]
        let profile: ProtocolProfile
    }

    init(project: String, items: [ProjectLabelSet.Item] = []) {
        _project = State(initialValue: project)
        _items = State(initialValue: items)
    }

    @MainActor
    static func snapshot(project: String, items: [ProjectLabelSet.Item], app: AppModel) -> Self {
        let input = makeInput(project: project, items: items, app: app)
        var view = Self(project: project, items: items)
        let result = try? ProjectLabelSet.review(project: input.project, items: input.items,
                                                existing: input.existing, profile: input.profile)
        view._review = State(initialValue: result)
        view._reviewedInput = State(initialValue: result == nil ? nil : input)
        return view
    }

    private var input: Input { Self.makeInput(project: project, items: items, app: app) }

    @MainActor
    private static func makeInput(project: String, items: [ProjectLabelSet.Item], app: AppModel) -> Input {
        let queued = app.pending.filter { !$0.sensitive }.map(\.displayName)
        let printed = app.history.flatMap(\.labels).filter(\.done).map(\.name)
        return Input(project: project, items: items, existing: (queued + printed).sorted(), profile: app.profile)
    }

    var body: some View {
        let current = input
        let approved = reviewedInput == current ? review : nil
        VStack(alignment: .leading, spacing: 14) {
            Text("Project labels").font(.title2.bold())
            TextField("What are you organising?", text: $project)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Project description")
            if items.isEmpty {
                Text("Paste or type one item per line. You can add a second line to a label and change copies in the review.")
                    .foregroundStyle(.secondary)
                TextEditor(text: $list)
                    .font(.body)
                    .frame(minHeight: 218)
                    .border(.secondary.opacity(0.25))
                    .accessibilityLabel("Project items, one per line")
                if let problem { Text(problem).foregroundStyle(.red) }
            } else {
                if let previous = review {
                    Text("\(previous.style) · \(previous.lengthMM) mm each").foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items.indices, id: \.self) { index in
                            let row = review?.rows.first { $0.id == index + 1 }
                            rowEditor(index, row)
                            Divider()
                        }
                    }
                }
                HStack {
                    Button("Add Item", systemImage: "plus") { items.append(.init(name: "")) }
                        .disabled(items.count >= ProjectLabelSet.maxRows)
                    Spacer()
                    if let approved {
                        let count = approved.estimate.labels
                        Text("\(count) \(count == 1 ? "label" : "labels") · \(approved.estimate.tapeMM) mm estimated continuous tape")
                            .font(.headline.monospacedDigit())
                            .accessibilityIdentifier("project-tape-estimate")
                    }
                }
                if let approved {
                    ForEach(approved.problems, id: \.self) { Text($0).foregroundStyle(.red).font(.callout) }
                } else if let problem {
                    Text(problem).foregroundStyle(.red)
                } else {
                    ProgressView("Updating proofs…").controlSize(.small)
                }
            }
            Divider()
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if items.isEmpty {
                    Button("Review Labels", action: readList)
                        .buttonStyle(.borderedProminent)
                        .disabled(project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || list.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                } else {
                    Button("Add to Queue") {
                        guard let approved, approved.canStage, current == input else { return }
                        app.add(rendered: approved.selected.compactMap(\.label), requiredTape: .continuous)
                        app.showWorkspace(.queue)
                        dismiss()
                    }.buttonStyle(.borderedProminent).disabled(approved?.canStage != true || app.busy)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 740, idealWidth: 820, minHeight: 450, idealHeight: 600)
        .task(id: current) {
            guard !current.items.isEmpty, current != reviewedInput else { return }
            problem = nil
            do {
                try await Task.sleep(for: .milliseconds(180))
                let result = try await Task.detached(priority: .userInitiated) {
                    try ProjectLabelSet.review(project: current.project, items: current.items,
                                               existing: current.existing, profile: current.profile)
                }.value
                guard !Task.isCancelled else { return }
                review = result
                reviewedInput = current
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                problem = String(describing: error)
            }
        }
    }

    private func rowEditor(_ index: Int, _ row: ProjectLabelSet.Row?) -> some View {
        let number = index + 1
        let copies = items[index].copies
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Toggle(isOn: Binding(
                    get: { items[index].include ?? row?.included ?? true },
                    set: { items[index].include = $0 }
                )) {
                    Text("\(number)").monospacedDigit()
                }.accessibilityLabel("Include label \(number)")
                TextField("Label name", text: $items[index].name)
                    .accessibilityLabel("Name for label \(number)")
                TextField("Optional second line", text: $items[index].detail)
                    .accessibilityLabel("Second line for label \(number)")
                Stepper("\(copies) \(copies == 1 ? "copy" : "copies")", value: $items[index].copies, in: 1...50)
                    .monospacedDigit()
                    .accessibilityLabel("Copies for label \(number)")
                    .accessibilityValue("\(items[index].copies)")
                    .fixedSize()
            }.textFieldStyle(.roundedBorder)
            if let row {
                HStack(alignment: .top, spacing: 12) {
                    if let bitmap = row.printed {
                        DotsImage(bitmap: bitmap, pointsPerDot: 0.49)
                            .accessibilityLabel("Print proof for \(row.item.name)")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        if let previous = row.duplicateOf {
                            Text("Matches row \(previous) · \(row.included ? "included" : "skipped")")
                        }
                        if row.matchesExisting {
                            Text("Name found in Queue or History · \(row.included ? "included" : "skipped")")
                        }
                        if let error = row.problem { Text(error).foregroundStyle(.red) }
                        ForEach(row.warnings.indices, id: \.self) { Text(row.warnings[$0]) }
                    }.font(.caption).foregroundStyle(.secondary)
                }.padding(.leading, 32)
            }
        }.padding(.vertical, 8)
    }

    private func readList() {
        let names = list.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (1...ProjectLabelSet.maxRows).contains(names.count) else {
            problem = "Enter 1 to \(ProjectLabelSet.maxRows) items."
            return
        }
        problem = nil
        items = names.map { .init(name: $0) }
    }
}
#endif
