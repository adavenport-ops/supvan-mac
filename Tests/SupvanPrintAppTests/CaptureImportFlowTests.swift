#if os(macOS)
import CoreGraphics
import CoreText
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import XCTest
@testable import SupvanPrintApp

final class CaptureImportFlowTests: XCTestCase {
    private var tempDir: URL!
    private var defaultsSuite: String!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-capture-app-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defaultsSuite = "supvan-capture-tests-\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
    }

    override func tearDownWithError() throws {
        if let defaultsSuite {
            defaults?.removePersistentDomain(forName: defaultsSuite)
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    private func makeSyntheticLabelImage(text: String, qrPayload: String) throws -> CGImage {
        let qrBitmap = try Renderer.render(Template(name: "QR", lengthMM: 22, elements: [
            .qr(.init(x: 8, y: 4, size: 88, data: qrPayload, ecc: "M", includesQuietZone: true))
        ])).bitmap

        let scale = 3
        let pad = 12
        let qw = qrBitmap.width * scale + 2 * pad
        let qh = qrBitmap.height * scale + 2 * pad
        var rgba = [UInt8](repeating: 255, count: qw * qh * 4)
        for y in 0..<qrBitmap.height {
            for x in 0..<qrBitmap.width where qrBitmap.data[y * qrBitmap.width + x] != 0 {
                for dy in 0..<scale {
                    for dx in 0..<scale {
                        let i = ((pad + y * scale + dy) * qw + (pad + x * scale + dx)) * 4
                        rgba[i] = 0; rgba[i + 1] = 0; rgba[i + 2] = 0; rgba[i + 3] = 255
                    }
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(rgba) as CFData))
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let qrCG = try XCTUnwrap(CGImage(
            width: qw, height: qh, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: qw * 4, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))

        let ctx = try XCTUnwrap(CGContext(
            data: nil, width: 860, height: 300, bitsPerComponent: 8,
            bytesPerRow: 860 * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 860, height: 300))
        ctx.draw(qrCG, in: CGRect(x: 24, y: 24, width: 252, height: 252))

        let font = CTFontCreateWithName("Helvetica-Bold" as CFString, 52, nil)
        let attrs: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(red: 0, green: 0, blue: 0, alpha: 1),
        ]
        let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)!
        let line = CTLineCreateWithAttributedString(attrStr)
        ctx.textPosition = CGPoint(x: 310, y: 135)
        CTLineDraw(line, ctx)

        return try XCTUnwrap(ctx.makeImage())
    }

    @MainActor
    func testNoQueueOrPrintBeforeExplicitConfirmationThenPrintsOnSimulator() async throws {
        let store = QueueStore(directory: tempDir)
        let log = FrameLogFile(url: tempDir.appendingPathComponent("frames.log"))
        let app = AppModel(persist: false, log: log, store: store, printDefaults: defaults)
        let simulator = SimulatedPrinter()
        app.forceSimulator = true
        await app.connect(simulator: simulator)
        defer { app.disconnect() }
        XCTAssertTrue(app.connected)
        XCTAssertEqual(simulator.buffers.count, 0)

        let model = CaptureImportModel(
            initialTab: .photoScan,
            templateChoices: CaptureImportModel.templateChoices(from: app),
            profile: app.profile,
            preferences: defaults
        )

        let synthetic = try makeSyntheticLabelImage(text: "PATCH 09", qrPayload: "rack:A1/port:09")
        model.loadImage(synthetic, displayName: "patch-scan.png")
        model.analyzeCurrentCropSynchronously()

        // Adjust crop, edit fields, parse valid and malformed TSV — NONE may touch queue or printer.
        model.updateCrop(NormalizedCropRect(x: 0.01, y: 0.01, width: 0.98, height: 0.98), reanalyze: false)
        model.analyzeCurrentCropSynchronously()
        XCTAssertEqual(model.draft.barcodePayload, "rack:A1/port:09")

        model.draft.title = "Patch 09 Confirmed"
        model.parseTSV("Item\tCode\nA\t1\nB\t2")
        model.parseTSV("Malformed without tabs")
        model.refreshPreparedArtwork()

        XCTAssertTrue(app.queue.isEmpty, "Capture analysis and edits must never stage labels before confirmation")
        XCTAssertTrue(app.history.isEmpty)
        XCTAssertEqual(simulator.buffers.count, 0, "Capture flow must never print before confirmation")

        // Explicit confirmation stages into Queue — still zero prints until user prints from Queue.
        let staged = try model.confirmStageNativeLabel(into: app)
        XCTAssertEqual(app.queue.count, 1)
        XCTAssertEqual(staged.displayName, "Patch 09 Confirmed")
        XCTAssertEqual(simulator.buffers.count, 0)

        // Pin item copies to 1 (without altering UserDefaults.standard) for a deterministic 1-label simulator print.
        app.update(staged.id) { $0.copies = 1 }

        // Verify the staged bitmap decodes the exact verbatim QR payload.
        let decoded = try VisionBarcodeScanner.decode(staged.image)
        XCTAssertTrue(decoded.contains { $0.symbology == .qr && $0.payload == "rack:A1/port:09" })

        // Now print from Queue on the simulator to verify end-to-end compatibility.
        app.printAll()
        for _ in 0..<200 where app.busy {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        // Exactly one START_PRINT (0x13) command and committed print buffers on the simulator.
        XCTAssertEqual(simulator.events.filter { $0.hasPrefix("cmd 13 ") }.count, 1)
        XCTAssertGreaterThan(simulator.buffers.count, 0)
        XCTAssertEqual(app.queue.first?.state, .done)
    }

    @MainActor
    func testTSVCaptureReusesBatchReviewModelAndPreservesSavedMappings() throws {
        let template = Template(name: "Inventory", lengthMM: 45, elements: [
            .text(.init(x: 6, y: 6, w: 280, h: 28, text: "{{title}}", size: 24)),
            .barcode(.init(x: 6, y: 44, h: 32, data: "{{code}}")),
        ])
        let choice = CaptureTemplateChoice(id: "inventory-test", name: "Inventory", template: template, values: [:])

        // Save an existing BatchReviewModel mapping first to prove CaptureImportModel reuses it untouched.
        let initialTable = try SpreadsheetTable.parse("Display,Barcode\nPliers,P1")
        var existing = BatchReviewModel(template: template, table: initialTable, values: [:],
                                        templateID: choice.id, preferences: defaults)
        existing.bind("title", to: .column(0))
        existing.bind("code", to: .column(1))
        existing.rememberMapping(true, in: defaults)

        let model = CaptureImportModel(
            initialTab: .tablePaste,
            templateChoices: [choice],
            selectedTemplateID: choice.id,
            profile: .eSeries,
            preferences: defaults
        )

        // Empty and malformed tables report errors cleanly and clear any review.
        model.parseTSV("")
        XCTAssertNil(model.tsvReview)
        XCTAssertNotNil(model.tsvError)

        model.parseTSV("Display\tBarcode\n")
        XCTAssertNil(model.tsvReview)
        XCTAssertNotNil(model.tsvError)

        // Valid TSV with reordered headers restores the saved mapping through BatchReviewModel.
        model.parseTSV("Barcode\tDisplay\nH-03\tHammer\nW-07\tWrench\n")
        XCTAssertNil(model.tsvError)
        let review = try XCTUnwrap(model.tsvReview)
        XCTAssertTrue(review.batch.missingBindings.isEmpty)
        XCTAssertEqual(try review.batch.record(row: 1), ["title": "Hammer", "code": "H-03"])
        XCTAssertEqual(try review.batch.record(row: 2), ["title": "Wrench", "code": "W-07"])

        let app = AppModel(persist: false, log: FrameLogFile(url: tempDir.appendingPathComponent("frames-all.log")),
                           store: QueueStore(directory: tempDir), printDefaults: defaults)
        XCTAssertTrue(app.queue.isEmpty)
        let rendered = try review.labels()
        app.add(rendered: rendered, requiredTape: template.tapeHint)
        XCTAssertEqual(app.queue.count, 2)
    }

    @MainActor
    func testExplicitCorrectionAndOpenInDesignerDoNotStageOrPrint() throws {
        let app = AppModel(persist: false, log: FrameLogFile(url: tempDir.appendingPathComponent("frames-all.log")),
                           store: QueueStore(directory: tempDir), printDefaults: defaults)
        let model = CaptureImportModel(
            initialTab: .photoScan,
            templateChoices: CaptureImportModel.templateChoices(from: app),
            profile: app.profile,
            preferences: defaults
        )
        let synthetic = try makeSyntheticLabelImage(text: "CABINET 10", qrPayload: "cab:10")
        model.loadImage(synthetic, displayName: "cabinet.png")
        model.analyzeCurrentCropSynchronously()

        if let firstBlock = model.textBlocks.first {
            XCTAssertNotNil(model.textBlockCrops[firstBlock.id])
            model.setCorrectedText("Cabinet 10B", for: firstBlock.id)
            model.applyBlockAsTitle(firstBlock)
        } else {
            model.draft.title = "Cabinet 10B"
        }
        XCTAssertEqual(model.draft.title, "Cabinet 10B")
        XCTAssertEqual(model.draft.barcodePayload, "cab:10")

        try model.confirmOpenInDesigner(app)
        XCTAssertEqual(app.workspacePage, .designer)
        XCTAssertEqual(app.designer.template.name, "Cabinet 10B")
        XCTAssertTrue(app.queue.isEmpty)
    }

    @MainActor
    func testNormalEntryPointsOpenCaptureTrayWithoutSideEffects() {
        let app = AppModel(persist: false, log: FrameLogFile(url: tempDir.appendingPathComponent("frames-all.log")),
                           store: QueueStore(directory: tempDir), printDefaults: defaults)
        XCTAssertNil(app.captureTrayRequest)

        app.openCaptureTray()
        XCTAssertEqual(app.captureTrayRequest?.tab, .photoScan)
        XCTAssertTrue(app.queue.isEmpty)

        app.openTablePasteFromClipboard("Item\tCode\nA\t1\n")
        XCTAssertEqual(app.captureTrayRequest?.tab, .tablePaste)
        XCTAssertEqual(app.captureTrayRequest?.initialTSV, "Item\tCode\nA\t1\n")
        XCTAssertTrue(app.queue.isEmpty)
    }
}
#endif
