#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

@MainActor
final class PersonalTemplatesAndScopedEditTests: XCTestCase {
    private func makeIsolatedApp() -> (AppModel, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-app-lib-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let app = AppModel(persist: false, store: QueueStore(directory: dir))
        return (app, dir)
    }

    func testSavePinRenameReopenAndLooseFileWorkflowInIsolatedDir() async throws {
        let (app, dir) = makeIsolatedApp()
        let custom = Template(
            name: "Lunchbox — Nut Free",
            lengthMM: 50,
            elements: [
                .text(.init(x: 8, y: 8, w: 384, h: 40, text: "{{child}} — Nut Free", size: 24, fit: true)),
                .icon(.init(x: 340, y: 50, size: 32, name: "star")),
            ],
            sample: ["child": "Maya"]
        )
        app.designer.load(custom)
        app.designer.values["child"] = "Sam"
        XCTAssertTrue(app.designer.hasUnsavedChanges)

        let saved = try app.designer.saveToPersonalLibrary(tags: ["Kids", "Kitchen"], pinned: true)
        XCTAssertEqual(saved.slug, "lunchbox-nut-free")
        XCTAssertEqual(app.designer.personalTemplateSlug, "lunchbox-nut-free")
        XCTAssertFalse(app.designer.hasUnsavedChanges)
        XCTAssertEqual(app.personalTemplates.pinnedTemplates.map(\.slug), ["lunchbox-nut-free"])

        // Switch away to a starter, then reopen via the menu-bar pin route.
        app.designer.openTemplate("wifi-qr")
        XCTAssertNil(app.designer.personalTemplateSlug)
        app.openPersonalTemplate("lunchbox-nut-free")
        XCTAssertEqual(app.workspacePage, .designer)
        app.openPendingTemplate()
        XCTAssertEqual(app.designer.personalTemplateSlug, "lunchbox-nut-free")
        XCTAssertEqual(app.designer.template.savedValues?["child"], "Sam")

        // Safe rename while open keeps Designer bound to the renamed file and preserves pin/tags.
        let renamed = try app.personalTemplates.rename(slug: "lunchbox-nut-free", to: "School Lunchbox")
        app.designer.didRenamePersonalTemplate(from: "lunchbox-nut-free", to: renamed)
        XCTAssertEqual(app.designer.personalTemplateSlug, "school-lunchbox")
        XCTAssertEqual(app.designer.template.name, "School Lunchbox")
        XCTAssertEqual(app.personalTemplates.pinnedTemplates.map(\.slug), ["school-lunchbox"])
        XCTAssertEqual(renamed.tags, ["Kids", "Kitchen"])
        XCTAssertFalse(app.designer.hasUnsavedChanges)

        // Existing loose file Open/Save remains independent and intact.
        let looseURL = dir.appendingPathComponent("loose-template.json")
        let loose = Template(name: "Loose File", lengthMM: 40, elements: [
            .text(.init(x: 8, y: 12, w: 200, h: 32, text: "Standalone", size: 24))
        ])
        try loose.encoded().write(to: looseURL)
        app.designer.openTemplate(looseURL.path)
        XCTAssertNil(app.designer.personalTemplateSlug)
        XCTAssertEqual(app.designer.fileURL, looseURL)
        app.designer.editor.setTemplate { $0.name = "Loose File Updated" }
        XCTAssertTrue(app.designer.save())
        XCTAssertEqual(try Template.decode(Data(contentsOf: looseURL)).name, "Loose File Updated")
        XCTAssertEqual(app.personalTemplates.templates.map(\.slug), ["school-lunchbox"])
    }

    func testScopedDraftEditPreservesUnrelatedLayersAndSupportsSingleStepUndo() async throws {
        let (app, _) = makeIsolatedApp()
        let designer = app.designer
        let embeddedDots = Bitmap(width: 8, height: 8) { x, y in x == y }
        let original = Template(
            name: "Shelf Bin",
            lengthMM: 55,
            elements: [
                .text(.init(x: 12, y: 10, w: 200, h: 48, text: "M4 Bolts", size: 24)),
                .qr(.init(x: 240, y: 12, size: 72, data: "bin:m4")),
                .icon(.init(x: 330, y: 20, size: 48, name: "wrench")),
                .image(.init(x: 390, y: 12, bitmap: PackedBitmap(embeddedDots))),
            ]
        )
        designer.load(original)
        designer.editor.select(0)
        designer.beginScopedEdit()

        let request = try XCTUnwrap(designer.scopedEditRequest)
        XCTAssertEqual(request.selectedIndices, IndexSet(integer: 0))

        // Resize text and move selected layer without disturbing QR, icon, or image.
        let ops = try ScopedDraftCommand.parse("resize text to 32 and move right 8 dots", template: request.original, selectedIndices: request.selectedIndices)
        let preview = try TemplatePatch.apply(ops, to: request.original, record: request.previewRecord, profile: request.profile, dateContext: request.dateContext)
        XCTAssertNotEqual(preview.bitmap.data, designer.bitmap.data)
        XCTAssertTrue(preview.warnings.isEmpty)

        // Before applying, the open document must still be untouched.
        XCTAssertEqual(designer.template, original)

        try designer.applyScopedEdit(preview.template, replacing: request.original, document: request.id)
        guard case .text(let editedText) = designer.template.elements[0] else { return XCTFail("expected text") }
        XCTAssertEqual(editedText.size, 32)
        XCTAssertEqual(editedText.x, 20)
        for index in 1..<original.elements.count {
            XCTAssertEqual(designer.template.elements[index], original.elements[index], "Unrelated layer \(index) must be preserved")
        }
        XCTAssertEqual(designer.editor.selection, 0)
        XCTAssertTrue(designer.editor.canUndo)

        // Single Undo restores exact original template and selection.
        designer.editor.undo()
        XCTAssertEqual(designer.template, original)
        XCTAssertEqual(designer.editor.selection, 0)
        XCTAssertFalse(designer.editor.canUndo)

        // Redo reapplies cleanly.
        designer.editor.redo()
        XCTAssertEqual(designer.template, preview.template)

        // Stale document guard refuses applying after document changes.
        designer.load(original)
        XCTAssertThrowsError(try designer.applyScopedEdit(preview.template, replacing: request.original, document: request.id))
        XCTAssertEqual(designer.template, original)
    }
}
#endif
