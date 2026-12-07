#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

@MainActor
final class DesignVariantsAppTests: XCTestCase {
    private let fixedDate = LabelDateContext(
        instant: Date(timeIntervalSince1970: 1_796_600_000),
        timeZone: TimeZone(secondsFromGMT: 0)!
    )

    private func makeIsolatedApp() throws -> (AppModel, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-variants-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        let app = AppModel(persist: false, store: QueueStore(directory: dir))
        app.forceSimulator = true
        return (app, dir)
    }

    func testDescribeAndScopedEditKeepCurrentChooseUndoReopenAndSimulatePrint() async throws {
        let (app, dir) = try makeIsolatedApp()
        let designer = app.designer
        let stamp = PackedBitmap(Bitmap(width: 16, height: 16) { x, y in x == 0 || y == 0 || x == 15 || y == 15 })
        let dateField = LabelDateField(format: .isoDate, daysOffset: 30, remindDaysBefore: 5)
        let original = Template(
            name: "Pantry Jar",
            lengthMM: 75,
            elements: [
                .text(.init(x: 12, y: 8, w: 240, h: 42, text: "Red lentils", size: 24, weight: .bold, fit: true)),
                .text(.init(x: 12, y: 52, w: 240, h: 28, text: "Lentejas rojas", size: 20, weight: .regular, fit: true)),
                .text(.init(x: 260, y: 52, w: 120, h: 28, text: "", size: 16, weight: .regular, fit: true, dateField: dateField)),
                .image(.init(x: 390, y: 32, bitmap: stamp)),
                .qr(.init(x: 470, y: 12, size: 72, data: "pantry:07")),
            ],
            tape: "continuous"
        )
        let savedFile = dir.appendingPathComponent("pantry-jar.json")
        designer.load(original, url: savedFile)

        // 1. Entry point: Describe a Label opens on the current workspace and extracts locked facts.
        app.describeLabel()
        XCTAssertEqual(app.workspacePage, .designer)
        let describeReq = try XCTUnwrap(designer.draftRequest)
        let extracted = try XCTUnwrap(DescriptionDraft.fromExisting(describeReq.original, record: describeReq.previewRecord, dateContext: fixedDate))
        XCTAssertEqual(extracted.title, "Red lentils")
        XCTAssertEqual(extracted.subtitle, "Lentejas rojas")
        XCTAssertEqual(extracted.dateField, dateField)
        XCTAssertEqual(extracted.qr, "pantry:07")
        XCTAssertEqual(extracted.embeddedArtwork?.bitmap, stamp)

        // Generate visually comparable alternatives with real Apple Vision scan preflight.
        let descComp = try DesignVariants.forDescription(
            extracted,
            original: describeReq.original,
            profile: describeReq.profile,
            dateContext: fixedDate,
            decoder: MacScanPreflight.decoder()
        )
        XCTAssertEqual(descComp.variants.first?.kind, .keepCurrent)
        let bilingual = try XCTUnwrap(descComp.variants.first { $0.kind == .bilingualPair })
        XCTAssertTrue(bilingual.verification.allPreserved)
        XCTAssertEqual(bilingual.scanReport?.status, .pass, "Apple Vision raw + bloom should decode bilingual QR: \(bilingual.scanWarnings)")

        // Keep Current leaves open design untouched and adds no undo step.
        designer.draftRequest = nil
        XCTAssertEqual(designer.template, original)
        XCTAssertFalse(designer.editor.canUndo)

        // Reopen Describe a Label and choose the Bilingual Pair alternative.
        app.describeLabel()
        let reopenReq = try XCTUnwrap(designer.draftRequest)
        try designer.applyDescription(bilingual.template, replacing: reopenReq.original, document: reopenReq.id)
        designer.draftRequest = nil
        XCTAssertEqual(designer.template.elements, bilingual.template.elements)
        XCTAssertEqual(designer.fileURL, savedFile)
        XCTAssertTrue(designer.editor.canUndo)

        // Single-step Undo restores exact original; Redo reapplies Bilingual Pair.
        designer.editor.undo()
        XCTAssertEqual(designer.template, original)
        XCTAssertFalse(designer.editor.canUndo)
        designer.editor.redo()
        XCTAssertEqual(designer.template.elements, bilingual.template.elements)

        // Save and reopen from the isolated temporary folder: locked facts & artwork survive round-trip.
        XCTAssertTrue(designer.save())
        designer.openTemplate("wifi-qr")
        designer.openTemplate(savedFile.path)
        XCTAssertEqual(designer.template.elements, bilingual.template.elements)

        // 2. Entry point: Scoped Draft Edit (Layout Alternatives) on the reopened label.
        designer.editor.select(0)
        designer.beginScopedEdit()
        let scopedReq = try XCTUnwrap(designer.scopedEditRequest)
        let scopedComp = try DesignVariants.forScopedEdit(
            template: scopedReq.original,
            selectedIndices: scopedReq.selectedIndices,
            lockUnselectedPositions: false,
            record: scopedReq.previewRecord,
            profile: scopedReq.profile,
            dateContext: fixedDate,
            decoder: MacScanPreflight.decoder()
        )
        XCTAssertEqual(scopedComp.variants.first?.kind, .keepCurrent)
        let highContrast = try XCTUnwrap(scopedComp.variants.first { $0.kind == .highContrast })
        XCTAssertTrue(highContrast.verification.allPreserved)
        XCTAssertEqual(highContrast.scanReport?.status, .pass, "Vision scan check: \(highContrast.scanWarnings)")

        try designer.applyScopedEdit(highContrast.template, replacing: scopedReq.original, document: scopedReq.id)
        designer.scopedEditRequest = nil
        XCTAssertEqual(designer.template.elements, highContrast.template.elements)

        // Undo & reopen Scoped Draft Edit.
        designer.editor.undo()
        XCTAssertEqual(designer.template.elements, bilingual.template.elements)
        designer.editor.redo()
        designer.beginScopedEdit()
        XCTAssertEqual(designer.scopedEditRequest?.original.elements, highContrast.template.elements)
        designer.scopedEditRequest = nil

        // 3. Stage the chosen alternative and print through the offline simulator (zero hardware access).
        let printer = SimulatedPrinter()
        designer.addToQueue(app)
        XCTAssertEqual(app.queue.count, 1)
        app.queue[0].copies = 1
        await app.connect(simulator: printer)
        defer { app.disconnect() }
        XCTAssertTrue(app.connected)
        app.printAll()
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while app.busy || app.queue.first?.state != .done {
            guard clock.now < deadline else { return XCTFail("Simulated print timed out") }
            try await clock.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(app.queue.first?.state, .done)
        XCTAssertEqual(printer.writes.filter { $0 == Frames.command(Cmd.startPrint) }.count, 1)
    }

    func testVisionScanPreflightReportsActualWarningsForTightOneDotQR() throws {
        let tightQR = Template(
            name: "Tight QR",
            lengthMM: 50,
            elements: [
                .text(.init(x: 8, y: 8, w: 200, h: 40, text: "Dense", size: 24, weight: .bold)),
                .qr(.init(x: 340, y: 30, size: 33, data: "https://example.org/long-asset-identifier-12345")),
            ],
            tape: "continuous"
        )
        let comp = try DesignVariants.forScopedEdit(
            template: tightQR,
            selectedIndices: IndexSet(integer: 0),
            lockUnselectedPositions: true,
            profile: .eSeries,
            dateContext: fixedDate,
            decoder: MacScanPreflight.decoder()
        )
        let keepCurrent = try XCTUnwrap(comp.variants.first { $0.kind == .keepCurrent })
        XCTAssertNotEqual(keepCurrent.scanReport?.status, .pass)
        XCTAssertFalse(keepCurrent.scanWarnings.isEmpty, "Actual 1-dot QR scan warning must surface")
    }
}
#endif
