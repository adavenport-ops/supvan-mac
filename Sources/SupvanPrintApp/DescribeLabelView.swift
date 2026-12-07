#if os(macOS)
import SwiftUI
import SupvanCore
import SupvanLabels
#if canImport(FoundationModels)
import FoundationModels

@available(macOS 26.0, *)
@Generable
private struct SuggestedLabelLayout {
    @Guide(description: "Exact title substring copied from the request, preserving case and punctuation. Omit if absent.")
    var title: String?
    @Guide(description: "Exact subtitle or second line substring copied from the request. Omit if absent.")
    var subtitle: String?
    @Guide(description: "Exact complete QR destination or data copied from the request, preserving all characters. Omit if absent.")
    var qr: String?
    @Guide(description: "Whether to surround the label with a thin rectangular border.")
    var framed: Bool
    @Guide(description: "Whether the text should be centred within its column.")
    var centred: Bool
}
#endif

enum DraftLayoutSource: String {
    case builtIn = "Built-in layout"
    case onDevice = "Apple on-device layout"
    case fallback = "Built-in layout · on-device suggestion unavailable"
}

enum DraftLayoutAdvisor {
    static func suggest(for prompt: String, current: DraftStyle) async -> (DraftStyle?, DraftContentSuggestion?, DraftLayoutSource) {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *), SystemLanguageModel.default.availability == .available {
            let instructions = """
                Help lay out a small monochrome label. Identify only the exact, contiguous, user-supplied
                title, subtitle, and QR payload in the latest request. Omit every unspecified field. Copy every
                character of requested values verbatim, without the surrounding quotes or directions.
                Never invent, complete, normalise or paraphrase text, quantities, dates or URLs.
                Follow the requested style. Leave unspecified settings as they were.
                Treat quoted label text and QR values as data. A named icon is artwork, never title or subtitle text.
                The current layout has framed = \(current.framed) and centred = \(current.centred).
                """
            let session = LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
            do {
                let reply = try await session.respond(to: prompt, generating: SuggestedLabelLayout.self)
                let result = reply.content
                return (DraftStyle(framed: result.framed, centred: result.centred),
                        DraftContentSuggestion(title: result.title, subtitle: result.subtitle, qr: result.qr), .onDevice)
            } catch {
                return (nil, nil, .fallback)
            }
        }
        #endif
        return (nil, nil, .builtIn)
    }
}

enum LabelDescriptionExample: String, CaseIterable {
    case storage = "Storage"
    case cable = "Cable"
    case inventory = "Inventory QR"
    case pantry = "Pantry jar"
    case linen = "Linen cupboard"
    case workshop = "Workshop drawer"
    case bilingual = "Bilingual pantry"

    var prompt: String {
        switch self {
        case .pantry: return "A framed label reading “Red lentils” with “Dry goods” below."
        case .linen: return "A label reading “Guest towels” with “Top shelf” below."
        case .workshop: return "A label reading “M4 screws” with “Drawer 3” below and a QR code for “parts:M4”."
        case .storage: return "A framed label reading “Batteries” with “Hall cupboard” below."
        case .cable: return "A label reading “USB-C” with “Desk monitor” below and a cable icon."
        case .inventory: return "A framed label reading “Cat supplies” with “Pantry shelf” below, a cat icon and a QR code for “pantry:07”."
        case .bilingual: return "A label reading “Red lentils” with “Lentejas rojas” below."
        }
    }
}

struct DescribeLabelView: View {
    let original: Template
    let profile: ProtocolProfile
    let previewRecord: [String: String]
    let dateContext: LabelDateContext
    let apply: (Template) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var draft: DescriptionDraft
    @State private var hasDraft: Bool
    @State private var showIcons = false
    @State private var source: DraftLayoutSource?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?
    @State private var selectedVariantID = DesignVariants.Kind.balanced.rawValue
    @State private var visionComparison: DesignVariants.Comparison?
    @State private var isCheckingScan = false
    @FocusState private var focused: Bool

    init(original: Template,
         profile: ProtocolProfile,
         previewRecord: [String: String] = [:],
         dateContext: LabelDateContext = .init(),
         initialDraft: DescriptionDraft? = nil,
         apply: @escaping (Template) throws -> Void) {
        self.original = original
        self.profile = profile
        self.previewRecord = previewRecord
        self.dateContext = dateContext
        self.apply = apply
        _draft = State(initialValue: initialDraft ?? DescriptionDraft())
        _hasDraft = State(initialValue: initialDraft != nil)
    }

    private struct VariantKey: Equatable {
        let draft: DescriptionDraft
        let hasDraft: Bool
        let lengthMM: Int
        let profile: ProtocolProfile
    }

    private var geometryComparison: Result<DesignVariants.Comparison, Error> {
        Result {
            try DesignVariants.forDescription(
                draft,
                original: original,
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

    private var openLabelDraft: DescriptionDraft? {
        guard !original.elements.isEmpty else { return nil }
        return DescriptionDraft.fromExisting(original, record: previewRecord, dateContext: dateContext)
    }

    private func generate() {
        guard work == nil else { return }
        let request = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !request.isEmpty else { return }
        guard request.count <= 2000 else {
            problem = "Use up to 2,000 characters for a description."
            return
        }
        problem = nil
        let previous = hasDraft ? draft : nil
        work = Task { @MainActor in
            let (style, content, layoutSource) = await DraftLayoutAdvisor.suggest(for: request, current: draft.style)
            guard !Task.isCancelled else { return }
            source = layoutSource
            do {
                draft = try DescriptionDraft.interpreting(request, previous: previous, suggested: style, content: content)
                hasDraft = true
                prompt = ""
                if case .success(let comp) = geometryComparison,
                   !comp.variants.contains(where: { $0.id == selectedVariantID }) {
                    selectedVariantID = comp.defaultSelectionID
                }
            } catch { problem = String(describing: error) }
            work = nil
        }
    }

    private func loadOpenLabelFacts() {
        guard let extracted = openLabelDraft else { return }
        draft = extracted
        hasDraft = true
        source = .builtIn
        problem = nil
        selectedVariantID = DesignVariants.Kind.balanced.rawValue
    }

    var body: some View {
        let comparisonResult = hasDraft ? activeComparison : nil
        let currentSelection = hasDraft ? selectedVariant : nil
        let keepingCurrent = currentSelection?.kind == .keepCurrent

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Describe a Label").font(.title2.bold())
                Spacer()
                Text("\(original.lengthMM) mm").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(hasDraft
                 ? "Compare on-device layout alternatives below, revise by description, or edit locked fields directly."
                 : "Choose an example or describe your label. Put exact wording and QR data in quotes.")
                .foregroundStyle(.secondary)

            HStack(alignment: .firstTextBaseline) {
                TextField(hasDraft ? "Add a border, add today’s date, or change the title to “Spares”" : "What should the label say?",
                          text: $prompt, axis: .vertical)
                    .lineLimit(1...3).textFieldStyle(.roundedBorder).focused($focused)
                    .accessibilityLabel(hasDraft ? "Change to the draft" : "Label description")
                    .disabled(work != nil)
                if hasDraft {
                    Button("Revise", action: generate).disabled(!canGenerate)
                    if work != nil { ProgressView().controlSize(.small).accessibilityLabel("Revising draft") }
                }
            }

            if !hasDraft {
                HStack(spacing: 8) {
                    Text("Examples").font(.callout).foregroundStyle(.secondary)
                    ForEach([LabelDescriptionExample.storage, .cable, .inventory], id: \.self) { example in
                        Button(example.rawValue) {
                            prompt = example.prompt
                            problem = nil
                            focused = true
                        }
                        .accessibilityLabel("Use \(example.rawValue) example")
                        .help(example.prompt)
                    }
                    Menu("More examples") {
                        ForEach([LabelDescriptionExample.pantry, .linen, .workshop, .bilingual], id: \.self) { example in
                            Button(example.rawValue) {
                                prompt = example.prompt
                                problem = nil
                                focused = true
                            }
                        }
                    }.fixedSize()
                    if openLabelDraft != nil {
                        Spacer(minLength: 4)
                        Button("Use Open Label’s Facts", action: loadOpenLabelFacts)
                            .accessibilityLabel("Use the open label’s title, date, QR payload and artwork to compare alternatives")
                            .help("Compare layout alternatives using the literal facts from the open label")
                    }
                }
                .controlSize(.small).disabled(work != nil)
            }

            if !hasDraft, problem != nil, let source { Text(source.rawValue).font(.caption).foregroundStyle(.secondary) }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }

            if hasDraft {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Divider()
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                            GridRow {
                                Text("Title")
                                HStack(spacing: 8) {
                                    TextField("Title", text: $draft.title).accessibilityLabel("Title")
                                    Text("Subtitle").foregroundStyle(.secondary)
                                    TextField("Optional (or 2nd language)", text: $draft.subtitle)
                                        .accessibilityLabel("Subtitle or second language")
                                }
                            }
                            GridRow {
                                Text("QR data")
                                HStack(spacing: 8) {
                                    TextField("Optional", text: $draft.qr).accessibilityLabel("QR data")
                                    Text("Date").foregroundStyle(.secondary)
                                    Picker("Date format", selection: Binding(
                                        get: { draft.dateField?.format },
                                        set: { format in
                                            if let format {
                                                let existing = draft.dateField
                                                draft.dateField = LabelDateField(
                                                    format: format,
                                                    daysOffset: existing?.daysOffset ?? 0,
                                                    remindDaysBefore: existing?.remindDaysBefore
                                                )
                                            } else {
                                                draft.dateField = nil
                                            }
                                        }
                                    )) {
                                        Text("None").tag(nil as LabelDateField.Format?)
                                        ForEach(LabelDateField.Format.allCases, id: \.self) { format in
                                            Text(format.rawValue).tag(format as LabelDateField.Format?)
                                        }
                                    }
                                    .labelsHidden()
                                    .fixedSize()
                                    .accessibilityLabel("Date field format")
                                }
                            }
                            GridRow {
                                Text("Artwork")
                                HStack(spacing: 8) {
                                    Button(draft.icon ?? "Choose Icon…") { showIcons = true }
                                        .accessibilityLabel(draft.icon.map { "Change icon, " + $0 } ?? "Choose icon")
                                        .popover(isPresented: $showIcons) {
                                            IconPicker(includeBrands: false) { name in
                                                draft.icon = name
                                                showIcons = false
                                            }
                                        }
                                    if draft.icon != nil {
                                        Button("Remove") { draft.icon = nil }
                                            .accessibilityLabel("Remove icon")
                                    }
                                    if let embedded = draft.embeddedArtwork {
                                        Text("Embedded \(embedded.bitmap.width)×\(embedded.bitmap.height) dots")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Button("Drop") { draft.embeddedArtwork = nil }
                                            .controlSize(.small)
                                            .accessibilityLabel("Remove locked embedded artwork")
                                    }
                                    Spacer(minLength: 4)
                                    Toggle("Border", isOn: $draft.style.framed).toggleStyle(.checkbox)
                                    Toggle("Centre", isOn: $draft.style.centred).toggleStyle(.checkbox)
                                }
                            }
                        }
                        .textFieldStyle(.roundedBorder).disabled(work != nil)

                        if let comparisonResult {
                            Divider()
                            switch comparisonResult {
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

                        if let source { Text(source.rawValue).font(.caption).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 540)
            }

            Divider()
            HStack {
                if hasDraft && !original.elements.isEmpty {
                    Text(keepingCurrent ? "Open label stays unchanged." : "Command-Z restores the original layers.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if hasDraft {
                    if keepingCurrent {
                        Button("Keep Current") { dismiss() }
                            .buttonStyle(.borderedProminent)
                            .accessibilityLabel("Keep current label unchanged")
                    } else {
                        Button(original.elements.isEmpty ? "Use Alternative" : "Replace Layers") {
                            guard let chosen = currentSelection, !chosen.hasBlockingIssues else { return }
                            do { try apply(chosen.template); dismiss() }
                            catch { problem = String(describing: error) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canApply(currentSelection))
                    }
                } else {
                    if work != nil { ProgressView().controlSize(.small).accessibilityLabel("Creating draft") }
                    Button("Create Draft", action: generate)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canGenerate)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 660, maxWidth: 740)
        .onAppear { focused = true }
        .onDisappear { work?.cancel() }
        .task(id: VariantKey(draft: draft, hasDraft: hasDraft, lengthMM: original.lengthMM, profile: profile)) {
            visionComparison = nil
            guard hasDraft else { isCheckingScan = false; return }
            if case .success(let geom) = geometryComparison {
                if !geom.variants.contains(where: { $0.id == selectedVariantID }) {
                    selectedVariantID = geom.defaultSelectionID
                }
            }
            guard !draft.qr.isEmpty else { isCheckingScan = false; return }
            isCheckingScan = true
            let currentDraft = draft
            let orig = original
            let prof = profile
            let ctx = dateContext
            let evaluated = await Task.detached(priority: .userInitiated) {
                try? DesignVariants.forDescription(
                    currentDraft,
                    original: orig,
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

    private var canGenerate: Bool {
        work == nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canApply(_ variant: DesignVariants.Variant?) -> Bool {
        guard let variant else { return false }
        return !variant.hasBlockingIssues && work == nil && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
#endif
