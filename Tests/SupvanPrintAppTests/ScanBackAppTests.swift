#if os(macOS)
import CoreGraphics
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import XCTest
@testable import SupvanPrintApp

final class ScanBackAppTests: XCTestCase {
    @MainActor
    func testGuidedReferenceStripEntersNormalQueueStagingAndPrintsOnlyWhenExplicitlyApproved() async throws {
        let app = AppModel(persist: false)
        app.forceSimulator = true
        let sim = SimulatedPrinter()
        await app.connect(simulator: sim)
        defer { app.disconnect() }

        XCTAssertTrue(app.queue.isEmpty)
        let initialDensity = app.density

        // Staging the Guided Reference Strip enters the normal queue for approval; never prints directly.
        app.stageScanBackReferenceStrip()
        XCTAssertEqual(app.queue.count, 1)
        let item = try XCTUnwrap(app.queue.first)
        XCTAssertEqual(item.state, .ready)
        XCTAssertEqual(item.lengthMM, ScanBackReference.GuidedStrip.lengthMM)
        XCTAssertEqual(item.image.width, ScanBackReference.GuidedStrip.widthDots)
        XCTAssertEqual(item.image.height, ScanBackReference.GuidedStrip.heightDots)
        XCTAssertEqual(item.requiredTape, .continuous)
        XCTAssertTrue(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty,
                      "Staging the guided reference strip must never send START_PRINT")

        // Explicit Print in simulator completes cleanly without mutating density.
        app.printAll()
        let deadline = Date().addingTimeInterval(5)
        while app.busy && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertFalse(app.busy)
        XCTAssertEqual(app.queue.first?.state, .done)
        XCTAssertFalse(sim.events.filter { $0.hasPrefix("cmd 13 ") }.isEmpty)
        XCTAssertEqual(app.density, initialDensity)
    }

    @MainActor
    func testScanBackNeverWritesUncalibratedDensityOrPresetsToHardware() async throws {
        let app = AppModel(persist: false)
        app.forceSimulator = true
        app.density = 5
        try app.stockPresets.save(StockPreset(name: "15 mm White", kind: .continuous, density: 5, widthMM: 15))
        let presetsBefore = app.stockPresets

        let sim = SimulatedPrinter()
        await app.connect(simulator: sim)
        defer { app.disconnect() }
        let eventsBefore = sim.events.count

        // Analyze a faint photo fixture that triggers an advisory density suggestion.
        let target = ScanBackReference.GuidedStrip.target(profile: app.profile)
        let faintPhoto = try makeFaintStripPhoto(of: target.bitmap)
        let result = try ScanBackAnalyzer.analyze(photo: faintPhoto, target: target)
        XCTAssertTrue(result.analysis.measured.referenceFound)
        XCTAssertTrue(result.analysis.suggestions.contains { $0.category == .density })
        XCTAssertTrue(result.analysis.suggestions.allSatisfy { !$0.appliedToHardware })

        let vm = ScanBackViewModel(profile: app.profile, initialSource: .guidedStrip)
        vm.seedForPreview(photo: faintPhoto, photoName: "faint-strip.png", result: result)

        // Verify zero hardware traffic, zero density mutation, zero preset mutation.
        XCTAssertEqual(app.density, 5)
        XCTAssertEqual(app.stockPresets, presetsBefore)
        XCTAssertEqual(sim.events.count, eventsBefore, "Scan Back must never send commands to the printer")

        // Portable per-unit report omits Bluetooth peripheral UUID, roll chip UUID, and local filename.
        let report = try XCTUnwrap(vm.buildUnitReport(app: app))
        let md = report.markdown()
        let json = String(decoding: try report.jsonData(), as: UTF8.self)
        XCTAssertFalse(report.hardwareSettingsModified)
        for text in [md, json] {
            if let tapeUUID = app.tape?.uuid, !tapeUUID.isEmpty {
                XCTAssertFalse(text.contains(tapeUUID), "Roll chip UUID must not appear in portable report")
            }
            if let btID = app.bluetoothDetails?.identifier.uuidString {
                XCTAssertFalse(text.contains(btID), "Bluetooth peripheral UUID must not appear in portable report")
            }
            XCTAssertFalse(text.contains("faint-strip.png"), "Local photo filename must not appear in portable report")
        }
    }

    @MainActor
    func testDesignerTargetEntryPointIncludesExpectedQRCodes() throws {
        let app = AppModel(persist: false)
        app.designer.openTemplate("asset-tag-qr")
        let target = try ScanBackTarget.fromTemplate(
            app.designer.template,
            record: app.designer.previewRecord,
            dateContext: app.designer.renderedContext,
            profile: app.designer.profile
        )
        let vm = ScanBackViewModel(profile: app.profile, designerTarget: target, initialSource: .currentDesign)
        XCTAssertEqual(vm.source, .currentDesign)
        XCTAssertEqual(vm.target.kind, .designerLabel)
        XCTAssertEqual(vm.target.expectedCodes.count, 1)
        XCTAssertEqual(vm.target.expectedCodes.first?.kind, .qr)
    }

    private func makeFaintStripPhoto(of bitmap: Bitmap) throws -> CGImage {
        let scale = 3
        let padX = 120, padY = 120
        let stripW = bitmap.width * scale, stripH = bitmap.height * scale
        let imgW = stripW + 2 * padX, imgH = stripH + 2 * padY
        var pixels = [UInt8](repeating: 40, count: imgW * imgH)
        for sy in 0..<stripH {
            let dotY = sy / scale
            for sx in 0..<stripW {
                let dotX = sx / scale
                pixels[(padY + sy) * imgW + (padX + sx)] = bitmap[dotX, dotY] ? 190 : 238
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(CGImage(
            width: imgW, height: imgH, bitsPerComponent: 8, bitsPerPixel: 8,
            bytesPerRow: imgW, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))
    }
}
#endif
