#if os(macOS)
import Foundation
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

@MainActor
final class DesignerDocumentChangesTests: XCTestCase {
    private let original = Template(name: "Drawer", lengthMM: 45, elements: [
        .text(.init(x: 4, y: 8, w: 240, h: 35, text: "{{name}}", size: 24))
    ], sample: ["name": "Cable"])
    private let destination = Template(name: "New label", lengthMM: 50, elements: [])

    func testOnlyChangesToSavedContentNeedAPrompt() async {
        var prompts = 0
        let model = DesignerModel(confirmReplacement: { _ in prompts += 1; return .cancel })
        model.load(original)
        model.editor.select(0)
        XCTAssertFalse(model.hasUnsavedChanges)
        model.editor.nudge(dx: 1, dy: 0)
        XCTAssertTrue(model.hasUnsavedChanges)
        model.editor.undo()
        XCTAssertFalse(model.hasUnsavedChanges)
        model.values["name"] = "Tape"
        XCTAssertTrue(model.hasUnsavedChanges)
        model.values["name"] = nil
        XCTAssertFalse(model.hasUnsavedChanges)
        model.replace(with: destination)
        XCTAssertEqual(prompts, 0)
        XCTAssertEqual(model.template, destination)
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    func testCancelKeepsDraftAndUndoThenDiscardOpensChosenTemplate() async throws {
        var choice = DesignerSwitchChoice.cancel
        let model = DesignerModel(confirmReplacement: { _ in choice })
        model.load(original)
        model.editor.select(0)
        model.editor.nudge(dx: 2, dy: 0)
        model.values["name"] = "Chargers"
        let id = model.documentID
        let modified = model.template
        model.replace(with: destination)
        XCTAssertEqual(model.documentID, id)
        XCTAssertEqual(model.template, modified)
        XCTAssertEqual(model.values, ["name": "Chargers"])
        XCTAssertTrue(model.editor.canUndo)
        XCTAssertTrue(model.hasUnsavedChanges)
        choice = .discard
        model.openTemplate("wifi-qr")
        XCTAssertNotEqual(model.documentID, id)
        XCTAssertEqual(model.template, try XCTUnwrap(StarterTemplates.named("wifi-qr")))
        XCTAssertTrue(model.values.isEmpty)
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    func testQuitKeepsDirtyLabelIfSaveIsCancelled() {
        let model = DesignerModel(confirmReplacement: { _ in .save }, chooseSaveURL: { _ in nil })
        model.load(original)
        model.values["name"] = "Keep this"
        XCTAssertEqual(model.prepareToClose(), .cancel)
        XCTAssertTrue(model.hasUnsavedChanges)
        XCTAssertEqual(model.values["name"], "Keep this")
    }

    func testSaveAndSwitchWritesLayoutAndFieldValues() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = DesignerModel(confirmReplacement: { _ in .save }, chooseSaveURL: { _ in url })
        model.load(original)
        model.editor.setTemplate { $0.name = "Power cables" }
        model.values["name"] = "USB"
        model.replace(with: destination)
        let saved = try Template.decode(Data(contentsOf: url))
        XCTAssertEqual(saved.name, "Power cables")
        XCTAssertEqual(saved.savedValues, ["name": "USB"])
        XCTAssertEqual(model.template, destination)
        XCTAssertNil(model.fileURL)
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    func testCancelledSaveAndFailedWriteKeepOriginalDraft() async throws {
        let missingFolder = temporaryURL().appendingPathComponent("missing.json")
        var saveURL: URL?
        let model = DesignerModel(confirmReplacement: { _ in .save }, chooseSaveURL: { _ in saveURL })
        model.load(original)
        model.values["name"] = "Thermal labels"
        let id = model.documentID
        for target in [nil, missingFolder] as [URL?] {
            saveURL = target
            model.replace(with: destination)
            XCTAssertEqual(model.documentID, id)
            XCTAssertTrue(model.hasUnsavedChanges)
            XCTAssertEqual(model.values, ["name": "Thermal labels"])
            XCTAssertNil(model.fileURL)
        }
        XCTAssertTrue(model.problems.contains { $0.contains("Could not save") })
    }

    func testBrokenReplacementLeavesDraftAloneBeforePrompting() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("{}".utf8).write(to: url)
        let model = DesignerModel(confirmReplacement: { _ in XCTFail("Invalid files must not prompt"); return .discard })
        model.load(original)
        model.values["name"] = "Retained"
        let id = model.documentID
        model.openTemplate(url.path)
        XCTAssertEqual(model.documentID, id)
        XCTAssertTrue(model.hasUnsavedChanges)
        XCTAssertEqual(model.values["name"], "Retained")
        XCTAssertTrue(model.problems.contains { $0.contains("Could not open") })
    }

    func testMalformedArtworkAndIllegalGeometryCannotReplaceDraft() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let model = DesignerModel(confirmReplacement: { _ in XCTFail("Invalid layers must not prompt"); return .discard })
        model.load(original)
        model.editor.select(0)
        model.editor.nudge(dx: 1, dy: 0)
        model.values["name"] = "Keep this"
        let id = model.documentID
        let draft = model.template

        let inputs: [(Template.Element, String)] = [
            (.image(.init(x: 0, y: 0, bitmap: PackedBitmap(width: 3, height: 2, bits: "!!!!"))), "bitmap"),
            (.box(.init(x: Int(Int32.max) + 1, y: 0, w: 8, h: 8)), "geometry")
        ]
        for (layer, expectedProblem) in inputs {
            let invalid = Template(name: "Valid header", lengthMM: 50, elements: [layer])
            try invalid.encoded().write(to: url)
            model.openTemplate(url.path)
            XCTAssertEqual(model.documentID, id)
            XCTAssertEqual(model.template, draft)
            XCTAssertEqual(model.values["name"], "Keep this")
            XCTAssertTrue(model.editor.canUndo)
            XCTAssertTrue(model.hasUnsavedChanges)
            XCTAssertTrue(model.problems.contains { $0.localizedCaseInsensitiveContains(expectedProblem) })
        }
    }

    func testFileCanOpenBeforeItsRequiredFieldsAreFilled() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let needsInput = Template(name: "Choose an icon", lengthMM: 50, elements: [
            .icon(.init(x: 4, y: 4, size: 24, name: "{{icon}}"))
        ])
        try needsInput.encoded().write(to: url)
        let model = DesignerModel(confirmReplacement: { _ in .discard })
        model.load(original)
        model.values["name"] = "Edited"
        model.openTemplate(url.path)
        XCTAssertEqual(model.template, needsInput)
        XCTAssertEqual(model.fileURL, url)
        XCTAssertFalse(model.hasUnsavedChanges)
        model.values["icon"] = "check"
        XCTAssertEqual(model.previewRecord["icon"], "check")
        XCTAssertTrue(model.problems.isEmpty)
    }

    func testSavingUpdatesBaselineAndReopeningSameFileUsesJustSavedContent() async throws {
        let url = temporaryURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try original.encoded().write(to: url)
        let model = DesignerModel(confirmReplacement: { _ in .save })
        model.openTemplate(url.path)
        model.values["name"] = "USB"
        XCTAssertTrue(model.save())
        XCTAssertFalse(model.hasUnsavedChanges)
        model.editor.setTemplate { $0.name = "Changed again" }
        model.editor.undo()
        XCTAssertFalse(model.hasUnsavedChanges)
        model.editor.redo()
        model.values["name"] = "Short USB"
        model.openTemplate(url.path)
        XCTAssertEqual(model.template.name, "Changed again")
        XCTAssertEqual(model.previewRecord["name"], "Short USB")
        XCTAssertEqual(model.template, try Template.decode(Data(contentsOf: url)))
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    private func temporaryURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }
}
#endif
