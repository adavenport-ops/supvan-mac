import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

/// Re-usable spreadsheet jobs: stable keys, saved mapping, per-row fulfilled quantities and the explicit
/// repeat-import compare. Everything runs on synthetic sheets in a temporary directory.
final class SpreadsheetJobTests: XCTestCase {
    private let template = Template(name: "Inventory", lengthMM: 45, elements: [
        .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
        .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}")),
    ])
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func table(_ csv: String) throws -> SpreadsheetTable { try SpreadsheetTable.parse(csv) }

    private func makeJob(_ csv: String = "SKU,title,code,Qty\nA1,Pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1",
                         name: String = "Workshop tools") throws -> (SpreadsheetJob, SpreadsheetTable) {
        let sheet = try table(csv)
        let mapping = SpreadsheetMapping.suggested(template: template, table: sheet, values: [:])
        let job = try SpreadsheetJob.make(name: name, templateID: "tools", template: template, table: sheet, mapping: mapping,
                                          keyColumn: 0, quantityColumn: 3, defaultCopies: 1, now: t0)
        return (job, sheet)
    }

    private func compare(_ job: SpreadsheetJob, _ sheet: SpreadsheetTable) throws -> SpreadsheetJobComparison {
        try SpreadsheetJobComparison.make(job: job, template: template, table: sheet)
    }

    /// Queue the proposal as shown and return the job with its new runs.
    private func queueProposal(_ job: SpreadsheetJob, _ sheet: SpreadsheetTable, at now: Date) throws
        -> (job: SpreadsheetJob, labels: [LabelBatch.Label]) {
        let comparison = try compare(job, sheet)
        let plan = try comparison.plan(decisions: comparison.defaultDecisions(), now: now)
        return (plan.job, plan.labels)
    }

    private func history(_ job: SpreadsheetJob, key: String, copies: Int, at date: Date, done: Bool = true) -> PrintBatch {
        var label = SavedLabel(path: "/designer/x", name: SpreadsheetJob.queueName(job: job.name, key: key), copies: copies)
        label.done = done
        return PrintBatch(date: date, labels: [label])
    }

    // MARK: First import and the 6 -> 8 top-up

    func testFirstImportProposesEveryRowAtItsQuantityAndRecordsProofs() throws {
        let (job, sheet) = try makeJob()
        let comparison = try compare(job, sheet)
        XCTAssertEqual(comparison.rows.map(\.kind), [.added, .added, .added])
        XCTAssertEqual(comparison.rows.map(\.proposed), [6, 2, 1])
        XCTAssertTrue(comparison.rows.allSatisfy(\.selectedByDefault))
        let queued = try queueProposal(job, sheet, at: t0)
        XCTAssertEqual(queued.labels.map(\.copies), [6, 2, 1])
        XCTAssertEqual(queued.labels.map(\.name), ["Workshop tools · A1", "Workshop tools · B2", "Workshop tools · C3"])
        let run = try XCTUnwrap(queued.job.rows["A1"]?.runs.first)
        XCTAssertEqual(run.fields, ["title": "Pliers", "code": "P1"])
        XCTAssertEqual(run.targetQuantity, 6)
        XCTAssertEqual(run.proofDigest?.count, 64)
        XCTAssertEqual(run.date, t0)
        XCTAssertEqual(run.sheetRow, 1)
        XCTAssertTrue(run.isOpen)
        XCTAssertEqual(job.rows.count, 0, "planning leaves the original job untouched")
    }

    func testSixToEightProposesTwoOnlyAfterSixAreConfirmedOrMarked() throws {
        let (job, sheet) = try makeJob()
        let queued = try queueProposal(job, sheet, at: t0).job
        let later = try table("SKU,title,code,Qty\nA1,Pliers,P1,8\nB2,Hammer,H3,2\nC3,Saw,S5,1")

        // Queued but nothing confirmed: nothing is proposed, for any row, and the reason is stated.
        var comparison = try compare(queued, later)
        XCTAssertEqual(comparison.rows.map(\.proposed), [0, 0, 0])
        XCTAssertTrue(comparison.rows.allSatisfy(\.isBlocked))
        XCTAssertTrue(try XCTUnwrap(comparison.row("A1")).notes.joined().contains("6 queued"))
        XCTAssertEqual(comparison.defaultDecisions().values.filter { $0 != .skip }.count, 0)

        // Four confirmed, two unaccounted: still nothing.
        var partial = queued.reconciled(with: [history(job, key: "A1", copies: 4, at: t0.addingTimeInterval(60))])
        XCTAssertEqual(partial.rows["A1"]?.runs.first?.confirmed, 4)
        XCTAssertEqual(try compare(partial, later).row("A1")?.proposed, 0)

        // Six confirmed: two more are proposed, as a quantity difference.
        partial = queued.reconciled(with: [history(job, key: "A1", copies: 6, at: t0.addingTimeInterval(60))])
        comparison = try compare(partial, later)
        let row = try XCTUnwrap(comparison.row("A1"))
        XCTAssertEqual(row.kind, .quantity)
        XCTAssertEqual(row.fulfilled, 6)
        XCTAssertEqual(row.proposed, 2)
        XCTAssertEqual(row.quantityChange?.old, 6)
        XCTAssertEqual(row.quantityChange?.new, 8)
        XCTAssertTrue(row.selectedByDefault)
        XCTAssertEqual(comparison.quantityDifferences.map(\.key), ["A1"])

        // Marking the six as printed gives the same answer, with its own date.
        let marked = queued.markingFulfilled(run: try XCTUnwrap(queued.rows["A1"]?.runs.first?.id), now: t0.addingTimeInterval(120))
        XCTAssertEqual(marked.rows["A1"]?.runs.first?.markedFulfilled, 6)
        XCTAssertEqual(marked.rows["A1"]?.runs.first?.markedDate, t0.addingTimeInterval(120))
        XCTAssertEqual(try compare(marked, later).row("A1")?.proposed, 2)

        // The top-up is a second run. The first run, its date and its proof are not rewritten.
        let plan = try compare(marked, later).plan(decisions: ["A1": .print(2)], now: t0.addingTimeInterval(180))
        XCTAssertEqual(plan.labels.map(\.copies), [2])
        let runs = try XCTUnwrap(plan.job.rows["A1"]?.runs)
        XCTAssertEqual(runs.count, 2)
        XCTAssertEqual(runs[0], marked.rows["A1"]?.runs.first)
        XCTAssertEqual(runs[1].copies, 2)
        XCTAssertEqual(runs[1].targetQuantity, 8)
        XCTAssertEqual(runs[1].date, t0.addingTimeInterval(180))
        XCTAssertEqual(runs[1].proofDigest, runs[0].proofDigest, "same text renders the same proof")
    }

    func testQuantityDecreaseAndExactMatchProposeNothing() throws {
        let (job, sheet) = try makeJob()
        var ledger = try queueProposal(job, sheet, at: t0).job
        for key in ["A1", "B2", "C3"] {
            let run = try XCTUnwrap(ledger.rows[key]?.runs.first?.id)
            ledger = ledger.markingFulfilled(run: run, now: t0)
        }
        let same = try compare(ledger, sheet)
        XCTAssertEqual(same.rows.map(\.kind), [.unchanged, .unchanged, .unchanged])
        XCTAssertEqual(same.rows.map(\.proposed), [0, 0, 0])
        XCTAssertTrue(same.autoQueued.isEmpty)
        let fewer = try compare(ledger, try table("SKU,title,code,Qty\nA1,Pliers,P1,4\nB2,Hammer,H3,2\nC3,Saw,S5,1"))
        let row = try XCTUnwrap(fewer.row("A1"))
        XCTAssertEqual(row.kind, .quantity)
        XCTAssertEqual(row.proposed, 0)
        XCTAssertFalse(row.selectedByDefault)
        XCTAssertTrue(row.notes.joined().contains("6 already made"))
    }

    // MARK: Order does not matter

    func testReorderedRowsAndColumnsFindTheSameKeysAndProposeTheSame() throws {
        let (job, sheet) = try makeJob()
        var ledger = try queueProposal(job, sheet, at: t0).job
        ledger = ledger.reconciled(with: [
            history(job, key: "A1", copies: 6, at: t0), history(job, key: "B2", copies: 2, at: t0),
            history(job, key: "C3", copies: 1, at: t0),
        ])
        let shuffled = try table("Qty,code,title,SKU\n1,S5,Saw,C3\n9,N1,Nails,D4\n8,P1,Pliers,A1\n2,H3,Hammer,B2")
        let comparison = try compare(ledger, shuffled)
        XCTAssertEqual(comparison.rows.map(\.key), ["C3", "D4", "A1", "B2"], "sheet order is kept for review")
        XCTAssertEqual(comparison.row("C3")?.kind, .unchanged)
        XCTAssertEqual(comparison.row("B2")?.kind, .unchanged)
        XCTAssertEqual(comparison.row("D4")?.kind, .added)
        XCTAssertEqual(comparison.row("D4")?.proposed, 9)
        XCTAssertEqual(comparison.row("A1")?.proposed, 2)
        XCTAssertEqual(comparison.row("A1")?.sheetRow, 3)
        XCTAssertEqual(comparison.removed.count, 0)
        // The proof is rendered from the row the key has now, not the row it had before.
        let proof = try comparison.proof(for: try XCTUnwrap(comparison.row("A1")))
        let expected = try Renderer.render(template, record: ["title": "Pliers", "code": "P1"]).bitmap
        XCTAssertEqual(proof.bitmap, expected)
    }

    // MARK: Changed, removed, renamed

    func testChangedTextIsShownAndNeverSelectedByDefault() throws {
        let (job, sheet) = try makeJob()
        let queued = try queueProposal(job, sheet, at: t0).job
        let ledger = queued.markingFulfilled(run: try XCTUnwrap(queued.rows["A1"]?.runs.first?.id), now: t0)
        let edited = try table("SKU,title,code,Qty\nA1,Long-nose pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1")
        let comparison = try compare(ledger, edited)
        let row = try XCTUnwrap(comparison.row("A1"))
        XCTAssertEqual(row.kind, .changed)
        XCTAssertEqual(row.fieldChanges.map(\.summary), ["title: “Pliers” → “Long-nose pliers”"])
        XCTAssertEqual(row.proposed, 6, "labels for the new text count from zero")
        XCTAssertFalse(row.selectedByDefault, "a changed label is never reprinted unprompted")
        XCTAssertEqual(comparison.defaultDecisions()["A1"], .skip)
        XCTAssertEqual(comparison.changed.map(\.key), ["A1"])
        // Choosing it prints the new text and keeps the old proof beside it.
        let plan = try comparison.plan(decisions: ["A1": .print(6)], now: t0.addingTimeInterval(10))
        let runs = try XCTUnwrap(plan.job.rows["A1"]?.runs)
        XCTAssertEqual(runs.map(\.fields["title"]), ["Pliers", "Long-nose pliers"])
        XCTAssertNotEqual(runs[0].proofDigest, runs[1].proofDigest)
        // Reverting the text makes the first run count again: six already made, nothing to print.
        let reverted = try compare(plan.job.markingFulfilled(run: runs[1].id, now: t0), sheet)
        XCTAssertEqual(reverted.row("A1")?.fulfilled, 6)
        XCTAssertEqual(reverted.row("A1")?.proposed, 0)
    }

    func testRemovedRowsStayInTheRecordAndComeBack() throws {
        let (job, sheet) = try makeJob()
        var ledger = try queueProposal(job, sheet, at: t0).job
        ledger = ledger.reconciled(with: [history(job, key: "B2", copies: 2, at: t0)])
        let smaller = try table("SKU,title,code,Qty\nA1,Pliers,P1,6\nC3,Saw,S5,1")
        let comparison = try compare(ledger, smaller)
        XCTAssertEqual(comparison.removed.map(\.key), ["B2"])
        XCTAssertEqual(comparison.removed.first?.fulfilled, 2)
        let plan = try comparison.plan(decisions: [:], now: t0.addingTimeInterval(500))
        XCTAssertEqual(plan.job.rows["B2"]?.removedDate, t0.addingTimeInterval(500))
        XCTAssertEqual(plan.job.rows["B2"]?.runs, ledger.rows["B2"]?.runs, "removal never deletes history")
        // A later sheet that has it again clears the mark and still counts the two labels.
        let back = try compare(plan.job, sheet)
        XCTAssertEqual(back.row("B2")?.fulfilled, 2)
        XCTAssertEqual(back.row("B2")?.kind, .unchanged)
        XCTAssertNil(try back.plan(decisions: [:], now: t0.addingTimeInterval(600)).job.rows["B2"]?.removedDate)
    }

    func testRetypedKeyIsNotSilentlyReprintedAndCanKeepItsHistory() throws {
        let (job, sheet) = try makeJob()
        var ledger = try queueProposal(job, sheet, at: t0).job
        ledger = ledger.reconciled(with: [history(job, key: "A1", copies: 6, at: t0)])
        let retyped = try table("SKU,title,code,Qty\na-1,Pliers,P1,6\nB2,Hammer,H3,2\nC3,Saw,S5,1")
        let comparison = try compare(ledger, retyped)
        let added = try XCTUnwrap(comparison.row("a-1"))
        XCTAssertEqual(added.kind, .added)
        XCTAssertFalse(added.selectedByDefault)
        XCTAssertTrue(added.notes.joined().contains("“A1” renamed"))
        XCTAssertEqual(comparison.removed.first?.key, "A1")
        XCTAssertTrue(comparison.removed.first?.notes.joined().contains("“a-1” looks like") ?? false)
        // Same label, new key: history moves, so the six still count.
        let renamed = try ledger.renamingKey(from: "A1", to: "a-1")
        let after = try compare(renamed, retyped)
        XCTAssertEqual(after.row("a-1")?.kind, .unchanged)
        XCTAssertEqual(after.row("a-1")?.proposed, 0)
        XCTAssertThrowsError(try ledger.renamingKey(from: "A1", to: "B2"))
        XCTAssertThrowsError(try ledger.renamingKey(from: "ZZ", to: "Q"))
    }

    // MARK: Collisions, missing keys, bad quantities

    func testBlankAndDuplicateKeysHoldOnlyThoseRowsAndNeverMarkTheirHistoryRemoved() throws {
        let (job, sheet) = try makeJob()
        var ledger = try queueProposal(job, sheet, at: t0).job
        ledger = ledger.reconciled(with: [history(job, key: "A1", copies: 6, at: t0), history(job, key: "B2", copies: 2, at: t0)])
        let messy = try table("SKU,title,code,Qty\nA1,Pliers,P1,6\nB2,Hammer,H3,2\n  ,Orphan,O1,1\nB2,Hammer 2,H4,3\nD4,Nails,N1,5\n,,,\n")
        let comparison = try compare(ledger, messy)
        XCTAssertEqual(comparison.rows.map(\.key), ["A1", "D4"])
        XCTAssertEqual(comparison.held.map(\.sheetRow), [2, 3, 4])
        XCTAssertEqual(comparison.removed.map(\.key), ["C3"], "B2 is held, not removed; C3 really is gone")
        let blank = try XCTUnwrap(comparison.diagnostics.first { $0.id == "blank-key" })
        XCTAssertEqual(blank.rows, [3])
        XCTAssertTrue(blank.detail.contains("Row 3"))
        XCTAssertTrue(blank.detail.contains("key column “SKU”"))
        XCTAssertTrue(blank.detail.contains("choose the file again"))
        let duplicate = try XCTUnwrap(comparison.diagnostics.first { $0.id == "duplicate-key-B2" })
        XCTAssertEqual(duplicate.rows, [2, 4])
        XCTAssertTrue(duplicate.detail.contains("Rows 2 and 4 share the key “B2”"))
        XCTAssertTrue(duplicate.detail.contains("nothing is printed twice"))
        // A held row can never be queued, whatever the caller asks for.
        let plan = try comparison.plan(decisions: ["B2": .print(3), "D4": .print(5)], now: t0)
        XCTAssertEqual(plan.labels.map(\.name), ["Workshop tools · D4"])
        XCTAssertEqual(plan.job.rows["B2"]?.removedDate, nil)
    }

    func testBadQuantityHoldsTheRowWithAnActionableMessage() throws {
        let (job, sheet) = try makeJob()
        _ = sheet
        let bad = try table("SKU,title,code,Qty\nA1,Pliers,P1,six\nB2,Hammer,H3,0\nC3,Saw,S5,100\nD4,Nails,N1,5")
        let comparison = try compare(job, bad)
        XCTAssertEqual(comparison.rows.map(\.key), ["D4"])
        let diagnostic = try XCTUnwrap(comparison.diagnostics.first { $0.id == "bad-quantity" })
        XCTAssertEqual(diagnostic.rows, [1, 2, 3])
        XCTAssertTrue(diagnostic.detail.contains("whole number from 1 to 99"))
        XCTAssertTrue(diagnostic.detail.contains("“Qty”"))
        XCTAssertTrue(comparison.held.first?.reason.contains("“six”") ?? false)
    }

    func testUnrenderableRowIsHeldAndOthersStillProceed() throws {
        let (job, _) = try makeJob()
        let sheet = try table("SKU,title,code,Qty\nA1,Pliers,P1,2\nB2,Wrench,Ü,1\nC3,Saw,S5,1")
        let comparison = try compare(job, sheet)
        XCTAssertEqual(comparison.rows.map(\.key), ["A1", "B2", "C3"])
        // Rendering fails at plan time for B2 only when chosen: the whole plan is rejected, nothing is recorded.
        XCTAssertThrowsError(try comparison.plan(decisions: ["A1": .print(2), "B2": .print(1)], now: t0))
        XCTAssertEqual(job.rows.count, 0)
        XCTAssertEqual(try comparison.plan(decisions: ["A1": .print(2)], now: t0).labels.count, 1)
    }

    func testWrongKeyColumnNeedsConfirmationBeforeAnythingIsPlanned() throws {
        var (job, sheet) = try makeJob("SKU,title,code,Qty\nA1,Pliers,P1,1\nB2,Hammer,H3,1\nC3,Saw,S5,1\nD4,Nails,N1,1")
        job = try queueProposal(job, sheet, at: t0).job
        sheet = try table("SKU,title,code,Qty\nQ1,Pliers,P1,1\nQ2,Hammer,H3,1\nQ3,Saw,S5,1\nQ4,Nails,N1,1")
        let comparison = try compare(job, sheet)
        XCTAssertEqual(comparison.keyOverlapWarning?.found, 0)
        XCTAssertEqual(comparison.keyOverlapWarning?.known, 4)
        XCTAssertTrue(comparison.needsAcknowledgement)
        XCTAssertEqual(comparison.blockingDiagnostics.count, 1)
        XCTAssertThrowsError(try comparison.plan(decisions: comparison.defaultDecisions(), now: t0)) { error in
            XCTAssertTrue(String(describing: error).contains("right sheet"))
        }
        XCTAssertNoThrow(try comparison.plan(decisions: [:], acknowledgedKeyMismatch: true, now: t0))
    }

    // MARK: Renamed columns

    func testRenamedColumnsGetDiagnosticsSuggestionsAndAnExplicitRepair() throws {
        let (job, sheet) = try makeJob()
        _ = sheet
        let renamed = try table("Item Code,Name,code,Count\nA1,Pliers,P1,6")
        XCTAssertThrowsError(try compare(job, renamed)) { error in
            XCTAssertTrue(String(describing: error).contains("no column named “SKU”"))
        }
        let gaps = job.columnGaps(template: template, table: renamed)
        let byRole = Dictionary(uniqueKeysWithValues: gaps.map { ($0.role, $0) })
        XCTAssertEqual(Set(byRole.keys), [.key, .quantity, .field("title")])
        XCTAssertEqual(byRole[.key]?.reason, .missing)
        XCTAssertEqual(byRole[.key]?.expectedHeader, "SKU")
        XCTAssertNil(byRole[.key]?.suggested, "SKU against Item Code is not a confident match")
        XCTAssertNil(byRole[.field("title")]?.suggested)
        XCTAssertFalse(byRole[.key]?.candidates.contains { $0.header == "code" } ?? true, "columns the job already uses are not offered")
        let repaired = try job.reconnected([.key: .column(0), .field("title"): .column(1), .quantity: .column(3)],
                                           template: template, table: renamed)
        XCTAssertEqual(repaired.keyHeader, "Item Code")
        XCTAssertEqual(repaired.quantityHeader, "Count")
        XCTAssertEqual(repaired.fieldSources["title"], .header("Name"))
        XCTAssertEqual(try compare(repaired, renamed).rows.map(\.key), ["A1"])
        XCTAssertEqual(job.keyHeader, "SKU", "reconnecting returns a copy")
    }

    func testSuggestionsIgnoreCaseAndPunctuationAndNeverApplyThemself() throws {
        let (job, _) = try makeJob()
        let renamed = try table("sku,Title,code,QTY\nA1,Pliers,P1,6")
        let gaps = job.columnGaps(template: template, table: renamed)
        XCTAssertEqual(Set(gaps.map(\.role)), [.key, .quantity, .field("title")])
        XCTAssertEqual(gaps.first { $0.role == .key }?.suggested, 0)
        XCTAssertEqual(gaps.first { $0.role == .quantity }?.suggested, 3)
        XCTAssertNil(job.mapping(template: template, table: renamed), "no mapping until the person confirms")
    }

    func testDuplicatedBlankAndUnmappedColumnsAreReportedAndRefused() throws {
        let (job, _) = try makeJob()
        let dup = try table("SKU,title,code,Qty,SKU\nA1,Pliers,P1,6,Z9")
        XCTAssertEqual(job.columnGaps(template: template, table: dup).map(\.reason), [.duplicated])
        XCTAssertThrowsError(try job.reconnected([.key: .column(4)], template: template, table: dup)) { error in
            XCTAssertTrue(String(describing: error).contains("More than one column"))
        }
        let blankHeader = try table("SKU,title,code,Qty,\nA1,Pliers,P1,6,x")
        XCTAssertThrowsError(try job.reconnected([.quantity: .column(4)], template: template, table: blankHeader)) { error in
            XCTAssertTrue(String(describing: error).contains("has no name"))
        }
        XCTAssertThrowsError(try SpreadsheetJob.make(name: "X", templateID: "t", template: template, table: blankHeader,
                                                     mapping: .suggested(template: template, table: blankHeader, values: [:]),
                                                     keyColumn: 4, quantityColumn: nil, defaultCopies: 1))
        let wider = Template(name: "Wider", lengthMM: 45, elements: template.elements + [.text(.init(x: 6, y: 80, w: 100, h: 20, text: "{{bin}}", size: 16))])
        let gaps = job.columnGaps(template: wider, table: try table("SKU,title,code,Qty,bin\nA1,Pliers,P1,6,B7"))
        XCTAssertEqual(gaps.map(\.reason), [.unmapped])
        XCTAssertEqual(gaps.first?.suggested, 4)
        XCTAssertTrue(gaps.first?.message.contains("template gained it") ?? false)
        XCTAssertThrowsError(try job.reconnected([.key: .defaultValue], template: template, table: dup))
    }

    func testJobCreationRefusesUnusableChoicesWithPlainReasons() throws {
        let sheet = try table("SKU,title,code,Qty\nA1,Pliers,P1,6")
        let mapping = SpreadsheetMapping.suggested(template: template, table: sheet, values: [:])
        func make(name: String = "J", mapping m: SpreadsheetMapping? = nil, copies: Int = 1) throws -> SpreadsheetJob {
            try SpreadsheetJob.make(name: name, templateID: "t", template: template, table: sheet, mapping: m ?? mapping,
                                    keyColumn: 0, quantityColumn: 3, defaultCopies: copies)
        }
        XCTAssertThrowsError(try make(name: "  "))
        XCTAssertThrowsError(try make(copies: 0))
        XCTAssertThrowsError(try make(copies: 100))
        XCTAssertThrowsError(try make(mapping: SpreadsheetMapping(bindings: ["title": .column(1)]))) { error in
            XCTAssertTrue(String(describing: error).contains("“code”"))
        }
        XCTAssertThrowsError(try make(mapping: SpreadsheetMapping(bindings: ["title": .column(1), "code": .defaultValue])))
    }

    // MARK: Interrupted work

    func testInterruptedBatchBlocksUntilThePersonDecidesAndNeverReprintsSilently() throws {
        let (job, sheet) = try makeJob()
        let queued = try queueProposal(job, sheet, at: t0).job
        // The printer stopped after 3 of 6 for A1; B2 and C3 never started.
        let stopped = queued.reconciled(with: [history(job, key: "A1", copies: 3, at: t0.addingTimeInterval(30))])
        var comparison = try compare(stopped, sheet)
        XCTAssertEqual(comparison.rows.map(\.proposed), [0, 0, 0])
        XCTAssertEqual(comparison.rows.map(\.isBlocked), [true, true, true])
        XCTAssertEqual(comparison.rows.first?.fulfilled, 3)
        XCTAssertTrue(comparison.rows.first?.notes.joined().contains("3 confirmed") ?? false)
        XCTAssertEqual(stopped.openRuns.map { $0.key }, ["A1", "B2", "C3"])
        // Even a hand-built decision cannot queue a blocked key.
        XCTAssertThrowsError(try comparison.plan(decisions: ["A1": .print(3)], now: t0)) { error in
            XCTAssertTrue(String(describing: error).contains("not accounted for"))
        }
        XCTAssertThrowsError(try comparison.plan(decisions: ["A1": .alreadyPrinted(3)], now: t0))

        // The person checked the strip. A1: the other three are not there.
        let aRun = try XCTUnwrap(stopped.rows["A1"]?.runs.first?.id)
        let released = stopped.releasing(run: aRun, now: t0.addingTimeInterval(90))
        XCTAssertEqual(released.rows["A1"]?.runs.first?.confirmed, 3)
        XCTAssertEqual(released.rows["A1"]?.runs.first?.releasedDate, t0.addingTimeInterval(90))
        comparison = try compare(released, sheet)
        let a = try XCTUnwrap(comparison.row("A1"))
        XCTAssertEqual(a.kind, .incomplete)
        XCTAssertEqual(a.fulfilled, 3)
        XCTAssertEqual(a.proposed, 3)
        XCTAssertTrue(a.selectedByDefault)
        // B2 and C3: they are on the strip. Marked, so nothing more is proposed.
        let both = try ["B2", "C3"].reduce(released) { job, key in
            job.markingFulfilled(run: try XCTUnwrap(job.rows[key]?.runs.first?.id), now: t0.addingTimeInterval(95))
        }
        comparison = try compare(both, sheet)
        XCTAssertEqual(comparison.rows.map(\.proposed), [3, 0, 0])
        XCTAssertEqual(comparison.rows.map(\.kind), [.incomplete, .unchanged, .unchanged])
    }

    func testCrashAfterLedgerWriteButBeforeQueueingBlocksRatherThanDuplicates() throws {
        let directory = try temporaryDirectory()
        let store = SpreadsheetJobStore(directory: directory)
        let (job, sheet) = try makeJob()
        try store.save(job)
        // The app wrote the ledger and was killed before the queue received the labels.
        let plan = try compare(job, sheet).plan(decisions: try compare(job, sheet).defaultDecisions(), now: t0)
        try store.save(plan.job)
        let reopened = try store.load(job.id)
        XCTAssertEqual(reopened, plan.job)
        let again = try compare(reopened, sheet)
        XCTAssertEqual(again.rows.map(\.proposed), [0, 0, 0])
        XCTAssertTrue(again.rows.allSatisfy(\.isBlocked))
        // The person says none were printed: the same proposal returns, once.
        let cleared = reopened.openRuns.reduce(reopened) { $0.releasing(run: $1.run.id, now: t0) }
        XCTAssertEqual(try compare(cleared, sheet).rows.map(\.proposed), [6, 2, 1])
    }

    func testHistoryEvidenceIgnoresOldUnfinishedAndOtherNamesAndNeverShrinks() throws {
        let (job, sheet) = try makeJob()
        let queued = try queueProposal(job, sheet, at: t0).job
        let early = history(job, key: "A1", copies: 6, at: t0.addingTimeInterval(-3600))
        let notDone = history(job, key: "A1", copies: 6, at: t0.addingTimeInterval(10), done: false)
        let other = history(SpreadsheetJob(name: "Other job", templateID: "t", templateName: "T", sheet: nil, keyHeader: "k",
                                            quantityHeader: nil, defaultCopies: 1, fieldSources: [:]),
                            key: "A1", copies: 6, at: t0.addingTimeInterval(10))
        XCTAssertEqual(queued.reconciled(with: [early, notDone, other]).rows["A1"]?.runs.first?.confirmed, 0)
        // Per-copy checkpoints rewrite the same history batch with a growing count: counts follow, never add up twice.
        let id = UUID()
        func batch(_ copies: Int) -> PrintBatch {
            var label = SavedLabel(path: "/designer/x", name: "Workshop tools · A1", copies: copies)
            label.done = true
            return PrintBatch(id: id, date: t0.addingTimeInterval(10), labels: [label])
        }
        var current = queued.reconciled(with: [batch(2)])
        XCTAssertEqual(current.rows["A1"]?.runs.first?.confirmed, 2)
        current = current.reconciled(with: [batch(4)])
        XCTAssertEqual(current.rows["A1"]?.runs.first?.confirmed, 4)
        XCTAssertEqual(current.reconciled(with: []).rows["A1"]?.runs.first?.confirmed, 4, "clearing history cannot take a confirmation back")
        XCTAssertEqual(current.reconciled(with: [batch(9)]).rows["A1"]?.runs.first?.confirmed, 6, "never more than were queued")
    }

    func testDeclaredAlreadyPrintedRecordsAFulfilledRunWithoutLabels() throws {
        let (job, sheet) = try makeJob()
        let comparison = try compare(job, sheet)
        let plan = try comparison.plan(decisions: ["A1": .alreadyPrinted(6), "B2": .print(2)], now: t0)
        XCTAssertEqual(plan.labels.map(\.name), ["Workshop tools · B2"])
        XCTAssertEqual(plan.declared, 6)
        let run = try XCTUnwrap(plan.job.rows["A1"]?.runs.first)
        XCTAssertEqual(run.origin, .declared)
        XCTAssertFalse(run.isOpen)
        XCTAssertEqual(run.fulfilled, 6)
        XCTAssertNil(run.proofDigest)
        let later = try compare(plan.job, try table("SKU,title,code,Qty\nA1,Pliers,P1,8\nB2,Hammer,H3,2"))
        XCTAssertEqual(later.row("A1")?.proposed, 2)
    }

    // MARK: Store

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-jobs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testStoreRoundTripsUpdatesUnderLockAndRejectsDuplicateNames() throws {
        let store = SpreadsheetJobStore(directory: try temporaryDirectory().appendingPathComponent("nested"))
        XCTAssertEqual(store.list().jobs.count, 0)
        let (job, sheet) = try makeJob()
        try store.save(job)
        let plan = try compare(job, sheet).plan(decisions: try compare(job, sheet).defaultDecisions(), fileName: "tools.csv", now: t0)
        try store.save(plan.job)
        let listed = store.list()
        XCTAssertEqual(listed.jobs, [plan.job])
        XCTAssertEqual(listed.problems, [])
        XCTAssertEqual(listed.jobs.first?.lastFileName, "tools.csv")
        let updated = try store.update(job.id) { $0.markingFulfilled(run: $0.rows["A1"]!.runs[0].id, now: self.t0) }
        XCTAssertEqual(try store.load(job.id), updated)
        let (clone, _) = try makeJob(name: "  WORKSHOP TOOLS ")
        XCTAssertThrowsError(try store.save(clone)) { error in
            XCTAssertTrue(String(describing: error).contains("already exists"))
        }
        let (second, _) = try makeJob(name: "Pantry")
        try store.save(second)
        XCTAssertEqual(Set(store.list().jobs.map(\.name)), ["Workshop tools", "Pantry"])
        try store.delete(second.id)
        try store.delete(second.id)
        XCTAssertEqual(store.list().jobs.map(\.name), ["Workshop tools"])
    }

    func testStoreReportsUnreadableAndNewerFilesAndLeavesThemUntouched() throws {
        let directory = try temporaryDirectory()
        let store = SpreadsheetJobStore(directory: directory)
        let (job, _) = try makeJob()
        try store.save(job)
        let garbage = directory.appendingPathComponent("broken.json")
        try Data("{ not json".utf8).write(to: garbage)
        var newer = job
        newer.version = 99
        _ = newer
        let newerID = UUID()
        let newerFile = directory.appendingPathComponent("\(newerID.uuidString.lowercased()).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var data = try encoder.encode(SpreadsheetJob(id: newerID, name: "Future", templateID: "t", templateName: "T", sheet: nil,
                                                    keyHeader: "k", quantityHeader: nil, defaultCopies: 1, fieldSources: [:]))
        data = Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"version\":1", with: "\"version\":99").utf8)
        try data.write(to: newerFile)
        let listing = store.list()
        XCTAssertEqual(listing.jobs.map(\.name), ["Workshop tools"])
        XCTAssertEqual(listing.problems.count, 2)
        XCTAssertTrue(listing.problems.contains { $0.hasPrefix("broken.json") && $0.contains("left as it is") })
        XCTAssertTrue(listing.problems.contains { $0.contains("newer version") })
        XCTAssertEqual(try Data(contentsOf: garbage), Data("{ not json".utf8))
        XCTAssertEqual(try Data(contentsOf: newerFile), data)
        XCTAssertThrowsError(try store.save(newer.with(id: newerID)))
        XCTAssertThrowsError(try store.update(newerID) { $0 })
        XCTAssertEqual(try Data(contentsOf: newerFile), data)
    }
}

private extension SpreadsheetJob {
    func with(id: UUID) -> SpreadsheetJob {
        var copy = SpreadsheetJob(id: id, name: name, templateID: templateID, templateName: templateName, sheet: sheet,
                                  keyHeader: keyHeader, quantityHeader: quantityHeader, defaultCopies: defaultCopies,
                                  fieldSources: fieldSources)
        copy.version = version
        return copy
    }
}

private extension SpreadsheetJobComparison {
    /// Whether nothing at all would be queued.
    var autoQueued: [Row] { rows.filter { $0.proposed > 0 && $0.selectedByDefault } }
}
