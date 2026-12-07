#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

/// The job sheet inside the app: reached from History, built from the records on disk and in the queue, saved
/// as previewed, and never sending anything to a printer. Everything uses temporary directories and the simulator.
@MainActor
final class JobSheetAppTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let fixedNow = Date(timeIntervalSince1970: 1_800_100_000)

    private struct Rig {
        let directory: URL
        let defaults: UserDefaults
        let suite: String
    }

    private func rig() throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-jobsheet-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let suite = "supvan-jobsheet-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        return Rig(directory: directory, defaults: defaults, suite: suite)
    }

    /// A relaunch: a fresh model on the same folder and the same saved settings.
    private func app(_ rig: Rig, persist: Bool = true) -> AppModel {
        let model = AppModel(persist: persist, log: FrameLogFile(url: rig.directory.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: rig.directory), printDefaults: rig.defaults,
                             cueOutput: SilentCueOutput(), reminderClient: DisabledReminderClient(),
                             bridgeCredentialStore: InMemoryBridgeCredentialStore())
        model.forceSimulator = true
        return model
    }

    private func page(_ seed: Int) -> Bitmap { Bitmap(width: 40, height: 12) { x, y in (x + y * 2 + seed) % 7 == 0 } }

    private func saveRecords(_ rig: Rig) throws {
        let store = QueueStore(directory: rig.directory)
        var printed = SavedLabel(path: "/designer/x", name: "Pantry jar", dots: page(1), lengthMM: 44, requiredTape: .continuous,
                                 copies: 3, done: true)
        printed.printedPage = PrintedPage(dots: PackedBitmap(page(1)), lengthMM: 44, tape: .continuous)
        try store.record(PrintBatch(date: t0, labels: [printed]))
        var open = SavedLabel(path: "/designer/y", name: "Interrupted", dots: page(2), lengthMM: 44, requiredTape: .continuous,
                              copies: 6)
        open.copyReview = CopyReview(requested: 6, confirmed: 2)
        try store.saveQueue([open])
        var job = SpreadsheetJob(name: "Freezer meals", templateID: "food", templateName: "Food", created: t0, sheet: nil, keyHeader: "Code",
                                 quantityHeader: "Qty", defaultCopies: 1, fieldSources: ["Item": .header("Item")])
        job.rows["F-01"] = JobRow(key: "F-01", runs: [
            JobRun(origin: .queued, date: t0.addingTimeInterval(60), sheetRow: 1, fields: ["Item": "Chilli"], targetQuantity: 6, copies: 6,
                   queueName: "Freezer meals · F-01", proofDigest: "ab", confirmed: 3, markedFulfilled: 3,
                   markedDate: t0.addingTimeInterval(120)),
        ])
        try SpreadsheetJobStore(directory: rig.directory.appendingPathComponent("SpreadsheetJobs")).save(job)
    }

    /// The three kinds of record a sheet reads: History, the saved queue and the spreadsheet job files.
    private func records(_ directory: URL) throws -> [String: Data] {
        var found: [String: Data] = [:]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil))
        for case let url as URL in enumerator where !url.hasDirectoryPath && url.pathExtension == "json" {
            found[url.resolvingSymlinksInPath().path.replacingOccurrences(of: directory.resolvingSymlinksInPath().path, with: "")] = try Data(contentsOf: url)
        }
        return found
    }

    func testPrivateCopyCountsStayOutOfJobSheets() throws {
        let model = app(try rig(), persist: false)
        model.add(designed: [("Session label", page(3), [], 3)], sensitive: true)
        model.queue[0].copyReview = CopyReview(requested: 3, confirmed: 1)
        XCTAssertTrue(model.jobSheetInput().queue.isEmpty)
        XCTAssertEqual(model.queue.count, 1)
    }

    // MARK: Entry points

    func testTheMenuReachesTheSheetOverHistoryWithoutAddingAPage() throws {
        let model = app(try rig(), persist: false)
        model.workspacePage = .queue
        model.showJobSheet()
        XCTAssertEqual(model.workspacePage, .history)
        XCTAssertTrue(model.jobSheetPresented)
        XCTAssertEqual(model.windowRequest?.scene, .workspace)
        XCTAssertEqual(WorkspacePage.allCases.map(\.rawValue), ["Queue", "Designer", "History", "Household", "Printer"],
                       "The job sheet is a sheet over History, not a new page, and Printer Doctor is unchanged")
    }

    func testSnapshotModelNeverReadsTheRealSpreadsheetJobs() throws {
        let rig = try rig()
        try saveRecords(rig)
        let model = app(rig, persist: false)
        XCTAssertTrue(model.jobSheetInput().jobs.isEmpty)
        XCTAssertNil(model.makeJobSheetModel().sheet.entries.first { $0.origin == .spreadsheetRun })
    }

    // MARK: Same document after a restart; nothing migrated

    func testAfterARestartTheSameRecordsGiveTheSameFileAndChoicesAreRemembered() throws {
        let rig = try rig()
        try saveRecords(rig)
        let before = try records(rig.directory)

        let first = JobSheetModel(defaults: rig.defaults, clock: { self.fixedNow }, source: app(rig).jobSheetInput)
        XCTAssertEqual(first.sheet.entries.map(\.origin), [.printHistory, .spreadsheetRun, .openCount])
        first.options.labels = false
        first.options.digests = false
        first.format = .csv
        let firstText = first.fileText

        // A new process: new app model, new sheet model, same folder and settings.
        let second = JobSheetModel(defaults: rig.defaults, clock: { self.fixedNow }, source: app(rig).jobSheetInput)
        XCTAssertFalse(second.options.labels)
        XCTAssertFalse(second.options.digests)
        XCTAssertTrue(second.options.counts)
        XCTAssertEqual(second.format, .csv)
        XCTAssertEqual(second.fileText, firstText)
        XCTAssertFalse(second.fileText.contains("Pantry jar"))
        let after = try records(rig.directory)
        for (name, data) in before { XCTAssertEqual(after[name], data, "\(name) was changed") }
        // The app model itself creates its reminder list when it starts. The sheet adds nothing of its own.
        XCTAssertEqual(Set(after.keys).subtracting(before.keys), ["/expiry-reminders.json"])
    }

    // MARK: Export saves the previewed text

    func testExportWritesExactlyThePreviewedTextAndNothingElse() throws {
        let rig = try rig()
        try saveRecords(rig)
        let model = JobSheetModel(defaults: rig.defaults, clock: { self.fixedNow }, source: app(rig).jobSheetInput)
        let target = rig.directory.appendingPathComponent("export.json")
        XCTAssertTrue(model.write(to: target))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), model.fileText)
        let decoded = try JSONDecoder.iso.decode(JobSheet.self, from: Data(contentsOf: target))
        XCTAssertEqual(decoded.manifestDigest, model.sheet.manifestDigest)
        XCTAssertEqual(decoded.format, "supvan-job-sheet")
        XCTAssertEqual(model.suggestedFileName, "Supvan job sheet \(Self.day(fixedNow)).json")
        let denied = rig.directory.appendingPathComponent("no/such/folder/export.json")
        XCTAssertFalse(model.write(to: denied))
        XCTAssertTrue(model.notice?.hasPrefix("Could not save") == true)
    }

    func testTheOnScreenPreviewIsOnlyTruncatedWhenLongAndSaysSo() throws {
        let rig = try rig()
        let long = (0..<200).map { SavedLabel(path: "/x", name: "Label \($0)", copies: 1, done: true) }
        let model = JobSheetModel(defaults: nil, clock: { self.fixedNow }) {
            JobSheetInput(history: [PrintBatch(date: self.t0, labels: long)])
        }
        XCTAssertGreaterThan(model.fileText.count, JobSheetModel.previewCharacterLimit)
        XCTAssertTrue(model.previewText.contains("more characters in the saved file"))
        let target = rig.directory.appendingPathComponent("all.json")
        XCTAssertTrue(model.write(to: target))
        XCTAssertTrue(try String(contentsOf: target, encoding: .utf8).contains("Label 199"))
    }

    // MARK: Copy recovery

    func testAnOpenCopyCountClearsOnceThePersonCountsUsableCopies() throws {
        let rig = try rig()
        let model = app(rig, persist: false)
        var open = SavedLabel(path: "/designer/y", name: "Pantry", dots: TestPattern.borderAndGrid(lengthMM: 45), lengthMM: 45, copies: 5)
        open.copyReview = CopyReview(requested: 10, confirmed: 5)
        let row = try XCTUnwrap(model.restore([open], asDone: true).first)
        let sheet = JobSheet.build(model.jobSheetInput())
        XCTAssertEqual(sheet.entries.map(\.origin), [.openCount])
        XCTAssertEqual(sheet.entries.first?.uncertain, 5)
        XCTAssertEqual(sheet.totals.uncertainCopies, 5)
        model.reconcileCopies(row.id, usable: 6)
        XCTAssertTrue(JobSheet.build(model.jobSheetInput()).entries.isEmpty, "The count is resolved by copy recovery; the sheet follows it")
    }

    // MARK: Simulator and targets, with no writes

    func testSimulatedPrinterGetsE11RowsAndTheSheetSendsNothing() async throws {
        let rig = try rig()
        let printer = SimulatedPrinter()
        let model = app(rig, persist: false)
        await model.connect(simulator: printer)
        defer { model.disconnect() }
        let writesBefore = printer.writes.count
        let sheet = JobSheet.build({
            var input = model.jobSheetInput()
            input.history = [PrintBatch(date: t0, labels: [SavedLabel(path: "/x", name: "A", lengthMM: 44, requiredTape: .continuous, copies: 1, done: true)])]
            return input
        }())
        let targets = try XCTUnwrap(sheet.targets)
        XCTAssertEqual(targets.map(\.model), ["E11", "E11"])
        XCTAssertTrue(targets.allSatisfy { $0.action != .planOnly })
        XCTAssertEqual(printer.writes.count, writesBefore, "Building the sheet writes nothing to the printer")
        XCTAssertFalse(printer.writes.contains(Frames.command(Cmd.startPrint)))
    }

    func testAnUnsupportedModelIsPlannedForAndOffersNoWrite() async throws {
        let rig = try rig()
        let model = app(rig, persist: false)
        model.rejectedHardware = ObservedHardware.unsupported(model: "E12", family: .e12)
        var input = model.jobSheetInput()
        input.history = [PrintBatch(date: t0, labels: [SavedLabel(path: "/x", name: "A", lengthMM: 44, requiredTape: .continuous, copies: 1, done: true)])]
        let sheet = JobSheet.build(input)
        let plan = try XCTUnwrap(sheet.targets?.first { $0.action == .planOnly })
        XCTAssertEqual(plan.model, "E12")
        XCTAssertFalse(plan.action.allowsPrinterWrites)
        XCTAssertEqual(sheet.targets?.filter(\.action.allowsPrinterWrites).map(\.model), ["E11", "E11"])
        XCTAssertEqual(JobSheetView.verdict(for: plan), "\(plan.evidence.title). Plan only: nothing is sent to this printer.")
    }

    // MARK: Row text only carries chosen groups

    func testRowTextShowsOnlyTheChosenInformation() throws {
        var entry = JobSheetEntry(row: 2, origin: .spreadsheetRun, status: .operatorCounted)
        entry.name = "Freezer meals · F-01"
        entry.confirmed = 3
        entry.requested = 6
        entry.uncertain = 0
        entry.correctedQuantity = 6
        entry.correctionNote = "3 marked printed"
        entry.followsRow = 1
        entry.tape = .continuous
        entry.lengthMM = 44
        XCTAssertEqual(JobSheetView.detailLine(entry),
                       "Spreadsheet run · 3 of 6 confirmed · corrected to 6 (3 marked printed) · follows row 1 · continuous 44 mm")
        XCTAssertEqual(JobSheetView.detailLine(JobSheetEntry(row: 1, origin: .printHistory, status: .confirmed)), "No details chosen")
        XCTAssertNil(JobSheetView.recordLine(entry))
        entry.countedInRow = 1
        XCTAssertTrue(JobSheetView.detailLine(entry).contains("already counted in row 1"))
    }

    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
#endif
