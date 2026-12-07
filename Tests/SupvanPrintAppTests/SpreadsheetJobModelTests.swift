#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

/// The re-usable spreadsheet job window's model against real files in a temporary directory, the real
/// queue and the simulated printer. No personal files, no hardware, nothing outside the temporary directory.
@MainActor
final class SpreadsheetJobModelTests: XCTestCase {
    private let template = Template(name: "Inventory", lengthMM: 45, elements: [
        .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
        .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}")),
    ], tape: "continuous")
    private var directory: URL!
    private var history: [PrintBatch] = []
    private var clock = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-job-model-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        history = []
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel() -> SpreadsheetJobModel {
        SpreadsheetJobModel(
            context: .init(templateID: "tools", template: template, values: [:], dateContext: .init(), defaultCopies: 1, gapMM: 0),
            store: SpreadsheetJobStore(directory: directory.appendingPathComponent("jobs")),
            history: { [unowned self] in history },
            now: { [unowned self] in clock })
    }

    private func write(_ csv: String, as name: String = "tools.csv") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try csv.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private let first = "SKU,title,code,Qty\nA1,Pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1\n"

    private func createdJob(_ model: SpreadsheetJobModel, csv: String? = nil) async throws -> SpreadsheetJob {
        await model.startNewJob(file: try write(csv ?? first))
        XCTAssertEqual(model.stage, .setup)
        model.name = "Workshop tools"
        model.createJob()
        XCTAssertNil(model.message)
        XCTAssertEqual(model.stage, .review)
        return try XCTUnwrap(model.job)
    }

    private func tick(_ seconds: TimeInterval = 60) { clock.addTimeInterval(seconds) }

    // MARK: End to end through a normal entry

    func testNewJobGuessesColumnsThenReviewQueuesExactlyWhatWasApproved() async throws {
        let model = makeModel()
        await model.startNewJob(file: try write(first))
        XCTAssertEqual(model.keyColumn, 0, "SKU is recognised as a key")
        XCTAssertEqual(model.quantityColumn, 3, "Qty is recognised as the quantity")
        XCTAssertEqual(model.name, "tools")
        XCTAssertTrue(model.setupDiagnostics.isEmpty)
        model.name = "Workshop tools"
        model.createJob()
        let comparison = try XCTUnwrap(model.comparison)
        XCTAssertEqual(comparison.rows.map(\.proposed), [6, 2, 1])
        XCTAssertEqual(model.labelsToQueue, 9)
        XCTAssertEqual(model.estimate.labels, 9)
        XCTAssertEqual(model.estimate.tapeMM, 405)
        XCTAssertTrue(model.canCommit)
        // The person lowers one row and skips another: the queue gets exactly that.
        model.setDecision(.print(4), for: "A1")
        model.setDecision(.skip, for: "C3")
        let app = AppModel(persist: false)
        let committed = try model.commit { labels in app.add(rendered: labels, requiredTape: self.template.tapeHint) }
        XCTAssertEqual(committed, .init(queued: 6, declared: 0))
        XCTAssertEqual(app.pending.map(\.displayName), ["Workshop tools · A1", "Workshop tools · B2"])
        XCTAssertEqual(app.pending.map(\.copies), [4, 2])
        XCTAssertEqual(app.pending.map(\.requiredTape), [.continuous, .continuous])
        let stored = try XCTUnwrap(model.store.list().jobs.first)
        XCTAssertEqual(stored.rows["A1"]?.runs.first?.copies, 4)
        XCTAssertNil(stored.rows["C3"], "a skipped row leaves no record")
        XCTAssertEqual(stored.lastFileName, "tools.csv")
    }

    func testSecondImportAfterConfirmedPrintsProposesOnlyTheTopUpWhateverTheOrder() async throws {
        let model = makeModel()
        let created = try await createdJob(model)
        let app = AppModel(persist: false)
        try model.commit { app.add(rendered: $0, requiredTape: self.template.tapeHint) }
        // The run's queue name is the queue row's name: that is how print history finds it again.
        let run = try XCTUnwrap(model.job?.rows["A1"]?.runs.first)
        XCTAssertEqual(app.pending.first?.displayName, run.queueName)

        // Print history now shows A1's six and B2's two labels; C3 was never printed.
        tick()
        history = [PrintBatch(date: clock, labels: [
            printedLabel(name: "Workshop tools · A1", copies: 6), printedLabel(name: "Workshop tools · B2", copies: 2),
        ])]
        tick()
        let reordered = try write("Qty,SKU,code,title\n1,C3,S5,Saw\n8,A1,P1,Pliers\n2,B2,H3,Hammer\n3,D4,N1,Nails\n", as: "tools-v2.csv")
        let again = makeModel()
        let job = try XCTUnwrap(again.jobs.first { $0.id == created.id })
        await again.openJob(job, file: reordered)
        XCTAssertEqual(again.stage, .review)
        let comparison = try XCTUnwrap(again.comparison)
        XCTAssertEqual(comparison.rows.map(\.key), ["C3", "A1", "B2", "D4"])
        XCTAssertEqual(comparison.row("A1")?.proposed, 2)
        XCTAssertEqual(comparison.row("A1")?.fulfilled, 6)
        XCTAssertEqual(comparison.row("B2")?.kind, .unchanged)
        XCTAssertEqual(comparison.row("D4")?.proposed, 3)
        XCTAssertTrue(comparison.row("C3")?.isBlocked ?? false, "C3 was queued and never confirmed: asked, not repeated")
        XCTAssertEqual(again.labelsToQueue, 5)
        XCTAssertEqual(again.job?.rows["A1"]?.runs.first?.confirmed, 6, "the confirmation was saved when the sheet opened")
        let queue = AppModel(persist: false)
        try again.commit { queue.add(rendered: $0, requiredTape: self.template.tapeHint) }
        XCTAssertEqual(queue.pending.map(\.copies), [2, 3])
        XCTAssertEqual(queue.pending.map(\.displayName), ["Workshop tools · A1", "Workshop tools · D4"])
    }

    private func printedLabel(name: String, copies: Int) -> SavedLabel {
        var label = SavedLabel(path: "/designer/\(name)", name: name, copies: copies)
        label.done = true
        return label
    }

    // MARK: The simulated printer

    func testSimulatedPrintsNeverCountAsConfirmedSoTheyAreAskedAboutNotRepeated() async throws {
        let model = makeModel()
        _ = try await createdJob(model)
        let app = AppModel(persist: false, log: FrameLogFile(url: directory.appendingPathComponent("frames.log")),
                           store: QueueStore(directory: directory.appendingPathComponent("queue")))
        app.forceSimulator = true
        let printer = SimulatedPrinter()
        await app.connect(simulator: printer)
        defer { app.disconnect() }
        try model.commit { app.add(rendered: $0, requiredTape: self.template.tapeHint) }
        let names = Set(app.pending.map(\.displayName))
        app.printAll()
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while app.busy || !app.pending.isEmpty {
            guard clock.now < deadline else { return XCTFail("simulated print did not finish") }
            try await clock.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(app.progress.done, 9)
        XCTAssertEqual(names, Set(try XCTUnwrap(model.job).openRuns.map(\.run.queueName)))
        // The simulator is not a printer: nothing reaches the print history.
        XCTAssertTrue(app.history.isEmpty)
        let reopened = makeModel()
        let job = try XCTUnwrap(reopened.jobs.first)
        await reopened.openJob(job, file: try write(first))
        XCTAssertEqual(reopened.comparison?.rows.map(\.proposed), [0, 0, 0])
        XCTAssertEqual(reopened.labelsToQueue, 0)
        // The person looked at the simulated output and says the labels were printed: now they count.
        for entry in try XCTUnwrap(reopened.job).openRuns { reopened.markPrinted(run: entry.run.id) }
        XCTAssertEqual(reopened.comparison?.rows.map(\.kind), [.unchanged, .unchanged, .unchanged])
        XCTAssertEqual(reopened.labelsToQueue, 0)
    }

    // MARK: Interrupted work

    func testInterruptedPrintShowsConfirmedCountAndWaitsForTheStripCheck() async throws {
        let model = makeModel()
        _ = try await createdJob(model)
        try model.commit { _ in }
        tick()
        history = [PrintBatch(date: clock, labels: [printedLabel(name: "Workshop tools · A1", copies: 3)])]
        let reopened = makeModel()
        await reopened.openJob(try XCTUnwrap(reopened.jobs.first), file: try write(first))
        let row = try XCTUnwrap(reopened.comparison?.row("A1"))
        XCTAssertEqual(row.openRuns.first?.confirmed, 3)
        XCTAssertEqual(row.openRuns.first?.unaccounted, 3)
        XCTAssertEqual(reopened.comparison?.rows.map(\.proposed), [0, 0, 0])
        // Setting a decision on a blocked row is ignored.
        reopened.setDecision(.print(6), for: "A1")
        XCTAssertEqual(reopened.decision(for: "A1"), .skip)
        XCTAssertEqual(try reopened.commit { _ in XCTFail("nothing may be queued while labels are unaccounted for") },
                       .init(queued: 0, declared: 0))
        // The strip has three: say the other three do not exist. Three more are proposed, and only three.
        reopened.markNotPrinted(run: try XCTUnwrap(row.openRuns.first?.id))
        let after = try XCTUnwrap(reopened.comparison?.row("A1"))
        XCTAssertEqual(after.kind, .incomplete)
        XCTAssertEqual(after.proposed, 3)
        XCTAssertEqual(reopened.decision(for: "A1"), .print(3))
    }

    func testLedgerIsOnDiskBeforeTheQueueReceivesTheLabels() async throws {
        let model = makeModel()
        _ = try await createdJob(model)
        var seen: SpreadsheetJob?
        try model.commit { _ in seen = self.makeModel().store.list().jobs.first }
        XCTAssertEqual(seen?.openRuns.count, 3, "a crash after queueing would find the runs; a crash before it cannot lose them")
    }

    func testALedgerThatCannotBeWrittenQueuesNothing() async throws {
        let model = makeModel()
        _ = try await createdJob(model)
        let jobs = directory.appendingPathComponent("jobs")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: jobs.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: jobs.path) }
        var queued = 0
        XCTAssertThrowsError(try model.commit { queued += $0.count })
        XCTAssertEqual(queued, 0)
    }

    func testAJobChangedElsewhereIsNotOverwrittenByAStaleReview() async throws {
        let model = makeModel()
        let created = try await createdJob(model)
        let stale = makeModel()
        await stale.openJob(try XCTUnwrap(stale.jobs.first { $0.id == created.id }), file: try write(first))
        // Meanwhile a second window queues the same rows.
        try model.commit { _ in }
        var queued = 0
        XCTAssertThrowsError(try stale.commit { queued += $0.count }) { error in
            XCTAssertTrue(String(describing: error).contains("changed since you opened the sheet"))
        }
        XCTAssertEqual(queued, 0)
        XCTAssertEqual(model.store.list().jobs.first?.openRuns.count, 3)
    }

    // MARK: Diagnostics through the window

    func testRenamedColumnsStopAtReconnectWithSuggestionsAndSaveTheRepair() async throws {
        let model = makeModel()
        let created = try await createdJob(model)
        try model.commit { _ in }
        let renamed = try write("sku,Title,CODE,Quantity\nA1,Pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1\n", as: "renamed.csv")
        let again = makeModel()
        await again.openJob(try XCTUnwrap(again.jobs.first { $0.id == created.id }), file: renamed)
        XCTAssertEqual(again.stage, .reconnect)
        XCTAssertEqual(Set(again.gaps.map(\.role)), [.key, .quantity, .field("title"), .field("code")])
        XCTAssertTrue(again.gaps.allSatisfy { $0.reason == .missing })
        XCTAssertEqual(again.choices[.key], .column(0), "the near match is pre-selected, not applied")
        XCTAssertNil(again.comparison)
        XCTAssertNil(again.choices[.quantity], "“Quantity” is not a confident match for “Qty”")
        XCTAssertFalse(again.canApplyReconnect, "every gap needs an explicit choice")
        again.choices[.quantity] = .column(3)
        XCTAssertTrue(again.canApplyReconnect)
        again.applyReconnect()
        XCTAssertEqual(again.stage, .review)
        XCTAssertEqual(again.comparison?.row("A1")?.openRuns.count, 1)
        // Nothing is stored until the review is saved.
        XCTAssertEqual(again.store.list().jobs.first?.keyHeader, "SKU")
        try again.commit { _ in }
        let stored = try XCTUnwrap(again.store.list().jobs.first)
        XCTAssertEqual(stored.keyHeader, "sku")
        XCTAssertEqual(stored.quantityHeader, "Quantity")
        XCTAssertEqual(stored.fieldSources["title"], .header("Title"))
    }

    func testCollidingKeysAreExplainedAndLeaveTheRestWorking() async throws {
        let model = makeModel()
        await model.startNewJob(file: try write("SKU,title,code,Qty\nA1,Pliers,P1,6\nA1,Pliers 2,P2,1\n,Orphan,O1,1\nD4,Nails,N1,5\n"))
        let setup = model.setupDiagnostics
        XCTAssertEqual(Set(setup.map(\.id)), ["duplicate-key-A1", "blank-key"])
        model.createJob()
        let comparison = try XCTUnwrap(model.comparison)
        XCTAssertEqual(comparison.rows.map(\.key), ["D4"])
        XCTAssertEqual(comparison.held.map(\.sheetRow), [1, 2, 3])
        XCTAssertEqual(model.labelsToQueue, 5)
        XCTAssertTrue(comparison.diagnostics.first { $0.id == "duplicate-key-A1" }?.detail.contains("Rows 1 and 2 share") ?? false)
    }

    func testWrongKeyOrWorksheetNeedsConfirmationBeforeAdding() async throws {
        let model = makeModel()
        let created = try await createdJob(model, csv: "SKU,title,code,Qty\nA1,Pliers,P1,1\nB2,Hammer,H3,1\nC3,Saw,S5,1\nD4,Nails,N1,1\n")
        try model.commit { _ in }
        let other = try write("SKU,title,code,Qty\nQ1,Pliers,P1,1\nQ2,Hammer,H3,1\nQ3,Saw,S5,1\nQ4,Nails,N1,1\n", as: "other.csv")
        let again = makeModel()
        await again.openJob(try XCTUnwrap(again.jobs.first { $0.id == created.id }), file: other)
        XCTAssertEqual(again.warningsToConfirm.count, 1)
        XCTAssertFalse(again.canCommit)
        XCTAssertThrowsError(try again.commit { _ in })
        again.confirmedWarnings = true
        XCTAssertTrue(again.canCommit)

        // A job made from a named worksheet opened on a plain CSV asks the same.
        let sheeted = makeModel()
        var job = try SpreadsheetJob.make(name: "From workbook", templateID: "tools", template: template,
                                          table: try SpreadsheetTable.parse(first),
                                          mapping: .suggested(template: template, table: try SpreadsheetTable.parse(first), values: [:]),
                                          keyColumn: 0, quantityColumn: 3, defaultCopies: 1, sheet: "Labels", now: clock)
        job.sheet = "Labels"
        try sheeted.store.save(job)
        sheeted.refresh()
        await sheeted.openJob(try XCTUnwrap(sheeted.jobs.first { $0.name == "From workbook" }), file: try write(first))
        XCTAssertNotNil(sheeted.warningsToConfirm.first { $0.contains("plain CSV") })
        XCTAssertFalse(sheeted.canCommit)
        XCTAssertThrowsError(try sheeted.commit { _ in XCTFail("nothing may be queued before the sheet is confirmed") })
        sheeted.confirmedWarnings = true
        XCTAssertTrue(sheeted.canCommit)
    }

    func testUnreadableFilesAndDuplicateNamesAreReportedNotSwallowed() async throws {
        let model = makeModel()
        await model.startNewJob(file: directory.appendingPathComponent("missing.csv"))
        XCTAssertEqual(model.stage, .jobs)
        XCTAssertTrue(model.message?.contains("Could not read “missing.csv”") ?? false)
        let old = try write("not a workbook", as: "legacy.xls")
        await model.startNewJob(file: old)
        XCTAssertEqual(model.stage, .jobs)
        XCTAssertTrue(model.message?.contains(".xlsx or .csv") ?? false)
        _ = try await createdJob(makeModel())
        let duplicate = makeModel()
        await duplicate.startNewJob(file: try write(first))
        duplicate.name = "workshop TOOLS"
        duplicate.createJob()
        XCTAssertTrue(duplicate.message?.contains("already exists") ?? false)
        XCTAssertEqual(duplicate.stage, .setup)
        duplicate.name = ""
        XCTAssertNil(try? duplicate.setupResult.get())
    }

    func testAlreadyPrintedBaselineAndRetypedKeysThroughTheWindow() async throws {
        let model = makeModel()
        _ = try await createdJob(model)
        model.declareAllAlreadyPrinted()
        XCTAssertEqual(model.labelsToQueue, 0)
        XCTAssertEqual(model.declaredCount, 9)
        XCTAssertTrue(model.canCommit)
        let committed = try model.commit { _ in XCTFail("declared labels are never queued") }
        XCTAssertEqual(committed, .init(queued: 0, declared: 9))
        let retyped = try write("SKU,title,code,Qty\na-1,Pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1\n", as: "retyped.csv")
        let again = makeModel()
        await again.openJob(try XCTUnwrap(again.jobs.first), file: retyped)
        XCTAssertEqual(again.labelsToQueue, 0, "a retyped key is not printed unprompted")
        XCTAssertEqual(again.comparison?.row("a-1")?.possibleRenameOf, "A1")
        again.treatAsRenamed(newKey: "a-1")
        XCTAssertEqual(again.comparison?.row("a-1")?.kind, .unchanged)
        XCTAssertEqual(again.comparison?.removed.count, 0)
        XCTAssertEqual(again.job?.rows["a-1"]?.runs.first?.origin, .declared)
        XCTAssertNil(again.job?.rows["A1"])
    }

    func testDeletingAJobKeepsEverythingElse() async throws {
        let model = makeModel()
        let created = try await createdJob(model)
        model.showJobs()
        XCTAssertEqual(model.jobs.count, 1)
        model.delete(created)
        XCTAssertEqual(model.jobs.count, 0)
        XCTAssertEqual(model.store.list().jobs.count, 0)
    }
}
#endif
