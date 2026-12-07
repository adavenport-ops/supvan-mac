import Foundation

/// Changes one template field per label, including every QR or barcode that references it.
public struct NumberedLabelSeries: Sendable {
    public static let countRange = 1...200
    public let identifiers: [String]
    private let template: Template
    private let field: String
    private let values: [String: String]
    private let dateContext: LabelDateContext

    public init(template: Template, field: String, first: String, count: Int,
                values: [String: String], dateContext: LabelDateContext = .init()) throws {
        guard template.fields.contains(field) else { throw LabelError.template("Choose a field used in the label.") }
        guard Self.countRange.contains(count) else { throw LabelError.template("Choose between 1 and 200 labels.") }
        let suffix = first.reversed().prefix { $0.isASCII && $0.isNumber }.reversed()
        guard (1...12).contains(suffix.count), let start = Int(String(suffix)) else {
            throw LabelError.template("End the first value with 1 to 12 digits, for example BIN-001.")
        }
        let prefix = first.dropLast(suffix.count)
        identifiers = (0..<count).map { offset in
            let digits = String(start + offset)
            return prefix + String(repeating: "0", count: max(0, suffix.count - digits.count)) + digits
        }
        self.template = template
        self.field = field
        self.values = SpreadsheetMapping.defaults(template: template, values: values)
        self.dateContext = dateContext
    }

    private func record(at index: Int) throws -> [String: String] {
        guard identifiers.indices.contains(index) else { throw LabelError.template("Choose a label in this series.") }
        var record = values
        record[field] = identifiers[index]
        return record
    }

    public func filledTemplate(at index: Int) throws -> Template {
        try template.filled(with: record(at: index), dateContext: dateContext)
    }

    public func render(at index: Int) throws -> LabelBatch.Label {
        guard identifiers.indices.contains(index) else { throw LabelError.template("Choose a label in this series.") }
        let identifier = identifiers[index]
        do {
            let record = try record(at: index)
            let filled = try template.filled(with: record, dateContext: dateContext)
            let result = try Renderer.renderResolved(filled)
            return .init(name: identifier, bitmap: result.bitmap, warnings: result.warnings,
                         reminder: try template.expiryReminder(record: record, dateContext: dateContext))
        } catch {
            throw LabelError.template("\(identifier): \(error)")
        }
    }

    public func renderAll() throws -> [LabelBatch.Label] {
        try identifiers.indices.map(render)
    }
}
