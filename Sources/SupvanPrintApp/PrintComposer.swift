#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

@MainActor
final class PrintComposer: ObservableObject {
    typealias Source = PrintDraft.Source
    typealias Input = PrintDraft.Input
    typealias Review = PrintDraft.Review

    enum Phase {
        case editing
        case preparing(Input)
        case ready(Input, Review)
        case failed(Input, String)
    }

    @Published var source: Source = .description {
        didSet { if oldValue != source { changesMade() } }
    }
    @Published var description = "" {
        didSet { if oldValue != description { changesMade() } }
    }
    @Published var list = "" {
        didSet { if oldValue != list { changesMade() } }
    }
    @Published private(set) var phase: Phase = .editing
    @Published private(set) var addedCount: Int?
    private var generation: Task<Void, Never>?

    func input(for app: AppModel) -> Input {
        let text = (source == .description ? description : list).trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = source == .list
            ? (app.pending.filter { !$0.sensitive }.map(\.displayName) +
                app.history.flatMap(\.labels).filter(\.done).map(\.name)).sorted()
            : []
        return Input(source: source, text: text, profile: app.profile,
                     tape: app.tapeKind, lengthMM: app.labelLengthMM, gapMM: app.estimatedGapMM, existing: existing)
    }

    func phase(for app: AppModel) -> Phase {
        let current = input(for: app)
        switch phase {
        case .preparing(let input) where input == current: return phase
        case .ready(let input, _) where input == current: return phase
        case .failed(let input, _) where input == current: return phase
        default: return .editing
        }
    }

    func preview(on app: AppModel) {
        let current = input(for: app)
        guard !current.text.isEmpty, !app.busy else { return }
        generation?.cancel()
        addedCount = nil
        phase = .preparing(current)
        generation = Task { [weak self, weak app] in
            let prepared = await Task.detached(priority: .userInitiated) {
                Result { try PrintDraft.render(current) }
            }.value
            guard !Task.isCancelled, let self, let app, input(for: app) == current else { return }
            switch prepared {
            case .success(let review): phase = .ready(current, review)
            case .failure(let error): phase = .failed(current, String(describing: error))
            }
        }
    }

    func waitForPreview() async { await generation?.value }

    func review(for app: AppModel) -> Review? {
        if case .ready(_, let review) = phase(for: app) { return review }
        return nil
    }

    @discardableResult
    func stage(on app: AppModel) -> Bool {
        guard !app.busy, !app.servicingPrinter, !app.showingPrinted, let review = review(for: app), review.canStage else { return false }
        app.add(rendered: review.labels, requiredTape: review.tape)
        if source == .description { description = "" } else { list = "" }
        phase = .editing
        addedCount = review.estimate.labels
        return true
    }

    func changesMade() {
        generation?.cancel()
        phase = .editing
        addedCount = nil
    }
}

struct PrintComposerBar: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var composer: PrintComposer

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                Label("Create labels", systemImage: "tag")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Picker("Start from", selection: $composer.source) {
                    ForEach(PrintComposer.Source.allCases) { source in
                        Text(source == .description ? "Describe a label" : "Paste a list").tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer(minLength: 0)
                if composer.source == .list {
                    Button("Paste Text", systemImage: "clipboard") {
                        guard let text = NSPasteboard.general.string(forType: .string) else { return }
                        composer.list = text
                    }
                    .help("Replace the list with copied text")
                }
            }
            HStack(alignment: composer.source == .list ? .bottom : .center, spacing: 12) {
                if composer.source == .description {
                    TextField("e.g. A label reading “Spare cables”", text: $composer.description)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Label description")
                        .onSubmit { composer.preview(on: app) }
                } else {
                    TextEditor(text: $composer.list)
                        .font(.body)
                        .frame(height: 61)
                        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.quaternary))
                        .overlay(alignment: .topLeading) {
                            if composer.list.isEmpty {
                                Text("Paste or type one label per line").foregroundStyle(.secondary).padding(6)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("Label names, one per line")
                }
                if case .preparing = composer.phase(for: app) { ProgressView().controlSize(.small) }
                Button(composer.source == .description ? "Preview Label" : "Preview List") { composer.preview(on: app) }
                    .buttonStyle(.borderedProminent)
                    .disabled(composer.input(for: app).text.isEmpty)
            }
            if case .failed(_, let message) = composer.phase(for: app) {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout)
            } else if let count = composer.addedCount {
                Label("Added \(count) \(count == 1 ? "label" : "labels") to Queue", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .transition(.opacity)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.43), in: RoundedRectangle(cornerRadius: 9))
        .padding(12)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: composer.addedCount)
    }
}

struct PrintComposerProof: View {
    @EnvironmentObject private var app: AppModel
    @ObservedObject var composer: PrintComposer
    let review: PrintComposer.Review

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Review before adding to Queue").font(.headline).accessibilityAddTraits(.isHeader)
                    if let only = review.rows.first, review.rows.count == 1 {
                        proof(only, width: 400)
                            .frame(maxWidth: .infinity)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 238), spacing: 12, alignment: .topLeading)],
                                  alignment: .leading, spacing: 12) {
                            ForEach(review.rows) { row in
                                proof(row, width: 212)
                            }
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Label("\(review.estimate.labels) \(review.estimate.labels == 1 ? "label" : "labels") · \(review.estimate.tapeMM) mm estimated tape", systemImage: "ruler")
                        .font(.headline).monospacedDigit()
                    if let problem = review.problems.first {
                        Text(problem).foregroundStyle(.red)
                    } else if review.estimate.labels == 0 {
                        Text("Every row matches an existing label. Edit the list to add different labels.")
                            .foregroundStyle(.secondary)
                    } else if app.tapeKind != review.tape {
                        Text("Requires \(TapePreflight.name(of: review.tape)) tape.").foregroundStyle(.secondary)
                    } else if !app.pending.isEmpty {
                        Text("The Queue already has \(app.estimate.labels) pending copies.").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                Spacer(minLength: 10)
                Button("Show Queue") { composer.changesMade() }
                Button("Add to Queue") { composer.stage(on: app) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!review.canStage || app.servicingPrinter)
            }
            .padding(14)
        }
    }

    private func proof(_ row: PrintComposer.Review.Row, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let dots = row.dots {
                PrintProofStrip(dots: dots, title: row.name, included: row.included, maximumWidth: width)
            } else {
                Text(row.name).fontWeight(.medium)
            }
            if let note = row.note {
                Label(note, systemImage: row.included ? "exclamationmark.circle" : "slash.circle")
                    .foregroundStyle(row.included ? Color.orange : Color.secondary)
            }
            ForEach(Array(row.warnings.enumerated()), id: \.offset) { _, warning in
                Text(warning).foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }
}

private struct PrintProofStrip: View {
    let dots: Bitmap
    let title: String
    let included: Bool
    let maximumWidth: CGFloat

    var body: some View {
        let zoom = min(1.05, maximumWidth / CGFloat(dots.width))
        let width = CGFloat(dots.width) * zoom
        VStack(alignment: .leading, spacing: 2) {
            LabelMillimetreRuler(widthDots: dots.width, zoom: zoom)
                .frame(width: width, height: 15)
                .accessibilityHidden(true)
            DotsImage(bitmap: dots, pointsPerDot: zoom)
                .clipShape(.rect(cornerRadius: 2))
                .overlay { RoundedRectangle(cornerRadius: 2).strokeBorder(.black.opacity(0.13)) }
                .shadow(color: .black.opacity(0.16), radius: 3, y: 2)
                .accessibilityLabel("Print proof for \(title)")
        }
        .padding(8)
        .background(.quaternary.opacity(0.44), in: RoundedRectangle(cornerRadius: 6))
        .opacity(included ? 1 : 0.64)
    }
}
#endif
