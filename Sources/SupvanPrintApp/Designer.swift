#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI
import UniformTypeIdentifiers

// Label designer: a true-dot canvas over TemplateEditor (SupvanLabels), an
// inspector, and an icon picker. What the canvas shows is the Renderer's
// bitmap, so it is exactly what prints; dots the head can't print are tinted.

enum DesignerCanvasPage: String, CaseIterable, Identifiable {
    case edit = "Edit"
    case proof = "Proof"
    case compare = "Compare"
    var id: Self { self }
}

@MainActor
final class DesignerModel: ObservableObject {
    @Published var canvasPage = DesignerCanvasPage.edit
    @Published var editor = TemplateEditor(Template(name: "Untitled", lengthMM: 50, elements: [])) {
        didSet {
            if editor.template != oldValue.template { rerender() }
        }
    }
    /// Values for {{fields}}, for the preview and for "Add to queue".
    @Published var values: [String: String] = [:] { didSet { rerender() } }
    /// Opt-in private label mode: keeps field values, raster and QR content out of
    /// saved templates, queue, history, reminders and frame payload logs.
    @Published var sensitiveMode = false { didSet { rerender() } }
    @Published private(set) var bitmap = Bitmap(width: 400, height: 96, data: [UInt8](repeating: 0, count: 400 * 96))
    @Published private(set) var problems: [String] = []
    private var rendered = Result<RenderResult, Error>.failure(LabelError.template("The label preview is unavailable."))
    /// The instant behind the current preview, so a queued label and its reminder share one date.
    private(set) var renderedContext = LabelDateContext()
    @Published private(set) var originalProof: Bitmap?
    @Published var fileURL: URL?
    @Published private(set) var personalTemplateSlug: String?
    private(set) var documentID = UUID()
    struct DraftRequest: Identifiable {
        let id: UUID
        let original: Template
        let previewRecord: [String: String]
        let profile: ProtocolProfile
        let dateContext: LabelDateContext
        /// Words to draw ideas for when the sheet opens (Siri, Shortcuts, Services, supvanprint://describe).
        var ideasRequest: String? = nil
    }
    struct ScopedEditRequest: Identifiable {
        let id: UUID
        let original: Template
        let selectedIndices: IndexSet
        let previewRecord: [String: String]
        let profile: ProtocolProfile
        let dateContext: LabelDateContext
    }
    @Published var draftRequest: DraftRequest?
    @Published var showHouseholdKits = false
    @Published var scopedEditRequest: ScopedEditRequest?

    func beginDescription(ideasFor ideasRequest: String? = nil) {
        guard draftRequest == nil else { return }
        draftRequest = DraftRequest(
            id: documentID,
            original: template,
            previewRecord: previewRecord,
            profile: profile,
            dateContext: dateContext(),
            ideasRequest: ideasRequest
        )
    }

    func beginScopedEdit() {
        guard scopedEditRequest == nil else { return }
        scopedEditRequest = ScopedEditRequest(
            id: documentID,
            original: template,
            selectedIndices: editor.selectedIndices,
            previewRecord: previewRecord,
            profile: profile,
            dateContext: dateContext()
        )
    }

    private var baseline: Template?
    let templateLibrary: PersonalTemplateLibrary
    private let onLibraryChanged: @MainActor () -> Void
    private let confirmReplacement: @MainActor (String) -> DesignerSwitchChoice
    private let chooseSaveURL: @MainActor (String) -> URL?
    private let dateContext: @MainActor () -> LabelDateContext
    // Saving field values should not change the layout undo stack.
    private var savedFieldEdits: [String: String] = [:]
    // Persisted by hand: @AppStorage inside an ObservableObject does not publish changes.
    @Published var zoom = DesignerZoom(savedValue: UserDefaults.standard.integer(forKey: "designerZoom")) {
        didSet { UserDefaults.standard.set(zoom.savedValue, forKey: "designerZoom") }
    }
    @Published var snap = UserDefaults.standard.object(forKey: "designerSnap") as? Int ?? 1 {
        didSet { UserDefaults.standard.set(snap, forKey: "designerSnap"); editor.snap = snap }
    }
    @AppStorage("profile") var profileRaw = ProtocolProfile.eSeries.rawValue

    static var togglesLayerSelection: Bool {
        !NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty
    }

    var profile: ProtocolProfile { ProtocolProfile(rawValue: profileRaw) ?? .eSeries }
    var template: Template {
        editor.template.updatingSavedValues(with: savedFieldEdits)
    }

    private var documentToSave: Template {
        sensitiveMode ? template : template.updatingSavedValues(with: values)
    }

    var hasUnsavedChanges: Bool { documentToSave != baseline }

    var sensitiveDetection: SensitiveLabel.Detection? {
        guard !sensitiveMode else { return nil }
        var texts: [String] = []
        var qrData: [String] = []
        for el in template.elements {
            switch el {
            case .text(let t) where t.dateField == nil: texts.append(t.text)
            case .qr(let q): qrData.append(q.data)
            default: break
            }
        }
        return SensitiveLabel.detectSensitivePattern(
            text: texts.joined(separator: "\n"),
            qr: qrData.first,
            fields: values,
            templateName: template.name
        )
    }

    init(templateLibrary: PersonalTemplateLibrary = .applicationDefault,
         onLibraryChanged: @escaping @MainActor () -> Void = {},
         confirmReplacement: @escaping @MainActor (String) -> DesignerSwitchChoice = { DesignerSwitchChoice.ask(for: $0) },
         chooseSaveURL: @escaping @MainActor (String) -> URL? = { name in
             let panel = NSSavePanel()
             panel.allowedContentTypes = [.json]
             panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-") + ".json"
             return panel.runModal() == .OK ? panel.url : nil
         },
         dateContext: @escaping @MainActor () -> LabelDateContext = { .init() }) {
        self.templateLibrary = templateLibrary
        self.onLibraryChanged = onLibraryChanged
        self.confirmReplacement = confirmReplacement
        self.chooseSaveURL = chooseSaveURL
        self.dateContext = dateContext
        editor.snap = snap
        load(StarterTemplates.named("asset-tag-qr") ?? editor.template)
    }

    var designValues: [String: String] {
        (template.sample ?? [:]).merging(template.savedValues ?? [:]) { _, saved in saved }.merging(values) { _, typed in typed }
    }

    /// Preview fields use typed values, then saved values, then examples.
    var previewRecord: [String: String] {
        let t = template
        var r: [String: String] = [:]
        for f in t.fields { r[f] = values[f] ?? t.savedValues?[f] ?? t.sample?[f] ?? "[\(f)]" }
        return r
    }

    func bounds(at index: Int) -> DotRect { editor.bounds(at: index, record: previewRecord) }

    var outOfBounds: [Int] { editor.outOfBounds(record: previewRecord) }

    func rerender() {
        let template = template
        let record = previewRecord
        do {
            let context = dateContext()
            let r = try Renderer.render(template, record: record, dateContext: context, redactWarnings: sensitiveMode)
            renderedContext = context
            rendered = .success(r)
            bitmap = r.bitmap
            let otherBoundsWarnings = editor.outOfBounds(record: record).compactMap { index -> String? in
                let element = template.elements[index]
                if case .image = element { return nil }
                return "\(element.kindName) \(index + 1) runs off the label"
            }
            problems = r.warnings + LabelLayout(labelLengthMM: template.lengthMM, profile: profile).warnings(for: r.bitmap)
                + otherBoundsWarnings
        } catch {
            rendered = .failure(error)
            problems = ["\(error)"]
        }
    }

    func renderedPreview() throws -> RenderResult { try rendered.get() }

    /// Install a validated document. Interactive entry points go through replace.
    func load(_ t: Template, url: URL? = nil, personalSlug: String? = nil) {
        baseline = t
        documentID = UUID()
        savedFieldEdits = [:]
        editor.load(t)
        values = [:]
        sensitiveMode = false
        fileURL = url
        personalTemplateSlug = personalSlug ?? url.flatMap { templateLibrary.slug(forFileURL: $0) }
        originalProof = try? renderedPreview().bitmap
    }

    func applyDescription(_ draft: Template, replacing original: Template, document: UUID) throws {
        guard documentID == document, template == original else {
            throw LabelError.template("The open label changed. Reopen Describe a Label to use its current size and layers.")
        }
        editor.edit { $0.elements = draft.elements }
    }

    /// Apply a non-destructive scoped edit as one undo step, preserving selection and unrelated layers.
    func applyScopedEdit(_ edited: Template, replacing original: Template, document: UUID) throws {
        guard documentID == document, template == original else {
            throw LabelError.template("The open label changed. Reopen Scoped Draft Edit to use its current layers.")
        }
        editor.edit { current in
            current.lengthMM = edited.lengthMM
            current.elements = edited.elements
        }
    }

    func add(_ kind: String, iconName: String? = nil) {
        let b = editor.selection.map { bounds(at: $0) }
        let x = min(max(0, (b.map { $0.x + 8 } ?? 8)), max(0, template.widthDots - 40))
        guard var e = Template.Element.new(kind, x: x, y: b.map { min($0.y + 8, 48) } ?? 8) else { return }
        if let iconName, case .icon(var icon) = e {
            icon.name = iconName
            e = .icon(icon)
        }
        if case .text(var date) = e, date.dateField != nil {
            date.w = min(date.w, template.widthDots - date.x)
            date.y = min(date.y, max(0, template.heightDots - date.h))
            date.h = min(date.h, template.heightDots - date.y)
            e = .text(date)
        }
        editor.add(e)
    }

    /// Insert a row of monochrome rating marks (and optional translated text) in one undoable edit.
    func insertRatingMarks(icons: [String], text: String? = nil, size: Int = 24, spacing: Int = 4, invert: Bool = false) {
        let valid = icons.filter { Icons.find($0) != nil }
        guard !valid.isEmpty else { return }
        let hasText = !(text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        if let problem = RatingMarksSheet.fitProblem(template: template, count: valid.count, size: size,
                                                    spacing: spacing, hasText: hasText) {
            problems = [problem]
            return
        }
        let row = MonochromeMarks.rowDimensions(count: valid.count, size: size, spacing: spacing)
        let selectionBounds = editor.selection.map { bounds(at: $0) }
        let preferredY = selectionBounds.map { min($0.y + 8, max(0, template.heightDots - row.height)) }
            ?? max(0, (template.heightDots - row.height) / 2)
        let cleanedText = text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if cleanedText.isEmpty {
            let preferredX = selectionBounds.map { $0.x + 8 } ?? 8
            let x = max(0, min(preferredX, max(0, template.widthDots - row.width)))
            editor.insertMonochromeMarks(valid, size: size, spacing: spacing, x: x, y: preferredY, invert: invert)
        } else {
            let textH = max(row.height, min(40, template.heightDots - 16))
            let textY = max(0, min(preferredY, template.heightDots - textH))
            let availableW = max(40, template.widthDots - 16 - row.width - spacing)
            let textW = min(200, availableW)
            let textElement: Template.Element = .text(.init(x: 8, y: textY, w: textW, h: textH,
                                                            text: cleanedText, size: min(32, textH),
                                                            weight: .bold, fit: true, invert: invert ? true : nil))
            let markX = min(8 + textW + spacing, max(0, template.widthDots - row.width))
            let markY = textY + max(0, (textH - row.height) / 2)
            let markElements = MonochromeMarks.rowElements(icons: valid, size: size, spacing: spacing,
                                                           x: markX, y: markY, invert: invert)
            editor.add([textElement] + markElements)
        }
    }

    func reportClipboardProblem(_ error: Error) { problems = ["\(error)"] }

    // MARK: Files

    func importImage(threshold: Int) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .bmp, .gif, .tiff]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let maximumSize = (Template.Element.Image.maximumWidth, Template.Element.Image.maximumHeight)
            let bitmap = try ImageLoader.load(url, threshold: UInt8(clamping: threshold), maximumSize: maximumSize).bitmap
            let x = max(0, min(8, template.widthDots - bitmap.width))
            let y = max(0, min(8, template.heightDots - bitmap.height))
            editor.add(.image(.init(x: x, y: y, bitmap: PackedBitmap(bitmap))))
        } catch { problems = ["\(error)"] }
    }

    /// Place shaped text (already embedded dots) as an ordinary image layer, left-aligned and vertically centred.
    func addTextArtwork(_ bitmap: Bitmap) {
        let x = max(0, min(8, template.widthDots - bitmap.width))
        let y = max(0, (template.heightDots - bitmap.height) / 2)
        editor.add(.image(.init(x: x, y: y, bitmap: PackedBitmap(bitmap))))
    }

    func open() {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.json]
        guard p.runModal() == .OK, let u = p.url else { return }
        openTemplate(u.path)
    }

    /// Resolve a personal id (`my:<slug>`), file or starter before asking the user to leave their draft.
    func openTemplate(_ reference: String) {
        do {
            if let personal = try templateLibrary.resolve(reference) {
                replace(with: personal.template, url: personal.fileURL, personalSlug: personal.slug)
                return
            }
            let template = try Template.load(reference, library: templateLibrary)
            let url = URL(fileURLWithPath: (reference as NSString).expandingTildeInPath)
            let resolvedURL = FileManager.default.fileExists(atPath: url.path) ? url : nil
            replace(with: template, url: resolvedURL)
        } catch { problems = ["Could not open \(reference): \(error)"] }
    }

    func replace(with destination: Template, url: URL? = nil, personalSlug: String? = nil) {
        let choice = prepareToClose()
        guard choice != .cancel else { return }
        if choice == .save, let url, let fileURL, let baseline,
           url.standardizedFileURL.resolvingSymlinksInPath() == fileURL.standardizedFileURL.resolvingSymlinksInPath() {
            load(baseline, url: url, personalSlug: personalSlug ?? personalTemplateSlug)
            return
        }
        load(destination, url: url, personalSlug: personalSlug)
    }

    /// A cancelled dialog or unsuccessful save keeps the current document open.
    func prepareToClose() -> DesignerSwitchChoice {
        guard hasUnsavedChanges else { return .discard }
        let id = documentID
        let choice = confirmReplacement(fileURL?.lastPathComponent ?? template.name)
        guard id == documentID else { return .cancel }
        if choice == .save, !save() { return .cancel }
        return choice
    }

    @discardableResult
    func save(asNew: Bool = false) -> Bool {
        let currentID = documentID
        let url = (asNew ? nil : fileURL) ?? chooseSaveURL(template.name)
        guard let url, documentID == currentID else { return false }
        do {
            let saved = documentToSave
            try saved.encoded().write(to: url, options: .atomic)
            if !sensitiveMode {
                savedFieldEdits.merge(values) { _, typed in typed }
            }
            baseline = saved
            originalProof = try? renderedPreview().bitmap
            fileURL = url
            personalTemplateSlug = templateLibrary.slug(forFileURL: url)
            if personalTemplateSlug != nil { onLibraryChanged() }
            return true
        } catch {
            problems = ["Could not save \(url.lastPathComponent): \(error)"]
            return false
        }
    }

    @discardableResult
    func saveToPersonalLibrary(name: String? = nil, slug: String? = nil, tags: [String]? = nil,
                               pinned: Bool? = nil, overwrite: Bool = true) throws -> PersonalTemplate {
        var toSave = documentToSave
        if let name {
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw LabelError.template("Template name cannot be empty.") }
            toSave.name = trimmed
        }
        let saved = try templateLibrary.save(toSave, slug: slug, tags: tags, pinned: pinned, overwrite: overwrite)
        if editor.template.name != saved.template.name {
            editor.setTemplate { $0.name = saved.template.name }
        }
        if !sensitiveMode {
            savedFieldEdits.merge(values) { _, typed in typed }
        }
        baseline = saved.template
        fileURL = saved.fileURL
        personalTemplateSlug = saved.slug
        onLibraryChanged()
        return saved
    }

    func didRenamePersonalTemplate(from oldSlug: String, to renamed: PersonalTemplate) {
        guard personalTemplateSlug == oldSlug else { return }
        if editor.template.name != renamed.template.name {
            editor.setTemplate { $0.name = renamed.template.name }
        }
        fileURL = renamed.fileURL
        personalTemplateSlug = renamed.slug
        if baseline != nil { baseline?.name = renamed.template.name }
    }

    func didDeletePersonalTemplate(slug: String) {
        guard personalTemplateSlug == slug else { return }
        personalTemplateSlug = nil
        fileURL = nil
    }

    /// Stage the approved canvas render once all required fields have values.
    func addToQueue(_ app: AppModel) {
        let template = template
        let rec = designValues
        let isSensitive = sensitiveMode
        do {
            let missing = template.fields.filter { rec[$0] == nil }
            guard missing.isEmpty else { throw LabelError.missingFields(missing) }
            let r = try renderedPreview()
            let reminder = isSensitive ? nil : try template.expiryReminder(record: rec, dateContext: renderedContext)
            let name = isSensitive ? SensitiveLabel.redactedDisplayName : template.name
            app.add(designed: [(name: name, bitmap: r.bitmap, warnings: r.warnings, copies: nil)],
                    requiredTape: template.tapeHint,
                    reminders: [reminder],
                    sensitive: isSensitive)
            app.workspacePage = .queue
        } catch { problems = ["\(error)"] }
    }

    /// Print the current Designer label directly in Private mode without touching the queue,
    /// history, reminders, template saved values, or frame payload logs.
    func printPrivately(using app: AppModel) async -> String? {
        let template = template
        let rec = designValues
        do {
            let missing = template.fields.filter { rec[$0] == nil }
            guard missing.isEmpty else { throw LabelError.missingFields(missing) }
            let r = try Renderer.render(template, record: rec, dateContext: renderedContext, redactWarnings: true)
            return await app.printNow(r.bitmap, lengthMM: template.lengthMM, requiredTape: template.tapeHint,
                                      name: SensitiveLabel.redactedDisplayName, sensitive: true)
        } catch {
            return "\(error)"
        }
    }

    /// Saved column choices and spreadsheet jobs are keyed by the file, starter or document being designed.
    var spreadsheetTemplateID: String {
        fileURL?.standardizedFileURL.path
            ?? StarterTemplates.all.first { $0.template == template }?.id
            ?? documentID.uuidString
    }

    /// Select the source file. Import review owns all changes before confirmation.
    func chooseSpreadsheet() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .tabSeparatedText, UTType(filenameExtension: "xlsx") ?? .data]
        return panel.runModal() == .OK ? panel.url : nil
    }
}

struct DesignerView: View {
    private struct SpreadsheetJobRequest: Identifiable {
        let id = UUID()
        /// A sheet already chosen in the one-off review; nil opens the job list.
        let file: URL?
        let templateID: String
        let template: Template
        let values: [String: String]
        let profile: ProtocolProfile
        let dateContext = LabelDateContext()
    }

    private struct SpreadsheetReview: Identifiable {
        let id = UUID()
        let file: URL
        let templateID: String
        let dateContext = LabelDateContext()
        let template: Template
        let values: [String: String]
        let profile: ProtocolProfile
    }

    @EnvironmentObject var app: AppModel

    @ObservedObject var m: DesignerModel
    @State private var showIcons = false
    @State private var showStamps = false
    @StateObject private var stamps = StampEditorModel()
    @State private var showRatingMarks = false
    @State private var showSeries = false
    @State private var showScanProof = false
    @State private var showScanBack = false
    @State private var pendingFormReference: String?
    @State private var showTemplateLibrary = false
    @State private var libraryBackupAction: TemplateLibrarySheet.BackupAction?
    @State private var showSaveToLibrary = false
    @State private var showTextArtwork = false
    @State private var spreadsheetReview: SpreadsheetReview?
    @State private var jobRequest: SpreadsheetJobRequest?
    @FocusState private var canvasFocused: Bool

    private func addLayer(_ kind: String) {
        m.canvasPage = .edit
        m.add(kind)
        canvasFocused = true
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                DesignCanvas(m: m, substrate: $app.proofSubstrate, focused: $canvasFocused)
                if m.canvasPage != .proof || !m.problems.isEmpty {
                    Divider()
                    ProblemBar(problems: m.problems)
                }
            }
            .frame(minWidth: 520)
            if m.canvasPage != .proof {
                Inspector(m: m, focusCanvas: { canvasFocused = true })
                    .frame(minWidth: 280, idealWidth: 300, maxWidth: 380)
            }
        }
        .defaultFocus($canvasFocused, true)
        .onChange(of: app.pendingTemplate, initial: true) { _, _ in app.openPendingTemplate() }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Menu {
                    Button("New 50 mm label") { m.replace(with: Template(name: "Untitled", lengthMM: 50, elements: [])) }
                    Divider()
                    Button("Browse Template Library…") { showTemplateLibrary = true }
                    Button("Save to My Templates…") { showSaveToLibrary = true }
                    Button("Export Library Backup…") { libraryBackupAction = .export; showTemplateLibrary = true }
                    Button("Restore from Backup…") { libraryBackupAction = .restore; showTemplateLibrary = true }
                    Button("Fill and Print Form…") { app.openFormStation(template: m.personalTemplateSlug.map { PersonalTemplate.namespacePrefix + $0 }) }
                    Button("Patch Panel Strip…") { app.openPatchPanelStrip() }
                    PersonalTemplatesMenuSection(store: app.personalTemplates) { slug in
                        m.openTemplate(PersonalTemplate.namespacePrefix + slug)
                    }
                    Divider()
                    ForEach(StarterTemplates.all, id: \.id) { s in
                        Button(s.template.name) { m.replace(with: s.template) }
                    }
                } label: { Label("Templates", systemImage: "square.grid.2x2").labelStyle(.titleAndIcon) }
                .accessibilityLabel("Templates")
                Button { m.open() } label: { Label("Open", systemImage: "folder") }
                Button { m.save() } label: { Label("Save", systemImage: "square.and.arrow.down") }
                    .keyboardShortcut("s")
            }
            ToolbarItemGroup {
                Menu {
                    Button { addLayer("text") } label: { Label("Text", systemImage: "textformat") }
                    Button { addLayer("date") } label: { Label("Date", systemImage: "calendar") }
                    Button { m.importImage(threshold: app.threshold); canvasFocused = true } label: { Label("Image…", systemImage: "photo") }
                    Button { showTextArtwork = true } label: { Label("Text as Artwork…", systemImage: "textformat.abc") }
                        .help("Draw text in any script the Mac's fonts cover as printer dots")
                    Button { showIcons = true } label: { Label("Icon…", systemImage: "star.square") }
                    Button { showStamps = true } label: { Label("Stamp…", systemImage: "pencil.and.scribble") }
                    Button { showRatingMarks = true } label: { Label("Rating Marks…", systemImage: "flame") }
                    Divider()
                    Button { addLayer("qr") } label: { Label("QR Code", systemImage: "qrcode") }
                    Button { addLayer("barcode") } label: { Label("Barcode", systemImage: "barcode") }
                    Divider()
                    Button { addLayer("box") } label: { Label("Box", systemImage: "rectangle") }
                    Button { addLayer("line") } label: { Label("Line", systemImage: "line.diagonal") }
                    Menu {
                        ForEach(Template.Element.Frame.Style.allCases, id: \.self) { style in
                            Button(style.displayName) { m.addFrame(style); canvasFocused = true }
                        }
                    } label: { Label("Frame", systemImage: "square.dashed") }
                } label: {
                    Label("Add Layer", systemImage: "plus").labelStyle(.titleAndIcon)
                }
                .help("Add a layer to the label")
                .popover(isPresented: $showIcons) {
                    IconPicker { name in
                        m.add("icon", iconName: name)
                        showIcons = false
                        canvasFocused = true
                    }
                }
                Divider()
                Button { m.beginScopedEdit() } label: { Label("Edit Selection", systemImage: "slider.horizontal.3").labelStyle(.titleAndIcon) }
                    .help("Edit selected layers non-destructively with preview and undo")
                    .disabled(m.template.elements.isEmpty)
                Divider()
                Button { m.editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                    .keyboardShortcut("z").disabled(!m.editor.canUndo)
                Button { m.editor.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                    .keyboardShortcut("z", modifiers: [.command, .shift]).disabled(!m.editor.canRedo)
                Button { showScanProof = true } label: { Label("Scan Proof", systemImage: "qrcode.viewfinder") }
                    .help("Check QR and barcode scanability on rendered printer dots")
                    .popover(isPresented: $showScanProof) {
                        ScanProofView(template: m.template, record: m.previewRecord, profile: m.profile)
                    }
                Button { showScanBack = true } label: { Label("Scan Back", systemImage: "doc.viewfinder") }
                    .help("Compare a local photo of a printed label or reference strip against its reference dots")
                Divider()
                Button { m.canvasPage = .proof } label: { Label("Proof", systemImage: "ruler").labelStyle(.titleAndIcon) }
                    .keyboardShortcut("0")
                    .accessibilityLabel("Proof")
                    .help("Check the label at actual size on this display and on simulated tape (Command-0)")
                Divider()
                Menu {
                    Button(m.sensitiveMode ? "This label (Private, Session Only)" : "This label") { m.addToQueue(app) }
                    Button("Numbered series…") { showSeries = true }
                    Button("Household kits…") { m.showHouseholdKits = true }
                    Button("From copied table (TSV)…") { app.openTablePasteFromClipboard() }
                    Button("One per row of a CSV or Excel file…") {
                        guard let file = m.chooseSpreadsheet() else { return }
                        spreadsheetReview = SpreadsheetReview(file: file, templateID: m.spreadsheetTemplateID, template: m.template,
                                                              values: m.values, profile: m.profile)
                    }
                    Button("Re-usable spreadsheet job…") {
                        jobRequest = SpreadsheetJobRequest(file: nil, templateID: m.spreadsheetTemplateID, template: m.template,
                                                           values: m.values, profile: m.profile)
                    }.disabled(m.sensitiveMode)
                } label: { Label("Add to Queue", systemImage: "tray.and.arrow.down").labelStyle(.titleAndIcon) }
                .accessibilityLabel("Add to Queue")
            }
        }
        .sheet(item: $m.draftRequest) { request in
            DescribeLabelView(original: request.original, profile: request.profile,
                              previewRecord: request.previewRecord, dateContext: request.dateContext,
                              initialIdeasRequest: request.ideasRequest) { draft in
                try m.applyDescription(draft, replacing: request.original, document: request.id)
                canvasFocused = true
            }
        }
        .sheet(item: $m.scopedEditRequest) { request in
            ScopedDraftEditView(original: request.original, selectedIndices: request.selectedIndices,
                                previewRecord: request.previewRecord, profile: request.profile,
                                dateContext: request.dateContext) { edited in
                try m.applyScopedEdit(edited, replacing: request.original, document: request.id)
                canvasFocused = true
            }
        }
        .sheet(isPresented: $showTemplateLibrary, onDismiss: {
            libraryBackupAction = nil
            if let reference = pendingFormReference {
                pendingFormReference = nil
                app.openFormStation(template: reference)
            }
        }) {
            TemplateLibrarySheet(store: app.personalTemplates, designer: m, stamps: stamps, initialAction: libraryBackupAction) { reference in pendingFormReference = reference }
        }
        .sheet(isPresented: $showSaveToLibrary) {
            SavePersonalTemplateSheet(store: app.personalTemplates, designer: m)
        }
        .sheet(isPresented: $showStamps) {
            StampEditorView(model: stamps, insert: { dots in
                m.insertStamp(dots)
                showStamps = false
                canvasFocused = true
            }, close: { showStamps = false })
        }
        .sheet(isPresented: $showRatingMarks) {
            RatingMarksSheet(template: m.template) { icons, text, size, spacing, invert in
                m.insertRatingMarks(icons: icons, text: text, size: size, spacing: spacing, invert: invert)
                canvasFocused = true
            }
        }
        .sheet(isPresented: $showScanBack) {
            let currentTarget = try? ScanBackTarget.fromTemplate(m.template, record: m.previewRecord,
                                                                 dateContext: m.renderedContext, profile: m.profile)
            ScanBackView(app: app, designerTarget: currentTarget,
                         initialSource: currentTarget != nil ? .currentDesign : .guidedStrip)
        }
        .sheet(isPresented: $showTextArtwork) {
            TextArtworkSheet { bitmap in
                m.addTextArtwork(bitmap)
                canvasFocused = true
            }
        }
        .sheet(isPresented: $showSeries) {
            NumberedLabelsView(template: m.template, values: m.designValues, profile: m.profile, gapMM: app.estimatedGapMM) { labels in
                app.add(rendered: labels, requiredTape: m.template.tapeHint, sensitive: m.sensitiveMode)
                app.workspacePage = .queue
            }
        }
        .sheet(isPresented: $m.showHouseholdKits) {
            HouseholdKitsView(profile: m.profile, gapMM: app.estimatedGapMM) { labels, tape in
                app.add(rendered: labels, requiredTape: tape, sensitive: m.sensitiveMode)
                app.workspacePage = .queue
            }
        }
        .sheet(item: $spreadsheetReview) { request in
            BatchImportView(url: request.file, templateID: request.templateID, template: request.template, values: request.values,
                            profile: request.profile, dateContext: request.dateContext, defaultCopies: app.copies, gapMM: app.estimatedGapMM,
                            reuseAsJob: m.sensitiveMode ? nil : { file in
                                // One sheet at a time: close the one-off review, then open the job window on the same file.
                                spreadsheetReview = nil
                                DispatchQueue.main.async {
                                    jobRequest = SpreadsheetJobRequest(file: file, templateID: request.templateID, template: request.template,
                                                                       values: request.values, profile: request.profile)
                                }
                            }) { labels in
                app.add(rendered: labels, requiredTape: request.template.tapeHint, sensitive: m.sensitiveMode)
                app.workspacePage = .queue
            }
        }
        .sheet(item: $jobRequest) { request in
            SpreadsheetJobView(context: .init(templateID: request.templateID, template: request.template, values: request.values,
                                              dateContext: request.dateContext, defaultCopies: app.copies, gapMM: app.estimatedGapMM),
                               profile: request.profile, history: { app.history }, initialFile: request.file,
                               chooseFile: { m.chooseSpreadsheet() }) { labels in
                app.add(rendered: labels, requiredTape: request.template.tapeHint, sensitive: m.sensitiveMode)
                app.workspacePage = .queue
            }
        }
        .navigationTitle(m.fileURL?.lastPathComponent ?? m.template.name)

    }
}

/// The original zoom preference stores a manual integer. Zero (including an
/// absent preference) fits the label to the space remaining around the canvas.
enum DesignerZoom: Hashable {
    case fit
    case multiple(Int)

    static let canvasPadding: CGFloat = 24

    init(savedValue: Int) {
        self = (1...12).contains(savedValue) ? .multiple(savedValue) : .fit
    }

    var savedValue: Int {
        switch self {
        case .fit: return 0
        case .multiple(let value): return value
        }
    }

    func pointsPerDot(width: Int, height: Int, viewport: CGSize) -> CGFloat {
        switch self {
        case .multiple(let value):
            return CGFloat(value)
        case .fit:
            let availableWidth = max(1, viewport.width - 2 * Self.canvasPadding)
            let availableHeight = max(1, viewport.height - 2 * Self.canvasPadding)
            return min(availableWidth / CGFloat(width), availableHeight / CGFloat(height), 12)
        }
    }
}

/// The design raster, selection outlines and pointer all use the same display scale.
struct DesignCanvas: View {
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguishShapes
    @Environment(\.colorSchemeContrast) private var contrast
    @ObservedObject var m: DesignerModel
    @Binding var substrate: PaperSubstrate
    @FocusState.Binding var focused: Bool
    @State private var pointer: PointerInteraction?

    private struct PointerInteraction {
        let layer: Int?
        let togglesSelection: Bool
        var didDrag = false
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Designer canvas", selection: $m.canvasPage) {
                    ForEach(DesignerCanvasPage.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if m.sensitiveMode {
                    Label("Private mode", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .help(SensitiveLabel.scopeSummary)
                }
                Text(m.template.name).font(.headline).lineLimit(1)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            Divider()
            if m.canvasPage == .proof {
                DesignerProofView(m: m, substrate: $substrate)
                    .onExitCommand { m.canvasPage = .edit }
            } else if m.canvasPage == .compare {
                if let original = m.originalProof, let current = try? m.renderedPreview().bitmap {
                    DesignerProofPicker(original: original, current: current, isSaved: m.fileURL != nil,
                                        layout: LabelLayout(labelLengthMM: m.template.lengthMM, profile: m.profile))
                } else {
                    ContentUnavailableView("Proof unavailable", systemImage: "rectangle.on.rectangle",
                                           description: Text("Resolve the rendering warnings to compare the artwork."))
                }
            } else {
                GeometryReader { viewport in
                    let scale = m.zoom.pointsPerDot(width: m.bitmap.width, height: m.bitmap.height, viewport: viewport.size)
                    ScrollView([.horizontal, .vertical]) {
                        label(at: scale)
                            .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                            .overlay(alignment: .topLeading) {
                                LabelMillimetreRuler(widthDots: m.bitmap.width, zoom: scale)
                                    .frame(width: CGFloat(m.bitmap.width) * scale, height: 19)
                                    .offset(y: -21)
                                    .allowsHitTesting(false).accessibilityHidden(true)
                            }
                            .padding(DesignerZoom.canvasPadding)
                            .frame(minWidth: viewport.size.width, minHeight: viewport.size.height)
                    }
                }
                .background {
                    Color(nsColor: .controlBackgroundColor).onTapGesture {
                        m.editor.select(nil)
                        focused = true
                    }
                }
                .focusable()
                .focused($focused)
                .overlay {
                    if focused {
                        RoundedRectangle(cornerRadius: 3)
                            .strokeBorder(Color.accentColor, lineWidth: contrast == .increased ? 3 : 1.5)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .focusEffectDisabled()
                .onCommand(#selector(NSResponder.selectAll(_:))) {
                    m.editor.selectAll()
                }
                .onCopyCommand(perform: copyAction)
                .onPasteCommand(of: [DesignerModel.layerType]) { (providers: [NSItemProvider]) in
                    if let provider = providers.first { m.pasteLayers(from: provider) }
                }
                .onKeyPress(phases: [.down, .repeat]) { press in
                    let step = press.modifiers.contains(.shift) ? 8 : 1
                    if [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(press.key) {
                        let modifiers = press.modifiers.intersection([.command, .control, .option, .shift])
                        guard !modifiers.contains(.command), !modifiers.contains(.control) else { return .ignored }
                        if modifiers.contains(.option) {
                            let horizontal = press.key == .leftArrow || press.key == .rightArrow
                            let negative = press.key == .leftArrow || press.key == .upArrow
                            return m.editor.resizeSelectedLayer(horizontal: horizontal, step: negative ? -step : step)
                                ? .handled : .ignored
                        }
                    }
                    switch press.key {
                    case "[" where press.modifiers.isEmpty: m.editor.selectAdjacentLayer(forward: false)
                    case "]" where press.modifiers.isEmpty: m.editor.selectAdjacentLayer(forward: true)
                    case .leftArrow: m.editor.nudge(dx: -step, dy: 0)
                    case .rightArrow: m.editor.nudge(dx: step, dy: 0)
                    case .upArrow: m.editor.nudge(dx: 0, dy: -step)
                    case .downArrow: m.editor.nudge(dx: 0, dy: step)
                    case .delete, .deleteForward: m.editor.deleteSelection()
                    case .escape: m.editor.select(nil)
                    default:
                        if press.characters == "d" && press.modifiers.contains(.command) { m.editor.duplicateSelection() } else { return .ignored }
                    }
                    return .handled
                }
                HStack {
                    Menu {
                        Button("Copy Layers") { m.copyLayers() }.disabled(m.editor.selectedIndices.isEmpty)
                        Button("Paste Layers") { m.pasteLayers(); focused = true }
                    } label: { Label("Layer clipboard", systemImage: "clipboard") }
                    .menuStyle(.borderlessButton).labelStyle(.iconOnly).fixedSize()
                    .help("Copy or paste layers")
                    Picker("Snap", selection: $m.snap) {
                        Text("1 dot").tag(1)
                        Text("1 mm").tag(8)
                    }
                    .pickerStyle(.segmented).frame(width: 150)
                    Spacer()
                    ViewThatFits(in: .horizontal) {
                        Text("\(m.template.lengthMM) mm · \(m.bitmap.width) × \(m.bitmap.height) dots")
                        Text("\(m.template.lengthMM) mm")
                    }
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("\(m.bitmap.width) × \(m.bitmap.height) printer dots")
                    Spacer()
                    Picker("Zoom", selection: $m.zoom) {
                        Text("Fit to Window").tag(DesignerZoom.fit)
                        Divider()
                        ForEach(1...12, id: \.self) { value in
                            Text("\(value)×").tag(DesignerZoom.multiple(value))
                        }
                    }
                    .labelsHidden().fixedSize()
                    .accessibilityLabel("Canvas zoom")
                    .help("Fit the whole label or choose a fixed zoom")
                }
                .padding(8)
            }
        }
        .onChange(of: m.documentID) { _, _ in m.canvasPage = .edit }
    }

    private func label(at z: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            DotsImage(bitmap: m.bitmap, pointsPerDot: z)
            UnprintableBands(profile: m.profile, heightDots: m.bitmap.height, zoom: z)
            if z >= 6 { DotGrid(widthDots: m.bitmap.width, heightDots: m.bitmap.height, zoom: z) }
            ForEach(m.outOfBounds, id: \.self) { i in
                let path = outline(m.bounds(at: i), z: z)
                if distinguishShapes || contrast == .increased {
                    path.stroke(.white, lineWidth: 4)
                    path.stroke(.black, style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                } else {
                    path.stroke(.orange, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            ForEach(Array(m.editor.selectedIndices), id: \.self) { index in
                outline(m.bounds(at: index), z: z).stroke(Color.accentColor, lineWidth: 2)
            }
            if let index = m.editor.selection {
                let b = m.bounds(at: index)
                Text("\(b.x), \(b.y)  \(b.w) x \(b.h)")
                    .font(.caption2.monospacedDigit()).padding(.horizontal, 4).background(.thinMaterial, in: Capsule())
                    .offset(x: CGFloat(b.x) * z, y: max(0, CGFloat(b.y) * z - 18))
            }
        }
        .frame(width: CGFloat(m.bitmap.width) * z, height: CGFloat(m.bitmap.height) * z)
        .border(Color.secondary.opacity(0.4))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { updatePointer($0, zoom: z) }
            .onEnded { gesture in
                updatePointer(gesture, zoom: z)
                if pointer?.didDrag == true {
                    m.editor.endDrag()
                } else if let pointer {
                    m.editor.select(pointer.layer, toggling: pointer.togglesSelection)
                }
                pointer = nil
            })
    }

    private var copyAction: (() -> [NSItemProvider])? {
        guard !m.editor.selectedIndices.isEmpty else { return nil }
        return { m.layerProviders() }
    }

    private func updatePointer(_ gesture: DragGesture.Value, zoom: CGFloat) {
        if pointer == nil {
            let start = gesture.startLocation
            let layer = m.editor.hit(x: Int(start.x / zoom), y: Int(start.y / zoom), record: m.previewRecord)
            let togglesSelection = DesignerModel.togglesLayerSelection
            pointer = PointerInteraction(layer: layer, togglesSelection: togglesSelection)
            focused = true
        }

        guard let pointer, let layer = pointer.layer, !pointer.togglesSelection else { return }
        let dx = Int((gesture.translation.width / zoom).rounded())
        let dy = Int((gesture.translation.height / zoom).rounded())
        if !pointer.didDrag {
            guard dx != 0 || dy != 0 else { return }
            if !m.editor.selectedIndices.contains(layer) { m.editor.select(layer) }
            self.pointer?.didDrag = true
            m.editor.beginDrag(record: m.previewRecord)
        }
        m.editor.drag(dx: dx, dy: dy)
    }

    func outline(_ b: DotRect, z: CGFloat) -> Path {
        Path(CGRect(x: CGFloat(b.x) * z, y: CGFloat(b.y) * z, width: CGFloat(b.w) * z, height: CGFloat(b.h) * z))
    }
}

/// Tinted bands follow the measured printable area of the selected profile.
struct UnprintableBands: View {
    let profile: ProtocolProfile
    let heightDots: Int
    let zoom: CGFloat

    var body: some View {
        SwiftUI.Canvas { ctx, size in
            let loss = profile.edgeLoss
            let left = CGFloat(loss.left) * zoom, right = CGFloat(loss.right) * zoom
            let leadingRows = (headDots - heightDots) / 2
            let top = CGFloat(max(0, loss.top - leadingRows)) * zoom
            let bottom = CGFloat(max(0, loss.bottom - (headDots - heightDots - leadingRows))) * zoom
            var bands = Path()
            for rect in [CGRect(x: 0, y: 0, width: left, height: size.height),
                         CGRect(x: size.width - right, y: 0, width: right, height: size.height),
                         CGRect(x: 0, y: 0, width: size.width, height: top),
                         CGRect(x: 0, y: size.height - bottom, width: size.width, height: bottom)] where !rect.isEmpty {
                bands.addRect(rect)
            }
            ctx.clip(to: bands)
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.red.opacity(0.22)))
            var hatching = Path()
            for x in stride(from: -size.height, through: size.width, by: 6) {
                hatching.move(to: CGPoint(x: x, y: size.height))
                hatching.addLine(to: CGPoint(x: x + size.height, y: 0))
            }
            ctx.stroke(hatching, with: .color(.black.opacity(0.65)), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

/// Faint lines between dots, with a stronger line every millimetre.
struct DotGrid: View {
    let widthDots: Int, heightDots: Int
    let zoom: CGFloat

    var body: some View {
        SwiftUI.Canvas { ctx, size in
            for x in 0...widthDots {
                let p = Path { $0.move(to: CGPoint(x: CGFloat(x) * zoom, y: 0)); $0.addLine(to: CGPoint(x: CGFloat(x) * zoom, y: size.height)) }
                ctx.stroke(p, with: .color(.gray.opacity(x % dotsPerMM == 0 ? 0.35 : 0.12)), lineWidth: 0.5)
            }
            for y in 0...heightDots {
                let p = Path { $0.move(to: CGPoint(x: 0, y: CGFloat(y) * zoom)); $0.addLine(to: CGPoint(x: size.width, y: CGFloat(y) * zoom)) }
                ctx.stroke(p, with: .color(.gray.opacity(y % dotsPerMM == 0 ? 0.35 : 0.12)), lineWidth: 0.5)
            }
        }
        .allowsHitTesting(false)
    }
}

struct ProblemBar: View {
    let problems: [String]
    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: problems.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(problems.isEmpty ? Color.green : Color.orange)
            Text(problems.isEmpty ? "Prints as shown." : problems.joined(separator: "\n"))
                .font(.callout).foregroundStyle(problems.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
            Spacer()
        }
        .padding(8)
    }
}

/// Searchable grid of icons and brand marks.
struct IconPicker: View {
    var includeBrands = true
    let pick: (String) -> Void
    @State private var query = ""
    @State private var collection = "all"

    var body: some View {
        let selected = collection == "all" ? (query.isEmpty ? "home" : nil) : collection
        let hits = Icons.search(query, limit: 120, setID: selected, includeBrands: includeBrands)
        VStack(alignment: .leading, spacing: 8) {
            Picker("Icon collection", selection: $collection) {
                Text("All").tag("all")
                Text("Household").tag("home")
                Text("Lucide").tag("lucide")
                if includeBrands { Text("Brands").tag("brands") }
            }.pickerStyle(.segmented)
            TextField("Search icons", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(56), spacing: 6), count: 6), spacing: 6) {
                    ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
                        let id = h.identifier
                        Button { pick(id) } label: {
                            if let b = iconBitmap(id, size: 48) {
                                DotsImage(bitmap: b, pointsPerDot: 48 / CGFloat(max(1, b.width, b.height)))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text(id))
                        .help(h.tags.first.map { "\(id) (\($0))" } ?? id)
                    }
                }
            }
            if hits.isEmpty { Text("No matching icons").foregroundStyle(.secondary) }
            if hits.contains(where: { $0.set == "brands" }) {
                Text(Icons.trademarkNote).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 400, height: 440)
    }
}

func iconBitmap(_ name: String, size: Int) -> Bitmap? {
    guard let (set, n) = Icons.find(name), let bm = set.bitmap(n, atMost: size) else { return nil }
    return Bitmap(width: bm.size, height: bm.size) { x, y in bm.ink[y][x] }
}
#endif
