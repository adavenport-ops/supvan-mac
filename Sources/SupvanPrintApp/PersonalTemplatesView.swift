#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI
import UniformTypeIdentifiers

/// Observable wrapper around the local PersonalTemplateLibrary for Designer and StatusMenu.
@MainActor
final class PersonalTemplateStore: ObservableObject {
    let library: PersonalTemplateLibrary
    @Published private(set) var templates: [PersonalTemplate] = []
    @Published var lastError: String?

    init(library: PersonalTemplateLibrary) {
        self.library = library
        refresh()
    }

    var pinnedTemplates: [PersonalTemplate] {
        templates.filter(\.pinned)
    }

    var allTags: [String] {
        PersonalTemplateLibrary.normalizeTags(PersonalTemplateLibrary.suggestedTags + templates.flatMap(\.tags))
    }

    func refresh() {
        templates = library.list()
    }

    func item(slug: String) -> PersonalTemplate? {
        templates.first { $0.slug == slug }
    }

    @discardableResult
    func save(_ template: Template, slug: String? = nil, tags: [String]? = nil,
              pinned: Bool? = nil, overwrite: Bool = true) throws -> PersonalTemplate {
        let saved = try library.save(template, slug: slug, tags: tags, pinned: pinned, overwrite: overwrite)
        lastError = nil
        refresh()
        return saved
    }

    @discardableResult
    func rename(slug: String, to newName: String) throws -> PersonalTemplate {
        let renamed = try library.rename(slug: slug, to: newName)
        lastError = nil
        refresh()
        return renamed
    }

    @discardableResult
    func setPinned(_ pinned: Bool, slug: String) throws -> PersonalTemplate {
        let updated = try library.setPinned(pinned, slug: slug)
        lastError = nil
        refresh()
        return updated
    }

    @discardableResult
    func setTags(_ tags: [String], slug: String) throws -> PersonalTemplate {
        let updated = try library.setTags(tags, slug: slug)
        lastError = nil
        refresh()
        return updated
    }

    func delete(slug: String) throws {
        try library.delete(slug: slug)
        lastError = nil
        refresh()
    }
}

/// Searchable browser for My Templates and Starters with household tags, pins and safe rename.
struct TemplateLibrarySheet: View {
    enum SourceFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case personal = "My Templates"
        case starter = "Starters"
        var id: String { rawValue }
    }

    /// What to start on opening, from the Templates menu's backup items.
    enum BackupAction { case export, restore }

    @ObservedObject var store: PersonalTemplateStore
    @ObservedObject var designer: DesignerModel
    @StateObject private var backup: LibraryBackupModel
    private let initialAction: BackupAction?
    /// Opens the locked Fill and Print Form on a template reference.
    private let fill: ((String) -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var source: SourceFilter = .all
    @State private var selectedTag: String?
    @State private var pinnedOnly = false
    @State private var problem: String?
    @State private var notice: String?
    @State private var includeSavedValues = true
    @State private var showRestore = false

    @State private var renaming: PersonalTemplate?
    @State private var renameText = ""
    @State private var tagging: PersonalTemplate?
    @State private var tagSelection: Set<String> = []
    @State private var customTags = ""
    @State private var deleting: PersonalTemplate?

    init(store: PersonalTemplateStore, designer: DesignerModel, stamps: StampEditorModel,
         initialAction: BackupAction? = nil, fill: ((String) -> Void)? = nil) {
        self.store = store
        self.designer = designer
        self.initialAction = initialAction
        self.fill = fill
        _backup = StateObject(wrappedValue: LibraryBackupModel(templates: store, stamps: stamps))
    }

    private var entries: [TemplateCatalogEntry] {
        let filterSource: TemplateCatalogEntry.Source?
        switch source {
        case .all: filterSource = nil
        case .personal: filterSource = .personal
        case .starter: filterSource = .starter
        }
        return store.library.catalog(query: query, tag: selectedTag, source: filterSource, pinnedOnly: pinnedOnly)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Template Library").font(.title2.bold())
                Spacer()
                Menu {
                    Button("Export Library Backup…") { exportBackup() }
                    Button("Restore from Backup…") { chooseBackupToRestore() }
                    Divider()
                    Toggle("Include saved field values", isOn: $includeSavedValues)
                } label: {
                    Label("Backup", systemImage: "externaldrive")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Export or restore your templates, pins, tags and stamps as one file")
                .accessibilityLabel("Library backup")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }

            HStack(spacing: 10) {
                TextField("Search templates, tags or fields", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search templates")
                Picker("Collection", selection: $source) {
                    ForEach(SourceFilter.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 250)
            }

            HStack(spacing: 6) {
                Toggle("Pinned", isOn: $pinnedOnly)
                    .toggleStyle(.button)
                    .controlSize(.small)
                Divider().frame(height: 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Button("All tags") { selectedTag = nil }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(selectedTag == nil ? .accentColor : nil)
                        ForEach(store.allTags, id: \.self) { tag in
                            Button(tag) { selectedTag = selectedTag == tag ? nil : tag }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(selectedTag == tag ? .accentColor : nil)
                        }
                    }
                }
            }

            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }
            if let notice {
                Text(notice).font(.callout).foregroundStyle(.secondary)
            }

            List {
                if entries.isEmpty {
                    Text(source == .personal && store.templates.isEmpty
                         ? "No saved personal templates yet. Use Templates → Save to My Templates… to save one."
                         : "No templates match the current search and filters.")
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 16)
                } else {
                    ForEach(entries) { entry in
                        if entry.source == .personal, let personal = store.item(slug: entry.slug) {
                            personalRow(personal)
                        } else {
                            starterRow(entry)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(minHeight: 300)

            HStack {
                Text("Local MCP clients discover saved templates as my:<slug> via list_templates. Backup saves templates, pins, tags and stamps to a file you choose.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(18)
        .frame(width: 680, height: 500)
        .onAppear { store.refresh() }
        .task {
            switch initialAction {
            case .export: exportBackup()
            case .restore: chooseBackupToRestore()
            case nil: break
            }
        }
        .sheet(isPresented: $showRestore) {
            LibraryRestoreSheet(model: backup)
        }
        .sheet(item: $renaming) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text("Rename Template").font(.headline)
                TextField("Template name", text: $renameText).textFieldStyle(.roundedBorder)
                Text("New ID: my:\(PersonalTemplateLibrary.slug(for: renameText))")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Rename") {
                        do {
                            let renamed = try store.rename(slug: item.slug, to: renameText)
                            designer.didRenamePersonalTemplate(from: item.slug, to: renamed)
                            problem = nil
                            renaming = nil
                        } catch {
                            problem = "\(error)"
                            renaming = nil
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(renameText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(18)
            .frame(width: 360)
        }
        .sheet(item: $tagging) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text("Tags for “\(item.template.name)”").font(.headline)
                HStack(spacing: 8) {
                    ForEach(PersonalTemplateLibrary.suggestedTags, id: \.self) { tag in
                        Toggle(tag, isOn: Binding(
                            get: { tagSelection.contains(tag) },
                            set: { on in
                                if on { tagSelection.insert(tag) } else { tagSelection.remove(tag) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
                TextField("Additional tags (comma-separated)", text: $customTags)
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("Cancel") { tagging = nil }.keyboardShortcut(.cancelAction)
                    Button("Save Tags") {
                        let combined = Array(tagSelection) + customTags.split(separator: ",").map(String.init)
                        do {
                            _ = try store.setTags(combined, slug: item.slug)
                            problem = nil
                            tagging = nil
                        } catch {
                            problem = "\(error)"
                            tagging = nil
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(18)
            .frame(width: 420)
        }
        .alert(item: $deleting) { item in
            Alert(
                title: Text("Delete “\(item.template.name)” from My Templates?"),
                message: Text("This removes \(item.id) from your local library."),
                primaryButton: .destructive(Text("Delete")) {
                    do {
                        try store.delete(slug: item.slug)
                        designer.didDeletePersonalTemplate(slug: item.slug)
                        problem = nil
                    } catch {
                        problem = "\(error)"
                    }
                },
                secondaryButton: .cancel()
            )
        }
    }

    private func exportBackup() {
        let panel = NSSavePanel()
        panel.title = "Export Library Backup"
        panel.message = "Saves your personal templates, pins, tags and stamps. It holds no queue, history, printer or file-path data."
        panel.nameFieldStringValue = LibraryBackupModel.suggestedFileName()
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let counts = try backup.export(to: url, includeSavedValues: includeSavedValues)
            notice = "Exported \(counts.templates) template\(counts.templates == 1 ? "" : "s") and \(counts.stamps) stamp\(counts.stamps == 1 ? "" : "s") to “\(url.lastPathComponent)”."
            problem = nil
        } catch {
            notice = nil
            problem = "The backup was not saved: \(LibraryBackupModel.describe(error))"
        }
    }

    private func chooseBackupToRestore() {
        let panel = NSOpenPanel()
        panel.title = "Restore from Backup"
        panel.message = "Choose a Supvan Print library backup. You will see what it would add before anything changes."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        notice = nil
        if backup.load(from: url) {
            problem = nil
            showRestore = true
        } else {
            problem = "That file cannot be restored: \(backup.message ?? "unreadable")"
        }
    }

    /// Close this sheet first: the form is presented by the window, and a sheet cannot open over a closing one.
    private func openForm(_ reference: String, _ fill: @escaping (String) -> Void) {
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { fill(reference) }
    }

    private func personalRow(_ item: PersonalTemplate) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if item.pinned {
                        Image(systemName: "pin.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("Pinned to menu bar")
                    }
                    Text(item.template.name).font(.headline)
                    Text(item.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 8) {
                    Text("\(item.template.lengthMM) mm · \(item.template.tape ?? "continuous")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if !item.tags.isEmpty {
                        Text(item.tags.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            Button {
                do {
                    _ = try store.setPinned(!item.pinned, slug: item.slug)
                    problem = nil
                } catch {
                    problem = "\(error)"
                }
            } label: {
                Image(systemName: item.pinned ? "pin.slash" : "pin")
            }
            .buttonStyle(.borderless)
            .help(item.pinned ? "Unpin from menu bar" : "Pin to menu bar")
            .accessibilityLabel(item.pinned ? "Unpin \(item.template.name)" : "Pin \(item.template.name)")

            Menu {
                Button("Rename…") {
                    renameText = item.template.name
                    renaming = item
                }
                Button("Edit Tags…") {
                    let suggested = Set(PersonalTemplateLibrary.suggestedTags)
                    tagSelection = Set(item.tags.filter { suggested.contains($0) })
                    customTags = item.tags.filter { !suggested.contains($0) }.joined(separator: ", ")
                    tagging = item
                }
                Divider()
                Button("Delete…", role: .destructive) { deleting = item }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel("Actions for \(item.template.name)")

            if let fill {
                Button("Fill…") { openForm(item.id, fill) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Fill in this template's fields with its layout locked")
            }
            Button("Open") {
                designer.openTemplate(item.id)
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }

    private func starterRow(_ entry: TemplateCatalogEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(entry.name).font(.headline)
                    Text(entry.id)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }
                Text("\(entry.lengthMM) mm · \(entry.tape)\(entry.summary.isEmpty ? "" : " · \(entry.summary)")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            if let fill {
                Button("Fill…") { openForm(entry.id, fill) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Fill in this example's fields with its layout locked")
            }
            Button("Open") {
                designer.replace(with: entry.template)
                dismiss()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

/// Sheet for saving the active Designer document into My Templates with tags and menu-bar pin.
struct SavePersonalTemplateSheet: View {
    @ObservedObject var store: PersonalTemplateStore
    @ObservedObject var designer: DesignerModel
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var selectedTags: Set<String>
    @State private var customTags: String
    @State private var pinned: Bool
    @State private var saveAsCopy: Bool
    @State private var problem: String?

    init(store: PersonalTemplateStore, designer: DesignerModel) {
        self.store = store
        self.designer = designer
        let existing = designer.personalTemplateSlug.flatMap { store.item(slug: $0) }
        let suggested = Set(PersonalTemplateLibrary.suggestedTags)
        let existingTags = existing?.tags ?? []
        _name = State(initialValue: designer.template.name)
        _selectedTags = State(initialValue: Set(existingTags.filter { suggested.contains($0) }))
        _customTags = State(initialValue: existingTags.filter { !suggested.contains($0) }.joined(separator: ", "))
        _pinned = State(initialValue: existing?.pinned ?? false)
        _saveAsCopy = State(initialValue: false)
    }

    private var targetSlug: String {
        if !saveAsCopy, let current = designer.personalTemplateSlug,
           PersonalTemplateLibrary.slug(for: name) == current {
            return current
        }
        return PersonalTemplateLibrary.slug(for: name)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save to My Templates").font(.title2.bold())
            TextField("Template name", text: $name)
                .textFieldStyle(.roundedBorder)
            Text("Library ID: my:\(targetSlug)")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 6) {
                Text("Tags").font(.callout.weight(.medium))
                HStack(spacing: 10) {
                    ForEach(PersonalTemplateLibrary.suggestedTags, id: \.self) { tag in
                        Toggle(tag, isOn: Binding(
                            get: { selectedTags.contains(tag) },
                            set: { on in
                                if on { selectedTags.insert(tag) } else { selectedTags.remove(tag) }
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
                TextField("Additional tags (comma-separated)", text: $customTags)
                    .textFieldStyle(.roundedBorder)
            }

            Toggle("Pin to menu bar for quick reopen", isOn: $pinned)
                .toggleStyle(.checkbox)

            if designer.personalTemplateSlug != nil {
                Toggle("Save as a new copy instead of updating", isOn: $saveAsCopy)
                    .toggleStyle(.checkbox)
            }

            if let problem {
                Text(problem).font(.callout).foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let tags = Array(selectedTags) + customTags.split(separator: ",").map(String.init)
                    do {
                        let requestedSlug = (!saveAsCopy && designer.personalTemplateSlug != nil && PersonalTemplateLibrary.slug(for: name) == designer.personalTemplateSlug)
                            ? designer.personalTemplateSlug
                            : nil
                        _ = try designer.saveToPersonalLibrary(
                            name: name,
                            slug: requestedSlug,
                            tags: tags,
                            pinned: pinned,
                            overwrite: !saveAsCopy
                        )
                        store.refresh()
                        dismiss()
                    } catch {
                        problem = "\(error)"
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

/// Live-updating menu items for personal templates inside Designer's Templates menu.
struct PersonalTemplatesMenuSection: View {
    @ObservedObject var store: PersonalTemplateStore
    let open: (String) -> Void

    var body: some View {
        if !store.templates.isEmpty {
            Divider()
            if !store.pinnedTemplates.isEmpty {
                Section("Pinned Templates") {
                    ForEach(store.pinnedTemplates) { item in
                        Button {
                            open(item.slug)
                        } label: {
                            Label(item.template.name, systemImage: "pin.fill")
                        }
                    }
                }
            }
            Menu("My Templates (\(store.templates.count))") {
                ForEach(store.templates) { item in
                    Button(item.template.name) { open(item.slug) }
                }
            }
        }
    }
}

/// Live-updating pinned favourites section for the macOS Menu Bar Extra (`StatusMenu`).
struct PinnedTemplatesMenuSection: View {
    @ObservedObject var store: PersonalTemplateStore
    let open: (String) -> Void

    var body: some View {
        if !store.pinnedTemplates.isEmpty {
            Divider()
            Section("Pinned Templates") {
                ForEach(store.pinnedTemplates) { item in
                    Button(item.template.name) { open(item.slug) }
                }
            }
        }
    }
}
#endif
