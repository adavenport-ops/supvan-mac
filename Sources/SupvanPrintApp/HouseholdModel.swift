#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels

/// State and actions behind the Household workspace page. The catalogue rules
/// live in `HouseholdCatalogue`; this class adds persistence, the form draft,
/// and the two-step confirmation flow. It never prints and never sends anything:
/// "staging" puts one label in the normal print queue, where it waits like any other.
@MainActor
final class HouseholdModel: ObservableObject {
    /// An action waiting for the person to confirm. Nothing has changed yet.
    enum Pending: Identifiable, Equatable {
        case maintenance(MaintenancePlan)
        case label(LabelPlan)
        case remove(id: CatalogueItemID, name: String, revision: Int)
        case importFile(name: String, plan: CatalogueExchange.Plan)

        var id: String {
            switch self {
            case .maintenance(let plan): return "maintenance-\(plan.id)"
            case .label(let plan): return "label-\(plan.id)"
            case .remove(let id, _, _): return "remove-\(id)"
            case .importFile(let name, _): return "import-\(name)"
            }
        }

        var title: String {
            switch self {
            case .maintenance(let plan): return plan.kind == .renewal ? "Record renewal?" : "Record maintenance?"
            case .label: return "Queue a replacement label?"
            case .remove(_, let name, _): return "Remove “\(name)”?"
            case .importFile(let name, _): return "Import “\(name)”?"
            }
        }

        var message: String {
            switch self {
            case .maintenance(let plan): return plan.summary
            case .label(let plan): return plan.summary + " Nothing prints until you choose Print in the queue."
            case .remove(_, let name, _):
                return "“\(name)” leaves the catalogue. A label already on it will say the item was removed when scanned."
            case .importFile(_, let plan):
                var text = plan.report.summary.prefix(1).uppercased() + plan.report.summary.dropFirst() + "."
                for skipped in plan.report.skipped.prefix(4) { text += "\n• \(skipped.name): \(skipped.reason)" }
                if plan.report.skipped.count > 4 { text += "\n• …and \(plan.report.skipped.count - 4) more." }
                return text + "\nExisting items are never overwritten."
            }
        }

        var confirmTitle: String {
            switch self {
            case .maintenance(let plan): return plan.kind == .renewal ? "Record Renewal" : "Record Maintenance"
            case .label: return "Queue Replacement"
            case .remove: return "Remove Item"
            case .importFile(_, let plan): return plan.report.added.isEmpty ? "Close" : "Import \(plan.report.added.count)"
            }
        }

        var destructive: Bool { if case .remove = self { return true } else { return false } }
    }

    /// The form. `revision` is nil for an item that has not been saved yet.
    struct Draft: Equatable {
        var id: CatalogueItemID?
        var revision: Int?
        var fields: CatalogueDraft
    }

    @Published private(set) var book = HouseholdCatalogue()
    @Published var query = ""
    @Published var roomFilter: String?
    @Published var attentionOnly = false
    @Published private(set) var selection: CatalogueItemID?
    @Published var draft: Draft?
    @Published var pending: Pending?
    @Published private(set) var notice: String?
    @Published private(set) var problem: String?
    /// The queue row staged for each item, so a second tap cannot silently double up.
    private var stagedRows: [CatalogueItemID: UUID] = [:]

    private let store: HouseholdCatalogueStore
    private let persist: Bool
    private let today: () -> String
    private let stage: (String, Bitmap, [String], TapeKind?) -> UUID?
    private let isQueued: (UUID) -> Bool

    init(store: HouseholdCatalogueStore, persist: Bool,
         today: @escaping () -> String = { CatalogueDay.string(from: Date()) },
         stage: @escaping (String, Bitmap, [String], TapeKind?) -> UUID?,
         isQueued: @escaping (UUID) -> Bool) {
        self.store = store
        self.persist = persist
        self.today = today
        self.stage = stage
        self.isQueued = isQueued
    }

    // MARK: Reading

    var todayString: String { today() }

    var visibleItems: [CatalogueItem] {
        attentionOnly ? matchingItemsNeedingAttention : book.search(query, room: roomFilter)
    }

    private var matchingItemsNeedingAttention: [CatalogueItem] {
        let day = today()
        return book.search(query, room: roomFilter).filter { book.status(of: $0, today: day).needsAttention }
    }

    func clearFilters() {
        query = ""
        roomFilter = nil
        attentionOnly = false
    }

    var attentionCount: Int { matchingItemsNeedingAttention.count }
    var selectedItem: CatalogueItem? { selection.flatMap(book.item) }
    func status(of item: CatalogueItem) -> MaintenanceStatus { book.status(of: item, today: today()) }
    var isDirty: Bool {
        guard let draft else { return false }
        if let id = draft.id, let item = book.item(id) { return draft.fields != CatalogueDraft(item) }
        return draft.fields != CatalogueDraft()
    }

    /// Re-read the catalogue file. A file this app cannot read is reported and left alone.
    func reload() {
        guard persist else { return }
        do {
            let latest = try store.load()
            if latest != book { book = latest }
            if let selection, book.item(selection) == nil { self.selection = nil; if draft?.id == selection { draft = nil } }
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Selection and editing

    /// Moves the selection. Unsaved form changes block it so they are never lost silently.
    @discardableResult
    func select(_ id: CatalogueItemID?) -> Bool {
        if id == selection, draft != nil || id == nil { return true }
        guard !isDirty else {
            problem = "Save or revert your changes first."
            return false
        }
        selection = id
        draft = id.flatMap(book.item).map { Draft(id: $0.id, revision: $0.revision, fields: CatalogueDraft($0)) }
        notice = nil
        problem = nil
        return true
    }

    func beginNewItem() {
        guard !isDirty else { problem = "Save or revert your changes first."; return }
        selection = nil
        var fields = CatalogueDraft()
        fields.room = roomFilter ?? book.items.last?.room ?? ""
        draft = Draft(id: nil, revision: nil, fields: fields)
        notice = nil
        problem = nil
    }

    func revert() {
        guard let draft else { return }
        if let id = draft.id, let item = book.item(id) {
            self.draft = Draft(id: id, revision: item.revision, fields: CatalogueDraft(item))
        } else {
            self.draft = nil
        }
        problem = nil
    }

    /// Run a change against the file's latest contents, or the in-memory copy without persistence.
    private func commit<T>(_ change: (inout HouseholdCatalogue) throws -> T) -> T? {
        do {
            let result: T
            if persist {
                let updated = try store.update(change)
                book = updated.book
                result = updated.result
            } else {
                var copy = book
                result = try change(&copy)
                book = copy
            }
            problem = nil
            return result
        } catch {
            problem = error.localizedDescription
            if persist, let latest = try? store.load(), latest != book { book = latest }
            return nil
        }
    }

    func save() {
        guard let draft else { return }
        let day = today()
        if let id = draft.id, let revision = draft.revision {
            guard let item = commit({ try $0.update(id, to: draft.fields, expectedRevision: revision, today: day) }) else { return }
            self.draft = Draft(id: id, revision: item.revision, fields: CatalogueDraft(item))
            notice = item.log.last?.kind == .moved ? "Moved “\(item.name)” to \(item.place). Its QR code is unchanged." : "Saved “\(item.name)”."
        } else {
            guard let item = commit({ try $0.add(draft.fields, today: day) }) else { return }
            selection = item.id
            self.draft = Draft(id: item.id, revision: item.revision, fields: CatalogueDraft(item))
            notice = "Added “\(item.name)”."
        }
    }

    // MARK: Lookup

    /// Open the record a scanned link or typed code names. Never creates anything.
    func open(_ code: String) {
        reload()
        switch book.lookup(code) {
        case .found(let item):
            clearFilters()
            guard select(item.id) else { return }
            if item.labelOutOfDate, let label = item.label {
                let was = label.location.isEmpty ? label.room : "\(label.room) › \(label.location)"
                notice = "The last label for this item says “\(label.name)”, \(was). It is now \(item.place)."
                    + " The QR still finds it; queue a replacement to fix the text."
            }
        case .retired(let gone):
            problem = "“\(gone.name)” was removed on \(gone.day). This label is out of date and can be peeled off."
        case .unknown(let id):
            problem = "No item with code \(id) is in this catalogue. The label may belong to another Mac, or to an item that was never saved here."
        case .malformed(let text):
            problem = text.isEmpty ? "Enter a household label link or code." : "“\(text)” isn’t a household item link or code."
        }
    }

    // MARK: Maintenance (two steps)

    func requestMaintenance(_ kind: CatalogueItem.EventKind) {
        guard let id = selection, !isDirty else { problem = isDirty ? "Save or revert your changes first." : nil; return }
        reload()
        do { pending = .maintenance(try book.planMaintenance(id, kind: kind, on: today(), today: today())) }
        catch { problem = error.localizedDescription }
    }

    // MARK: Labels (two steps for a replacement)

    /// First labels stage straight away. A replacement waits for confirmation.
    func requestLabel() {
        guard let id = selection else { return }
        guard !isDirty else { problem = "Save or revert your changes first."; return }
        reload()
        if let row = stagedRows[id], isQueued(row) {
            problem = "A label for this item is already waiting in the print queue. Print or remove it first."
            return
        }
        do {
            let plan = try book.planLabel(id)
            if plan.replacement { pending = .label(plan) } else { stageLabel(plan, formWasClean: true) }
        } catch { problem = error.localizedDescription }
    }

    private func stageLabel(_ plan: LabelPlan, formWasClean: Bool) {
        // Refuse if the record changed after the plan was shown, before anything is queued.
        reload()
        guard let item = book.item(plan.id), item.revision == plan.revision else {
            problem = "“\(plan.name)” changed after you reviewed this label. Review it again."
            return
        }
        let template = CatalogueLabel.template(for: plan)
        let render: RenderResult
        do { render = try Renderer.render(template) } catch { problem = "\(error)"; return }
        guard let row = stage(String(plan.name.prefix(60)), render.bitmap, render.warnings, template.tapeHint) else {
            problem = "The label could not be added to the queue."
            return
        }
        stagedRows[plan.id] = row
        let day = today()
        if commit({ try $0.recordStaged(plan, today: day) }) != nil {
            notice = (plan.replacement ? "Queued a replacement label for “\(plan.name)”." : "Queued a label for “\(plan.name)”.")
                + " Review it in the queue; nothing has printed."
        } else {
            problem = "The label is in the queue, but the catalogue could not note it. \(problem ?? "")"
        }
        syncForm(formWasClean: formWasClean)
    }

    /// After a record changes underneath an open form. A clean form shows the new
    /// record. One with unsaved edits keeps them, takes the new revision so it
    /// can still be saved, and shows the new maintenance date.
    private func syncForm(formWasClean: Bool) {
        guard let id = selection, let item = book.item(id), draft?.id == id else { return }
        if formWasClean {
            draft = Draft(id: id, revision: item.revision, fields: CatalogueDraft(item))
        } else {
            draft?.revision = item.revision
            draft?.fields.nextMaintenance = item.nextMaintenance
        }
    }

    // MARK: Removing

    func requestRemove() {
        guard let item = selectedItem else { return }
        guard !isDirty else { problem = "Save or revert your changes first."; return }
        reload()
        guard let latest = book.item(item.id) else { return }
        pending = .remove(id: latest.id, name: latest.name, revision: latest.revision)
    }

    // MARK: Confirmation

    func confirm() {
        guard let action = pending else { return }
        pending = nil
        let day = today()
        let formWasClean = !isDirty
        switch action {
        case .maintenance(let plan):
            guard let item = commit({ try $0.apply(plan, today: day) }) else { return }
            notice = "Recorded \(plan.verb) of “\(item.name)” on \(plan.day)."
                + (item.nextMaintenance.map { " Next planned for \($0)." } ?? " No next date is planned.")
            syncForm(formWasClean: formWasClean)
        case .label(let plan):
            stageLabel(plan, formWasClean: formWasClean)
        case .remove(let id, let name, let revision):
            guard commit({ try $0.remove(id, expectedRevision: revision, today: day) }) != nil else { return }
            stagedRows[id] = nil
            selection = nil
            draft = nil
            notice = "Removed “\(name)”."
        case .importFile(_, let plan):
            guard !plan.report.added.isEmpty else { return }
            guard let report = commit({ plan.apply(to: &$0) }) else { return }
            notice = "Imported \(report.added.count) \(report.added.count == 1 ? "item" : "items")."
                + (report.skipped.isEmpty ? "" : " Skipped \(report.skipped.count).")
        }
    }

    func cancel() { pending = nil }

    // MARK: Export and import

    func export(to url: URL) {
        reload()
        do {
            try CatalogueExchange.export(book).write(to: url, options: .atomic)
            notice = "Exported \(book.items.count) \(book.items.count == 1 ? "item" : "items") to \(url.lastPathComponent)."
            problem = nil
        } catch { problem = "Could not export. \(error.localizedDescription)" }
    }

    /// Read a file and show what importing would do. Nothing changes until the person confirms.
    func beginImport(from url: URL) {
        guard !isDirty else { problem = "Save or revert your changes first."; return }
        reload()
        do {
            let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            guard size <= CatalogueExchange.maximumBytes else {
                throw CatalogueError.unsupported("That file is larger than \(CatalogueExchange.maximumBytes / 1024 / 1024) MB, which is more than a catalogue export.")
            }
            pending = .importFile(name: url.lastPathComponent, plan: try CatalogueExchange.plan(Data(contentsOf: url), into: book))
            problem = nil
        } catch { problem = error.localizedDescription }
    }
}
#endif
