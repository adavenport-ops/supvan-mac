#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class LayerClipboardTests: XCTestCase {
    @MainActor
    func testEditableLayersTravelBetweenDocumentsAndUndoTogether() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let m = DesignerModel()
        let image = Bitmap(width: 3, height: 2, data: [1, 0, 1, 0, 1, 0])
        let layers: [Template.Element] = [
            .image(.init(x: 13, y: 20, bitmap: PackedBitmap(image))),
            .text(.init(x: 10, y: 30, w: 120, h: 32, text: "{{batch}} {{sample}}", size: 12)),
            .qr(.init(x: 200, y: 8, size: 80, data: "{{url}}")),
        ]
        var source = Template(name: "Artwork", lengthMM: 50, elements: [], sample: ["sample": "Preview", "unrelated": "Private"])
        source.savedValues = ["url": "lab-01", "batch": "Previous batch", "unrelated": "Private"]
        m.load(source)
        m.editor.add(layers)
        m.values["batch"] = "Lot 9"
        let expectedDots = m.bitmap
        m.copyLayers(to: board)

        let existing = Template.Element.line(.init(x1: 9, y1: 2, x2: 22, y2: 2))
        let destination = Template(name: "Destination", lengthMM: 50, elements: [existing])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        m.load(destination, url: url)
        m.editor.selection = 0
        m.pasteLayers(from: board)
        XCTAssertEqual(m.template.elements, [existing] + layers)
        XCTAssertEqual(m.editor.selectedIndices, IndexSet(integersIn: 1...3))
        XCTAssertEqual(m.template.sample, ["sample": "Preview"])
        XCTAssertEqual(m.template.savedValues, ["url": "lab-01", "batch": "Lot 9"])
        m.editor.undo()
        XCTAssertEqual(m.template, destination)
        XCTAssertEqual(m.editor.selectedIndices, IndexSet(integer: 0))
        XCTAssertFalse(m.editor.canUndo)
        m.editor.redo()
        XCTAssertEqual(m.editor.selectedIndices, IndexSet(integersIn: 1...3))
        m.save()
        let saved = try Template.decode(Data(contentsOf: url))
        m.load(saved)
        XCTAssertEqual(m.template.elements, [existing] + layers)
        var onlyTransferred = saved
        onlyTransferred.elements.removeFirst()
        XCTAssertEqual(try Renderer.render(onlyTransferred, record: m.previewRecord).bitmap, expectedDots)
    }

    @MainActor
    func testRotatedSelectionKeepsItsPrintedDotsAfterPasteAndReopen() async throws {
        let model = DesignerModel()
        let layers: [Template.Element] = [
            .icon(.init(x: 16, y: 8, size: 24, name: "arrow-right")),
            .text(.init(x: 40, y: 8, w: 36, h: 24, text: "E11", size: 12)),
            .qr(.init(x: 16, y: 32, size: 48, data: "L-42")),
        ]
        let blank = Template(name: "Second label", lengthMM: 50, elements: [])
        model.load(Template(name: "First label", lengthMM: 50, elements: layers))
        model.editor.selectAll()
        model.editor.rotateSelection(clockwise: true, record: model.previewRecord)
        model.editor.nudge(dx: 5, dy: 1)
        let expected = model.bitmap
        let turned = model.template.elements
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.copyLayers(to: board)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        model.load(blank, url: file)
        model.pasteLayers(from: board)
        XCTAssertEqual(model.bitmap, expected)
        XCTAssertEqual(model.template.elements, turned)
        XCTAssertEqual(model.editor.selectedIndices.count, layers.count)
        model.editor.undo()
        XCTAssertEqual(model.template, blank)
        model.editor.redo()
        model.save()
        model.load(try Template.decode(Data(contentsOf: file)))
        XCTAssertEqual(model.template.elements, turned)
        XCTAssertEqual(model.bitmap, expected)
        let queue = AppModel(persist: false)
        model.addToQueue(queue)
        XCTAssertEqual(queue.queue.first?.image, expected)
    }

    @MainActor
    func testDestinationFieldKeepsItsValueAndOnlySelectedLayersAreCopied() async {
        let m = DesignerModel()
        let q = Template.Element.qr(.init(x: 8, y: 8, size: 80, data: "{{site}}"))
        let extra = Template.Element.box(.init(x: 2, y: 2, w: 30, h: 20))
        m.load(Template(name: "Source", lengthMM: 50, elements: [extra, q], sample: ["site": "Example"]))
        m.values["site"] = "Source address"
        m.editor.selection = 1
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        m.copyLayers(to: board)
        m.load(Template(name: "Destination", lengthMM: 50, elements: [q], sample: ["site": "Destination example"]))
        m.values["site"] = "Destination address"
        m.pasteLayers(from: board)
        XCTAssertEqual(m.template.elements, [q, q])
        XCTAssertEqual(m.previewRecord["site"], "Destination address")
        XCTAssertEqual(m.template.sample?["site"], "Destination example")
        XCTAssertNil(m.template.savedValues)
    }

    @MainActor
    func testPasteChecksResolvedTextAgainstDestinationValueBeforeEditing() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let m = DesignerModel()
        let name = String(repeating: "{{part}} ", count: 9)
        let layer = Template.Element.text(.init(x: 4, y: 4, w: 320, h: 24, text: name, size: 12))
        m.load(Template(name: "Source", lengthMM: 50, elements: [], sample: ["part": "Item"]))
        m.editor.add(layer)
        m.copyLayers(to: board)

        let destination = Template(name: "Destination", lengthMM: 50, elements: [])
        m.load(destination)
        m.values["part"] = String(repeating: "A", count: 1024)
        m.pasteLayers(from: board)
        XCTAssertEqual(m.template, destination)
        XCTAssertTrue(m.editor.selectedIndices.isEmpty)
        XCTAssertFalse(m.editor.canUndo)
        XCTAssertTrue(m.problems.contains("These layers are too large to render together."))

        m.values["part"] = "Short part"
        m.pasteLayers(from: board)
        XCTAssertEqual(m.template.elements, [layer])
        XCTAssertEqual(m.previewRecord["part"], "Short part")
    }

    @MainActor
    func testMalformedOrUnsupportedPasteLeavesDocumentAndHistoryIntact() async throws {
        let m = DesignerModel()
        let target = Template(name: "Blank", lengthMM: 50, elements: [])
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let invalid = #"{"version":2,"elements":[],"examples":{},"defaults":{}}"#
        for contents in ["plain text", invalid] {
            m.load(target)
            board.clearContents()
            board.setString(contents, forType: DesignerModel.layerPasteboardType)
            m.pasteLayers(from: board)
            XCTAssertFalse(m.problems.isEmpty)
            XCTAssertEqual(m.template, target)
            XCTAssertFalse(m.editor.canUndo)
        }
        board.clearContents()
        board.setString("Text", forType: .string)
        m.copyLayers(to: board)
        XCTAssertEqual(board.string(forType: .string), "Text")
    }
}
#endif
