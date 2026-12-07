// The explicit compare of a spreadsheet against a saved job: which keys are new,
// changed, unchanged or gone, which quantities moved, and exactly how many labels
// to propose for each. Nothing here prints, queues or stores anything: it reads a
// job and a table and returns a plan the person reviews. Pure, Linux-testable.

import Foundation
import SupvanCore

public struct FieldChange: Equatable, Sendable {
    public let field: String
    public let old: String?
    public let new: String?

    public var summary: String {
        "\(field): \(old.map { "“\($0)”" } ?? "none") → \(new.map { "“\($0)”" } ?? "none")"
    }
}

/// A problem found in the sheet, with what to do about it.
public struct JobDiagnostic: Equatable, Sendable, Identifiable {
    public enum Severity: Sendable { case blocking, warning }
    public let id: String
    public let severity: Severity
    public let title: String
    /// Always says what to change and what happens meanwhile.
    public let detail: String
    /// Data rows involved (numbered from 1 after the header).
    public let rows: [Int]
}

public enum JobRowDecision: Equatable, Sendable {
    /// Queue this many labels.
    case print(Int)
    /// These already exist: record them as printed, without queueing anything.
    case alreadyPrinted(Int)
    case skip
}

public struct SpreadsheetJobComparison: Sendable {
    public enum Kind: Equatable, Sendable {
        /// No label has been made for this key.
        case added
        /// The field values differ from the label on the tape.
        case changed
        /// Same text, different quantity.
        case quantity
        /// Same text and quantity as before, but fewer labels are counted as made than the sheet asks for.
        case incomplete
        case unchanged
    }

    public struct Row: Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        /// Data row in this sheet, numbered from 1.
        public let sheetRow: Int
        public let fields: [String: String]
        /// The quantity the sheet asks for now.
        public let target: Int
        public let kind: Kind
        public let fieldChanges: [FieldChange]
        /// The quantity the sheet asked for when this key was last queued or declared.
        public let previousTarget: Int?
        /// Copies counted as made for exactly the current text.
        public let fulfilled: Int
        /// Labels queued earlier that are neither confirmed nor released. While any exist, nothing is proposed.
        public let openRuns: [JobRun]
        public let proposed: Int
        /// Whether Add to Queue includes it before the person touches it.
        public let selectedByDefault: Bool
        public let notes: [String]
        /// For an added row: a vanished key that may be this one retyped.
        public let possibleRenameOf: String?
        public var isBlocked: Bool { !openRuns.isEmpty }

        public var quantityChange: (old: Int, new: Int)? {
            guard let previousTarget, previousTarget != target else { return nil }
            return (previousTarget, target)
        }
    }

    public struct Removed: Identifiable, Sendable {
        public var id: String { key }
        public let key: String
        public let fulfilled: Int
        public let lastDate: Date?
        public let fields: [String: String]
        public let notes: [String]
    }

    public struct Held: Identifiable, Sendable {
        public let id: Int
        public var sheetRow: Int { id }
        public let key: String?
        public let reason: String
    }

    /// The job, with any column replacements the person chose. Not yet stored.
    public let job: SpreadsheetJob
    public let rows: [Row]
    public let removed: [Removed]
    public let held: [Held]
    public let diagnostics: [JobDiagnostic]
    /// Known keys the sheet did not contain, against known keys in total. Set only when it looks like the wrong key column.
    public let keyOverlapWarning: (found: Int, known: Int)?
    let batch: LabelBatch
    let template: Template

    public var added: [Row] { rows.filter { $0.kind == .added } }
    public var changed: [Row] { rows.filter { $0.kind == .changed } }
    public var quantityDifferences: [Row] { rows.filter { $0.kind == .quantity } }
    public var unchanged: [Row] { rows.filter { $0.kind == .unchanged } }
    public var blockingDiagnostics: [JobDiagnostic] { diagnostics.filter { $0.severity == .blocking } }

    /// Sheet-wide problems that stop the import until fixed or acknowledged. Row problems only hold those rows back.
    public var needsAcknowledgement: Bool { keyOverlapWarning != nil }

    public func row(_ key: String) -> Row? { rows.first { $0.key == key } }

    /// Exact proof for a row: the label as it would be queued, from the current sheet and design.
    public func proof(for row: Row) throws -> LabelBatch.Label {
        try batch.render(row: row.sheetRow)
    }

    // MARK: Building

    public enum CompareError: Error, Equatable, CustomStringConvertible {
        case columns([JobDiagnostic])
        public var description: String {
            if case .columns(let found) = self { return found.map(\.detail).joined(separator: "\n") }
            return ""
        }
    }

    /// Compare. Throws only when a column the job needs is missing, ambiguous or unmapped: repair those with
    /// `SpreadsheetJob.columnGaps` and `reconnected` first.
    public static func make(job: SpreadsheetJob, template: Template, table: SpreadsheetTable, values: [String: String] = [:],
                            dateContext: LabelDateContext = .init()) throws -> SpreadsheetJobComparison {
        let gaps = job.columnGaps(template: template, table: table)
        guard gaps.isEmpty else {
            throw CompareError.columns(gaps.map {
                JobDiagnostic(id: "column-\($0.role)", severity: .blocking, title: $0.roleTitle, detail: $0.message, rows: [])
            })
        }
        guard let mapping = job.mapping(template: template, table: table),
              let keyColumn = job.column(header: job.keyHeader, in: table) else {
            throw CompareError.columns([JobDiagnostic(id: "mapping", severity: .blocking, title: "Columns",
                                                      detail: "The job's columns could not be matched to this sheet.", rows: [])])
        }
        let quantityColumn = job.quantityHeader.flatMap { job.column(header: $0, in: table) }
        let batch = LabelBatch(template: template, table: table, values: values, mapping: mapping, dateContext: dateContext)

        var diagnostics: [JobDiagnostic] = []
        var held: [Held] = []

        // 1. Keys: blank and repeated keys have no identity, so those rows are held out.
        var keyed: [(row: Int, key: String)] = []
        var blank: [Int] = []
        for row in 1..<(table.rowCount + 1) {
            let cells = table.columns.map { table.cell(row: row, column: $0.id) ?? "" }
            if cells.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) { continue }
            if let key = SpreadsheetJob.normalisedKey(table.cell(row: row, column: keyColumn)) {
                keyed.append((row, key))
            } else {
                blank.append(row)
                held.append(Held(id: row, key: nil, reason: "No value in the key column “\(job.keyHeader)”."))
            }
        }
        if !blank.isEmpty {
            diagnostics.append(JobDiagnostic(
                id: "blank-key", severity: .warning, title: "\(blank.count) \(blank.count == 1 ? "row has" : "rows have") no key",
                detail: "\(Self.rowList(blank)) \(blank.count == 1 ? "has" : "have") nothing in the key column “\(job.keyHeader)”, so the app cannot tell which label \(blank.count == 1 ? "it is" : "they are"). Fill \(blank.count == 1 ? "it" : "them") in or delete the \(blank.count == 1 ? "row" : "rows"), then choose the file again. \(blank.count == 1 ? "It is" : "They are") left out of this import, so nothing is printed for \(blank.count == 1 ? "it" : "them").",
                rows: blank))
        }
        let byKey = Dictionary(grouping: keyed, by: \.key)
        var heldKeys = Set<String>()
        for (key, group) in byKey.sorted(by: { $0.value[0].row < $1.value[0].row }) where group.count > 1 {
            heldKeys.insert(key)
            let rows = group.map(\.row)
            for item in group { held.append(Held(id: item.row, key: key, reason: "The key “\(key)” is also used by \(Self.rowList(rows.filter { $0 != item.row }))." )) }
            diagnostics.append(JobDiagnostic(
                id: "duplicate-key-\(key)", severity: .warning, title: "Key “\(key)” is used \(group.count) times",
                detail: "\(Self.rowList(rows)) share the key “\(key)” in column “\(job.keyHeader)”. Give each row its own key, or delete the repeats, then choose the file again. All of them are left out so nothing is printed twice, and the history for “\(key)” is untouched.",
                rows: rows))
        }

        // 2. Rows: values, quantity, and what the ledger says about each key.
        let unique = keyed.filter { !heldKeys.contains($0.key) }
        var staged: [(row: Int, key: String, fields: [String: String], target: Int)] = []
        var badQuantity: [Int] = []
        var unreadable: [Held] = []
        for (row, key) in unique {
            do {
                let fields = try batch.record(row: row)
                let target = try Self.quantity(row: row, table: table, column: quantityColumn, defaultCopies: job.defaultCopies)
                staged.append((row, key, fields, target))
            } catch let error as QuantityProblem {
                badQuantity.append(row)
                heldKeys.insert(key)
                held.append(Held(id: row, key: key, reason: error.detail))
            } catch {
                heldKeys.insert(key)
                let item = Held(id: row, key: key, reason: String(describing: error))
                held.append(item)
                unreadable.append(item)
            }
        }
        if !badQuantity.isEmpty {
            let column = job.quantityHeader.map { "“\($0)”" } ?? "the quantity column"
            diagnostics.append(JobDiagnostic(
                id: "bad-quantity", severity: .warning,
                title: "\(badQuantity.count) \(badQuantity.count == 1 ? "quantity needs" : "quantities need") fixing",
                detail: "\(Self.rowList(badQuantity)) \(badQuantity.count == 1 ? "has" : "have") a quantity in \(column) that is not a whole number from 1 to \(SpreadsheetJob.maximumCopies). Correct \(badQuantity.count == 1 ? "it" : "them") in the sheet and choose the file again. \(badQuantity.count == 1 ? "The row is" : "Those rows are") left out and nothing is printed for \(badQuantity.count == 1 ? "it" : "them").",
                rows: badQuantity))
        }
        if !unreadable.isEmpty {
            diagnostics.append(JobDiagnostic(
                id: "unreadable-rows", severity: .warning, title: "\(unreadable.count) \(unreadable.count == 1 ? "row" : "rows") cannot be read",
                detail: unreadable.map { "Row \($0.sheetRow): \($0.reason)" }.joined(separator: "\n") + "\nFix the sheet and choose the file again. Those rows are left out.",
                rows: unreadable.map(\.sheetRow)))
        }

        // 3. Removed keys, and keys that may only have been retyped.
        let present = Set(staged.map(\.key))
        let known = job.rows.values.filter { !$0.runs.isEmpty }
        let removedRows = known.filter { !present.contains($0.key) && !heldKeys.contains($0.key) }
        // A new key that matches a vanished key apart from case or punctuation, or carries its exact text, may be a rename.
        let newKeys = staged.filter { job.rows[$0.key]?.runs.isEmpty ?? true }
        var renameOf: [String: JobRow] = [:]
        for item in newKeys {
            let loose = SpreadsheetJob.looseKey(item.key)
            if let old = removedRows.first(where: { SpreadsheetJob.looseKey($0.key) == loose })
                ?? removedRows.first(where: { $0.reference?.fields == item.fields }) {
                renameOf[item.key] = old
            }
        }
        let renamedFrom = Dictionary(renameOf.map { ($0.value.key, $0.key) }, uniquingKeysWith: { first, _ in first })

        var rows: [Row] = []
        for item in staged {
            let ledger = job.rows[item.key]
            let reference = ledger?.reference
            let fulfilled = ledger?.fulfilled(matching: item.fields) ?? 0
            let open = ledger?.openRuns ?? []
            var notes: [String] = []
            var changes: [FieldChange] = []
            let kind: Kind
            if let reference {
                changes = Self.changes(from: reference.fields, to: item.fields)
                if !changes.isEmpty { kind = .changed }
                else if reference.targetQuantity != item.target { kind = .quantity }
                else if fulfilled < item.target { kind = .incomplete }
                else { kind = .unchanged }
            } else {
                kind = .added
            }
            var proposed = max(0, item.target - fulfilled)
            var selected = proposed > 0
            switch kind {
            case .changed:
                selected = false
                notes.append("The text differs from the label already made. Tick it to print the new text.")
            case .added:
                if let old = renameOf[item.key] {
                    selected = false
                    notes.append("Looks like “\(old.key)” renamed (\(old.totalFulfilled) already made). Tick it only if these are new labels, or use “Same label, new key” to keep its history.")
                }
            case .quantity:
                if item.target < (fulfilled) { notes.append("\(fulfilled) already made, the sheet now asks for \(item.target). Nothing to print.") }
            case .incomplete:
                if open.isEmpty {
                    notes.append("\(fulfilled) of \(item.target) counted as made. The rest were released as not printed, so the difference is proposed.")
                }
            case .unchanged: break
            }
            if !open.isEmpty {
                proposed = 0
                selected = false
                let queued = open.reduce(0) { $0 + $1.copies }
                let counted = open.reduce(0) { $0 + $1.fulfilled }
                notes.append("\(queued) queued on \(Self.day(open[0].date)), \(counted) confirmed. Print them, or say whether they were made, before anything more is proposed.")
            }
            rows.append(Row(key: item.key, sheetRow: item.row, fields: item.fields, target: item.target, kind: kind,
                            fieldChanges: changes, previousTarget: reference?.targetQuantity, fulfilled: fulfilled,
                            openRuns: open, proposed: proposed, selectedByDefault: selected, notes: notes,
                            possibleRenameOf: kind == .added ? renameOf[item.key]?.key : nil))
        }

        let removed = removedRows.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { row -> Removed in
            var notes = ["No longer in the sheet. Its \(row.totalFulfilled) printed \(row.totalFulfilled == 1 ? "label stays" : "labels stay") in the record."]
            if let new = renamedFrom[row.key] { notes.append("The new key “\(new)” looks like this one renamed.") }
            return Removed(key: row.key, fulfilled: row.totalFulfilled, lastDate: row.runs.map(\.date).max(),
                           fields: row.reference?.fields ?? [:], notes: notes)
        }

        // 4. Wrong key column? Few known keys present usually means so.
        var overlap: (found: Int, known: Int)?
        if known.count >= 3 {
            let found = known.filter { present.contains($0.key) || heldKeys.contains($0.key) }.count
            if found * 2 < known.count { overlap = (found, known.count) }
        }
        if let overlap {
            diagnostics.append(JobDiagnostic(
                id: "key-overlap", severity: .blocking, title: "Only \(overlap.found) of \(overlap.known) known keys are in this sheet",
                detail: "This job knows \(overlap.known) keys and this sheet has \(overlap.found) of them, so the key column “\(job.keyHeader)” may not be the right one, or this may be a different sheet. If it is right, tick the confirmation. Otherwise go back and choose the key column again: the rest would be treated as new and printed again.",
                rows: []))
        }

        return SpreadsheetJobComparison(job: job, rows: rows, removed: removed, held: held.sorted { $0.id < $1.id },
                                        diagnostics: diagnostics, keyOverlapWarning: overlap, batch: batch, template: template)
    }

    // MARK: Decisions and the queue plan

    /// What the review starts with: the proposal for each included row, nothing for the rest.
    public func defaultDecisions() -> [String: JobRowDecision] {
        var decisions: [String: JobRowDecision] = [:]
        for row in rows {
            decisions[row.key] = row.selectedByDefault && row.proposed > 0 ? .print(row.proposed) : .skip
        }
        return decisions
    }

    public struct Plan: Sendable {
        /// The job with this import's new runs and removed marks. Write it before queueing the labels.
        public let job: SpreadsheetJob
        public let labels: [LabelBatch.Label]
        public let declared: Int
        public let tapeHint: TapeKind?
    }

    public enum PlanError: Error, Equatable, CustomStringConvertible {
        case blocked(String)
        case invalid(String)
        public var description: String {
            switch self {
            case .blocked(let text), .invalid(let text): return text
            }
        }
    }

    /// Render every chosen row once and record the runs that would be queued. Any problem rejects the whole plan,
    /// so a failure cannot leave half a batch recorded. Does not store or queue anything.
    public func plan(decisions: [String: JobRowDecision], acknowledgedKeyMismatch: Bool = false, fileName: String? = nil,
                     sheet: String? = nil, now: Date = Date()) throws -> Plan {
        if needsAcknowledgement, !acknowledgedKeyMismatch {
            throw PlanError.blocked("Confirm that this is the right sheet and key column first.")
        }
        var job = self.job
        var labels: [LabelBatch.Label] = []
        var declared = 0
        for row in rows {
            let decision = decisions[row.key] ?? .skip
            let queueName = SpreadsheetJob.queueName(job: job.name, key: row.key)
            switch decision {
            case .skip: continue
            case .print(let copies):
                guard (1...SpreadsheetJob.maximumCopies).contains(copies) else {
                    throw PlanError.invalid("“\(row.key)”: copies must be from 1 to \(SpreadsheetJob.maximumCopies).")
                }
                guard !row.isBlocked else {
                    throw PlanError.blocked("“\(row.key)” still has labels queued earlier that are not accounted for. Say whether they were printed first.")
                }
                let proof = try batch.render(row: row.sheetRow)
                labels.append(LabelBatch.Label(name: queueName, bitmap: proof.bitmap, warnings: proof.warnings,
                                               copies: copies, reminder: proof.reminder))
                let run = JobRun(origin: .queued, date: now, sheetRow: row.sheetRow, fields: row.fields, targetQuantity: row.target,
                                 copies: copies, queueName: queueName, proofDigest: Self.digest(proof.bitmap))
                job.rows[row.key, default: JobRow(key: row.key)].runs.append(run)
            case .alreadyPrinted(let copies):
                guard (1...SpreadsheetJob.maximumCopies).contains(copies) else {
                    throw PlanError.invalid("“\(row.key)”: copies must be from 1 to \(SpreadsheetJob.maximumCopies).")
                }
                guard !row.isBlocked else {
                    throw PlanError.blocked("“\(row.key)” still has labels queued earlier that are not accounted for. Say whether they were printed first.")
                }
                let run = JobRun(origin: .declared, date: now, sheetRow: row.sheetRow, fields: row.fields, targetQuantity: row.target,
                                 copies: copies, queueName: queueName, proofDigest: nil, markedFulfilled: copies, markedDate: now)
                job.rows[row.key, default: JobRow(key: row.key)].runs.append(run)
                declared += copies
            }
        }
        let present = Set(rows.map(\.key))
        for key in job.rows.keys {
            if present.contains(key) { job.rows[key]?.removedDate = nil }
            else if removed.contains(where: { $0.key == key }), var row = job.rows[key] {
                row.removedDate = row.removedDate ?? now
                job.rows[key] = row
            }
        }
        job.updated = now
        job.lastImport = now
        job.lastFileName = fileName ?? job.lastFileName
        job.sheet = sheet ?? job.sheet
        return Plan(job: job, labels: labels, declared: declared, tapeHint: template.tapeHint)
    }

    // MARK: Helpers

    struct QuantityProblem: Error { let detail: String }

    static func quantity(row: Int, table: SpreadsheetTable, column: Int?, defaultCopies: Int) throws -> Int {
        guard let column else { return defaultCopies }
        let raw = table.cell(row: row, column: column)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(raw),
              (1...SpreadsheetJob.maximumCopies).contains(count) else {
            throw QuantityProblem(detail: "The quantity “\(raw)” is not a whole number from 1 to \(SpreadsheetJob.maximumCopies).")
        }
        return count
    }

    static func changes(from old: [String: String], to new: [String: String]) -> [FieldChange] {
        Set(old.keys).union(new.keys).sorted().compactMap { field in
            old[field] == new[field] ? nil : FieldChange(field: field, old: old[field], new: new[field])
        }
    }

    static func digest(_ bitmap: Bitmap) -> String {
        var bytes = withUnsafeBytes(of: UInt32(bitmap.width).bigEndian, Array.init)
        bytes += withUnsafeBytes(of: UInt32(bitmap.height).bigEndian, Array.init)
        bytes += [UInt8](PackedBitmap(bitmap).decodedPackedBytes ?? Data())
        return BridgeDigest.sha256Hex(bytes)
    }

    static func rowList(_ rows: [Int]) -> String {
        let sorted = rows.sorted()
        switch sorted.count {
        case 1: return "Row \(sorted[0])"
        case 2: return "Rows \(sorted[0]) and \(sorted[1])"
        case 3...6: return "Rows " + sorted.dropLast().map(String.init).joined(separator: ", ") + " and \(sorted.last!)"
        default: return "Rows " + sorted.prefix(5).map(String.init).joined(separator: ", ") + " and \(sorted.count - 5) more"
        }
    }

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm zzz"
        return formatter.string(from: date)
    }
}
