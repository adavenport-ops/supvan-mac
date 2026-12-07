#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import XCTest
@testable import SupvanPrintApp

final class NestedStripAppTests: XCTestCase {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-nested-strip-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Real Apple Vision QR Decode & Quiet-Zone Preservation

    @MainActor
    func testVisionDecodesMicroQRAndSingleRowQRInEmittedStripsAndRefusesOversizedQRInTwoUp() throws {
        let microQR1 = try NestedStrip.microLabelBitmap(text: "R-10K", heightDots: 36, minWidthDots: 120, qrPayload: "R-10K")
        let microQR2 = try NestedStrip.microLabelBitmap(text: "C-100N", heightDots: 36, minWidthDots: 120, qrPayload: "C-100N")
        let assetTemplate = try XCTUnwrap(StarterTemplates.named("asset-tag-qr"))
        let assetItem = try NestedStrip.Item.fromTemplate(
            assetTemplate,
            record: ["name": "MacBook Pro 14", "asset": "A-0042", "owner": "Studio"],
            id: "asset-qr",
            name: "Asset QR"
        )

        let microItem1 = NestedStrip.Item(
            id: "micro-1",
            name: "10kΩ QR",
            bitmap: microQR1,
            separateLengthMM: 20,
            contentKind: .barcode,
            barcodes: MacNestedStripBuilder.detectBarcodeRequirements(in: microQR1),
            allowsTrimBlankMargin: false
        )
        let microItem2 = NestedStrip.Item(
            id: "micro-2",
            name: "100nF QR",
            bitmap: microQR2,
            separateLengthMM: 20,
            contentKind: .barcode,
            barcodes: MacNestedStripBuilder.detectBarcodeRequirements(in: microQR2),
            allowsTrimBlankMargin: false
        )

        XCTAssertEqual(microItem1.barcodes.map(\.payload), ["R-10K"])
        XCTAssertEqual(microItem2.barcodes.map(\.payload), ["C-100N"])

        // Two-up mode: micro-QRs fit and decode with real Apple Vision; oversized 2-dot asset QR is refused (never scaled!).
        let twoUp = MacNestedStripBuilder.plan(
            items: [microItem1, microItem2, assetItem],
            options: .init(mode: .twoUp, profile: .eSeries, cutClearanceDots: 4)
        )
        XCTAssertTrue(twoUp.canStage, "Refusals: \(twoUp.refusals.map(\.message))")
        let twoUpStrip = try XCTUnwrap(twoUp.strips.first, "Refusals: \(twoUp.refusals.map(\.message))")
        XCTAssertEqual(twoUp.strips.count, 1)
        XCTAssertEqual(twoUpStrip.placements.map(\.itemID), ["micro-1", "micro-2"])
        XCTAssertEqual(twoUpStrip.placements.map(\.verifiedBarcodes), [["R-10K"], ["C-100N"]])
        XCTAssertEqual(twoUp.refusals.map(\.itemID), ["asset-qr"])
        XCTAssertEqual(twoUpStrip.layoutWarnings, [])

        // Single-row mode: all three (including 2-dot-module asset-tag-qr) pack and decode cleanly via Apple Vision.
        let singleRow = MacNestedStripBuilder.plan(
            items: [microItem1, assetItem],
            options: .init(mode: .singleRow, profile: .eSeries, cutClearanceDots: 4)
        )
        XCTAssertTrue(singleRow.allPlaced, "Unexpected refusals: \(singleRow.refusals)")
        XCTAssertEqual(singleRow.strips.count, 1)
        XCTAssertEqual(singleRow.strips[0].placements.map(\.verifiedBarcodes), [["R-10K"], ["A-0042"]])
        XCTAssertEqual(singleRow.strips[0].layoutWarnings, [])

        // Rotated 90° vertical micro-QR decodes cleanly via Apple Vision on the emitted two-up strip.
        let verticalQRBitmap = NestedStrip.rotateClockwise90(microQR1) // 36 x 120 vertical
        let verticalQRItem = NestedStrip.Item(
            id: "rot-qr",
            name: "Rotated micro QR",
            bitmap: verticalQRBitmap,
            separateLengthMM: 10,
            contentKind: .barcode,
            barcodes: MacNestedStripBuilder.detectBarcodeRequirements(in: verticalQRBitmap),
            allowsTrimBlankMargin: false
        )
        let rotatedPlan = MacNestedStripBuilder.plan(
            items: [verticalQRItem],
            options: .init(mode: .twoUp, profile: .eSeries, allowRotation: true)
        )
        XCTAssertTrue(rotatedPlan.allPlaced, "Rotated QR refusals: \(rotatedPlan.refusals)")
        XCTAssertEqual(rotatedPlan.strips[0].placements.first?.rotation, .clockwise90)
        XCTAssertEqual(rotatedPlan.strips[0].placements.first?.verifiedBarcodes, ["R-10K"])
    }

    // MARK: Temporary Directory Persistence, Explicit Staging & Simulated Printing

    @MainActor
    func testEndToEndTemporaryDirectoryStagingPersistenceAndSimulatedPrint() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = QueueStore(directory: tempDir)
        let suiteName = "supvan-nested-strip-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let model = AppModel(persist: true, store: store, printDefaults: defaults)
        model.forceSimulator = true
        model.tapeKind = .continuous
        model.profile = .eSeries
        model.cutMode = .continuous

        // Write a synthetic oversized PNG photo (160 x 72) in the temp directory and import it as a real file row.
        let photoBitmap = Bitmap(width: 160, height: 72) { x, y in (x + y) % 4 == 0 }
        let photoURL = tempDir.appendingPathComponent("studio-photo.png")
        try PNG.encode(photoBitmap, scale: 1).write(to: photoURL)
        model.add(urls: [photoURL])
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertFalse(model.queue[0].designed)

        // Add 4 designed micro-labels to the queue.
        let m1 = try NestedStrip.microLabelBitmap(text: "10kΩ", heightDots: 36, minWidthDots: 120)
        let m2 = try NestedStrip.microLabelBitmap(text: "4.7kΩ", heightDots: 36, minWidthDots: 120)
        let m3 = try NestedStrip.microLabelBitmap(text: "1kΩ", heightDots: 36, minWidthDots: 120)
        let m4 = try NestedStrip.microLabelBitmap(text: "220Ω", heightDots: 36, minWidthDots: 120)
        model.add(designed: [
            ("10kΩ", m1, [], 1),
            ("4.7kΩ", m2, [], 1),
            ("1kΩ", m3, [], 1),
            ("220Ω", m4, [], 1),
        ], requiredTape: .continuous)
        XCTAssertEqual(model.queue.count, 5)

        // Connect simulated printer — planning and staging must send ZERO print commands.
        let sim = SimulatedPrinter()
        await model.connect(simulator: sim)
        XCTAssertTrue(model.connected)

        let items = MacNestedStripBuilder.items(fromPending: model)
        let options = MacNestedStripBuilder.defaultOptions(for: model, mode: .twoUp)
        let plan = MacNestedStripBuilder.plan(items: items, options: options)

        XCTAssertTrue(plan.canStage)
        XCTAssertEqual(plan.strips.count, 1)
        XCTAssertEqual(plan.comparison.placedLabels, 4)
        XCTAssertEqual(plan.refusals.count, 1)
        XCTAssertEqual(plan.refusals[0].itemName, "studio-photo.png")
        XCTAssertGreaterThan(plan.comparison.savedTapeMM, 0)
        XCTAssertTrue(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty, "Planning must never print")

        // Stage the strip into the normal print/cut queue, skipping only the 4 packed source rows.
        let stagedCount = MacNestedStripBuilder.stage(plan, into: model, skipPackedSourceRows: true)
        XCTAssertEqual(stagedCount, 1)
        XCTAssertTrue(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty, "Staging must never print automatically")

        // Refused photo stays unskipped; 4 packed micro-labels are preserved & marked skip; 1 continuous strip added.
        XCTAssertEqual(model.queue.count, 6)
        XCTAssertFalse(model.queue[0].skip, "Refused photo must stay active in queue")
        XCTAssertTrue(model.queue[1...4].allSatisfy(\.skip), "Packed source rows are preserved and skipped")
        let stagedRow = model.queue[5]
        XCTAssertTrue(stagedRow.designed)
        XCTAssertEqual(stagedRow.requiredTape, .continuous)
        XCTAssertEqual(stagedRow.lengthMM, plan.strips[0].lengthMM)
        XCTAssertEqual(stagedRow.image, plan.strips[0].bitmap)
        XCTAssertEqual(model.selection, stagedRow.id)

        // Verify persistence into the isolated temporary directory.
        let saved = store.loadQueue()
        XCTAssertEqual(saved.count, 6)
        XCTAssertEqual(saved.last?.requiredTape, .continuous)
        XCTAssertEqual(saved.last?.dots?.bitmap, plan.strips[0].bitmap)

        // Skip the oversized photo and print the staged strip through the normal simulator print flow.
        model.update(model.queue[0].id) { $0.skip = true }
        XCTAssertEqual(model.pending.map(\.id), [stagedRow.id])

        model.printAll()
        for _ in 0..<200 {
            if !model.busy && model.queue.first(where: { $0.id == stagedRow.id })?.state == .done { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }

        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.queue.first(where: { $0.id == stagedRow.id })?.state, .done)
        XCTAssertFalse(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty, "Simulated printer should receive START_PRINT for staged strip")
        XCTAssertEqual(model.batchOutcome?.result, .completed)
        model.disconnect()
    }

    @MainActor
    func testStripReviewRespectsUpdatedCopiesAndIndividualPrintDecisions() throws {
        let model = AppModel(persist: false)
        model.tapeKind = .continuous
        let dots = Bitmap(width: 64, height: 16, data: Array(repeating: 1, count: 64 * 16))
        model.add(designed: [("Shelf A", dots, [], 1), ("Shelf B", dots, [], 1), ("Shelf C", dots, [], 1)])
        model.queue[1].reminder = ExpiryReminderRequest(title: "Shelf B", expiry: "2027-01-01", daysBefore: 1)
        model.queue[2].copyReview = CopyReview(requested: 3, confirmed: 1)
        let reviewed = MacNestedStripBuilder.items(fromPending: model, detectBarcodes: false)
        let plan = MacNestedStripBuilder.plan(items: reviewed, options: MacNestedStripBuilder.defaultOptions(for: model))
        XCTAssertTrue(plan.canStage)
        XCTAssertTrue(plan.refusals.contains { $0.reason == .expiryReminder })
        XCTAssertTrue(plan.refusals.contains { $0.reason == .pendingCopyReview })
        model.queue[0].copies = 2
        XCTAssertEqual(MacNestedStripBuilder.stage(plan, into: model, skipPackedSourceRows: true, originalRows: reviewed), 0)
        XCTAssertEqual(model.queue.count, 3)
        XCTAssertFalse(model.queue.contains(where: \.skip))
    }

    @MainActor
    func testPrivateQueueRowCannotBecomePersistentStripOrContactSheetArtwork() throws {
        let model = AppModel(persist: false)
        let dots = Bitmap(width: 64, height: 16) { _, _ in true }
        model.add(designed: [("Secret", dots, ["Secret warning"], 1)], sensitive: true)
        XCTAssertEqual(MacNestedStripBuilder.items(fromPending: model).first?.restriction, .privateLabel)
        let entry = try XCTUnwrap(QueueContactSheetBuilder.build(from: model).entries.first)
        XCTAssertFalse(entry.page.data.contains(1))
        XCTAssertFalse(entry.printed.data.contains(1))
        XCTAssertEqual(entry.identifier, SensitiveLabel.redactedDisplayName)
        XCTAssertEqual(entry.warnings, ["Private artwork hidden"])
    }

    // MARK: Household Kits Preservation & Die-Cut Guard

    @MainActor
    func testHouseholdKitsDefaultsPreservedAndOptInStripStaging() throws {
        let model = AppModel(persist: false)
        model.tapeKind = .continuous
        model.profile = .eSeries

        let kit = try HouseholdKits.spiceRack(names: ["Salt", "Paprika", "Cumin", "Oregano"], lengthMM: 40, framed: true)

        // Opt-in strip path in single-row mode packs all 4 framed spice labels onto 1 continuous strip.
        let items = try MacNestedStripBuilder.items(fromKit: kit)
        let singlePlan = MacNestedStripBuilder.plan(
            items: items,
            options: MacNestedStripBuilder.defaultOptions(for: model, mode: .singleRow)
        )
        XCTAssertTrue(singlePlan.allPlaced)
        XCTAssertEqual(singlePlan.strips.count, 1)
        XCTAssertEqual(singlePlan.comparison.fewerPrintStarts, 3)

        // Framed 88-dot spice labels are honestly refused in two-up mode (never scaled!).
        let twoUpPlan = MacNestedStripBuilder.plan(
            items: items,
            options: MacNestedStripBuilder.defaultOptions(for: model, mode: .twoUp)
        )
        XCTAssertFalse(twoUpPlan.canStage)
        XCTAssertEqual(twoUpPlan.refusals.count, 4)

        // Explicit staging adds only the continuous strip to Queue without auto-printing.
        let staged = MacNestedStripBuilder.stage(singlePlan, into: model, skipPackedSourceRows: false)
        XCTAssertEqual(staged, 1)
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertEqual(model.queue[0].requiredTape, .continuous)
        XCTAssertFalse(model.busy)
    }

    @MainActor
    func testDieCutActiveTapeBlocksStagingInAppModel() throws {
        let model = AppModel(persist: false)
        model.tapeKind = .dieCut
        let micro = try NestedStrip.microLabelBitmap(text: "10kΩ", heightDots: 36, minWidthDots: 120)
        model.add(designed: [("10kΩ", micro, [], 1)], requiredTape: .continuous)

        let items = MacNestedStripBuilder.items(fromPending: model)
        let options = MacNestedStripBuilder.defaultOptions(for: model, mode: .twoUp)
        let plan = MacNestedStripBuilder.plan(items: items, options: options)

        XCTAssertFalse(plan.canStage)
        XCTAssertNotNil(plan.dieCutRestriction)
        XCTAssertEqual(MacNestedStripBuilder.stage(plan, into: model, skipPackedSourceRows: true), 0)
        XCTAssertEqual(model.queue.count, 1, "Blocked die-cut plan must not modify queue")
        XCTAssertFalse(model.queue[0].skip)
    }
}
#endif
