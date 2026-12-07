#if os(macOS)
import AppKit
import SupvanLabels
import SwiftUI
import UniformTypeIdentifiers

/// The Household workspace page: search the catalogue on the left, edit one
/// item and act on it on the right.
struct HouseholdView: View {
    @EnvironmentObject private var app: AppModel

    var body: some View { HouseholdPage(model: app.household) }
}

private struct HouseholdPage: View {
    @ObservedObject var model: HouseholdModel
    @EnvironmentObject private var app: AppModel
    @State private var showLookup = false
    @State private var suggestProject = false
    @State private var lookupText = ""

    var body: some View {
        let items = model.visibleItems
        let isEditing = model.isDirty || (model.draft != nil && model.draft?.id == nil)
        VStack(spacing: 0) {
            if !model.book.items.isEmpty || model.draft != nil {
                toolbar
                DisclosureGroup("Find labels for a project", isExpanded: $suggestProject) {
                    HouseholdProjectView().padding(.vertical, 6)
                }.padding(.horizontal, 16).padding(.bottom, 8)
            }
            if model.notice != nil || model.problem != nil {
                banner.padding(.horizontal, 16).padding(.bottom, 8)
            }
            Divider()
            if model.book.items.isEmpty, model.draft == nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Find labels for a project").font(.title2.bold())
                        HouseholdProjectView()
                        Divider()
                        Text("Track a household item").font(.headline)
                        Text("Give a bin, shelf or appliance a QR label so you can find its record later.")
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Add Item") { model.beginNewItem() }
                            Button("Import Catalogue…") { importCatalogue() }
                            Button("Look Up Label Code…") { lookupText = ""; showLookup = true }
                        }
                    }.padding(24).frame(maxWidth: 600, alignment: .leading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty && !isEditing {
                emptyResults.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    itemList(items).frame(minWidth: 270, idealWidth: 310, maxWidth: 420, maxHeight: .infinity)
                    detail.frame(minWidth: 460, maxHeight: .infinity)
                }
            }
        }
        .onAppear { model.reload() }
        .alert(item: Binding(get: { model.pending }, set: { if $0 == nil { model.cancel() } })) { action in
            let confirm = Alert.Button.default(Text(action.confirmTitle)) { model.confirm() }
            let destructive = Alert.Button.destructive(Text(action.confirmTitle)) { model.confirm() }
            return Alert(title: Text(action.title), message: Text(action.message),
                         primaryButton: action.destructive ? destructive : confirm,
                         secondaryButton: .cancel { model.cancel() })
        }
        .sheet(isPresented: $showLookup) { lookupSheet }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        let due = model.attentionCount
        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search name, room, location or notes", text: $model.query)
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search the household catalogue")
                if !model.query.isEmpty {
                    Button { model.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            .frame(minWidth: 220, maxWidth: 380)

            Picker("Room", selection: $model.roomFilter) {
                Text("All rooms").tag(String?.none)
                ForEach(model.book.rooms, id: \.self) { Text($0).tag(String?.some($0)) }
            }
            .labelsHidden().fixedSize().accessibilityLabel("Room")

            Toggle(isOn: $model.attentionOnly) {
                Label(due == 0 ? "Needs attention" : "Needs attention (\(due))",
                      systemImage: "wrench.and.screwdriver")
            }
            .toggleStyle(.button).controlSize(.regular)
            .help("Show only items whose maintenance is due within 14 days or overdue")
            Spacer(minLength: 0)
            Menu {
                Button("Look Up Label Code…") { lookupText = ""; showLookup = true }
                Divider()
                Button("Export Catalogue…") { exportCatalogue() }.disabled(model.book.items.isEmpty)
                Button("Import Catalogue…") { importCatalogue() }
            } label: { Label("More", systemImage: "ellipsis.circle") }
                .menuStyle(.borderlessButton).fixedSize()
            Button { model.beginNewItem() } label: { Label("Add Item", systemImage: "plus") }
                .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private var banner: some View {
        let text = model.problem ?? model.notice ?? ""
        let isProblem = model.problem != nil
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: isProblem ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(isProblem ? Color.orange : Color.accentColor).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            if !isProblem, text.contains("print queue") || text.contains("the queue") {
                Button("Show Queue") { app.showWorkspace(.queue) }
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 6).fill((isProblem ? Color.orange : Color.accentColor).opacity(0.12)))
        .accessibilityElement(children: .combine)
    }

    // MARK: List

    private var emptyResults: some View {
        ContentUnavailableView {
            if !model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Label("No matching items", systemImage: "magnifyingglass")
            } else if model.attentionOnly {
                Label("No maintenance due", systemImage: "checkmark.circle")
            } else {
                Label("No items in this room", systemImage: "shippingbox")
            }
        } description: {
            if model.attentionOnly && model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(model.roomFilter.map { "Nothing in \($0) is due in the next 14 days." } ?? "Nothing is due in the next 14 days.")
            } else {
                Text("Try another search or show the full catalogue.")
            }
        } actions: {
            Button("Show All Items") { model.clearFilters() }
        }
    }

    private func itemList(_ items: [CatalogueItem]) -> some View {
        let rooms = Dictionary(grouping: items, by: { HouseholdCatalogue.fold($0.room) })
        let order = items.reduce(into: [String]()) { if !$0.contains(HouseholdCatalogue.fold($1.room)) { $0.append(HouseholdCatalogue.fold($1.room)) } }
        return Group {
            if items.isEmpty {
                emptyResults
            } else {
                List(selection: Binding(get: { model.selection }, set: { model.select($0) })) {
                    ForEach(order, id: \.self) { key in
                        Section(rooms[key]?.first?.room ?? key) {
                            ForEach(rooms[key] ?? []) { item in row(item).tag(item.id) }
                        }
                    }
                }
                .listStyle(.inset)
            }
        }
    }

    private func row(_ item: CatalogueItem) -> some View {
        let status = model.status(of: item)
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).lineLimit(1).truncationMode(.middle)
                if !item.location.isEmpty {
                    Text(item.location).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if status.needsAttention {
                Image(systemName: "wrench.and.screwdriver.fill").foregroundStyle(.orange)
                    .help(status.summary).accessibilityLabel(status.summary)
            }
            if item.labelOutOfDate {
                Image(systemName: "tag.slash").foregroundStyle(.secondary)
                    .help("The last label staged for this item is out of date").accessibilityLabel("Label out of date")
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let draft = model.draft {
            ScrollView { editor(draft).padding(16) }
        } else {
            ContentUnavailableView("Select an item", systemImage: "shippingbox",
                                   description: Text("Choose an item to see where it is, plan maintenance or queue its label."))
        }
    }

    private func fieldsBinding<T>(_ path: WritableKeyPath<CatalogueDraft, T>) -> Binding<T> {
        Binding(get: { model.draft?.fields[keyPath: path] ?? CatalogueDraft()[keyPath: path] },
                set: { model.draft?.fields[keyPath: path] = $0 })
    }

    private func editor(_ draft: HouseholdModel.Draft) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = draft.id, let item = model.book.item(id) {
                header(item)
                labelBox(item)
                upkeepBox(item)
            } else {
                Text("New item").font(.title2.weight(.semibold))
            }
            GroupBox("Details") {
                VStack(alignment: .leading, spacing: 10) {
                    labelled("Name") { TextField("Water filter", text: fieldsBinding(\.name)).textFieldStyle(.roundedBorder) }
                    labelled("Room") {
                        HStack {
                            TextField("Kitchen", text: fieldsBinding(\.room)).textFieldStyle(.roundedBorder)
                            if !model.book.rooms.isEmpty {
                                Menu("Rooms") {
                                    ForEach(model.book.rooms, id: \.self) { room in Button(room) { model.draft?.fields.room = room } }
                                }.fixedSize().accessibilityLabel("Choose an existing room")
                            }
                        }
                    }
                    labelled("Location") { TextField("Under the sink, left cupboard", text: fieldsBinding(\.location)).textFieldStyle(.roundedBorder) }
                    labelled("Notes") {
                        TextEditor(text: fieldsBinding(\.notes))
                            .font(.body).frame(minHeight: 52, maxHeight: 90)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color(nsColor: .separatorColor)))
                            .accessibilityLabel("Notes")
                    }
                    if draft.id != nil {
                        Text("Changing the room or location moves the item. Its label and QR code stay valid.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
            }
            GroupBox("Maintenance plan") { maintenanceFields.padding(6).frame(maxWidth: .infinity, alignment: .leading) }
            HStack {
                Button("Revert") { model.revert() }.disabled(!model.isDirty && draft.id != nil)
                Spacer()
                Button(draft.id == nil ? "Add to Catalogue" : "Save Changes") { model.save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!model.isDirty)
            }
            if let id = draft.id, let item = model.book.item(id) {
                DisclosureGroup("Activity (\(item.log.count))") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(item.log.suffix(12).reversed().enumerated()), id: \.offset) { _, event in
                            Text("\(event.day) · \(Self.title(event.kind)): \(event.detail)").font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
                }
                HStack {
                    Spacer()
                    Button("Remove Item…", role: .destructive) { model.requestRemove() }.disabled(model.isDirty)
                }
            }
        }
    }

    private func labelled<V: View>(_ title: String, @ViewBuilder _ content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    private var maintenanceFields: some View {
        let nextBinding = Binding<Date?>(
            get: { model.draft?.fields.nextMaintenance.flatMap(Self.date(from:)) },
            set: { model.draft?.fields.nextMaintenance = $0.map { CatalogueDay.string(from: $0, timeZone: .current) } })
        return VStack(alignment: .leading, spacing: 10) {
            Toggle("Plan next maintenance or renewal", isOn: Binding(
                get: { model.draft?.fields.nextMaintenance != nil },
                set: { model.draft?.fields.nextMaintenance = $0 ? CatalogueDay.adding(30, to: model.todayString) : nil }))
            if nextBinding.wrappedValue != nil {
                DatePicker("Next date", selection: Binding(get: { nextBinding.wrappedValue ?? Date() }, set: { nextBinding.wrappedValue = $0 }),
                           displayedComponents: .date)
                    .fixedSize()
            }
            Toggle("Repeat after each one", isOn: Binding(
                get: { model.draft?.fields.maintenanceEveryDays != nil },
                set: { model.draft?.fields.maintenanceEveryDays = $0 ? 180 : nil }))
            if let every = model.draft?.fields.maintenanceEveryDays {
                Stepper("Every \(every) days", value: Binding(get: { every }, set: { model.draft?.fields.maintenanceEveryDays = $0 }),
                        in: CatalogueItem.intervalRange, step: every >= 90 ? 30 : 1)
                    .monospacedDigit().fixedSize()
                Text("Recording maintenance then sets the next date for you. Nothing is scheduled with the system and no notification is sent; due items show here.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Due items show in this page. No notification is sent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static func date(from day: String) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }

    // MARK: Header and actions for a saved item

    private func header(_ item: CatalogueItem) -> some View {
        let status = model.status(of: item)
        return VStack(alignment: .leading, spacing: 2) {
            Text(item.name).font(.title2.weight(.semibold)).lineLimit(2)
            Text(item.place).foregroundStyle(.secondary)
            if status != .none {
                HStack(spacing: 5) {
                    if status.needsAttention {
                        Image(systemName: "calendar.badge.clock").accessibilityHidden(true)
                    }
                    Text(status.summary + (item.nextMaintenance.map { " · planned \($0)" } ?? ""))
                }
                .font(.callout)
                .foregroundStyle(status.needsAttention ? Color.primary : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func labelBox(_ item: CatalogueItem) -> some View {
        let link = CatalogueLabel.link(for: item.id)
        return GroupBox("Label") {
            VStack(alignment: .leading, spacing: 8) {
                Text(labelSummary(item)).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text(link).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                HStack {
                    Button(item.label == nil ? "Stage Label" : "Stage Replacement…") { model.requestLabel() }
                        .disabled(model.isDirty)
                        .help("Adds the label to the print queue. Nothing prints until you choose Print there.")
                    Button("Copy Link") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(link, forType: .string)
                    }
                }
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    private func upkeepBox(_ item: CatalogueItem) -> some View {
        GroupBox("Upkeep") {
            VStack(alignment: .leading, spacing: 8) {
                Text(item.maintenanceEveryDays.map { "Repeats every \($0) days." } ?? "No repeat interval.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("Record Maintenance…") { model.requestMaintenance(.maintenance) }
                    Button("Record Renewal…") { model.requestMaintenance(.renewal) }
                }.disabled(model.isDirty)
            }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    private func labelSummary(_ item: CatalogueItem) -> String {
        guard let label = item.label else { return "No label has been staged for this item yet. The QR code will carry only its code, so moving the item never invalidates it." }
        let was = label.location.isEmpty ? label.room : "\(label.room) › \(label.location)"
        if item.labelOutOfDate {
            return "Last label staged \(label.day) says “\(label.name)”, \(was). This item has changed since, so that label is out of date. Its QR still opens this record."
        }
        return "Last label staged \(label.day) matches this record."
    }

    private static func title(_ kind: CatalogueItem.EventKind) -> String {
        switch kind {
        case .created: return "Added"
        case .edited: return "Edited"
        case .moved: return "Moved"
        case .maintenance: return "Maintenance"
        case .renewal: return "Renewal"
        case .labelStaged: return "Label queued"
        case .replacementStaged: return "Replacement queued"
        }
    }

    // MARK: Lookup sheet

    private var lookupSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Look up a label").font(.headline)
            Text("Paste the link a QR scan gave you, or type the 8-character code. This only opens the record; nothing is created.")
                .font(.callout).foregroundStyle(.secondary)
            TextField("supvanprint://item/…", text: $lookupText).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Label link or code")
                .onSubmit(lookUp)
            HStack {
                Spacer()
                Button("Cancel") { showLookup = false }.keyboardShortcut(.cancelAction)
                Button("Look Up", action: lookUp).keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent).disabled(lookupText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20).frame(width: 440)
    }

    private func lookUp() {
        showLookup = false
        model.open(lookupText)
    }

    // MARK: Files

    private func exportCatalogue() {
        let panel = NSSavePanel()
        panel.title = "Export Household Catalogue"
        panel.message = "Saves every item, including notes, to a file on this Mac."
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Household catalogue \(model.todayString).json"
        if panel.runModal() == .OK, let url = panel.url { model.export(to: url) }
    }

    private func importCatalogue() {
        let panel = NSOpenPanel()
        panel.title = "Import Household Catalogue"
        panel.message = "Choose a file made by Export Catalogue. You will see what it adds before anything changes."
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { model.beginImport(from: url) }
    }
}
#endif
