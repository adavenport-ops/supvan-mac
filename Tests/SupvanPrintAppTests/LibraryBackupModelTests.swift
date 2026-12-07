#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

/// The backup model against temporary template and stamp stores. Never touches the real libraries.
@MainActor
final class LibraryBackupModelTests: XCTestCase {
    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-backup-app-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeModel(stampsURL: URL? = nil) -> (model: LibraryBackupModel, directory: URL) {
        let dir = makeDirectory()
        let templates = PersonalTemplateStore(library: PersonalTemplateLibrary(directory: dir.appendingPathComponent("Templates", isDirectory: true)))
        let stamps = StampEditorModel(store: StampStore(url: stampsURL ?? dir.appendingPathComponent("stamps.json")),
                                      confirmDiscard: { XCTFail("nothing to discard"); return true })
        return (LibraryBackupModel(templates: templates, stamps: stamps), dir)
    }

    private func template(_ name: String, field: String = "item") -> Template {
        Template(name: name, lengthMM: 50,
                 elements: [.text(.init(x: 8, y: 12, w: 300, h: 40, text: "{{\(field)}}", size: 24, fit: true))],
                 tape: "continuous", sample: [field: "Example"])
    }

    private func saveStamp(_ model: StampEditorModel, name: String, to corner: Int) {
        model.newStamp(side: 24)
        model.editor.beginStroke(.filledRectangle, at: 2, 2)
        model.editor.continueStroke(to: corner, corner)
        model.editor.endStroke()
        model.name = name
        XCTAssertTrue(model.save(), model.message ?? "")
    }

    /// A model holding two templates (one pinned) and two stamps.
    private func makePopulated() throws -> (model: LibraryBackupModel, directory: URL) {
        let (model, dir) = makeModel()
        try model.templates.save(template("Lunchbox", field: "child"), tags: ["Kids"], pinned: true)
        try model.templates.save(template("Soup"))
        saveStamp(model.stamps, name: "Key", to: 12)
        saveStamp(model.stamps, name: "Star", to: 18)
        return (model, dir)
    }

    func testExportThenRestoreIntoEmptyLibrariesAndItPersists() throws {
        let (source, sourceDir) = try makePopulated()
        let file = sourceDir.appendingPathComponent("backup.json")
        let counts = try source.export(to: file, includeSavedValues: true)
        XCTAssertEqual(counts, .init(templates: 2, stamps: 2))

        let (target, targetDir) = makeModel()
        XCTAssertTrue(target.load(from: file))
        XCTAssertEqual(target.preview?.count(.new), 4)
        XCTAssertEqual(target.selectedCount, 4)
        XCTAssertTrue(target.templates.templates.isEmpty, "loading a backup changes nothing")
        XCTAssertTrue(target.stamps.library.stamps.isEmpty)

        target.restoreSelected()
        let result = try XCTUnwrap(target.result)
        XCTAssertEqual(result.addedCount(.template), 2)
        XCTAssertEqual(result.addedCount(.stamp), 2)
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(target.templates.templates.map(\.slug), ["lunchbox", "soup"])
        XCTAssertEqual(target.templates.pinnedTemplates.map(\.slug), ["lunchbox"])
        XCTAssertEqual(target.templates.item(slug: "lunchbox")?.tags, ["Kids"])
        XCTAssertEqual(target.stamps.library.stamps.map(\.slug).sorted(), ["key", "star"])
        XCTAssertEqual(target.stamps.library.stamp(slug: "key")?.dots, source.stamps.library.stamp(slug: "key")?.dots)

        // The stamp file on disk has the restored stamps for the next launch.
        let reloaded = StampStore(url: targetDir.appendingPathComponent("stamps.json")).load()
        XCTAssertNil(reloaded.movedAside)
        XCTAssertEqual(reloaded.library.stamps.map(\.slug).sorted(), ["key", "star"])
    }

    func testRestoringAgainAddsNothingAndAConflictKeepsBoth() throws {
        let (source, sourceDir) = try makePopulated()
        let file = sourceDir.appendingPathComponent("backup.json")
        try source.export(to: file, includeSavedValues: true)

        let (target, _) = makeModel()
        try target.templates.save(template("Soup", field: "my-own"), tags: ["Kitchen"])
        saveStamp(target.stamps, name: "Key", to: 6)                         // same name, different dots
        XCTAssertTrue(target.load(from: file))
        XCTAssertEqual(target.preview?.count(.conflict), 2)
        target.restoreSelected()

        XCTAssertEqual(Set(target.templates.templates.map(\.template.name)), ["Lunchbox", "Soup", "Soup (imported)"])
        XCTAssertEqual(target.templates.item(slug: "soup")?.template.fields, ["my-own"], "mine is untouched")
        XCTAssertEqual(Set(target.stamps.library.stamps.map(\.name)), ["Key", "Key (imported)", "Star"])
        XCTAssertEqual(target.result?.added.filter(\.keptBoth).count, 2)

        XCTAssertTrue(target.load(from: file))
        XCTAssertEqual(target.preview?.count(.duplicate), 4)
        XCTAssertEqual(target.selectedCount, 0)
        target.restoreSelected()
        XCTAssertTrue(try XCTUnwrap(target.result).added.isEmpty)
        XCTAssertEqual(target.templates.templates.count, 3)
        XCTAssertEqual(target.stamps.library.stamps.count, 3)
    }

    func testSelectionControlsWhatIsRestoredAndDuplicatesCannotBePicked() throws {
        let (source, sourceDir) = try makePopulated()
        let file = sourceDir.appendingPathComponent("backup.json")
        try source.export(to: file, includeSavedValues: true)

        let (target, _) = makeModel()
        try target.templates.save(template("Lunchbox", field: "child"))   // identical to the backup's
        XCTAssertTrue(target.load(from: file))
        XCTAssertEqual(target.preview?.count(.duplicate), 1)
        XCTAssertEqual(target.selectedCount, 3)

        target.setSelected("template:lunchbox", true)
        XCTAssertFalse(target.isSelected("template:lunchbox"), "an identical item is never imported")
        target.selectNone()
        XCTAssertEqual(target.selectedCount, 0)
        target.setSelected("stamp:star", true)
        target.restoreSelected()

        XCTAssertEqual(target.templates.templates.map(\.slug), ["lunchbox"])
        XCTAssertEqual(target.stamps.library.stamps.map(\.slug), ["star"])
    }

    func testAnInvalidFileIsRefusedWithAMessageAndChangesNothing() throws {
        let (target, dir) = makeModel()
        try target.templates.save(template("Soup"))
        let junk = dir.appendingPathComponent("junk.json")
        try Data("{\"nope\": true}".utf8).write(to: junk)

        XCTAssertFalse(target.load(from: junk))
        XCTAssertNil(target.preview)
        XCTAssertNotNil(target.message)
        XCTAssertEqual(target.selectedCount, 0)
        target.restoreSelected()
        XCTAssertNil(target.result)
        XCTAssertFalse(target.load(from: dir.appendingPathComponent("missing.json")))
        XCTAssertFalse(target.load(from: dir), "a folder is refused")
        XCTAssertEqual(target.templates.templates.map(\.slug), ["soup"])
        XCTAssertTrue(target.stamps.library.stamps.isEmpty)
    }

    func testAStampFileThatCannotBeWrittenLeavesStampsAloneAndStillRestoresTemplates() throws {
        let (source, sourceDir) = try makePopulated()
        let file = sourceDir.appendingPathComponent("backup.json")
        try source.export(to: file, includeSavedValues: true)

        let blockerDir = makeDirectory()
        let blocker = blockerDir.appendingPathComponent("blocker")
        try Data("not a folder".utf8).write(to: blocker)
        let (target, _) = makeModel(stampsURL: blocker.appendingPathComponent("stamps.json"))
        XCTAssertTrue(target.load(from: file))
        target.restoreSelected()

        let result = try XCTUnwrap(target.result)
        XCTAssertEqual(result.addedCount(.template), 2)
        XCTAssertEqual(result.addedCount(.stamp), 0)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.failures[0].contains("stamps could not be saved"), result.failures[0])
        XCTAssertTrue(target.stamps.library.stamps.isEmpty)
    }

    func testExportOmitsSavedFieldValuesOnRequestAndNeverWritesPaths() throws {
        let (model, dir) = makeModel()
        var wifi = template("Wi-Fi", field: "ssid")
        wifi.savedValues = ["ssid": "Home", "password": "correct horse"]
        try model.templates.save(wifi)

        let kept = dir.appendingPathComponent("with.json"), stripped = dir.appendingPathComponent("without.json")
        try model.export(to: kept, includeSavedValues: true)
        try model.export(to: stripped, includeSavedValues: false)
        XCTAssertTrue(try String(contentsOf: kept, encoding: .utf8).contains("correct horse"))
        let text = try String(contentsOf: stripped, encoding: .utf8)
        XCTAssertFalse(text.contains("correct horse"))
        // JSON escapes "/" as "\/", so compare with it undone.
        let unescaped = text.replacingOccurrences(of: "\\/", with: "/")
        XCTAssertFalse(unescaped.contains(dir.path))
        XCTAssertFalse(unescaped.contains(NSHomeDirectory()))
    }

    func testItemDetailTextAndFileName() throws {
        XCTAssertNotNil(LibraryBackupModel.suggestedFileName().range(of: #"^Supvan Library Backup \d{4}-\d{2}-\d{2}\.json$"#, options: .regularExpression))
        XCTAssertNotNil(LibraryBackupModel.timestamp(Date()).range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2} \S+$"#, options: .regularExpression))

        let (source, sourceDir) = try makePopulated()
        let file = sourceDir.appendingPathComponent("backup.json")
        try source.export(to: file, includeSavedValues: true)
        let (target, _) = makeModel()
        try target.templates.save(template("Soup", field: "my-own"))
        try target.templates.save(template("Lunchbox", field: "child"))
        XCTAssertTrue(target.load(from: file))
        let items = try XCTUnwrap(target.preview).items
        func item(_ id: String) throws -> LibraryRestorePreview.Item { try XCTUnwrap(items.first { $0.id == id }) }
        XCTAssertEqual(try item("template:soup").detail, "Different from “Soup” (my:soup) in your library. Both are kept; this one is added as “Soup (imported)”.")
        XCTAssertEqual(try item("template:lunchbox").detail, "Identical to “Lunchbox” (my:lunchbox) already in your library. Skipped.")
        XCTAssertEqual(try item("stamp:key").detail, "custom:key · 24 × 24 dots")
        XCTAssertEqual(try item("stamp:key").statusTitle, "New")
    }
}
#endif
