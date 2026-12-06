#if os(macOS)
import Foundation
import SupvanLabels

struct BatchReviewModel {
    let template: Template
    let table: SpreadsheetTable
    let values: [String: String]
    let templateID: String
    private let dateContext: LabelDateContext
    private(set) var mapping: SpreadsheetMapping
    private(set) var batch: LabelBatch
    var firstRow = "1"
    var lastRow: String
    let defaultCopies: Int
    var quantityColumn: Int?
    var excluded: Set<Int> = []

    init(template: Template, table: SpreadsheetTable, values: [String: String], templateID: String,
         dateContext: LabelDateContext = .init(), defaultCopies: Int = 1, preferences: UserDefaults = .standard) {
        self.defaultCopies = defaultCopies
        self.dateContext = dateContext
        self.template = template
        self.table = table
        self.values = values
        self.templateID = templateID
        let key = SavedSpreadsheetMapping.key(templateID: templateID, template: template, table: table)
        let saved = Self.saved(in: preferences).first { $0.key == key }
        quantityColumn = saved?.quantityHeader.flatMap { header in table.columns.first { $0.header == header }?.id }
        var initial = saved?.restored(templateID: templateID, template: template, table: table)
            ?? .suggested(template: template, table: table, values: values)
        let defaults = (template.savedValues ?? [:]).merging(values) { _, typed in typed }
        for field in template.fields where initial.bindings[field] == .defaultValue && defaults[field] == nil {
            initial.bindings.removeValue(forKey: field)
        }
        mapping = initial
        batch = LabelBatch(template: template, table: table, values: values, mapping: initial, dateContext: dateContext)
        lastRow = String(table.rowCount)
    }

    mutating func bind(_ field: String, to binding: SpreadsheetMapping.Binding?) {
        mapping.bindings[field] = binding
        batch = LabelBatch(template: template, table: table, values: values, mapping: mapping, dateContext: dateContext)
    }

    var range: ClosedRange<Int>? { batch.rows(first: firstRow, last: lastRow) }

    var selectedCount: Int {
        guard let range else { return 0 }
        return range.count - excluded.lazy.filter(range.contains).count
    }

    func rowSummary(_ row: Int) -> String {
        for field in template.fields {
            if case .column(let column) = mapping.bindings[field],
               let value = table.cell(row: row, column: column), !value.isEmpty { return value }
        }
        return table.columns.first.flatMap { table.cell(row: row, column: $0.id) } ?? ""
    }

    struct RowProblem: Error {
        let row: Int
        let detail: String
    }

    func copies(for row: Int) throws -> Int {
        guard let quantityColumn else { return defaultCopies }
        let raw = table.cell(row: row, column: quantityColumn)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty, raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(raw), (1...99).contains(count) else {
            throw RowProblem(row: row, detail: "Row \(row) needs a whole quantity from 1 to 99. Change the column or untick this row.")
        }
        return count
    }

    func estimate(gapMM: Int) throws -> QueuePlan.Estimate {
        var total = 0
        if quantityColumn == nil {
            total = selectedCount * defaultCopies
        } else if let range {
            for row in range where !excluded.contains(row) { total += try copies(for: row) }
        }
        return QueuePlan.estimate([.init(lengthMM: template.lengthMM, copies: total)], gapMM: gapMM)
    }

    func labels() throws -> [LabelBatch.Label] {
        guard let range, selectedCount > 0 else { throw LabelError.template("Include at least one data row.") }
        return try range.compactMap { row in
            guard !excluded.contains(row) else { return nil }
            try Task.checkCancellation()
            let quantity = try copies(for: row)
            do {
                var label = try batch.render(row: row)
                label.copies = quantity
                return label
            }
            catch { throw RowProblem(row: row, detail: String(describing: error)) }
        }
    }

    var reusableMapping: SavedSpreadsheetMapping? {
        SavedSpreadsheetMapping(templateID: templateID, template: template, table: table, mapping: mapping, quantityColumn: quantityColumn)
    }

    private static let preferencesKey = "spreadsheetColumnMappings.v1"

    private static func saved(in preferences: UserDefaults) -> [SavedSpreadsheetMapping] {
        guard let data = preferences.data(forKey: preferencesKey) else { return [] }
        return (try? JSONDecoder().decode([SavedSpreadsheetMapping].self, from: data)) ?? []
    }

    func rememberMapping(_ remember: Bool, in preferences: UserDefaults = .standard) {
        let key = SavedSpreadsheetMapping.key(templateID: templateID, template: template, table: table)
        var mappings = Self.saved(in: preferences).filter { $0.key != key }
        if remember, let reusableMapping { mappings.append(reusableMapping) }
        if let data = try? JSONEncoder().encode(mappings) { preferences.set(data, forKey: Self.preferencesKey) }
    }
}
#endif
