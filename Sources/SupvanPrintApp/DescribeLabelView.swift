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

    var prompt: String {
        switch self {
        case .pantry: return "A framed label reading “Red lentils” with “Dry goods” below."
        case .linen: return "A label reading “Guest towels” with “Top shelf” below."
        case .workshop: return "A label reading “M4 screws” with “Drawer 3” below and a QR code for “parts:M4”."
        case .storage: return "A framed label reading “Batteries” with “Hall cupboard” below."
        case .cable: return "A label reading “USB-C” with “Desk monitor” below and a cable icon."
        case .inventory: return "A framed label reading “Cat supplies” with “Pantry shelf” below, a cat icon and a QR code for “pantry:07”."
        }
    }
}

struct DescribeLabelView: View {
    let original: Template
    let profile: ProtocolProfile
    let apply: (Template) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var prompt = ""
    @State private var draft = DescriptionDraft()
    @State private var hasDraft = false
    @State private var showIcons = false
    @State private var source: DraftLayoutSource?
    @State private var problem: String?
    @State private var work: Task<Void, Never>?
    @FocusState private var focused: Bool

    private struct Proof {
        let template: Template
        let result: RenderResult
        let warnings: [String]
    }

    private var proof: Result<Proof, Error> {
        Result {
            let template = try draft.template(on: original, profile: profile)
            let result = try Renderer.render(template)
            let warnings = result.warnings + LabelLayout(labelLengthMM: template.lengthMM, profile: profile).warnings(for: result.bitmap)
            return Proof(template: template, result: result, warnings: warnings)
        }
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
            } catch { problem = String(describing: error) }
            work = nil
        }
    }

    var body: some View {
        let preview = hasDraft ? proof : nil
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Describe a Label").font(.title2.bold())
                Spacer()
                Text("\(original.lengthMM) mm").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(hasDraft ? "Describe a change, or edit the fields below." : "Choose an example or describe your label. Put exact wording and QR data in quotes.")
                .foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                TextField(hasDraft ? "Add a border, or change the title to “Spares”" : "What should the label say?", text: $prompt, axis: .vertical)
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
                    Menu("More household examples") {
                        ForEach([LabelDescriptionExample.pantry, .linen, .workshop], id: \.self) { example in
                            Button(example.rawValue) {
                                prompt = example.prompt
                                problem = nil
                                focused = true
                            }
                        }
                    }.fixedSize()
                }
                .controlSize(.small).disabled(work != nil)
            }
            if !hasDraft, problem != nil, let source { Text(source.rawValue).font(.caption).foregroundStyle(.secondary) }
            if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if hasDraft {
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                    GridRow { Text("Title"); TextField("Title", text: $draft.title) }
                    GridRow { Text("Subtitle"); TextField("Optional", text: $draft.subtitle).accessibilityLabel("Subtitle") }
                    GridRow { Text("QR data"); TextField("Optional", text: $draft.qr).accessibilityLabel("QR data") }
                    GridRow {
                        Text("Icon")
                        HStack {
                            Button(draft.icon ?? "Choose Icon…") { showIcons = true }
                                .accessibilityLabel(draft.icon.map { "Change icon, " + $0 } ?? "Choose icon")
                                .popover(isPresented: $showIcons) {
                                    IconPicker(includeBrands: false) { name in
                                        draft.icon = name
                                        showIcons = false
                                    }
                                }
                            if draft.icon != nil { Button("Remove") { draft.icon = nil }.accessibilityLabel("Remove icon") }
                        }
                    }
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.vertical, .horizontal])
                        HStack {
                            Toggle("Border", isOn: $draft.style.framed)
                            Toggle("Centre text", isOn: $draft.style.centred)
                        }.toggleStyle(.checkbox)
                    }
                }
                .textFieldStyle(.roundedBorder).disabled(work != nil)
                if let preview {
                    switch preview {
                    case .success(let proof):
                        GeometryReader { geometry in
                            let scale = min(2, geometry.size.width / CGFloat(proof.result.bitmap.width),
                                            geometry.size.height / CGFloat(proof.result.bitmap.height))
                            DotsImage(bitmap: proof.result.bitmap, pointsPerDot: scale)
                                .border(.secondary.opacity(0.4))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .accessibilityLabel("Draft label preview")
                        }
                        .frame(height: 128)
                        if !proof.warnings.isEmpty {
                            Text(proof.warnings.joined(separator: "\n")).font(.callout).foregroundStyle(.red)
                        }
                    case .failure(let error):
                        Text(String(describing: error)).font(.callout).foregroundStyle(.red)
                    }
                }
                if let source { Text(source.rawValue).font(.caption).foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                if hasDraft && !original.elements.isEmpty {
                    Text("Undo restores the original layers.").font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                if hasDraft {
                    Button(original.elements.isEmpty ? "Use Draft" : "Replace Layers") {
                        guard case .success(let proof) = preview, proof.warnings.isEmpty else { return }
                        do { try apply(proof.template); dismiss() }
                        catch { problem = String(describing: error) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canApply(preview))
                } else {
                    if work != nil { ProgressView().controlSize(.small).accessibilityLabel("Creating draft") }
                    Button("Create Draft", action: generate)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canGenerate)
                }
            }
        }
        .padding(22).frame(minWidth: 480, idealWidth: 590, maxWidth: 640)
        .onAppear { focused = true }
        .onDisappear { work?.cancel() }
    }

    private var canGenerate: Bool {
        work == nil && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func canApply(_ preview: Result<Proof, Error>?) -> Bool {
        guard case .success(let proof) = preview else { return false }
        return proof.warnings.isEmpty && work == nil && prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
#endif
