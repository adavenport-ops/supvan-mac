#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SwiftUI

/// Which locked-fill sheet the window shows. Held by AppModel so menu, menu bar and library entry points share it.
struct FormStationRoute: Identifiable, Equatable {
    enum Kind: Equatable {
        case fill(reference: String?)
        case patchStrip
    }
    let kind: Kind
    let id = UUID()
}

/// State of the Fill and Print Form: choose a saved template, fill its named fields, review the
/// exact dots and copies, then stage. The model only reads templates; there is no path from
/// here to a library write, and staging only adds to the queue.
@MainActor
final class FormStationModel: ObservableObject {
    struct Choice: Identifiable, Equatable {
        enum Source { case personal, example }
        let id: String            // `my:<slug>` or a starter id
        let name: String
        let summary: String
        let source: Source
        let pinned: Bool
        let lengthMM: Int
        let fieldCount: Int
    }

    private let library: PersonalTemplateLibrary
    private let profile: () -> ProtocolProfile
    private let clock: () -> LabelDateContext

    @Published private(set) var choices: [Choice] = []
    @Published var query = ""
    @Published private(set) var selection: String?
    @Published private(set) var station: FormStation?
    @Published private(set) var loadProblem: String?
    @Published private(set) var review: FormStation.Review?
    @Published private(set) var copiesProblem: String?
    @Published var notice: String?
    @Published var values: [String: String] = [:] { didSet { refresh() } }
    @Published var blankAllowed: Set<String> = [] { didSet { refresh() } }
    @Published var copiesText = "1" { didSet { refresh() } }

    private var dateContext: LabelDateContext

    init(library: PersonalTemplateLibrary, profile: @escaping () -> ProtocolProfile = { .eSeries },
         clock: @escaping () -> LabelDateContext = { LabelDateContext() }, initial reference: String? = nil) {
        self.library = library
        self.profile = profile
        self.clock = clock
        dateContext = clock()
        reloadChoices()
        if let reference { select(reference) }
        else if let pinned = choices.first(where: { $0.source == .personal && $0.pinned }) { select(pinned.id) }
    }

    // MARK: Choosing

    func reloadChoices() {
        let personal = library.list().map {
            Choice(id: $0.id, name: $0.template.name, summary: $0.template.summary ?? "", source: .personal,
                   pinned: $0.pinned, lengthMM: $0.template.lengthMM, fieldCount: $0.template.fields.count)
        }
        let examples = StarterTemplates.all.map {
            Choice(id: $0.id, name: $0.template.name, summary: $0.template.summary ?? "", source: .example,
                   pinned: false, lengthMM: $0.template.lengthMM, fieldCount: $0.template.fields.count)
        }
        choices = personal + examples
    }

    var visibleChoices: [Choice] {
        let tokens = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !tokens.isEmpty else { return choices }
        return choices.filter { choice in
            let haystack = (choice.name + " " + choice.summary + " " + choice.id).lowercased()
            return tokens.allSatisfy { haystack.contains($0) }
        }
    }

    private func template(for reference: String) throws -> Template {
        if let personal = try library.resolve(reference) { return personal.template }
        guard let starter = StarterTemplates.named(reference) else {
            throw LabelError.template("No template named “\(reference)”.")
        }
        return starter
    }

    /// Open a template for filling. A different template starts with its own empty form.
    func select(_ reference: String?) {
        selection = reference
        notice = nil
        loadProblem = nil
        guard let reference else {
            station = nil; review = nil
            return
        }
        do {
            let loaded = FormStation(template: try template(for: reference))
            station = loaded
            blankAllowed = []
            copiesText = "1"
            dateContext = clock()
            values = loaded.initialValues
        } catch {
            station = nil; review = nil
            loadProblem = "Could not open “\(reference)”: \(error)"
        }
    }

    // MARK: Review

    var copies: Int? { try? FormStation.copies(from: copiesText) }
    var canStage: Bool { station != nil && copiesProblem == nil && review?.canStage == true }

    func refresh() {
        guard let station else { review = nil; return }
        do {
            _ = try FormStation.copies(from: copiesText)
            copiesProblem = nil
        } catch { copiesProblem = "\(error)" }
        review = station.review(values: values, copies: copies ?? 1, blankAllowed: blankAllowed,
                                profile: profile(), dateContext: dateContext)
    }

    /// The label the review shows: staged exactly as shown, or a draft with [field] in place of blanks.
    var proofLabel: LabelBatch.Label? { review?.label ?? review?.draft }

    // MARK: Staging

    /// Adds the reviewed label to the queue. Re-reads the template and the clock first, and refuses
    /// (keeping the operator's values) when either changed since the proof they looked at.
    @discardableResult
    func stage(into enqueue: ([LabelBatch.Label], TapeKind?) -> Void) -> Bool {
        guard let reference = selection, let station else { return false }
        let current: Template
        do { current = try template(for: reference) }
        catch {
            let name = station.template.name
            reloadChoices()
            select(nil)
            notice = "“\(name)” is no longer saved. Choose another template."
            return false
        }
        if current != station.template {
            let kept = values, keptBlank = blankAllowed, keptCopies = copiesText
            select(reference)
            values = kept; blankAllowed = keptBlank; copiesText = keptCopies
            notice = "“\(current.name)” was edited since you opened it. Check the proof again."
            return false
        }
        let reviewed = review?.label?.bitmap
        dateContext = clock()
        refresh()
        guard canStage, let label = review?.label else { return false }
        if label.bitmap != reviewed {
            notice = "A date on the label changed since you reviewed it. Check the proof again."
            return false
        }
        enqueue([label], station.template.tapeHint)
        notice = nil
        return true
    }
}
#endif
