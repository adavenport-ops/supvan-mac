#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Non-destructive scoped draft editing sheet for Designer.
/// Modifies only targeted layers (e.g. resize text, move selected layer, push to edge,
/// swap icon, toggle border) via TemplatePatch/TemplateEditor OR compares visually
/// comparable on-device layout alternatives preserving locked literal facts and artwork,
/// with live 1-bit preview, actual scan warnings and single-step Undo.
struct ScopedDraftEditView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case stepEdit = "Step Edit"
        case alternatives = "Layout Alternatives"
        var id: Self { self }
    }

    let original: Template
    let initialSelection: IndexSet
    let previewRecord: [String: String]
    let profile: ProtocolProfile
    let dateContext: LabelDateContext
    let apply: (Template) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode
    @State private var targetIndices: IndexSet
    @State private var operations: [TemplatePatch.Operation] = []
    @State private var commandText = ""
    @State private var moveStep = 8
    @State private var problem: String?
    @State private var lockUnselectedPositions: Bool
    @State private var selectedVariantID = DesignVariants.Kind.keepCurrent.rawValue
    @State private var visionComparison: DesignVariants.Comparison?
    @State private var isCheckingScan = false

    init(original: Template, selectedIndices: IndexSet, previewRecord: [String: String],
         profile: ProtocolProfile, dateContext: LabelDateContext,
         initialMode: Mode = .stepEdit,
         lockUnselectedPositions: Bool? = nil,
         apply: @escaping (Template) throws -> Void) {
        self.original = original
        self.initialSelection = selectedIndices
        self.previewRecord = previewRecord
        self.profile = profile
        self.dateContext = dateContext
        self.apply = apply
        _mode = State(initialValue: initialMode)
        let resolvedSelection: IndexSet
        if !selectedIndices.isEmpty {
            resolvedSelection = selectedIndices
        } else if !original.elements.isEmpty {
            resolvedSelection = IndexSet(integer: 0)
        } else {
            resolvedSelection = IndexSet()
        }
        _targetIndices = State(initialValue: resolvedSelection)
        let defaultLock = lockUnselectedPositions ?? (!selectedIndices.isEmpty && selectedIndices.count < original.elements.count)
        _lockUnselectedPositions = State(initialValue: defaultLock)
    }

    private struct VariantKey: Equatable {
        let mode: Mode
        let template: Template
        let selected: IndexSet
        let lockUnselected: Bool
        let profile: ProtocolProfile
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

    private var geometryComparison: Result<DesignVariants.Comparison, Error> {
        Result {
            try DesignVariants.forScopedEdit(
                template: currentTemplate,
                selectedIndices: targetIndices,
                lockUnselectedPositions: lockUnselectedPositions,
                record: previewRecord,
                profile: profile,
                dateContext: dateContext,
                decoder: nil
            )
        }
    }

    private var activeComparison: Result<DesignVariants.Comparison, Error> {
        if let visionComparison { return .success(visionComparison) }
        return geometryComparison
    }

    private var selectedVariant: DesignVariants.Variant? {
        guard case .success(let comparison) = activeComparison else { return nil }
        return comparison.variants.first { $0.id == selectedVariantID } ?? comparison.variants.first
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
        let chosenVariant = mode == .alternatives ? selectedVariant : nil
        let keepingCurrentAlternative = mode == .alternatives && (chosenVariant == nil || chosenVariant?.kind == .keepCurrent)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Scoped Draft Edit").font(.title2.bold())
                Spacer()
                if !currentTemplate.elements.isEmpty {
                    Picker("Edit mode", selection: $mode) {
                        ForEach(Mode.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityLabel("Scoped edit mode")
                }
            }

            if currentTemplate.elements.isEmpty {
                Text("Add a layer in Designer first, then use Scoped Draft Edit to adjust it or compare alternatives without disturbing other layers.")
                    .foregroundStyle(.secondary)
            } else if mode == .stepEdit {
                stepEditContent(state: state, unrelatedCount: unrelatedCount)
            } else {
                alternativesContent
            }

            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Text(mode == .alternatives
                     ? (keepingCurrentAlternative ? "Current design stays unchanged." : "Locked facts stay verbatim. Command-Z undoes in one step.")
                     : "Unrelated layers stay intact. Command-Z undoes the whole edit.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if mode == .alternatives {
                    if keepingCurrentAlternative {
                        Button("Keep Current") { dismiss() }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("Keep current layout unchanged")
                    } else {
                        Button("Apply Alternative") {
                            guard let chosen = chosenVariant, !chosen.hasBlockingIssues else { return }
                            do {
                                try apply(chosen.template)
                                dismiss()
                            } catch {
                                problem = String(describing: error)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(chosenVariant == nil || chosenVariant?.hasBlockingIssues == true)
                    }
                } else {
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
        }
        .padding(20)
        .frame(minWidth: 580, idealWidth: 660, maxWidth: 740)
        .task(id: VariantKey(mode: mode, template: currentTemplate, selected: targetIndices, lockUnselected: lockUnselectedPositions, profile: profile)) {
            visionComparison = nil
            guard mode == .alternatives, !currentTemplate.elements.isEmpty else {
                isCheckingScan = false
                return
            }
            if case .success(let geom) = geometryComparison,
               !geom.variants.contains(where: { $0.id == selectedVariantID }) {
                selectedVariantID = geom.variants.first?.id ?? DesignVariants.Kind.keepCurrent.rawValue
            }
            let hasCodes = currentTemplate.elements.contains { el in
                switch el {
                case .qr, .barcode: return true
                default: return false
                }
            }
            guard hasCodes else { isCheckingScan = false; return }
            isCheckingScan = true
            let tmpl = currentTemplate
            let sel = targetIndices
            let lock = lockUnselectedPositions
            let rec = previewRecord
            let prof = profile
            let ctx = dateContext
            let evaluated = await Task.detached(priority: .userInitiated) {
                try? DesignVariants.forScopedEdit(
                    template: tmpl,
                    selectedIndices: sel,
                    lockUnselectedPositions: lock,
                    record: rec,
                    profile: prof,
                    dateContext: ctx,
                    decoder: MacScanPreflight.decoder()
                )
            }.value
            guard !Task.isCancelled else { return }
            visionComparison = evaluated
            isCheckingScan = false
        }
    }

    @ViewBuilder
    private func stepEditContent(state: Result<TemplatePatchOutcome, Error>, unrelatedCount: Int) -> some View {
        HStack(spacing: 10) {
            Text("Target").font(.callout.weight(.medium))
            if selectedList.count > 1 {
                Text("\(selectedList.count) selected layers · \(unrelatedCount) preserved").foregroundStyle(.secondary)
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
            Text("\(currentTemplate.lengthMM) mm")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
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
                        get: { BitmapFont.named(textLayer.font ?? .sans, textLayer.weight ?? .bold).face(atMost: textLayer.size).pixelSize },
                        set: { enqueue([.resizeText(index: idx, size: $0)]) }
                    )) {
                        ForEach(BitmapFont.named(textLayer.font ?? .sans, textLayer.weight ?? .bold).sizes, id: \.self) { px in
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
    }

    @ViewBuilder
    private var alternativesContent: some View {
        HStack(spacing: 12) {
            if !selectedList.isEmpty && selectedList.count < currentTemplate.elements.count {
                Toggle("Lock unselected layer positions", isOn: $lockUnselectedPositions)
                    .toggleStyle(.checkbox)
                    .accessibilityHint("When checked, only the selected layers change. Uncheck to reflow the whole label while keeping all locked literal facts and artwork verbatim.")
            } else {
                Text("Comparing whole-label alternatives with all literal facts and artwork locked.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(currentTemplate.lengthMM) mm")
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }

        ScrollView {
            switch activeComparison {
            case .success(let comparison):
                DesignVariantsPickerView(
                    comparison: comparison,
                    selectedID: $selectedVariantID,
                    isCheckingScan: isCheckingScan
                )
            case .failure(let error):
                Text(String(describing: error))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxHeight: 460)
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
