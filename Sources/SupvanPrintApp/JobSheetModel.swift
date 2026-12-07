#if os(macOS)
import AppKit
import Foundation
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers

/// State behind the job sheet window. The sheet itself is built in SupvanLabels (`JobSheet`); this model reads the
/// records once per refresh, rebuilds the sheet when a choice changes and saves exactly the text that is previewed.
/// It never writes to History, the queue, a spreadsheet job or a printer.
@MainActor
final class JobSheetModel: ObservableObject {
    enum Format: String, CaseIterable, Identifiable {
        case json, csv

        var id: Self { self }
        var title: String { rawValue.uppercased() }
        var contentType: UTType { self == .json ? .json : .commaSeparatedText }
        var detail: String {
            self == .json
                ? "Everything chosen, with the target recommendation and the limits of the records."
                : "One row per entry for a spreadsheet. The recommendation and limits are not in a CSV."
        }
    }

    static let optionsKey = "jobSheet.options.v1"
    static let formatKey = "jobSheet.format.v1"
    static let titleLimit = 80

    private let source: () -> JobSheetInput
    private let defaults: UserDefaults?
    private let clock: () -> Date
    private var input: JobSheetInput

    @Published var options: JobSheetOptions { didSet { optionsChanged() } }
    @Published var format: Format { didSet { formatChanged() } }
    @Published var title: String { didSet { rebuild() } }
    @Published private(set) var sheet: JobSheet
    @Published private(set) var fileText = ""
    @Published private(set) var notice: String?

    init(defaults: UserDefaults?, clock: @escaping () -> Date = { Date() }, source: @escaping () -> JobSheetInput) {
        self.defaults = defaults
        self.clock = clock
        self.source = source
        var first = source()
        first.generated = clock()
        input = first
        options = Self.savedOptions(in: defaults)
        format = defaults?.string(forKey: Self.formatKey).flatMap(Format.init(rawValue:)) ?? .json
        title = first.title
        sheet = JobSheet.build(first, options: Self.savedOptions(in: defaults))
        rebuild()
    }

    // MARK: Saved choices

    private static func savedOptions(in defaults: UserDefaults?) -> JobSheetOptions {
        guard let data = defaults?.data(forKey: optionsKey),
              let saved = try? JSONDecoder().decode(JobSheetOptions.self, from: data) else { return .standard }
        return saved
    }

    private func optionsChanged() {
        if let data = try? JSONEncoder().encode(options) { defaults?.set(data, forKey: Self.optionsKey) }
        rebuild()
    }

    private func formatChanged() {
        defaults?.set(format.rawValue, forKey: Self.formatKey)
        rebuild()
    }

    // MARK: Building

    /// Read the records again. The sheet's own time moves on; its manifest digest does not unless the records change.
    func refresh() {
        var next = source()
        next.generated = clock()
        next.title = cleanTitle
        input = next
        notice = nil
        rebuild()
    }

    private var cleanTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return String((trimmed.isEmpty ? "Job sheet" : trimmed).prefix(Self.titleLimit))
    }

    private func rebuild() {
        input.title = cleanTitle
        sheet = JobSheet.build(input, options: options)
        switch format {
        case .json: fileText = (try? sheet.json()) ?? ""
        case .csv: fileText = sheet.csv()
        }
    }

    var isEmpty: Bool { sheet.entries.isEmpty }

    /// `Supvan job sheet 2026-12-06.json`, dated in this Mac's time zone.
    var suggestedFileName: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return "Supvan job sheet \(formatter.string(from: sheet.generated)).\(format.rawValue)"
    }

    /// The first part of the file, for the on-screen preview. The saved file always has all of it.
    static let previewCharacterLimit = 12_000

    var previewText: String {
        guard fileText.count > Self.previewCharacterLimit else { return fileText }
        let hidden = fileText.count - Self.previewCharacterLimit
        return String(fileText.prefix(Self.previewCharacterLimit)) + "\n… \(hidden) more characters in the saved file"
    }

    // MARK: Export

    /// Save exactly the text that is previewed.
    @discardableResult
    func write(to url: URL) -> Bool {
        do {
            try Data(fileText.utf8).write(to: url, options: .atomic)
            notice = "Saved \(url.lastPathComponent)."
            return true
        } catch {
            notice = "Could not save the job sheet. \(error.localizedDescription)"
            return false
        }
    }

    func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedFileName
        panel.allowedContentTypes = [format.contentType]
        panel.canCreateDirectories = true
        panel.message = "The job sheet is saved as shown in the preview. Nothing is sent anywhere."
        if panel.runModal() == .OK, let url = panel.url { write(to: url) }
    }

    func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        notice = NSPasteboard.general.setString(fileText, forType: .string)
            ? "Copied the \(format.title) text." : "Could not copy to the clipboard."
    }

    // MARK: Display

    /// `2026-12-06 17:40 PST`, in this Mac's time zone.
    static func timestamp(_ date: Date) -> String { LibraryBackupModel.timestamp(date) }
}

extension AppModel {
    /// What a job sheet reads. Spreadsheet jobs come from the store beside the queue, so a model with
    /// `persist: false` (snapshots) never reads the real ones. Nothing here is written.
    func jobSheetInput() -> JobSheetInput {
        let jobs = persist
            ? SpreadsheetJobStore(directory: store.directory.appendingPathComponent("SpreadsheetJobs", isDirectory: true)).list().jobs
            : []
        return JobSheetInput(title: "Job sheet", history: history, jobs: jobs, queue: queue.filter { !$0.sensitive }.map(saved), generated: Date(),
                             connected: observedConnectedHardware ?? rejectedHardware, stock: detectedStock, presets: stockPresets)
    }

    func makeJobSheetModel(defaults: UserDefaults? = nil) -> JobSheetModel {
        JobSheetModel(defaults: defaults ?? (persist ? .standard : nil)) { [weak self] in self?.jobSheetInput() ?? JobSheetInput() }
    }

    func showJobSheet() {
        showWorkspace(.history)
        jobSheetPresented = true
    }
}
#endif
