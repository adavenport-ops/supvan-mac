import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMCP

final class FormStationMCPTests: XCTestCase {
    private var directory: URL!
    private var backend: SimBackend!
    private var tools: PrinterTools!
    private var server: MCPServer!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-mcp-form-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { [directory] in if let directory { try? FileManager.default.removeItem(at: directory) } }
        backend = SimBackend()
        tools = PrinterTools(backend: backend, usageStore: PrintUsageStore(directory: directory))
        server = MCPServer(name: "supvan-mcp", version: "0.1.0", tools: tools.tools)
    }

    private func call(_ name: String, _ args: JSON) async throws -> JSON {
        let req: JSON = ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": .string(name), "arguments": args]]
        let line = await server.handle(line: req.serialized())
        return try XCTUnwrap(try JSON.parse(try XCTUnwrap(line))["result"])
    }

    private func text(_ r: JSON) -> String { r["content"]?.array?.compactMap { $0["text"]?.string }.joined(separator: "\n") ?? "" }
    private func images(_ r: JSON) -> [JSON] { r["content"]?.array?.filter { $0["type"] == "image" } ?? [] }

    private let radio: JSON = ["unit": "R-07", "channel": "Channel 4", "holder": "Front desk"]

    func testFillPreviewsTheAppsDotsAndNeverPrintsOrEdits() async throws {
        let saved = try tools.templateLibrary.save(try XCTUnwrap(StarterTemplates.named("radio-unit-tag")))
        let before = try Data(contentsOf: saved.fileURL)
        let preview = try await call("fill_template_form", ["template": "my:radio-unit-tag", "values": radio, "copies": 3])
        XCTAssertEqual(preview["isError"], false, text(preview))
        XCTAssertTrue(text(preview).contains("Radio unit tag — R-07"))
        XCTAssertTrue(text(preview).contains("3 label(s)"))
        let review = FormStation(template: saved.template).review(values: ["unit": "R-07", "channel": "Channel 4", "holder": "Front desk"])
        let expected = PNG.encode(try LabelLayout(labelLengthMM: 60, profile: .eSeries).printedDots(for: try XCTUnwrap(review.label).bitmap), scale: 2)
        XCTAssertEqual(images(preview).first?["data"]?.string.flatMap { Data(base64Encoded: $0) }, expected, "same dots as the app's review")
        XCTAssertEqual(tools.pendingCount, 0)
        XCTAssertTrue(backend.printer.writes.isEmpty)
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), before, "the saved template is untouched")
    }

    func testStagingNeedsConfirmPrint() async throws {
        let staged = try await call("fill_template_form", ["template": "radio-unit-tag", "values": radio, "stage": true, "copies": 2])
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(text(staged).contains("Not printed yet"))
        XCTAssertEqual(tools.pendingCount, 1)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testReviewRulesApplyOverMCPAndNothingIsStaged() async throws {
        let bad: [(JSON, String)] = [
            (["template": "radio-unit-tag", "values": ["unit": "R-07", "channel": "c"], "stage": true], "Holder is empty"),
            (["template": "radio-unit-tag", "values": ["unit": "", "channel": "c", "holder": "h"], "blank_allowed": ["unit"], "stage": true], "Unit is required"),
            (["template": "radio-unit-tag", "values": ["unit": .string(String(repeating: "r", count: 400)), "channel": "c", "holder": "h"], "stage": true], "QR code (layer 2)"),
            (["template": "radio-unit-tag", "values": ["unit": "R", "channel": "c", "holder": "h", "extra": "x"], "stage": true], "No field named “extra”"),
            (["template": "radio-unit-tag", "values": radio, "copies": 100, "stage": true], "copies is 1 to 99"),
            (["template": "radio-unit-tag", "values": ["unit": 7, "channel": "c", "holder": "h"]], "must be a string"),
        ]
        for (args, expected) in bad {
            let result = try await call("fill_template_form", args)
            XCTAssertEqual(result["isError"], true, expected)
            XCTAssertTrue(text(result).contains(expected), "\(expected): \(text(result))")
        }
        let overServer = try await call("fill_template_form", ["template": "radio-unit-tag", "values": radio, "copies": 201])
        XCTAssertEqual(overServer["isError"], true)
        XCTAssertTrue(text(overServer).contains("1 to 200"))
        XCTAssertEqual(tools.pendingCount, 0)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testPatchPanelStripReportsExactGeometryAndSharesTheTemplateLogic() async throws {
        let args: JSON = ["ports": 12, "pitch_mm": .number(14.5), "labels": ["NAS-01", "", "Mic 3"]]
        let preview = try await call("build_patch_panel_strip", args)
        XCTAssertEqual(preview["isError"], false, text(preview))
        let spec = PatchPanelStrip.Spec(ports: 12, pitchHundredthsMM: 1450)
        let columns = try PatchPanelStrip.check(spec).geometry.dividerColumns.map(String.init).joined(separator: ", ")
        XCTAssertTrue(text(preview).contains("Dividers at dot columns \(columns)"), text(preview))
        XCTAssertTrue(text(preview).contains("every divider is exact"))
        XCTAssertTrue(text(preview).contains("177 mm long"))
        let template = try PatchPanelStrip.template(for: spec, labels: ["NAS-01", "", "Mic 3"])
        var values = template.savedValues ?? [:]
        for field in template.fields where values[field] == nil { values[field] = String(Int(field.suffix(2))!) }
        let bitmap = try XCTUnwrap(FormStation(template: template).review(values: values).label).bitmap
        let expected = PNG.encode(try LabelLayout(labelLengthMM: 177, profile: .eSeries).printedDots(for: bitmap), scale: 2)
        XCTAssertEqual(images(preview).first?["data"]?.string.flatMap { Data(base64Encoded: $0) }, expected)
        XCTAssertEqual(tools.pendingCount, 0)

        let staged = try await call("build_patch_panel_strip", ["ports": 4, "pitch_mm": .number(12.7), "printable_width_mm": 9, "stage": true])
        XCTAssertEqual(staged["isError"], false, text(staged))
        XCTAssertTrue(text(staged).contains("largest placement error"))
        XCTAssertEqual(tools.pendingCount, 1)
        XCTAssertTrue(backend.printer.writes.isEmpty)
    }

    func testPatchPanelStripRefusesBadSpecsWithoutStaging() async throws {
        for args: JSON in [
            ["ports": 49, "pitch_mm": .number(14.5)], ["ports": 12, "pitch_mm": .number(14.555)], ["ports": 12, "pitch_mm": 4],
            ["ports": 12, "pitch_mm": .number(14.5), "printable_width_mm": 13], ["ports": 48, "pitch_mm": 60],
            ["ports": 2, "pitch_mm": .number(14.5), "labels": ["a", "b", "c"]], ["ports": 12],
        ] {
            let result = try await call("build_patch_panel_strip", args.merging(["stage": true]))
            XCTAssertEqual(result["isError"], true, "\(args)")
        }
        XCTAssertEqual(tools.pendingCount, 0)
    }
}

private extension JSON {
    func merging(_ extra: [String: JSON]) -> JSON {
        guard case .object(var o) = self else { return self }
        o.merge(extra) { _, new in new }
        return .object(o)
    }
}
