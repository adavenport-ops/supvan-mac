#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Non-destructive scoped draft editing sheet for Designer.
/// Modifies only targeted layers (e.g. resize text, move selected layer, push to edge,
/// swap icon, toggle border) via TemplatePatch/TemplateEditor while preserving every
/// unrelated layer, with live 1-bit preview and single-step Undo.
struct ScopedDraftEditView: View {
    let original: Template
    let initialSelection: IndexSet
    let previewRecord: [String: String]
    let profile: ProtocolProfile
    let dateContext: LabelDateContext
    let apply: (Template) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var targetIndices: IndexSet
    @State private var operations: [TemplatePatch.Operation] = []
    @State private var commandText = ""
    @State private var moveStep = 8
    @State private var problem: String?

    init(original: Template, selectedIndices: IndexSet, previewRecord: [String: String],
         profile: ProtocolProfile, dateContext: LabelDateContext, apply: @escaping (Template) throws -> Void) {
        self.original = original
        self.initialSelection = selectedIndices
        self.previewRecord = previewRecord
        self.profile = profile
        self.dateContext = dateContext
        self.apply = apply
        if !selectedIndices.isEmpty {
            _targetIndices = State(initialValue: selectedIndices)
        } else if !original.elements.isEmpty {
            _targetIndices = State(initialValue: IndexSet(integer: 0))
        } else {
            _targetIndices = State(initialValue: IndexSet())
        }
    }

    private var currentState: Result<TemplatePatchOutcome, Error> {
        Result {
            if operations.isEmpty {
                let inspected = try TemplatePatch.inspect(original, record: previewRecord, profile: profile, dateContext: dateContext)
                return TemplatePatchOutcome(
                    template: original,
                    changedIndices: [],
                    changes: [],
                    inspection: inspected.inspection,
                    bitmap: inspected.bitmap,
                    printed: inspected.printed
                )
            }
            return try TemplatePatch.apply(operations, to: original, record: previewRecord, profile: profile, dateContext: dateContext)
        }
    }

    private var currentTemplate: Template {
        if case .success(let outcome) = currentState { return outcome.template }
        return original
    }

    private var selectedList: [Int] {
        Array(targetIndices).filter { currentTemplate.elements.indices.contains($0) }.sorted()
    }

    private var selectedSingleText: (index: Int, element: Template.Element.Text)? {
        guard selectedList.count == 1, let idx = selectedList.first,
              case .text(let text) = currentTemplate.elements[idx] else { return nil }
        return (idx, text)
    }

    private func enqueue(_ ops: [TemplatePatch.Operation]) {
        guard !ops.isEmpty else { return }
        let candidate = operations + ops
        do {
            _ = try TemplatePatch.apply(candidate, to: original, record: previewRecord, profile: profile, dateContext: dateContext)
            operations = candidate
            problem = nil
        } catch {
            problem = String(describing: error)
        }
    }

    private func runCommand() {
        let trimmed = commandText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let parsed = try ScopedDraftCommand.parse(trimmed, template: currentTemplate, selectedIndices: targetIndices)
            enqueue(parsed)
            if problem == nil { commandText = "" }
        } catch {
            problem = String(describing: error)
        }
    }

    var body: some View {
        let state = currentState
        let unrelatedCount = max(0, currentTemplate.elements.count - selectedList.count)

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Scoped Draft Edit").font(.title2.bold())
                Spacer()
                Text("\(currentTemplate.lengthMM) mm · \(unrelatedCount) unrelated layer\(unrelatedCount == 1 ? "" : "s") preserved")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            if currentTemplate.elements.isEmpty {
                Text("Add a layer in Designer first, then use Scoped Draft Edit to adjust it without disturbing other layers.")
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    Text("Target").font(.callout.weight(.medium))
                    if selectedList.count > 1 {
                        Text("\(selectedList.count) selected layers").foregroundStyle(.secondary)
                    } else {
                        Picker("Target layer", selection: Binding(
                            get: { selectedList.first ?? 0 },
                            set: { targetIndices = IndexSet(integer: $0) }
                        )) {
                            ForEach(Array(currentTemplate.elements.enumerated()), id: \.offset) { idx, el in
                                Text("Layer \(idx + 1): \(el.kindName) — \(layerSummary(el))").tag(idx)
                            }
                        }
                        .labelsHidden()
                    }
                    Spacer()
                    if !operations.isEmpty {
                        Button("Reset Draft") {
                            operations = []
                            problem = nil
                        }
                        .controlSize(.small)
                    }
                }

                HStack(spacing: 8) {
                    TextField("e.g. “resize text to 32”, “move right 8 dots”, “push to right edge”", text: $commandText)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Scoped edit instruction")
                        .onSubmit(runCommand)
                    Button("Preview Step", action: runCommand)
                        .disabled(commandText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    if let (idx, textLayer) = selectedSingleText {
                        HStack(spacing: 8) {
                            Text("Resize text").frame(width: 90, alignment: .leading).foregroundStyle(.secondary)
                            Button("Smaller") { enqueue([.resizeText(index: idx, deltaSteps: -1)]) }
                            Picker("Text size", selection: Binding(
                                get: { BitmapFont.named(textLayer.weight ?? .bold).face(atMost: textLayer.size).pixelSize },
                                set: { enqueue([.resizeText(index: idx, size: $0)]) }
                            )) {
                                ForEach(BitmapFont.named(textLayer.weight ?? .bold).sizes, id: \.self) { px in
                                    Text("\(px) px").tag(px)
                                }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Button("Larger") { enqueue([.resizeText(index: idx, deltaSteps: 1)]) }
                        }
                    }

                    if !selectedList.isEmpty {
                        HStack(spacing: 8) {
                            Text("Move layer").frame(width: 90, alignment: .leading).foregroundStyle(.secondary)
                            Picker("Move step", selection: $moveStep) {
                                Text("1 dot").tag(1)
                                Text("1 mm").tag(8)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .frame(width: 130)
                            Button { enqueue([.nudge(indices: selectedList, dx: -moveStep, dy: 0)]) } label: { Image(systemName: "arrow.left") }
                                .accessibilityLabel("Move left")
                            Button { enqueue([.nudge(indices: selectedList, dx: moveStep, dy: 0)]) } label: { Image(systemName: "arrow.right") }
                                .accessibilityLabel("Move right")
                            Button { enqueue([.nudge(indices: selectedList, dx: 0, dy: -moveStep)]) } label: { Image(systemName: "arrow.up") }
                                .accessibilityLabel("Move up")
                            Button { enqueue([.nudge(indices: selectedList, dx: 0, dy: moveStep)]) } label: { Image(systemName: "arrow.down") }
                                .accessibilityLabel("Move down")
                            Spacer()
                            Menu("Snap to Edge") {
                                Button("Left edge") { enqueue([.placeAtEdge(indices: selectedList, edge: .left)]) }
                                Button("Centre horizontally") { enqueue([.placeAtEdge(indices: selectedList, edge: .horizontalCentre)]) }
                                Button("Right edge") { enqueue([.placeAtEdge(indices: selectedList, edge: .right)]) }
                                Divider()
                                Button("Top edge") { enqueue([.placeAtEdge(indices: selectedList, edge: .top)]) }
                                Button("Centre vertically") { enqueue([.placeAtEdge(indices: selectedList, edge: .verticalCentre)]) }
                                Button("Bottom edge") { enqueue([.placeAtEdge(indices: selectedList, edge: .bottom)]) }
                            }
                            .fixedSize()
                        }
                    }
                }
            }

            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            switch state {
            case .success(let outcome):
                GeometryReader { geometry in
                    let scale = min(2, geometry.size.width / CGFloat(max(1, outcome.bitmap.width)),
                                    geometry.size.height / CGFloat(max(1, outcome.bitmap.height)))
                    DotsImage(bitmap: outcome.bitmap, printed: outcome.printed, pointsPerDot: scale)
                        .border(.secondary.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("Scoped draft preview")
                }
                .frame(height: 120)

                if !outcome.changes.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Pending changes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(Array(outcome.changes.enumerated()), id: \.offset) { _, change in
                            Text("• \(change)").font(.caption)
                        }
                    }
                }

                if !outcome.warnings.isEmpty {
                    Text(outcome.warnings.joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

            case .failure(let error):
                Text(String(describing: error)).font(.callout).foregroundStyle(.red)
            }

            Divider()
            HStack {
                Text("Unrelated layers stay intact. Command-Z undoes the whole edit.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Changes") {
                    guard case .success(let outcome) = state, !operations.isEmpty else { return }
                    do {
                        try apply(outcome.template)
                        dismiss()
                    } catch {
                        problem = String(describing: error)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(operations.isEmpty || (try? state.get()) == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 540, idealWidth: 620, maxWidth: 680)
    }

    private func layerSummary(_ e: Template.Element) -> String {
        switch e {
        case .text(let t): return t.dateField?.format.rawValue ?? t.text
        case .barcode(let b): return b.data
        case .qr(let q): return q.data
        case .icon(let i): return i.name
        case .box(let b): return "\(b.w) × \(b.h)"
        case .line(let l): return "\(l.x1),\(l.y1)–\(l.x2),\(l.y2)"
        case .frame(let f): return f.style.displayName
        case .image(let i): return "\(i.bitmap.width) × \(i.bitmap.height)"
        }
    }
}
#endif
