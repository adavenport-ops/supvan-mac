#if os(macOS)
import SwiftUI
import SupvanCore
import SupvanLabels

struct HouseholdKitsView: View {
    enum Preset: String, CaseIterable, Identifiable {
        case cablePairs = "Cable Pairs"
        case spiceRack = "Spice Rack"
        case breakerPanel = "Breaker Panel"
        var id: String { rawValue }
    }

    let profile: ProtocolProfile
    let gapMM: Int
    let enqueue: ([LabelBatch.Label], TapeKind) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var preset: Preset = .cablePairs

    // Cable Pairs state
    @State private var cables: [HouseholdKits.CablePair] = [
        .init(endA: "NAS-01 eth0", endB: "SW1 p7"),
        .init(endA: "Router WAN", endB: "Modem"),
        .init(endA: "Studio Dock", endB: "MacBook"),
    ]
    @State private var cableLengthMM = 70
    @State private var cableCopiesPerEnd = 1

    // Spice Rack state
    @State private var spiceText = "Salt\nSmoked Paprika\nOregano\nGround Cumin\nChili Flakes"
    @State private var spiceLengthMM = 45
    @State private var spiceFramed = true
    @State private var spiceInverted = false
    @State private var spiceUppercase = false
    @State private var spiceCopies = 1

    // Breaker Panel state
    @State private var circuits: [HouseholdKits.BreakerCircuit] = [
        .init(number: 1, title: "Kitchen Outlets", detail: "20A GFCI"),
        .init(number: 2, title: "Living Room", detail: "15A"),
        .init(number: 3, title: "Dishwasher", detail: "20A"),
        .init(number: 4, title: "Home Office", detail: "15A"),
    ]
    @State private var breakerLengthMM = 50
    @State private var breakerAlignment: HouseholdKits.BreakerAlignment = .alternatingTwoColumn
    @State private var breakerCopies = 1

    private struct StripSheetRequest: Identifiable {
        let id = UUID()
        let title: String
        let items: [NestedStrip.Item]
    }

    @State private var previewIndex = 0
    @State private var rendering = false
    @State private var failure: String?
    @State private var stripRequest: StripSheetRequest?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Household kits").font(.title2.bold())
                Spacer()
                Picker("Kit preset", selection: $preset) {
                    ForEach(Preset.allCases) { p in Text(p.rawValue).tag(p) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 320)
            }

            switch preset {
            case .cablePairs: cablePairsEditor
            case .spiceRack: spiceRackEditor
            case .breakerPanel: breakerPanelEditor
            }

            Divider()
            kitReview
            if let failure { ProblemBar(problems: [failure]) }
        }
        .padding(22)
        .frame(width: 600)
        .disabled(rendering)
        .interactiveDismissDisabled(rendering)
        .onChange(of: preset) { _, _ in previewIndex = 0; failure = nil }
        .onChange(of: cables) { _, _ in previewIndex = 0; failure = nil }
        .onChange(of: spiceText) { _, _ in previewIndex = 0; failure = nil }
        .onChange(of: circuits) { _, _ in previewIndex = 0; failure = nil }
        .sheet(item: $stripRequest) { request in
            NestedStripSheetView(
                source: .custom(title: request.title, items: request.items) { stripLabels in
                    enqueue(stripLabels, .continuous)
                    dismiss()
                },
                initialMode: .singleRow
            )
        }
    }

    // MARK: Editors

    private var cablePairsEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Creates two matching wrap flags per cable (End A → B and End B → A) with inverted local-end emphasis.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($cables) { $pair in
                        HStack(spacing: 8) {
                            TextField("ID", text: $pair.cableID, prompt: Text("ID"))
                                .frame(width: 64)
                            TextField("End A", text: $pair.endA, prompt: Text("End A"))
                            Image(systemName: "arrow.left.arrow.right")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            TextField("End B", text: $pair.endB, prompt: Text("End B"))
                            Button {
                                cables.removeAll { $0.id == pair.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(cables.count <= 1)
                            .accessibilityLabel("Remove cable")
                        }
                    }
                }
            }
            .frame(maxHeight: 150)

            HStack(spacing: 16) {
                Button {
                    cables.append(.init(endA: "", endB: ""))
                } label: {
                    Label("Add Cable", systemImage: "plus")
                }
                Spacer()
                Stepper("Length: \(cableLengthMM) mm", value: $cableLengthMM, in: HouseholdKits.cableLengthRange, step: 5)
                    .monospacedDigit()
                Stepper("Copies/end: \(cableCopiesPerEnd)", value: $cableCopiesPerEnd, in: HouseholdKits.copiesRange)
                    .monospacedDigit()
            }
            .font(.callout)
        }
    }

    private var spiceRackEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("One jar per line. Every label locks to the same font size so short and long spice names match.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $spiceText)
                .font(.body.monospaced())
                .frame(height: 120)
                .padding(4)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                .accessibilityLabel("Spice jar names, one per line")
            HStack(spacing: 14) {
                Stepper("Length: \(spiceLengthMM) mm", value: $spiceLengthMM, in: HouseholdKits.spiceLengthRange, step: 5)
                    .monospacedDigit()
                Stepper("Copies: \(spiceCopies)", value: $spiceCopies, in: HouseholdKits.copiesRange)
                    .monospacedDigit()
                Spacer()
                Toggle("Frame", isOn: $spiceFramed).disabled(spiceInverted)
                Toggle("Inverted", isOn: $spiceInverted)
                Toggle("CAPS", isOn: $spiceUppercase)
            }
            .font(.callout)
        }
    }

    private var breakerPanelEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mirrored left/right switch labels with a locked title font size across all circuits.")
                .font(.callout).foregroundStyle(.secondary)
            ScrollView {
                VStack(spacing: 6) {
                    ForEach($circuits) { $circuit in
                        HStack(spacing: 8) {
                            TextField("#", value: $circuit.number, format: .number)
                                .frame(width: 48)
                                .monospacedDigit()
                            TextField("Circuit", text: $circuit.title, prompt: Text("Kitchen Outlets"))
                            TextField("Amps / note", text: $circuit.detail, prompt: Text("20A"))
                                .frame(width: 110)
                            Button {
                                circuits.removeAll { $0.id == circuit.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .disabled(circuits.count <= 1)
                            .accessibilityLabel("Remove circuit")
                        }
                    }
                }
            }
            .frame(maxHeight: 150)

            HStack(spacing: 12) {
                Button {
                    let next = (circuits.map(\.number).max() ?? 0) + 1
                    circuits.append(.init(number: next, title: "", detail: "15A"))
                } label: {
                    Label("Add Circuit", systemImage: "plus")
                }
                Picker("Alignment", selection: $breakerAlignment) {
                    ForEach(HouseholdKits.BreakerAlignment.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .labelsHidden()
                .frame(width: 175)
                Spacer()
                Stepper("Length: \(breakerLengthMM) mm", value: $breakerLengthMM, in: HouseholdKits.breakerLengthRange, step: 5)
                    .monospacedDigit()
                Stepper("Copies: \(breakerCopies)", value: $breakerCopies, in: HouseholdKits.copiesRange)
                    .monospacedDigit()
            }
            .font(.callout)
        }
    }

    // MARK: Plan & Proof

    private func buildPlan() -> Result<HouseholdKitPlan, Error> {
        Result {
            switch preset {
            case .cablePairs:
                return try HouseholdKits.cablePairs(cables, lengthMM: cableLengthMM, copiesPerEnd: cableCopiesPerEnd)
            case .spiceRack:
                let lines = spiceText
                    .replacingOccurrences(of: "\r\n", with: "\n")
                    .replacingOccurrences(of: "\r", with: "\n")
                    .split(separator: "\n")
                    .map(String.init)
                return try HouseholdKits.spiceRack(names: lines, lengthMM: spiceLengthMM,
                                                   framed: spiceFramed, inverted: spiceInverted,
                                                   uppercase: spiceUppercase, copiesEach: spiceCopies)
            case .breakerPanel:
                return try HouseholdKits.breakerPanel(circuits, lengthMM: breakerLengthMM,
                                                      alignment: breakerAlignment, copiesEach: breakerCopies)
            }
        }
    }

    @ViewBuilder private var kitReview: some View {
        switch buildPlan() {
        case .failure(let error):
            ProblemBar(problems: [String(describing: error)])
            footer(nil)
        case .success(let plan):
            let index = min(previewIndex, plan.items.count - 1)
            let item = plan.items[index]
            let estimate = plan.estimate(gapMM: gapMM)

            HStack {
                Text(item.name).font(.headline).lineLimit(1)
                Spacer()
                if let size = plan.sharedFontSize {
                    Text("Uniform \(size) px")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
            }

            switch Result(catching: { try plan.render(at: index) }) {
            case .success(let label):
                let proof = label.preview(for: profile)
                DotsImage(bitmap: proof.page, printed: proof.printed,
                          pointsPerDot: min(1, 540 / CGFloat(max(1, proof.page.width))))
                    .frame(maxWidth: .infinity, minHeight: 108)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Preview of \(label.name)")
                if !proof.warnings.isEmpty { ProblemBar(problems: proof.warnings) }
            case .failure(let error):
                ProblemBar(problems: [String(describing: error)])
            }

            HStack {
                Stepper("Preview \(index + 1) of \(plan.items.count)", value: $previewIndex, in: 0...(plan.items.count - 1))
                    .monospacedDigit()
                Button("First") { previewIndex = 0 }.disabled(index == 0)
                Button("Last") { previewIndex = plan.items.count - 1 }.disabled(index == plan.items.count - 1)
                Spacer()
                Text(summaryText(plan: plan, estimate: estimate))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .font(.callout)

            footer(plan)
        }
    }

    private func summaryText(plan: HouseholdKitPlan, estimate: QueuePlan.Estimate) -> String {
        let countText = "\(estimate.labels) \(estimate.labels == 1 ? "label" : "labels")"
        if preset == .cablePairs {
            let pairs = plan.items.count / 2
            return "\(countText) (\(pairs) \(pairs == 1 ? "pair" : "pairs")) · est. \(estimate.tapeMM) mm"
        }
        return "\(countText) · est. \(estimate.tapeMM) mm"
    }

    private func footer(_ plan: HouseholdKitPlan?) -> some View {
        HStack {
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Pack as Strip…") {
                guard let plan, !rendering else { return }
                rendering = true
                Task {
                    defer { rendering = false }
                    do {
                        let items = try await Task.detached(priority: .userInitiated) {
                            try MacNestedStripBuilder.items(fromKit: plan)
                        }.value
                        stripRequest = StripSheetRequest(title: plan.title, items: items)
                    } catch {
                        failure = String(describing: error)
                    }
                }
            }
            .disabled(plan == nil || rendering)
            .help("Opt-in continuous strip layout with cut marks, feed-direction markers and exact tape comparison.")
            Button(rendering ? "Preparing…" : "Add to Queue") {
                guard let plan, !rendering else { return }
                rendering = true
                Task {
                    defer { rendering = false }
                    do {
                        let labels = try await Task.detached(priority: .userInitiated) { try plan.renderAll() }.value
                        enqueue(labels, plan.requiredTape)
                        dismiss()
                    } catch {
                        failure = String(describing: error)
                    }
                }
            }
            .keyboardShortcut(.defaultAction)
            .disabled(plan == nil || rendering)
        }
    }
}
#endif
