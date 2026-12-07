// Named, re-usable spreadsheet jobs. A job remembers which column is the stable
// key, how columns map to template fields, and what has already been printed
// for each key, so importing a newer copy of the same sheet only proposes
// what is missing. Pure Foundation: Linux-testable. The compare and the
// on-disk store live beside this file (SpreadsheetJobCompare, SpreadsheetJobStore).

import Foundation
import SupvanCore

/// Where a template field gets its value in a saved job.
public enum JobFieldSource: Codable, Equatable, Sendable {
    case header(String)
    case defaultValue
}

/// A column role a job depends on. Used to report and repair a renamed column.
public enum JobColumnRole: Hashable, Codable, Sendable {
    case key
    case quantity
    case field(String)
}

/// One batch of labels for a key: queued from a review, or declared as already
/// printed outside the app. Never rewritten after creation, except for the
/// counts and the two decision dates.
public struct JobRun: Codable, Equatable, Sendable, Identifiable {
    public enum Origin: String, Codable, Sendable { case queued, declared }

    public let id: UUID
    public let origin: Origin
    /// When the run was queued or declared. Kept for good.
    public let date: Date
    /// The data row in the spreadsheet that was imported then (a record, not an identity).
    public let sheetRow: Int
    /// The exact field values behind the proof.
    public let fields: [String: String]
    /// The quantity the sheet asked for at the time.
    public let targetQuantity: Int
    /// Labels this run added to the queue (or declared).
    public let copies: Int
    /// The name the queue and print history show for these labels.
    public let queueName: String
    /// SHA-256 of the rendered dots, so the proof can be matched later.
    public let proofDigest: String?
    /// Copies the print history shows as confirmed. Only grows.
    public var confirmed: Int
    /// Copies the person said were printed, without printer confirmation.
    public var markedFulfilled: Int
    public var markedDate: Date?
    /// The person said the unprinted remainder is not on the strip.
    public var releasedDate: Date?

    public init(id: UUID = UUID(), origin: Origin, date: Date, sheetRow: Int, fields: [String: String], targetQuantity: Int,
                copies: Int, queueName: String, proofDigest: String?, confirmed: Int = 0, markedFulfilled: Int = 0,
                markedDate: Date? = nil, releasedDate: Date? = nil) {
        self.id = id
        self.origin = origin
        self.date = date
        self.sheetRow = sheetRow
        self.fields = fields
        self.targetQuantity = targetQuantity
        self.copies = copies
        self.queueName = queueName
        self.proofDigest = proofDigest
        self.confirmed = confirmed
        self.markedFulfilled = markedFulfilled
        self.markedDate = markedDate
        self.releasedDate = releasedDate
    }

    /// Copies counted as made: confirmed or explicitly marked, never more than were queued.
    public var fulfilled: Int { min(copies, max(0, confirmed) + max(0, markedFulfilled)) }

    /// Queued, not all accounted for, and not released: it blocks a new proposal for the key.
    public var isOpen: Bool { releasedDate == nil && fulfilled < copies }

    public var unaccounted: Int { max(0, copies - fulfilled) }
}

public struct JobRow: Codable, Equatable, Sendable {
    public let key: String
    public var runs: [JobRun]
    /// Set when an import no longer contained the key. Cleared if it returns. History is kept either way.
    public var removedDate: Date?

    public init(key: String, runs: [JobRun] = [], removedDate: Date? = nil) {
        self.key = key
        self.runs = runs
        self.removedDate = removedDate
    }

    public var openRuns: [JobRun] { runs.filter(\.isOpen) }

    /// What is on the tape (or queued): the newest run that made, or is making, labels.
    public var reference: JobRun? {
        runs.filter { $0.fulfilled > 0 || $0.isOpen }.max { $0.date < $1.date }
    }

    /// Copies counted as made for exactly these field values.
    public func fulfilled(matching fields: [String: String]) -> Int {
        runs.filter { $0.fields == fields }.reduce(0) { $0 + $1.fulfilled }
    }

    public var totalFulfilled: Int { runs.reduce(0) { $0 + $1.fulfilled } }
}

public struct SpreadsheetJob: Codable, Equatable, Sendable, Identifiable {
    public static let currentVersion = 1
    public static let maximumCopies = 99

    public var version = SpreadsheetJob.currentVersion
    public let id: UUID
    public var name: String
    public var templateID: String
    public var templateName: String
    public let created: Date
    public var updated: Date
    public var sheet: String?
    /// Header of the column that identifies a row across imports.
    public var keyHeader: String
    public var quantityHeader: String?
    /// Copies per row when the job has no quantity column.
    public var defaultCopies: Int
    public var fieldSources: [String: JobFieldSource]
    /// The last file's name only. The person chooses the file again each time.
    public var lastFileName: String?
    public var lastImport: Date?
    public var rows: [String: JobRow]

    public init(id: UUID = UUID(), name: String, templateID: String, templateName: String, created: Date = Date(),
                sheet: String?, keyHeader: String, quantityHeader: String?, defaultCopies: Int,
                fieldSources: [String: JobFieldSource]) {
        self.id = id
        self.name = name
        self.templateID = templateID
        self.templateName = templateName
        self.created = created
        self.updated = created
        self.sheet = sheet
        self.keyHeader = keyHeader
        self.quantityHeader = quantityHeader
        self.defaultCopies = defaultCopies
        self.fieldSources = fieldSources
        self.rows = [:]
    }

    // MARK: Keys

    /// Trimmed and canonically composed. nil when blank: a row without a key has no identity.
    public static func normalisedKey(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Case, spacing and punctuation folded, to spot a key that was retyped rather than replaced.
    static func looseKey(_ key: String) -> String {
        String(key.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    public static func queueName(job: String, key: String) -> String { "\(job) · \(key)" }

    // MARK: Creation

    /// Build a job from the column choices a person made on a sample sheet. Every column the job depends on
    /// needs a unique, non-blank header so a later file can find it again whatever its order.
    public static func make(name: String, templateID: String, template: Template, table: SpreadsheetTable,
                            mapping: SpreadsheetMapping, keyColumn: Int, quantityColumn: Int?, defaultCopies: Int,
                            values: [String: String] = [:], sheet: String? = nil, now: Date = Date()) throws -> SpreadsheetJob {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw LabelError.template("Give the job a name.") }
        guard (1...maximumCopies).contains(defaultCopies) else {
            throw LabelError.template("Copies per row must be a whole number from 1 to \(maximumCopies).")
        }
        let groups = Dictionary(grouping: table.columns, by: \.header)
        func header(_ column: Int, role: String) throws -> String {
            guard table.columns.indices.contains(column) else { throw LabelError.template("The \(role) column is not in this sheet.") }
            let column = table.columns[column]
            guard !column.header.isEmpty else {
                throw LabelError.template("Column \(column.letter) has no name. A job finds its \(role) column by name, so add a heading to row 1 first.")
            }
            guard groups[column.header]?.count == 1 else {
                throw LabelError.template("More than one column is named “\(column.header)”. Rename one so the \(role) column can be found by name.")
            }
            return column.header
        }
        let keyHeader = try header(keyColumn, role: "key")
        let quantityHeader = try quantityColumn.map { try header($0, role: "quantity") }
        let defaults = SpreadsheetMapping.defaults(template: template, values: values)
        var sources: [String: JobFieldSource] = [:]
        for field in template.fields {
            switch mapping.bindings[field] {
            case .column(let column): sources[field] = .header(try header(column, role: "“\(field)”"))
            case .defaultValue:
                guard defaults[field] != nil else { throw LabelError.template("“\(field)” has no label value to fall back on. Choose a column.") }
                sources[field] = .defaultValue
            case nil: throw LabelError.template("Choose a column for “\(field)”.")
            }
        }
        var job = SpreadsheetJob(name: trimmed, templateID: templateID, templateName: template.name, created: now, sheet: sheet,
                                 keyHeader: keyHeader, quantityHeader: quantityHeader, defaultCopies: defaultCopies,
                                 fieldSources: sources)
        job.updated = now
        return job
    }

    // MARK: Columns

    /// Why a column the job needs cannot be used in a given sheet.
    public struct ColumnGap: Equatable, Sendable, Identifiable {
        public enum Reason: Equatable, Sendable { case missing, duplicated, unmapped }
        public let role: JobColumnRole
        public let reason: Reason
        /// The header the job remembers, or "" when the field had none.
        public let expectedHeader: String
        /// Columns the person may pick instead, best guess first.
        public let candidates: [SpreadsheetTable.Column]
        public let suggested: Int?
        public var id: JobColumnRole { role }

        public var roleTitle: String {
            switch role {
            case .key: return "Key column"
            case .quantity: return "Quantity column"
            case .field(let field): return "Field “\(field)”"
            }
        }

        public var message: String {
            switch reason {
            case .missing:
                return "\(roleTitle): the sheet has no column named “\(expectedHeader)”. Choose the column that replaces it."
            case .duplicated:
                return "\(roleTitle): more than one column is named “\(expectedHeader)”. Choose the right one, or rename the duplicates in the sheet."
            case .unmapped:
                return "\(roleTitle) has no source yet because the template gained it. Choose a column or a label value."
            }
        }
    }

    private func headerNeeds(template: Template) -> [(JobColumnRole, String?)] {
        var needs: [(JobColumnRole, String?)] = [(.key, keyHeader)]
        if let quantityHeader { needs.append((.quantity, quantityHeader)) }
        for field in template.fields {
            switch fieldSources[field] {
            case .header(let header): needs.append((.field(field), header))
            case .defaultValue: break
            case nil: needs.append((.field(field), nil))
            }
        }
        return needs
    }

    /// Every column this job needs that the sheet cannot supply uniquely. Empty means the job can run as saved.
    public func columnGaps(template: Template, table: SpreadsheetTable) -> [ColumnGap] {
        let byHeader = Dictionary(grouping: table.columns, by: \.header)
        let needs = headerNeeds(template: template)
        let claimed = Set(needs.compactMap { $0.1 }.filter { byHeader[$0]?.count == 1 })
        var gaps: [ColumnGap] = []
        for (role, header) in needs {
            guard let header else {
                gaps.append(ColumnGap(role: role, reason: .unmapped, expectedHeader: "",
                                      candidates: table.columns.filter { !claimed.contains($0.header) || $0.header.isEmpty },
                                      suggested: Self.suggestion(for: role.fieldName ?? "", in: table.columns, excluding: claimed)))
                continue
            }
            switch byHeader[header]?.count ?? 0 {
            case 1: continue
            case 0:
                let free = table.columns.filter { !claimed.contains($0.header) }
                gaps.append(ColumnGap(role: role, reason: .missing, expectedHeader: header, candidates: free,
                                      suggested: Self.suggestion(for: header, in: table.columns, excluding: claimed)))
            default:
                gaps.append(ColumnGap(role: role, reason: .duplicated, expectedHeader: header, candidates: byHeader[header] ?? [],
                                      suggested: nil))
            }
        }
        return gaps
    }

    /// A unique column whose name matches ignoring case, spacing and punctuation, or contains / is contained by
    /// the wanted name. The person still confirms it.
    static func suggestion(for wanted: String, in columns: [SpreadsheetTable.Column], excluding claimed: Set<String>) -> Int? {
        let target = looseKey(wanted)
        guard !target.isEmpty else { return nil }
        let free = columns.filter { !$0.header.isEmpty && !claimed.contains($0.header) }
        let exact = free.filter { looseKey($0.header) == target }
        if exact.count == 1 { return exact[0].id }
        guard exact.isEmpty else { return nil }
        let near = free.filter {
            let name = looseKey($0.header)
            return name.count >= 3 && (name.contains(target) || target.contains(name))
        }
        return near.count == 1 ? near[0].id : nil
    }

    public enum ColumnChoice: Hashable, Sendable {
        case column(Int)
        /// A field uses its label value; the quantity falls back to the job's default copies.
        case defaultValue
    }

    /// A copy of the job with the chosen replacements. Nothing is stored until the person adds to the queue or saves.
    public func reconnected(_ choices: [JobColumnRole: ColumnChoice], template: Template, table: SpreadsheetTable,
                            values: [String: String] = [:]) throws -> SpreadsheetJob {
        var job = self
        let byHeader = Dictionary(grouping: table.columns, by: \.header)
        let defaults = SpreadsheetMapping.defaults(template: template, values: values)
        func uniqueHeader(_ column: Int, role: String) throws -> String {
            guard table.columns.indices.contains(column) else { throw LabelError.template("That column is not in the sheet.") }
            let column = table.columns[column]
            guard !column.header.isEmpty else {
                throw LabelError.template("Column \(column.letter) has no name. Add a heading to row 1, then choose it again.")
            }
            guard byHeader[column.header]?.count == 1 else {
                throw LabelError.template("More than one column is named “\(column.header)”. Rename one so the \(role) can be found by name.")
            }
            return column.header
        }
        for (role, choice) in choices {
            switch (role, choice) {
            case (.key, .column(let column)): job.keyHeader = try uniqueHeader(column, role: "key column")
            case (.key, .defaultValue): throw LabelError.template("The key column must be a real column.")
            case (.quantity, .column(let column)): job.quantityHeader = try uniqueHeader(column, role: "quantity column")
            case (.quantity, .defaultValue): job.quantityHeader = nil
            case (.field(let field), .column(let column)): job.fieldSources[field] = .header(try uniqueHeader(column, role: "“\(field)” column"))
            case (.field(let field), .defaultValue):
                guard defaults[field] != nil else { throw LabelError.template("“\(field)” has no label value. Choose a column.") }
                job.fieldSources[field] = .defaultValue
            }
        }
        return job
    }

    /// The mapping for this sheet. nil while `columnGaps` is not empty.
    public func mapping(template: Template, table: SpreadsheetTable) -> SpreadsheetMapping? {
        guard columnGaps(template: template, table: table).isEmpty else { return nil }
        let byHeader = Dictionary(grouping: table.columns, by: \.header)
        var bindings: [String: SpreadsheetMapping.Binding] = [:]
        for field in template.fields {
            switch fieldSources[field] {
            case .header(let header): bindings[field] = byHeader[header].flatMap { $0.first }.map { .column($0.id) }
            case .defaultValue: bindings[field] = .defaultValue
            case nil: return nil
            }
        }
        return SpreadsheetMapping(bindings: bindings)
    }

    public func column(header: String, in table: SpreadsheetTable) -> Int? {
        let matches = table.columns.filter { $0.header == header }
        return matches.count == 1 ? matches[0].id : nil
    }

    // MARK: Ledger operations. Each returns a copy; the store writes it.

    /// Fold print-history evidence into open runs. A run counts a history label only when its name is
    /// the run's queue name, it is marked done, and the batch is not older than the run. Counts only grow, so
    /// clearing the history cannot take back a recorded confirmation. Released and complete runs are left alone.
    public func reconciled(with history: [PrintBatch]) -> SpreadsheetJob {
        var job = self
        for (key, var row) in rows {
            var changed = false
            for index in row.runs.indices where row.runs[index].isOpen {
                let run = row.runs[index]
                var total = 0
                for batch in history where batch.date >= run.date {
                    for label in batch.labels where label.done && label.name == run.queueName {
                        total += max(1, label.copies ?? 1)
                    }
                }
                let confirmed = min(run.copies, max(run.confirmed, total))
                if confirmed != run.confirmed { row.runs[index].confirmed = confirmed; changed = true }
            }
            if changed { job.rows[key] = row }
        }
        return job
    }

    /// The person checked the strip: the unaccounted copies of this run exist.
    public func markingFulfilled(run id: UUID, now: Date = Date()) -> SpreadsheetJob {
        updatingRun(id) { run in
            guard run.isOpen else { return }
            run.markedFulfilled += run.unaccounted
            run.markedDate = now
        }
    }

    /// The person checked the strip: the unaccounted copies of this run were not printed. Confirmed copies stand.
    public func releasing(run id: UUID, now: Date = Date()) -> SpreadsheetJob {
        updatingRun(id) { run in
            guard run.isOpen else { return }
            run.releasedDate = now
        }
    }

    private func updatingRun(_ id: UUID, _ change: (inout JobRun) -> Void) -> SpreadsheetJob {
        var job = self
        for (key, var row) in rows {
            guard let index = row.runs.firstIndex(where: { $0.id == id }) else { continue }
            change(&row.runs[index])
            job.rows[key] = row
            break
        }
        return job
    }

    /// Move a key's history to a new key. Refuses when the new key already has history, so two records are never merged.
    public func renamingKey(from old: String, to new: String) throws -> SpreadsheetJob {
        guard let target = Self.normalisedKey(new) else { throw LabelError.template("The new key is blank.") }
        guard target != old else { return self }
        guard let row = rows[old] else { throw LabelError.template("“\(old)” is not in this job.") }
        guard rows[target] == nil else {
            throw LabelError.template("“\(target)” already has its own print history. Choose a different key.")
        }
        var job = self
        job.rows[old] = nil
        var moved = JobRow(key: target, runs: row.runs, removedDate: nil)
        moved.removedDate = nil
        job.rows[target] = moved
        return job
    }

    public var openRuns: [(key: String, run: JobRun)] {
        rows.values.flatMap { row in row.openRuns.map { (row.key, $0) } }.sorted { ($0.run.date, $0.key) < ($1.run.date, $1.key) }
    }

    public var rowsInKeyOrder: [JobRow] { rows.values.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending } }
}

extension JobColumnRole {
    fileprivate var fieldName: String? {
        if case .field(let name) = self { return name }
        return nil
    }
}
