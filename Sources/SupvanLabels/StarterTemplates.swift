// Starter templates bundled with SupvanLabels (Resources/Templates/*.json).
// Each one carries sample values, so it renders and previews with no input.

import Foundation

public struct StarterTemplate: Sendable, Equatable {
    /// File name without extension, e.g. "asset-tag-qr". Use it anywhere a template path is accepted.
    public let id: String
    public let template: Template
}

public enum StarterTemplates {
    /// Every bundled template, sorted by id.
    public static let all: [StarterTemplate] = {
        guard let dir = LabelResources.url("Templates", nil, in: "Resources"),
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { u in
                guard let d = try? Data(contentsOf: u), let t = try? Template.decode(d) else { return nil }
                return StarterTemplate(id: u.deletingPathExtension().lastPathComponent, template: t)
            }
    }()

    public static func named(_ id: String) -> Template? {
        all.first { $0.id == id.lowercased() }?.template
    }
}

extension Template {
    /// A template from a personal library id (`my:<slug>`), a file path, or a starter template by id when no such file exists.
    public static func load(_ pathOrID: String, library: PersonalTemplateLibrary = .applicationDefault) throws -> Template {
        if let personal = try library.resolve(pathOrID) {
            return personal.template
        }
        let path = (pathOrID as NSString).expandingTildeInPath
        if FileManager.default.fileExists(atPath: path) {
            return try decode(try Data(contentsOf: URL(fileURLWithPath: path)))
        }
        if let t = StarterTemplates.named(pathOrID) { return t }
        let ids = StarterTemplates.all.map(\.id).joined(separator: ", ")
        throw LabelError.template("No template file at \(pathOrID), and no starter template by that name. Starters: \(ids)")
    }
}
