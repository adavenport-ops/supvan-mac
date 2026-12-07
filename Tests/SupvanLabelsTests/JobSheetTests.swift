import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

/// The local job sheet: built from stored batches and job runs, never written back, never sent anywhere.
/// Every case uses synthetic records in a temporary directory.
final class JobSheetTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let fixedNow = Date(timeIntervalSince1970: 1_800_100_000)

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func page(_ seed: Int, width: Int = 16, height: Int = 4) -> Bitmap {
        Bitmap(width: width, height: height) { x, y in (x + y * 3 + seed) % 5 == 0 }
    }

    private func label(_ name: String, copies: Int? = nil, seed: Int = 1, done: Bool = true, tape: TapeKind = .continuous,
                       lengthMM: Int = 30, path: String = "/designer/x") -> SavedLabel {
        var saved = SavedLabel(path: path, name: name, dots: page(seed), lengthMM: lengthMM, requiredTape: tape, copies: copies, done: done)
        saved.printedPage = PrintedPage(dots: PackedBitmap(page(seed)), lengthMM: lengthMM, tape: tape)
        return saved
    }

    private func job(_ name: String = "Workshop tools", runs: [String: [JobRun]]) -> SpreadsheetJob {
        var job = SpreadsheetJob(name: name, templateID: "tools", templateName: "Inventory", created: t0, sheet: nil, keyHeader: "SKU",
                                 quantityHeader: "Qty", defaultCopies: 1, fieldSources: ["title": .header("title")])
        for (key, list) in runs { job.rows[key] = JobRow(key: key, runs: list) }
        return job
    }

    private func run(_ name: String, at date: Date, copies: Int, confirmed: Int = 0, marked: Int = 0, released: Date? = nil,
                     origin: JobRun.Origin = .queued, digest: String? = "ab", target: Int? = nil, row: Int = 1) -> JobRun {
        JobRun(origin: origin, date: date, sheetRow: row, fields: ["title": name], targetQuantity: target ?? copies, copies: copies,
               queueName: name, proofDigest: digest, confirmed: confirmed, markedFulfilled: marked,
               markedDate: marked > 0 ? date : nil, releasedDate: released)
    }

    private func build(_ input: JobSheetInput, _ options: JobSheetOptions = .standard) -> JobSheet {
        JobSheet.build(input, options: options)
    }

    // MARK: Printed history

    func testHistoryRowsCarryIdentifiersConfirmedCopiesAndADigestOfTheDotsThatPrinted() throws {
        let batch = PrintBatch(date: t0, labels: [label("Pliers", copies: 3, seed: 1), label("Hammer", copies: 1, seed: 2)])
        let sheet = build(JobSheetInput(history: [batch], generated: fixedNow))
        XCTAssertEqual(sheet.entries.map(\.name), ["Pliers", "Hammer"])
        let first = try XCTUnwrap(sheet.entries.first)
        XCTAssertEqual(first.id, "\(batch.id.uuidString.lowercased()):0")
        XCTAssertEqual(first.batch, batch.id.uuidString.lowercased())
        XCTAssertEqual(first.confirmed, 3)
        XCTAssertNil(first.requested, "History stores confirmed copies, not the request")
        XCTAssertEqual(first.status, .confirmed)
        XCTAssertEqual(first.uncertain, 0)
        XCTAssertEqual(first.digestKind, "printed-page")
        XCTAssertEqual(first.digest, JobSheetDigest.dots(PackedBitmap(page(1))))
        XCTAssertEqual(first.dots, "16×4")
        XCTAssertEqual(first.tape, .continuous)
        XCTAssertEqual(sheet.totals.confirmedCopies, 4)
        XCTAssertEqual(sheet.totals.uncertainCopies, 0)
    }

    func testDigestMatchesTheSpreadsheetRunProofDigestFormula() throws {
        let bitmap = page(3, width: 24, height: 5)
        XCTAssertEqual(JobSheetDigest.dots(PackedBitmap(bitmap)), SpreadsheetJobComparison.digest(bitmap))
    }

    func testRowsOfOneBatchStayInPositionOrderPastTen() {
        let labels = (0..<12).map { label("L\($0)", seed: $0) }
        let sheet = build(JobSheetInput(history: [PrintBatch(date: t0, labels: labels)], generated: fixedNow))
        XCTAssertEqual(sheet.entries.compactMap(\.name), (0..<12).map { "L\($0)" })
        XCTAssertEqual(sheet.entries.map(\.row), Array(1...12))
    }

    func testBridgeTicketIDIsRecordedFromTheStoredPath() throws {
        let ticket = UUID()
        let batch = PrintBatch(date: t0, labels: [label("Proof", path: "/bridge/\(ticket.uuidString.lowercased())")])
        var bridge = batch
        bridge.source = "Bridge"
        let sheet = build(JobSheetInput(history: [bridge], generated: fixedNow))
        XCTAssertEqual(sheet.entries.first?.ticket, ticket.uuidString.lowercased())
        XCTAssertEqual(sheet.entries.first?.source, "Bridge")
        let plain = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [label("Proof")])], generated: fixedNow))
        XCTAssertNil(plain.entries.first?.ticket)
        XCTAssertFalse(try plain.json().contains("/designer/x"), "File paths are never exported")
    }

    func testOldRecordWithoutDotsHasNoDigestAndTheSheetSaysSo() {
        var old = SavedLabel(path: "/Users/someone/old.png", name: "Old", copies: 2, done: true)
        old.printedPage = nil
        let sheet = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [old])], generated: fixedNow))
        XCTAssertNil(sheet.entries.first?.digest)
        XCTAssertNil(sheet.entries.first?.dots)
        XCTAssertTrue(sheet.limitations.contains { $0.contains("no stored dots") })
        XCTAssertFalse((try? sheet.json())?.contains("/Users/someone") ?? true)
    }

    func testUncountedHistoryLabelIsOpenNotConfirmed() {
        var pending = label("Pending", copies: 4, done: false)
        pending.printedPage = nil
        let sheet = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [pending])], generated: fixedNow))
        let entry = sheet.entries[0]
        XCTAssertEqual(entry.status, .open)
        XCTAssertEqual(entry.confirmed, 0)
        XCTAssertEqual(entry.uncertain, 4)
        XCTAssertEqual(sheet.totals.uncertainCopies, 4)
    }

    // MARK: Spreadsheet runs

    func testCorrectedQuantityAppearsOnlyWhereAPersonRecordedIt() throws {
        let runs = [
            "A1": [run("Workshop tools · A1", at: t0, copies: 6, confirmed: 6)],
            "B2": [run("Workshop tools · B2", at: t0, copies: 6, confirmed: 3, marked: 3)],
            "C3": [run("Workshop tools · C3", at: t0, copies: 6, confirmed: 3, released: t0.addingTimeInterval(60))],
            "D4": [run("Workshop tools · D4", at: t0, copies: 6, confirmed: 2)],
            "E5": [run("Workshop tools · E5", at: t0, copies: 5, marked: 5, origin: .declared, digest: nil)],
        ]
        let sheet = build(JobSheetInput(jobs: [job(runs: runs)], generated: fixedNow))
        let byKey = Dictionary(uniqueKeysWithValues: sheet.entries.compactMap { entry in entry.key.map { ($0, entry) } })
        XCTAssertNil(byKey["A1"]?.correctedQuantity, "Printer-confirmed copies are not a correction")
        XCTAssertEqual(byKey["A1"]?.status, .confirmed)
        XCTAssertEqual(byKey["B2"]?.correctedQuantity, 6)
        XCTAssertEqual(byKey["B2"]?.status, .operatorCounted)
        XCTAssertEqual(byKey["B2"]?.correctionNote, "3 marked printed")
        XCTAssertEqual(byKey["C3"]?.correctedQuantity, 3)
        XCTAssertEqual(byKey["C3"]?.status, .released)
        XCTAssertEqual(byKey["C3"]?.uncertain, 0)
        XCTAssertNil(byKey["D4"]?.correctedQuantity, "Nobody decided: nothing is inferred")
        XCTAssertEqual(byKey["D4"]?.status, .open)
        XCTAssertEqual(byKey["D4"]?.uncertain, 4)
        XCTAssertEqual(byKey["E5"]?.correctedQuantity, 5)
        XCTAssertEqual(byKey["E5"]?.correctionNote, "declared printed outside the app")
        XCTAssertNil(byKey["E5"]?.digest)
        XCTAssertEqual(sheet.totals.correctedRows, 3)
        XCTAssertEqual(sheet.totals.uncertainCopies, 4)
    }

    func testLineageFollowsTheRecordedEarlierRunForTheSameKeyOnly() throws {
        let first = run("Workshop tools · A1", at: t0, copies: 2, confirmed: 2, digest: "d1")
        let second = run("Workshop tools · A1", at: t0.addingTimeInterval(3600), copies: 2, confirmed: 2, digest: "d2")
        let other = run("Workshop tools · B2", at: t0.addingTimeInterval(7200), copies: 1, confirmed: 1, digest: "d1")
        let sheet = build(JobSheetInput(jobs: [job(runs: ["A1": [second, first], "B2": [other]])], generated: fixedNow))
        XCTAssertEqual(sheet.entries.map(\.key), ["A1", "A1", "B2"])
        XCTAssertNil(sheet.entries[0].followsRow)
        XCTAssertEqual(sheet.entries[1].followsRow, 1)
        XCTAssertNil(sheet.entries[2].followsRow, "A different key is not a reprint")
        XCTAssertEqual(sheet.entries[2].sameDotsAsRows, [1], "Same digest is reported as a match, not as lineage")
    }

    func testRunCountsFoldInHistoryInMemoryWithoutChangingTheJob() throws {
        let queued = run("Workshop tools · A1", at: t0, copies: 3)
        let stored = job(runs: ["A1": [queued]])
        var confirmedLabel = SavedLabel(path: "/designer/x", name: "Workshop tools · A1", copies: 3, done: true)
        confirmedLabel.done = true
        let history = [PrintBatch(date: t0.addingTimeInterval(10), labels: [confirmedLabel])]
        let sheet = build(JobSheetInput(history: history, jobs: [stored], generated: fixedNow),
                          {
                              var options = JobSheetOptions()
                              options.printHistory = false
                              return options
                          }())
        XCTAssertEqual(sheet.entries.count, 1)
        XCTAssertEqual(sheet.entries[0].confirmed, 3)
        XCTAssertEqual(sheet.entries[0].status, .confirmed)
        XCTAssertEqual(stored.rows["A1"]?.runs.first?.confirmed, 0, "The stored job is not modified")
    }

    // MARK: Open copy counts

    func testOnlyAValidOpenCopyCountFromTheQueueAppears() throws {
        var open = label("Interrupted", copies: 6, done: false)
        open.copyReview = CopyReview(requested: 6, confirmed: 2)
        var invalid = label("Broken", copies: 6, done: false)
        invalid.copyReview = CopyReview(requested: 2, confirmed: 5)
        let plain = label("Waiting", done: false)
        let sheet = build(JobSheetInput(queue: [plain, open, invalid], generated: fixedNow))
        XCTAssertEqual(sheet.entries.count, 1)
        let entry = sheet.entries[0]
        XCTAssertEqual(entry.origin, .openCount)
        XCTAssertEqual(entry.requested, 6)
        XCTAssertEqual(entry.confirmed, 2)
        XCTAssertEqual(entry.uncertain, 4)
        XCTAssertNil(entry.date)
        XCTAssertTrue(sheet.limitations.contains { $0.contains("live queue") })
    }

    // MARK: One output, counted once

    func testAHistoryLabelAlreadyCountedInARunIsNotCountedTwice() throws {
        let queued = run("Workshop tools · A1", at: t0, copies: 3, confirmed: 3)
        var printed = label("Workshop tools · A1", copies: 3)
        printed.name = "Workshop tools · A1"
        let input = JobSheetInput(history: [PrintBatch(date: t0.addingTimeInterval(10), labels: [printed])],
                                  jobs: [job(runs: ["A1": [queued]])], generated: fixedNow)
        let both = build(input)
        XCTAssertEqual(both.entries.map(\.origin), [.spreadsheetRun, .printHistory])
        XCTAssertNil(both.entries[0].countedInRow)
        XCTAssertEqual(both.entries[1].countedInRow, 1)
        XCTAssertEqual(both.totals.confirmedCopies, 3, "Three labels exist, not six")
        XCTAssertTrue(both.limitations.contains { $0.contains("counted once") })
        // Hiding the column does not change what the total says.
        var quiet = JobSheetOptions()
        quiet.digests = false
        XCTAssertEqual(build(input, quiet).totals.confirmedCopies, 3)
        // Without the runs, the history row is the only evidence and counts in full.
        var historyOnly = JobSheetOptions()
        historyOnly.spreadsheetRuns = false
        let alone = build(input, historyOnly)
        XCTAssertNil(alone.entries[0].countedInRow)
        XCTAssertEqual(alone.totals.confirmedCopies, 3)
        XCTAssertFalse(alone.limitations.contains { $0.contains("counted once") })
    }

    func testAnOpenQueueCountForAnOpenRunIsCountedOnce() throws {
        let queued = run("Workshop tools · A1", at: t0, copies: 6, confirmed: 2)
        var open = label("Workshop tools · A1", copies: 6, done: false)
        open.name = "Workshop tools · A1"
        open.copyReview = CopyReview(requested: 6, confirmed: 2)
        let sheet = build(JobSheetInput(jobs: [job(runs: ["A1": [queued]])], queue: [open], generated: fixedNow))
        XCTAssertEqual(sheet.entries.map(\.origin), [.spreadsheetRun, .openCount])
        XCTAssertEqual(sheet.entries[1].countedInRow, 1)
        XCTAssertEqual(sheet.entries[1].uncertain, 4, "The row still shows its own numbers")
        XCTAssertEqual(sheet.totals.uncertainCopies, 4)
        XCTAssertEqual(sheet.totals.confirmedCopies, 2)
    }

    func testSameNameBeforeTheRunOrWithoutItsConfirmationsIsSeparateEvidence() throws {
        let queued = run("Workshop tools · A1", at: t0.addingTimeInterval(100), copies: 3, confirmed: 3)
        var earlier = label("x", copies: 2)
        earlier.name = "Workshop tools · A1"
        let before = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [earlier])],
                                         jobs: [job(runs: ["A1": [queued]])], generated: fixedNow))
        XCTAssertTrue(before.entries.allSatisfy { $0.countedInRow == nil })
        XCTAssertEqual(before.totals.confirmedCopies, 5)

        let unconfirmed = run("Workshop tools · A1", at: t0, copies: 3, confirmed: 0, marked: 3)
        var later = label("x", copies: 1)
        later.name = "Workshop tools · A1"
        let after = build(JobSheetInput(history: [PrintBatch(date: t0.addingTimeInterval(5), labels: [later])],
                                        jobs: [job(runs: ["A1": [unconfirmed]])], generated: fixedNow))
        XCTAssertTrue(after.entries.allSatisfy { $0.countedInRow == nil })
    }

    // MARK: Choosing what to export

    func testLeavingGroupsOutRemovesThemFromBothFormats() throws {
        let batch = PrintBatch(date: t0, labels: [label("Wi-Fi password for the shed", copies: 2)])
        var options = JobSheetOptions()
        options.labels = false
        options.identifiers = false
        options.digests = false
        options.dates = false
        let sheet = build(JobSheetInput(history: [batch], generated: fixedNow), options)
        let json = try sheet.json()
        XCTAssertFalse(json.contains("Wi-Fi password"))
        XCTAssertFalse(json.contains(batch.id.uuidString.lowercased()))
        XCTAssertFalse(json.contains("\"digest\""))
        XCTAssertFalse(json.contains("\"date\""))
        XCTAssertEqual(sheet.entries[0].confirmed, 2)
        let csv = sheet.csv()
        let header = csv.components(separatedBy: "\r\n")[0]
        XCTAssertEqual(header, "row,origin,status,requested,sheet_quantity,confirmed,counted_in_row,uncertain,corrected_quantity,correction_note,follows_row,same_dots_as_rows,tape,length_mm,dots")
        XCTAssertFalse(csv.contains("Wi-Fi"))
    }

    func testLineageStillUsesRowNumbersWhenIdentifiersAreHidden() throws {
        let first = run("Workshop tools · A1", at: t0, copies: 1, confirmed: 1)
        let second = run("Workshop tools · A1", at: t0.addingTimeInterval(60), copies: 1, confirmed: 1)
        var options = JobSheetOptions()
        options.identifiers = false
        let sheet = build(JobSheetInput(jobs: [job(runs: ["A1": [first, second]])], generated: fixedNow), options)
        XCTAssertEqual(sheet.entries[1].followsRow, 1)
        XCTAssertNil(sheet.entries[1].id)
        XCTAssertNil(sheet.entries[1].run)
    }

    func testRecordSourcesCanBeLeftOut() {
        var open = label("Interrupted", copies: 6, done: false)
        open.copyReview = CopyReview(requested: 6, confirmed: 1)
        let input = JobSheetInput(history: [PrintBatch(date: t0, labels: [label("A")])],
                                  jobs: [job(runs: ["A1": [run("Workshop tools · A1", at: t0, copies: 1, confirmed: 1)]])], queue: [open])
        XCTAssertEqual(build(input).entries.count, 3)
        var options = JobSheetOptions()
        options.printHistory = false
        options.openCounts = false
        XCTAssertEqual(build(input, options).entries.map(\.origin), [.spreadsheetRun])
        options.spreadsheetRuns = false
        XCTAssertTrue(build(input, options).entries.isEmpty)
    }

    func testSavedChoicesSurviveAnUpdateThatAddsAGroup() throws {
        let decoded = try JSONDecoder().decode(JobSheetOptions.self, from: Data(#"{"labels":false,"future":true}"#.utf8))
        XCTAssertFalse(decoded.labels)
        XCTAssertTrue(decoded.counts)
        XCTAssertTrue(decoded.target)
        var options = JobSheetOptions()
        options.corrections = false
        let again = try JSONDecoder().decode(JobSheetOptions.self, from: JSONEncoder().encode(options))
        XCTAssertEqual(again, options)
    }

    // MARK: Same document after a restart, and nothing written back

    func testTheSameStoredRecordsGiveTheSameDocumentAfterARestartAndAreNotModified() throws {
        let directory = try temporaryDirectory()
        let queueStore = QueueStore(directory: directory)
        var open = label("Interrupted", copies: 6, done: false)
        open.copyReview = CopyReview(requested: 6, confirmed: 2)
        try queueStore.saveQueue([open])
        try queueStore.record(PrintBatch(date: t0, labels: [label("Pliers", copies: 2, seed: 1)]))
        try queueStore.record(PrintBatch(date: t0.addingTimeInterval(60), labels: [label("Saw", copies: 1, seed: 2)]))
        let jobStore = SpreadsheetJobStore(directory: directory.appendingPathComponent("SpreadsheetJobs"))
        let stored = job(runs: ["A1": [run("Workshop tools · A1", at: t0, copies: 4, confirmed: 2, marked: 2)]])
        try jobStore.save(stored)

        func snapshot() throws -> [String: Data] {
            var files: [String: Data] = [:]
            let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            for case let url as URL in enumerator ?? FileManager.DirectoryEnumerator() {
                if url.hasDirectoryPath || url.lastPathComponent.hasSuffix(".lock") { continue }
                files[url.path.replacingOccurrences(of: directory.path, with: "")] = try Data(contentsOf: url)
            }
            return files
        }
        func makeSheet(generated: Date) -> JobSheet {
            let queue = QueueStore(directory: directory)
            let jobs = SpreadsheetJobStore(directory: directory.appendingPathComponent("SpreadsheetJobs"))
            return build(JobSheetInput(history: queue.loadHistory(), jobs: jobs.list().jobs, queue: queue.loadQueue(), generated: generated))
        }

        let before = try snapshot()
        let first = makeSheet(generated: fixedNow)
        // A new process reads the same files.
        let second = makeSheet(generated: fixedNow)
        XCTAssertEqual(try first.json(), try second.json())
        XCTAssertEqual(first.csv(), second.csv())
        XCTAssertEqual(first.entries.count, 4)
        // The time a sheet was made is not part of what it says.
        let later = makeSheet(generated: fixedNow.addingTimeInterval(86_400))
        XCTAssertEqual(first.manifestDigest, later.manifestDigest)
        XCTAssertEqual(first.manifestDigest.count, 64)
        XCTAssertEqual(try snapshot(), before, "Building a sheet writes nothing and migrates nothing")
        XCTAssertEqual(Set(before.keys.filter { $0.hasSuffix(".json") }).count, 3, "queue, history and one job file only: \(before.keys.sorted())")
    }

    func testChangingAChoiceChangesTheDigest() {
        let input = JobSheetInput(history: [PrintBatch(date: t0, labels: [label("A", copies: 1)])], generated: fixedNow)
        var options = JobSheetOptions()
        let full = build(input, options).manifestDigest
        options.labels = false
        XCTAssertNotEqual(build(input, options).manifestDigest, full)
    }

    // MARK: CSV

    func testCSVQuotesAndNeutralisesFormulaCells() {
        var tricky = label("=HYPERLINK(\"http://x\",\"a\")", copies: 1)
        tricky.name = "=HYPERLINK(\"http://x\",\"a\")"
        let comma = label("Salt, fine", copies: 1, seed: 2)
        let plus = label("+1 spare", copies: 1, seed: 3)
        let sheet = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [tricky, comma, plus])], generated: fixedNow))
        let csv = sheet.csv()
        XCTAssertTrue(csv.contains("\"'=HYPERLINK(\"\"http://x\"\",\"\"a\"\")\""))
        XCTAssertTrue(csv.contains("\"Salt, fine\""))
        XCTAssertTrue(csv.contains("'+1 spare"))
        XCTAssertTrue(csv.hasSuffix("\r\n"))
        XCTAssertEqual(csv.components(separatedBy: "\r\n").count, 5)
    }

    func testSummaryReadsInOneLine() {
        var open = label("Interrupted", copies: 6, done: false)
        open.copyReview = CopyReview(requested: 6, confirmed: 2)
        let sheet = build(JobSheetInput(history: [PrintBatch(date: t0, labels: [label("A", copies: 3)])], queue: [open], generated: fixedNow))
        XCTAssertEqual(sheet.summary, "2 rows · 5 confirmed copies · 4 uncertain")
    }

    // MARK: Target recommendation

    func testVerifiedStockGetsHardwareEvidenceAndAnUnmeasuredWidthDoesNot() throws {
        let stock = DetectedStock(kind: .continuous, tag: nil, widthMM: 15, lengthMM: 0)
        let known = TargetMatcher.recommendations(for: TargetNeed(tape: .continuous, widthMM: 15), connected: .supportedE11, stock: stock)
        XCTAssertEqual(known.map(\.profile), [.eSeries, .g15])
        XCTAssertEqual(known.map(\.evidence), [.hardwareVerified, .hardwareVerified])
        XCTAssertEqual(known.first?.action, .printVerified)
        XCTAssertTrue(known[0].evidenceNote.contains("ADR 0004"))
        XCTAssertTrue(known[1].caveats.contains { $0.contains("88 rows") })

        let unknown = TargetMatcher.recommendations(for: TargetNeed(tape: .continuous))
        XCTAssertEqual(unknown.first?.evidence, .referenceVectors)
        XCTAssertEqual(unknown.first?.action, .printUnverified)
        XCTAssertTrue(unknown.first?.caveats.contains { $0.contains("15 mm continuous") } ?? false)

        let other = TargetMatcher.recommendations(for: TargetNeed(tape: .continuous, widthMM: 12))
        XCTAssertEqual(other.first?.evidence, .referenceVectors, "12 mm continuous was not run on hardware")
    }

    func testDieCutIsOfferedButNotClaimedAsVerified() {
        let rows = TargetMatcher.recommendations(for: TargetNeed(tape: .dieCut, widthMM: 12, lengthMM: 40))
        XCTAssertEqual(rows.first?.evidence, .referenceVectors)
        XCTAssertEqual(rows.first?.action, .printUnverified)
        XCTAssertTrue(rows.first?.caveats.contains { $0.contains("simulator") } ?? false)
        XCTAssertEqual(TargetNeed(tape: .dieCut, widthMM: 12, lengthMM: 40).title, "Die-cut 12 × 40 mm")
    }

    func testAMatchingStockPresetIsNamedAndAnAmbiguousOneIsNotGuessed() throws {
        let stock = DetectedStock(kind: .continuous, tag: nil, widthMM: 15, lengthMM: 0)
        var presets = StockPresetBook()
        try presets.save(StockPreset(name: "15 mm White", kind: .continuous, density: 5, widthMM: 15))
        let need = TargetNeed(tape: .continuous, widthMM: 15)
        let exact = TargetMatcher.recommendations(for: need, stock: stock, presets: presets)
        XCTAssertTrue(exact[0].preset?.hasPrefix("15 mm White") ?? false)
        try presets.save(StockPreset(name: "15 mm Matte", kind: .continuous, density: 7, widthMM: 15))
        let ambiguous = TargetMatcher.recommendations(for: need, stock: stock, presets: presets)
        XCTAssertEqual(ambiguous[0].preset, "more than one preset matches; choose in Print Settings")
        XCTAssertNil(TargetMatcher.recommendations(for: need, presets: presets)[0].preset, "No loaded roll, no preset claim")
    }

    func testEveryModelThatIsNotAQualifiedE11IsPlanOnlyAndNeverOffersAWrite() throws {
        var checked = 0
        var observed: [(String, ObservedHardware)] = Lineup.bluetoothPrefixes.compactMap { entry in
            ObservedHardware.fromBluetoothName(entry.prefix + "0001").map { (entry.prefix, $0) }
        }
        observed += Lineup.usbModels.map { ($0.name, ObservedHardware.unsupported(model: $0.name, family: $0.family)) }
        for (label, hardware) in observed where hardware.family != .e11 {
            XCTAssertTrue(hardware.qualification.isReadOnlyOnly, "\(label)")
            for tape in TapeKind.allCases {
                let plan = TargetMatcher.plan(for: hardware, need: TargetNeed(tape: tape, widthMM: 15))
                XCTAssertEqual(plan.action, .planOnly, "\(label)")
                XCTAssertFalse(plan.action.allowsPrinterWrites, "\(label)")
                checked += 1
            }
            let rows = TargetMatcher.recommendations(for: TargetNeed(tape: .continuous, widthMM: 15), connected: hardware)
            XCTAssertEqual(rows.last?.action, .planOnly)
            XCTAssertEqual(rows.filter { $0.action.allowsPrinterWrites }.map(\.model), ["E11", "E11"],
                           "Only the E11 rows can print, whatever is connected")
        }
        XCTAssertGreaterThan(checked, 200)
        let unclassified = TargetMatcher.recommendations(for: TargetNeed(tape: .continuous), connected: .unclassified)
        XCTAssertEqual(unclassified.last?.action, .planOnly)
        XCTAssertNil(unclassified.last?.family)
    }

    func testAnE12IsInspectedWithItsExperimentalEvidenceAndStillCannotPrint() throws {
        let e12 = ObservedHardware.unsupported(model: "E12", family: .e12)
        let plan = TargetMatcher.plan(for: e12, need: TargetNeed(tape: .continuous, widthMM: 12))
        XCTAssertEqual(plan.evidence, .referenceVectors)
        XCTAssertEqual(plan.action, .planOnly)
        XCTAssertTrue(plan.caveats.joined().contains("No print or feed commands are sent"))
        XCTAssertTrue(plan.planningFacts.contains { $0.contains("BLE") })
    }

    func testUSBModelPlanningFactsComeFromTheCatalogue() throws {
        let t50 = ObservedHardware.unsupported(model: "T50M Pro", family: .t5080)
        let plan = TargetMatcher.plan(for: t50, need: TargetNeed(tape: .continuous))
        XCTAssertTrue(plan.planningFacts.contains("Print head 384 dots at 8 dots/mm, about 48 mm wide"))
        XCTAssertEqual(plan.evidence, .none)
    }

    func testSheetTargetsFollowTheStockTheRowsNeed() throws {
        var open = label("Tag", copies: 2, tape: .dieCut, lengthMM: 40)
        open.done = false
        let batch = PrintBatch(date: t0, labels: [label("Flag", copies: 1), open])
        let stock = DetectedStock(kind: .continuous, tag: nil, widthMM: 15, lengthMM: 0)
        let sheet = build(JobSheetInput(history: [batch], generated: fixedNow, connected: .supportedE11, stock: stock))
        let titles = Set((sheet.targets ?? []).map(\.need.title))
        XCTAssertEqual(titles, ["Continuous 15 mm", "Die-cut, 40 mm labels"])
        var options = JobSheetOptions()
        options.target = false
        XCTAssertNil(build(JobSheetInput(history: [batch], generated: fixedNow), options).targets)
    }
}
