import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMCP

final class TemplateLibraryAndPatchMCPTests: XCTestCase {
    private var directory: URL!
    private var backend: SimBackend!
    private var tools: PrinterTools!
    private var server: MCPServer!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-mcp-lib-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { [directory] in
            if let directory, FileManager.default.fileExists(atPath: directory.path) {
                try? FileManager.default.removeItem(at: directory)
            }
        }
        let usageStore = PrintUsageStore(directory: directory)
        backend = SimBackend()
        tools = PrinterTools(backend: backend, usageStore: usageStore)
        server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)
    }

    private func call(_ name: String, _ args: JSON = .object([:])) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let line = await server.handle(line: req.serialized())
        let raw = try XCTUnwrap(line)
        let parsed = try JSON.parse(raw)
        return try XCTUnwrap(parsed["result"])
    }

    private func text(_ r: JSON) -> String {
        r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? ""
    }

    func testLocalMCPDiscoveryRenderAndPathSafetyForPersonalTemplates() async throws {
        let lunchbox = Template(
            name: "Lunchbox — Nut Free",
            lengthMM: 50,
            elements: [
                .text(.init(x: 8, y: 8, w: 384, h: 40, text: "{{child}} — Nut Free", size: 24, fit: true)),
                .text(.init(x: 8, y: 52, w: 384, h: 32, text: "", size: 16, dateField: .init(format: .isoDate, daysOffset: 1))),
            ],
            summary: "School lunch container label",
            tape: "continuous",
            sample: ["child": "Maya"]
        )
        _ = try tools.templateLibrary.save(lunchbox, tags: ["Kids", "Kitchen"], pinned: true)

        let listed = try await call("list_templates", ["source": "personal", "tag": "Kitchen", "pinned_only": true])
        XCTAssertEqual(listed["isError"], false, text(listed))
        let listedText = text(listed)
        // Must never leak local directory path over MCP.
        XCTAssertFalse(listedText.contains(directory.path))
        let items = try XCTUnwrap(try JSON.parse(Data(listedText.utf8)).array)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0]["id"], "my:lunchbox-nut-free")
        XCTAssertEqual(items[0]["source"], "personal")
        XCTAssertEqual(items[0]["pinned"], true)
        XCTAssertEqual(items[0]["tags"], ["Kids", "Kitchen"])

        // Render via `my:<slug>` without passing an absolute path.
        let preview = try await call("preview_label", ["template": "my:lunchbox-nut-free", "fields": ["child": "Sam"]])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertEqual(preview["content"]?.array?.filter { $0["type"] == "image" }.count, 1)
        XCTAssertTrue(backend.printer.writes.isEmpty)

        // Stage and confirm in simulator.
        let staged = try await call("print_labels", ["template": "my:lunchbox-nut-free", "fields": ["child": "Sam"]])
        XCTAssertEqual(staged["isError"], false, text(staged))
        let stagedText = text(staged)
        let jobID = try XCTUnwrap(stagedText.range(of: #"job_id "([0-9a-f]{8})""#, options: .regularExpression)
            .map { String(stagedText[$0].dropFirst(8).dropLast()) })
        let confirmed = try await call("confirm_print", ["job_id": .string(jobID), "confirm": true])
        XCTAssertEqual(confirmed["isError"], false, text(confirmed))
        XCTAssertEqual(backend.printer.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)

        // Reject traversal IDs cleanly.
        let traversal = try await call("preview_label", ["template": "my:../secret"])
        XCTAssertEqual(traversal["isError"], true)
    }

    func testInspectAndPatchTemplateMatchesTemplateEditorByteForByte() async throws {
        let inspected = try await call("inspect_template", ["template": "asset-tag-qr"])
        XCTAssertEqual(inspected["isError"], false, text(inspected))
        let inspectJSON = try JSON.parse(Data(text(inspected).utf8))
        let elements = try XCTUnwrap(inspectJSON["elements"]?.array)
        let qrIndex = try XCTUnwrap(elements.first { $0["type"] == "qr" }?["index"]?.int)
        let textIndex = try XCTUnwrap(elements.first { $0["type"] == "text" }?["index"]?.int)
        XCTAssertFalse((inspectJSON["unused_regions"]?.array ?? []).isEmpty)
        XCTAssertEqual(inspected["content"]?.array?.filter { $0["type"] == "image" }.count, 1)

        let patched = try await call("patch_template", [
            "template": "asset-tag-qr",
            "patches": [
                ["op": "resize_length", "length_mm": 60],
                ["op": "resize_text", "index": .string("el-\(textIndex)"), "size": 32, "fit": true],
                ["op": "place_edge", "index": .number(Double(qrIndex)), "edge": "right", "margin": 4],
            ],
        ])
        XCTAssertEqual(patched["isError"], false, text(patched))
        let patchJSON = try JSON.parse(Data(text(patched).utf8))
        let patchedTemplate = try Template.decode(try XCTUnwrap(patchJSON["template_json"]).serialized())
        let returnedImage = try XCTUnwrap(patched["content"]?.array?.first { $0["type"] == "image" }?["data"]?.string)

        // Compare byte for byte against identical TemplateEditor operations.
        let base = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        var editor = TemplateEditor(base)
        editor.setTemplate { $0.lengthMM = 60 }
        if case .text(var tx) = editor.template.elements[textIndex] {
            tx.size = 32
            tx.fit = true
            editor.select(textIndex)
            editor.update(.text(tx))
        }
        let area = TemplatePatch.printableBounds(for: editor.template, profile: .eSeries)
        let qrBounds = editor.bounds(at: qrIndex, record: base.sample ?? [:])
        editor.select(qrIndex)
        editor.nudge(dx: (area.x + area.w - 4 - qrBounds.w) - qrBounds.x, dy: 0)

        XCTAssertEqual(patchedTemplate, editor.template)
        let manualRender = try Renderer.render(editor.template, record: base.sample ?? [:])
        let manualPrinted = try LabelLayout(labelLengthMM: editor.template.lengthMM, profile: .eSeries).printedDots(for: manualRender.bitmap)
        let manualPNG = PNG.encode(manualPrinted, scale: 2).base64EncodedString()
        XCTAssertEqual(returnedImage, manualPNG, "patch_template proof must match TemplateEditor byte for byte")

        // Out-of-bounds patch must report warnings and not print.
        let oob = try await call("patch_template", [
            "template": "asset-tag-qr",
            "patches": [["op": "nudge", "index": .number(Double(qrIndex)), "dx": 500, "dy": 0]],
        ])
        XCTAssertEqual(oob["isError"], false, text(oob))
        let oobJSON = try JSON.parse(Data(text(oob).utf8))
        XCTAssertFalse((oobJSON["warnings"]?.array ?? []).isEmpty)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testPatchPersonalTemplateIsNonDestructiveOnDisk() async throws {
        let original = Template(name: "Pantry Jar", lengthMM: 45, elements: [
            .text(.init(x: 8, y: 12, w: 200, h: 36, text: "Oats", size: 24)),
            .icon(.init(x: 240, y: 20, size: 48, name: "star")),
        ])
        _ = try tools.templateLibrary.save(original, tags: ["Kitchen"])

        let patched = try await call("patch_template", [
            "template": "my:pantry-jar",
            "patches": [
                ["op": "resize_text", "index": 0, "size": 40],
                ["op": "swap_icon", "index": 1, "name": "wifi"],
            ],
        ])
        XCTAssertEqual(patched["isError"], false, text(patched))
        // Saved file on disk must remain untouched.
        let reloaded = try tools.templateLibrary.load(slug: "pantry-jar")
        XCTAssertEqual(reloaded.template, original)
        // Patched template_json previews cleanly via preview_label.
        let patchJSON = try JSON.parse(Data(text(patched).utf8))
        let preview = try await call("preview_label", ["template_json": try XCTUnwrap(patchJSON["template_json"])])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }
}
