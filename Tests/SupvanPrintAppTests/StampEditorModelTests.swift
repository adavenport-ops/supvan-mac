#if os(macOS)
import AppKit
import Foundation
import SupvanCore
import SupvanLabels
import SwiftUI
@testable import SupvanPrintApp
import XCTest

@MainActor
final class StampEditorModelTests: XCTestCase {
    private func makeStore() throws -> StampStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return StampStore(url: dir.appendingPathComponent("stamps.json"))
    }

    private func draw(_ model: StampEditorModel, _ tool: StampTool, from a: (Int, Int), to b: (Int, Int)) {
        model.editor.beginStroke(tool, at: a.0, a.1)
        model.editor.continueStroke(to: b.0, b.1)
        model.editor.endStroke()
    }

    func testDrawSaveReopenInANewSessionAndInsertIntoALabel() throws {
        let store = try makeStore()
        let first = StampEditorModel(store: store, confirmDiscard: { XCTFail("nothing to discard"); return true })
        first.newStamp(side: 32)
        draw(first, .rectangle, from: (2, 2), to: (29, 20))
        draw(first, .line, from: (2, 2), to: (29, 28))
        first.name = "Greenhouse Key"
        XCTAssertTrue(first.save())
        let drawn = first.editor.bitmap
        XCTAssertEqual(first.editingSlug, "greenhouse-key")
        XCTAssertFalse(first.hasUnsavedChanges)

        // A new session (app relaunch) sees the stamp and can reopen and reuse it.
        let second = StampEditorModel(store: store)
        let stamp = try XCTUnwrap(second.library.stamp(slug: "greenhouse-key"))
        second.open(stamp)
        XCTAssertEqual(second.editor.bitmap, drawn)
        XCTAssertEqual(second.name, "Greenhouse Key")
        XCTAssertFalse(second.editor.canUndo)

        let designer = DesignerModel()
        designer.load(Template(name: "Spare keys", lengthMM: 35, elements: []))
        designer.insertStamp(try XCTUnwrap(second.dotsToInsert()))
        guard case .image(let image) = designer.editor.template.elements.first else { return XCTFail("expected an image layer") }
        XCTAssertEqual(image.bitmap.bitmap, drawn)
        XCTAssertEqual(designer.editor.selection, 0)
        XCTAssertEqual(designer.bitmap.width, 280)
        for y in 0..<32 { for x in 0..<32 {
            XCTAssertEqual(designer.bitmap[image.x + x, image.y + y], drawn[x, y], "canvas dot \(x),\(y) matches the editor grid")
        } }
        designer.editor.undo()
        XCTAssertTrue(designer.editor.template.elements.isEmpty, "inserting is one undo step")
    }

    func testEditingASavedStampUpdatesItWithoutChangingLabelsThatUsedIt() throws {
        let model = StampEditorModel(store: try makeStore())
        draw(model, .filledRectangle, from: (4, 4), to: (10, 10))
        model.name = "Block"
        XCTAssertTrue(model.save())
        let original = model.editor.bitmap
        let designer = DesignerModel()
        designer.load(Template(name: "T", lengthMM: 35, elements: []))
        designer.insertStamp(try XCTUnwrap(model.dotsToInsert()))
        let placed = designer.bitmap

        draw(model, .eraser, from: (4, 4), to: (10, 4))
        XCTAssertTrue(model.hasUnsavedChanges)
        XCTAssertTrue(model.save())
        XCTAssertEqual(model.library.stamps.count, 1, "Save Changes edits in place")
        XCTAssertNotEqual(model.library.stamps[0].dots, original)
        XCTAssertEqual(designer.bitmap, placed)
        XCTAssertTrue(model.save(asNew: true))
        XCTAssertEqual(model.library.stamps.map(\.slug), ["block", "block-2"])
        model.delete(model.library.stamps[0])
        XCTAssertEqual(model.library.stamps.map(\.slug), ["block-2"])
        XCTAssertEqual(designer.bitmap, placed, "deleting a stamp leaves labels that embedded it alone")
        XCTAssertEqual(StampEditorModel(store: model.store).library.stamps.map(\.slug), ["block-2"])
    }

    func testUnsavedWorkIsProtectedAndBlankInsertAndSaveAreRefused() throws {
        var asked = 0
        var allow = false
        let model = StampEditorModel(store: try makeStore(), confirmDiscard: { asked += 1; return allow })
        XCTAssertNil(model.dotsToInsert())
        XCTAssertNotNil(model.message)
        model.name = "Nothing"
        XCTAssertFalse(model.save())
        draw(model, .pencil, from: (1, 1), to: (5, 5))
        XCTAssertTrue(model.hasUnsavedChanges)
        model.newStamp(side: 16)
        XCTAssertEqual(asked, 1)
        XCTAssertEqual(model.editor.width, 32, "declining keeps the drawing")
        XCTAssertFalse(model.editor.grid.isBlank)
        allow = true
        model.newStamp(side: 16)
        XCTAssertEqual(model.editor.width, 16)
        XCTAssertTrue(model.editor.grid.isBlank)
    }

    func testSpeckleCleanerReportsAndMirrorTogglesDriveTheEditor() throws {
        let model = StampEditorModel(store: try makeStore())
        model.mirrorLeftRight = true
        draw(model, .pencil, from: (3, 3), to: (3, 3))
        XCTAssertEqual(model.editor.grid.inkCount, 2)
        XCTAssertEqual(model.editor.speckleCount, 2)
        model.removeSpeckles()
        XCTAssertEqual(model.message, "Removed 2 single dots.")
        model.removeSpeckles()
        XCTAssertEqual(model.message, "No single dots to remove.")
        model.mirrorLeftRight = false
        model.mirrorTopBottom = true
        XCTAssertEqual(model.editor.symmetry, .topBottom)
    }

    func testSaveFailureLeavesLibraryAndDrawingIntactAndReportsIt() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: dir)   // a file where the library folder should be
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let model = StampEditorModel(store: StampStore(url: dir.appendingPathComponent("stamps.json")))
        draw(model, .pencil, from: (1, 1), to: (8, 8))
        model.name = "Cannot save"
        XCTAssertFalse(model.save())
        XCTAssertTrue(model.library.stamps.isEmpty)
        XCTAssertTrue(model.hasUnsavedChanges)
        XCTAssertTrue(model.message?.hasPrefix("Could not save the stamp") == true)
    }

    func testDamagedStampFileIsKeptAndReported() throws {
        let store = try makeStore()
        try FileManager.default.createDirectory(at: store.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: store.url)
        let model = StampEditorModel(store: store)
        XCTAssertTrue(model.library.stamps.isEmpty)
        XCTAssertTrue(model.message?.contains("damaged-1.json") == true)
    }

    func testEditorViewRendersWithoutALiveWindow() throws {
        let model = StampEditorModel(store: try makeStore())
        draw(model, .rectangle, from: (2, 2), to: (20, 20))
        model.name = "Frame"
        XCTAssertTrue(model.save())
        let renderer = ImageRenderer(content: StampEditorView(model: model, insert: { _ in }, close: {}))
        renderer.scale = 1
        XCTAssertNotNil(renderer.nsImage)
    }
}

@MainActor
final class FrameLayerTests: XCTestCase {
    func testAddedFrameFitsThePrintableAreaStaysCleanAndFollowsLengthChanges() throws {
        for style in Template.Element.Frame.Style.allCases {
            let designer = DesignerModel()
            designer.load(Template(name: "Jam", lengthMM: 35, elements: [
                .text(.init(x: 24, y: 24, w: 232, h: 48, text: "Apricot jam", size: 32, align: .center)),
            ]))
            designer.addFrame(style)
            XCTAssertEqual(designer.editor.selected?.kindName, "Frame")
            XCTAssertEqual(designer.problems, [], "\(style): a new frame prints as shown")
            let loss = designer.profile.edgeLoss
            XCTAssertEqual(designer.bitmap.width, 280)
            for y in 0..<96 { for x in 0..<280 where designer.bitmap[x, y] {
                XCTAssertTrue(y >= loss.top && y < 96 - loss.bottom && x >= loss.left && x < 280 - loss.right)
            } }

            // The Inspector's length stepper does exactly this edit.
            designer.editor.setTemplate { $0.lengthMM = 55 }
            XCTAssertEqual(designer.bitmap.width, 440)
            XCTAssertEqual(designer.problems, [], "\(style) at 55 mm")
            guard case .frame(let frame) = designer.editor.template.elements[1] else { return XCTFail("frame") }
            XCTAssertEqual(frame.x + frame.w + loss.right + 1, 440, "\(style) keeps its right margin")
            XCTAssertEqual(designer.bitmap, try Renderer.render(designer.template).bitmap)
            designer.editor.undo()
            XCTAssertEqual(designer.bitmap.width, 280)
        }
    }

    func testFrameSurvivesSaveAndReopenAndCopyPaste() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let designer = DesignerModel(chooseSaveURL: { _ in url })
        designer.load(Template(name: "Frame file", lengthMM: 35, elements: []))
        designer.addFrame(.notched)
        let before = designer.bitmap
        XCTAssertTrue(designer.save())
        let reopened = DesignerModel()
        reopened.load(try Template.load(url.path), url: url)
        XCTAssertEqual(reopened.bitmap, before)
        reopened.editor.setTemplate { $0.lengthMM = 50 }
        XCTAssertEqual(reopened.bitmap.width, 400)
        XCTAssertEqual(reopened.editor.template.elements.count, 1)
    }

    func testFramesAndStampsTravelThroughTheLayerClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let designer = DesignerModel()
        designer.load(Template(name: "Source", lengthMM: 35, elements: []))
        designer.addFrame(.dashed)
        designer.insertStamp(Bitmap(width: 16, height: 16) { x, y in x == y })
        designer.editor.selectAll()
        let layers = designer.editor.template.elements
        designer.copyLayers(to: board)

        designer.load(Template(name: "Destination", lengthMM: 55, elements: []))
        designer.pasteLayers(from: board)
        XCTAssertEqual(designer.editor.template.elements, layers)
        XCTAssertEqual(designer.problems, [])

        // An oversized frame from another application is refused, not rendered.
        let hostile = #"{"version":1,"elements":[{"type":"frame","x":0,"y":0,"w":4000,"h":96,"style":"rounded"}],"examples":{},"defaults":{}}"#
        board.clearContents()
        XCTAssertTrue(board.setData(Data(hostile.utf8), forType: DesignerModel.layerPasteboardType))
        let count = designer.editor.template.elements.count
        designer.pasteLayers(from: board)
        XCTAssertEqual(designer.editor.template.elements.count, count)
        XCTAssertEqual(designer.problems, ["These layers exceed the supported clipboard format or size."])
    }

    func testInspectorFieldsRender() {
        let renderer = ImageRenderer(content: Form {
            FrameInspectorFields(frame: Template.Element.Frame(x: 1, y: 3, w: 278, h: 92, style: .flourish, thickness: 2, followsLabel: true), apply: { _ in })
        })
        renderer.scale = 1
        XCTAssertNotNil(renderer.nsImage)
    }
}
#endif
