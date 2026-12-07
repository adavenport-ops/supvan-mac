// An exportable local job sheet (a manifest of what was staged and printed). It is built
// only from records the app already keeps: print history batches, spreadsheet job runs and
// the queue's open copy counts. Building a sheet never writes to those records, never
// migrates them and never reaches a printer. The same stores give the same sheet after a
// restart: rows are ordered by date, and the manifest digest covers the exported content
// but not the time the sheet was made.
//
// Nothing is inferred. A count appears when it was recorded, a corrected quantity only when
// a person marked copies printed or released a remainder, lineage only where a run for the
// same key came earlier, and a digest only where the dots were stored. What is missing is
// listed under `limitations`. Pure Foundation, tested on Linux.

import Foundation
import SupvanCore

/// What to put in the export. Each group is independent. Source toggles choose which records are read.
public struct JobSheetOptions: Equatable, Codable, Sendable {
    // Records to read.
    public var printHistory = true
    public var spreadsheetRuns = true
    public var openCounts = true

    // Information to export.
    /// Label names, spreadsheet job names and keys. These can hold private text.
    public var labels = true
    /// Batch, run and ticket IDs.
    public var identifiers = true
    /// Source name, sheet row and dot digest.
    public var digests = true
    /// Copies requested and confirmed.
    public var counts = true
    /// Copies that are neither confirmed nor accounted for.
    public var uncertainty = true
    /// The quantity a person recorded after checking the strip.
    public var corrections = true
    /// Earlier runs for the same key and earlier output with the same dots.
    public var lineage = true
    /// Stock kind, label length and dot size.
    public var stock = true
    public var dates = true
    /// The target recommendation and its evidence.
    public var target = true

    public init() {}

    public static let standard = JobSheetOptions()

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case printHistory, spreadsheetRuns, openCounts, labels, identifiers, digests, counts, uncertainty, corrections
        case lineage, stock, dates, target
    }

    /// A newer or older file may lack a key. Missing keys keep their default, so a saved choice survives an update.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func flag(_ key: CodingKeys) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: key) ?? true }
        printHistory = try flag(.printHistory)
        spreadsheetRuns = try flag(.spreadsheetRuns)
        openCounts = try flag(.openCounts)
        labels = try flag(.labels)
        identifiers = try flag(.identifiers)
        digests = try flag(.digests)
        counts = try flag(.counts)
        uncertainty = try flag(.uncertainty)
        corrections = try flag(.corrections)
        lineage = try flag(.lineage)
        stock = try flag(.stock)
        dates = try flag(.dates)
        target = try flag(.target)
    }
}

public struct JobSheetEntry: Codable, Equatable, Sendable {
    public enum Origin: String, Codable, Sendable {
        case printHistory = "print-history"
        case spreadsheetRun = "spreadsheet-run"
        /// The queue holds a copy count that still needs a person.
        case openCount = "open-count"
    }

    public enum Status: String, Codable, Sendable {
        /// The printer reported every counted copy complete.
        case confirmed
        /// A person counted some or all of the copies without printer confirmation.
        case operatorCounted = "operator-counted"
        /// Copies exist that nobody has accounted for.
        case open
        /// A person said the unaccounted remainder was not printed.
        case released
    }

    /// 1-based position in this sheet. Always present, so references work when IDs are left out.
    public let row: Int
    public let origin: Origin
    public let status: Status

    // identifiers
    public var id: String?
    public var batch: String?
    public var position: Int?
    public var run: String?
    public var ticket: String?
    // dates
    public var date: Date?
    // labels
    public var name: String?
    public var job: String?
    public var key: String?
    // digests
    public var source: String?
    public var sourceRow: Int?
    public var digestKind: String?
    public var digest: String?
    // counts
    public var requested: Int?
    public var sheetQuantity: Int?
    public var confirmed: Int?
    /// This row's copies are already counted in the totals of that spreadsheet run row (matched by queue name).
    public var countedInRow: Int?
    // uncertainty
    public var uncertain: Int?
    // corrections
    public var correctedQuantity: Int?
    public var correctionNote: String?
    // lineage, as rows of this sheet
    public var followsRow: Int?
    public var sameDotsAsRows: [Int]?
    // stock
    public var tape: TapeKind?
    public var lengthMM: Int?
    public var dots: String?

    public init(row: Int, origin: Origin, status: Status) {
        self.row = row
        self.origin = origin
        self.status = status
    }
}

public struct JobSheet: Codable, Equatable, Sendable {
    public static let format = "supvan-job-sheet"
    public static let currentVersion = 1

    public struct Totals: Codable, Equatable, Sendable {
        public var rows: Int
        public var confirmedCopies: Int?
        public var uncertainCopies: Int?
        public var correctedRows: Int?
    }

    public let format: String
    public let version: Int
    public let title: String
    public let generated: Date
    /// SHA-256 over the exported content, not the time. The same records and choices give the same value.
    public let manifestDigest: String
    public let options: JobSheetOptions
    public let totals: Totals
    public let entries: [JobSheetEntry]
    public let targets: [TargetRecommendation]?
    public let limitations: [String]
}

public struct JobSheetInput: Sendable {
    public var title: String
    public var history: [PrintBatch]
    public var jobs: [SpreadsheetJob]
    /// The saved queue. Only rows with a valid copy count under review are read.
    public var queue: [SavedLabel]
    public var generated: Date
    public var connected: ObservedHardware?
    public var stock: DetectedStock?
    public var presets: StockPresetBook

    public init(title: String = "Job sheet", history: [PrintBatch] = [], jobs: [SpreadsheetJob] = [], queue: [SavedLabel] = [],
                generated: Date = Date(), connected: ObservedHardware? = nil, stock: DetectedStock? = nil,
                presets: StockPresetBook = StockPresetBook()) {
        self.title = title
        self.history = history
        self.jobs = jobs
        self.queue = queue
        self.generated = generated
        self.connected = connected
        self.stock = stock
        self.presets = presets
    }
}

public enum JobSheetDigest {
    /// SHA-256 of width and height (big-endian 32-bit) then the packed dots. Matches a spreadsheet run's proof digest.
    public static func dots(_ packed: PackedBitmap) -> String? {
        guard let bytes = packed.decodedPackedBytes else { return nil }
        var message = withUnsafeBytes(of: UInt32(truncatingIfNeeded: packed.width).bigEndian, Array.init)
        message += withUnsafeBytes(of: UInt32(truncatingIfNeeded: packed.height).bigEndian, Array.init)
        message += [UInt8](bytes)
        return BridgeDigest.sha256Hex(message)
    }
}

extension JobSheet {
    public static func build(_ input: JobSheetInput, options: JobSheetOptions = .standard) -> JobSheet {
        var drafts: [Draft] = []
        if options.printHistory { drafts += historyDrafts(input.history) }
        if options.spreadsheetRuns { drafts += runDrafts(input.jobs, history: input.history) }
        if options.openCounts { drafts += openCountDrafts(input.queue) }

        // Oldest first. Rows without a date (live counts) go last. The ID breaks ties, so the order never depends on load order.
        drafts.sort { ($0.date ?? .distantFuture, $0.sortGroup, $0.sortIndex, $0.sortID) < ($1.date ?? .distantFuture, $1.sortGroup, $1.sortIndex, $1.sortID) }

        Self.attribute(&drafts)
        var rowOfID: [String: Int] = [:]
        for (index, draft) in drafts.enumerated() { rowOfID[draft.sortID] = index + 1 }
        var firstRowWithDigest: [String: [Int]] = [:]
        var entries: [JobSheetEntry] = []
        for (index, draft) in drafts.enumerated() {
            var entry = draft.entry(row: index + 1)
            if let predecessor = draft.predecessorID { entry.followsRow = rowOfID[predecessor] }
            if let owner = draft.attributedToID { entry.countedInRow = rowOfID[owner] }
            if let digest = draft.digest, let earlier = firstRowWithDigest[digest], !earlier.isEmpty {
                entry.sameDotsAsRows = Array(earlier.suffix(5))
            }
            if let digest = draft.digest { firstRowWithDigest[digest, default: []].append(index + 1) }
            entries.append(entry)
        }

        let needs = Self.needs(from: drafts, stock: input.stock)
        var targets: [TargetRecommendation] = []
        for need in needs {
            targets += TargetMatcher.recommendations(for: need, connected: input.connected, stock: input.stock, presets: input.presets)
        }
        let limitations = Self.limitations(for: drafts, options: options)
        let redacted = entries.map { $0.applying(options) }
        // Totals use every row's own numbers, once: a row already counted inside a spreadsheet run is skipped.
        // They are worked out before the choices remove fields, so hiding a column never changes a total.
        let counted = entries.filter { $0.countedInRow == nil }
        var totals = Totals(rows: redacted.count)
        if options.counts { totals.confirmedCopies = counted.reduce(0) { $0 + ($1.confirmed ?? 0) } }
        if options.uncertainty { totals.uncertainCopies = counted.reduce(0) { $0 + ($1.uncertain ?? 0) } }
        if options.corrections { totals.correctedRows = entries.filter { $0.correctedQuantity != nil }.count }
        let shownTargets: [TargetRecommendation]? = options.target ? targets : nil

        let digest = Self.manifestDigest(entries: redacted, totals: totals, targets: shownTargets, limitations: limitations, options: options)
        return JobSheet(format: format, version: currentVersion, title: input.title, generated: input.generated,
                        manifestDigest: digest, options: options, totals: totals, entries: redacted, targets: shownTargets,
                        limitations: limitations)
    }

    // MARK: Drafts

    /// An entry with everything known. Options remove fields afterwards, so lineage still resolves when IDs are hidden.
    struct Draft {
        var sortID: String
        var origin: JobSheetEntry.Origin
        var status: JobSheetEntry.Status
        var date: Date?
        var batch: String?
        var position: Int?
        var run: String?
        var ticket: String?
        var name: String?
        var job: String?
        var key: String?
        var source: String?
        var sourceRow: Int?
        var digestKind: String?
        var digest: String?
        var requested: Int?
        var sheetQuantity: Int?
        var confirmed: Int?
        var uncertain: Int?
        var correctedQuantity: Int?
        var correctionNote: String?
        var predecessorID: String?
        /// The spreadsheet run whose counts already include this row.
        var attributedToID: String?
        var tape: TapeKind?
        var lengthMM: Int?
        var dots: String?
        /// Orders rows that share a date: by group, then numerically within it.
        var sortGroup = ""
        var sortIndex = 0

        func entry(row: Int) -> JobSheetEntry {
            var e = JobSheetEntry(row: row, origin: origin, status: status)
            e.id = sortID
            e.batch = batch
            e.position = position
            e.run = run
            e.ticket = ticket
            e.date = date
            e.name = name
            e.job = job
            e.key = key
            e.source = source
            e.sourceRow = sourceRow
            e.digestKind = digestKind
            e.digest = digest
            e.requested = requested
            e.sheetQuantity = sheetQuantity
            e.confirmed = confirmed
            e.uncertain = uncertain
            e.correctedQuantity = correctedQuantity
            e.correctionNote = correctionNote
            e.tape = tape
            e.lengthMM = lengthMM
            e.dots = dots
            return e
        }
    }

    private static func dotsText(_ packed: PackedBitmap?) -> String? {
        packed.map { "\($0.width)×\($0.height)" }
    }

    private static func historyDrafts(_ history: [PrintBatch]) -> [Draft] {
        var drafts: [Draft] = []
        for batch in history {
            for (position, label) in batch.labels.enumerated() {
                let page = label.printedPage?.dots ?? label.dots
                let id = "\(batch.id.uuidString.lowercased()):\(position)"
                var draft = Draft(sortID: id, origin: .printHistory, status: .confirmed, date: batch.date,
                                  batch: batch.id.uuidString.lowercased(), position: position)
                draft.sortGroup = batch.id.uuidString.lowercased()
                draft.sortIndex = position
                draft.name = label.name
                draft.source = batch.source
                draft.ticket = bridgeTicket(label.path)
                draft.digestKind = page.map { _ in label.printedPage != nil ? "printed-page" : "label-dots" }
                draft.digest = page.flatMap(JobSheetDigest.dots)
                draft.tape = label.printedPage?.tape ?? label.requiredTape
                draft.lengthMM = label.printedPage?.lengthMM ?? label.lengthMM
                draft.dots = dotsText(page)
                // Reuses the copy-recovery record when a batch kept one. History otherwise stores only the confirmed copies.
                if let review = label.copyReview, review.valid {
                    draft.requested = review.requested
                    draft.confirmed = review.confirmed
                    draft.uncertain = review.requested - review.confirmed
                    draft.status = draft.uncertain == 0 ? .confirmed : .open
                } else if label.done {
                    draft.confirmed = max(1, label.copies ?? 1)
                    draft.uncertain = 0
                } else {
                    let copies = max(1, label.copies ?? 1)
                    draft.requested = copies
                    draft.confirmed = 0
                    draft.uncertain = copies
                    draft.status = .open
                }
                drafts.append(draft)
            }
        }
        return drafts
    }

    private static func bridgeTicket(_ path: String) -> String? {
        let prefix = "/bridge/"
        guard path.hasPrefix(prefix), let id = UUID(uuidString: String(path.dropFirst(prefix.count))) else { return nil }
        return id.uuidString.lowercased()
    }

    private static func runDrafts(_ jobs: [SpreadsheetJob], history: [PrintBatch]) -> [Draft] {
        var drafts: [Draft] = []
        for stored in jobs {
            // In memory only: folds print history into the counts the way the job window does. Nothing is saved.
            let job = stored.reconciled(with: history)
            for row in job.rowsInKeyOrder {
                let ordered = row.runs.sorted { ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString) }
                var previous: String?
                for run in ordered {
                    let id = "job:\(job.id.uuidString.lowercased()):\(run.id.uuidString.lowercased())"
                    var draft = Draft(sortID: id, origin: .spreadsheetRun, status: .confirmed, date: run.date,
                                      run: run.id.uuidString.lowercased())
                    draft.sortGroup = id
                    draft.name = run.queueName
                    draft.job = job.name
                    draft.key = row.key
                    draft.source = run.origin == .declared ? "Spreadsheet job (declared printed)" : "Spreadsheet job"
                    draft.sourceRow = run.sheetRow
                    draft.digestKind = run.proofDigest == nil ? nil : "proof"
                    draft.digest = run.proofDigest
                    draft.requested = run.copies
                    draft.sheetQuantity = run.targetQuantity
                    draft.confirmed = min(run.copies, max(0, run.confirmed))
                    draft.uncertain = run.releasedDate == nil ? run.unaccounted : 0
                    draft.predecessorID = previous
                    previous = id
                    if run.releasedDate != nil {
                        draft.status = .released
                    } else if run.unaccounted > 0 {
                        draft.status = .open
                    } else if run.markedFulfilled > 0 {
                        draft.status = .operatorCounted
                    }
                    // A corrected quantity is only what a person recorded: marked printed, or remainder released.
                    var notes: [String] = []
                    if run.origin == .declared {
                        notes.append("declared printed outside the app")
                    } else if run.markedFulfilled > 0 {
                        notes.append("\(run.markedFulfilled) marked printed")
                    }
                    if run.releasedDate != nil { notes.append("remainder released as not printed") }
                    if run.markedFulfilled > 0 || run.releasedDate != nil {
                        draft.correctedQuantity = run.fulfilled
                        draft.correctionNote = notes.joined(separator: "; ")
                    }
                    drafts.append(draft)
                }
            }
        }
        return drafts
    }

    private static func openCountDrafts(_ queue: [SavedLabel]) -> [Draft] {
        var drafts: [Draft] = []
        for (index, label) in queue.enumerated() {
            guard let review = label.copyReview, review.valid else { continue }
            var draft = Draft(sortID: "queue:\(String(format: "%04d", index + 1))", origin: .openCount, status: .open, date: nil)
            draft.sortGroup = "queue"
            draft.sortIndex = index
            draft.name = label.name
            draft.source = "Queue (live, not a stored batch)"
            draft.digestKind = label.dots.map { _ in "label-dots" }
            draft.digest = label.dots.flatMap(JobSheetDigest.dots)
            draft.requested = review.requested
            draft.confirmed = review.confirmed
            draft.uncertain = review.requested - review.confirmed
            draft.tape = label.requiredTape
            draft.lengthMM = label.lengthMM
            draft.dots = dotsText(label.dots)
            drafts.append(draft)
        }
        return drafts
    }

    /// A history label or an open queue count whose name is a spreadsheet run's queue name is the same output the
    /// run already counted. It stays visible, but its copies are counted once, in the run's row. The match is by
    /// queue name, which is how spreadsheet jobs read history, so it is stated under the limits.
    private static func attribute(_ drafts: inout [Draft]) {
        let runs = drafts.filter { $0.origin == .spreadsheetRun }
        guard !runs.isEmpty else { return }
        for index in drafts.indices where drafts[index].origin != .spreadsheetRun {
            guard let name = drafts[index].name else { continue }
            let candidates = runs.filter { run in
                guard run.name == name else { return false }
                switch drafts[index].origin {
                case .printHistory:
                    // History counts toward a run only once it ran, and only if the run took confirmations in.
                    return (run.confirmed ?? 0) > 0 && (run.date ?? .distantPast) <= (drafts[index].date ?? .distantFuture)
                default:
                    return (run.uncertain ?? 0) > 0
                }
            }
            drafts[index].attributedToID = candidates.max { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }?.sortID
        }
    }

    // MARK: Needs and limits

    private static func needs(from drafts: [Draft], stock: DetectedStock?) -> [TargetNeed] {
        var kinds: [TapeKind: Set<Int>] = [:]
        for draft in drafts {
            guard let tape = draft.tape else { continue }
            kinds[tape, default: []].formUnion(draft.lengthMM.map { [$0] } ?? [])
        }
        return TapeKind.allCases.compactMap { kind in
            guard let lengths = kinds[kind] else { return nil }
            let width = stock?.kind == kind ? stock?.widthMM : nil
            return TargetNeed(tape: kind, widthMM: width, lengthMM: kind == .dieCut && lengths.count == 1 ? lengths.first : nil)
        }
    }

    private static func limitations(for drafts: [Draft], options: JobSheetOptions) -> [String] {
        var notes = [
            "Simulated prints never reach print history, so they are not listed.",
            "Print history keeps the 30 most recent batches. Older prints are not listed.",
        ]
        if drafts.contains(where: { $0.origin == .printHistory }) {
            notes.append("Print history stores the copies the printer confirmed, not the quantity that was requested.")
        }
        if drafts.contains(where: { $0.origin == .spreadsheetRun }) {
            notes.append("A spreadsheet run records the proof digest and the sheet row, not the revision of the spreadsheet file.")
        }
        let withoutDigest = drafts.filter { $0.digest == nil }.count
        if withoutDigest > 0 {
            notes.append("\(withoutDigest) \(withoutDigest == 1 ? "row has" : "rows have") no stored dots, so no digest.")
        }
        if drafts.contains(where: { $0.attributedToID != nil }) {
            notes.append("A history label or open count with the same name as a spreadsheet run is counted once, in the run's row. The match is by queue name.")
        }
        notes.append("A corrected quantity appears only where a person marked copies printed or released the remainder.")
        notes.append("Lineage lists an earlier run for the same key. Output with the same dots digest is a match, not a recorded reprint.")
        if options.openCounts, drafts.contains(where: { $0.origin == .openCount }) {
            notes.append("Open counts come from the live queue and change when you count the copies.")
        }
        return notes
    }

    // MARK: Digest

    private static func manifestDigest(entries: [JobSheetEntry], totals: Totals, targets: [TargetRecommendation]?,
                                       limitations: [String], options: JobSheetOptions) -> String {
        struct Body: Encodable {
            let format: String
            let version: Int
            let options: JobSheetOptions
            let totals: Totals
            let entries: [JobSheetEntry]
            let targets: [TargetRecommendation]?
            let limitations: [String]
        }
        let body = Body(format: format, version: currentVersion, options: options, totals: totals, entries: entries,
                        targets: targets, limitations: limitations)
        return BridgeDigest.sha256Hex((try? encoder().encode(body)) ?? Data())
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return encoder
    }
}

extension JobSheetEntry {
    /// Drop every field in a group the person left out. `row`, origin and status always stay.
    func applying(_ options: JobSheetOptions) -> JobSheetEntry {
        var e = self
        if !options.identifiers { e.id = nil; e.batch = nil; e.position = nil; e.run = nil; e.ticket = nil }
        if !options.dates { e.date = nil }
        if !options.labels { e.name = nil; e.job = nil; e.key = nil }
        if !options.digests { e.source = nil; e.sourceRow = nil; e.digestKind = nil; e.digest = nil }
        if !options.counts { e.requested = nil; e.sheetQuantity = nil; e.confirmed = nil; e.countedInRow = nil }
        if !options.uncertainty { e.uncertain = nil }
        if !options.corrections { e.correctedQuantity = nil; e.correctionNote = nil }
        if !options.lineage { e.followsRow = nil; e.sameDotsAsRows = nil }
        if !options.stock { e.tape = nil; e.lengthMM = nil; e.dots = nil }
        return e
    }
}

// MARK: Export

extension JobSheet {
    /// Sorted-key JSON. The text a person previews is the text that is saved.
    public func json() throws -> String {
        String(decoding: try Self.encoder().encode(self), as: UTF8.self)
    }

    /// One header row, then one row per entry. Only the columns for included groups appear. Cells that a spreadsheet
    /// would read as a formula are prefixed with an apostrophe, because label text comes from people and imported files.
    public func csv() -> String {
        let o = options
        var columns: [(String, (JobSheetEntry) -> String)] = [
            ("row", { String($0.row) }),
            ("origin", { $0.origin.rawValue }),
            ("status", { $0.status.rawValue }),
        ]
        func add(_ include: Bool, _ name: String, _ value: @escaping (JobSheetEntry) -> String) {
            if include { columns.append((name, value)) }
        }
        add(o.identifiers, "id") { $0.id ?? "" }
        add(o.identifiers, "ticket") { $0.ticket ?? "" }
        add(o.dates, "date") { $0.date.map(Self.isoDate) ?? "" }
        add(o.labels, "job") { $0.job ?? "" }
        add(o.labels, "key") { $0.key ?? "" }
        add(o.labels, "name") { $0.name ?? "" }
        add(o.digests, "source") { $0.source ?? "" }
        add(o.digests, "source_row") { $0.sourceRow.map(String.init) ?? "" }
        add(o.digests, "digest_kind") { $0.digestKind ?? "" }
        add(o.digests, "digest") { $0.digest ?? "" }
        add(o.counts, "requested") { $0.requested.map(String.init) ?? "" }
        add(o.counts, "sheet_quantity") { $0.sheetQuantity.map(String.init) ?? "" }
        add(o.counts, "confirmed") { $0.confirmed.map(String.init) ?? "" }
        add(o.counts, "counted_in_row") { $0.countedInRow.map(String.init) ?? "" }
        add(o.uncertainty, "uncertain") { $0.uncertain.map(String.init) ?? "" }
        add(o.corrections, "corrected_quantity") { $0.correctedQuantity.map(String.init) ?? "" }
        add(o.corrections, "correction_note") { $0.correctionNote ?? "" }
        add(o.lineage, "follows_row") { $0.followsRow.map(String.init) ?? "" }
        add(o.lineage, "same_dots_as_rows") { ($0.sameDotsAsRows ?? []).map(String.init).joined(separator: " ") }
        add(o.stock, "tape") { $0.tape?.rawValue ?? "" }
        add(o.stock, "length_mm") { $0.lengthMM.map(String.init) ?? "" }
        add(o.stock, "dots") { $0.dots ?? "" }

        var lines = [columns.map { Self.cell($0.0) }.joined(separator: ",")]
        for entry in entries { lines.append(columns.map { Self.cell($0.1(entry)) }.joined(separator: ",")) }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    static func isoDate(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    static func cell(_ raw: String) -> String {
        var text = raw
        if let first = text.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { text = "'" + text }
        guard text.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// For the preview header and accessibility: the counts in one sentence.
    public var summary: String {
        var parts = ["\(totals.rows) \(totals.rows == 1 ? "row" : "rows")"]
        if let confirmed = totals.confirmedCopies { parts.append("\(confirmed) confirmed \(confirmed == 1 ? "copy" : "copies")") }
        if let uncertain = totals.uncertainCopies, uncertain > 0 { parts.append("\(uncertain) uncertain") }
        if let corrected = totals.correctedRows, corrected > 0 { parts.append("\(corrected) corrected by hand") }
        return parts.joined(separator: " · ")
    }
}
