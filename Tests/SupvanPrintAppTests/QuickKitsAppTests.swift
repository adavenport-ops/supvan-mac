#if os(macOS)
import CoreGraphics
import Foundation
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanPrintApp
import Vision
import XCTest

final class QuickKitsAppTests: XCTestCase {

    // MARK: Vision QR Decode Verification

    private func decodeQR(from bitmap: Bitmap) throws -> [String] {
        // Add a generous 16-dot white quiet border around the 1-bit bitmap and scale 4x for Vision.
        let pad = 16
        let scale = 4
        let width = (bitmap.width + pad * 2) * scale
        let height = (bitmap.height + pad * 2) * scale
        var pixels = [UInt8](repeating: 255, count: width * height)
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width where bitmap[x, y] {
                for dy in 0..<scale {
                    let row = ((y + pad) * scale + dy) * width
                    for dx in 0..<scale {
                        pixels[row + (x + pad) * scale + dx] = 0
                    }
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        let cgImage = try XCTUnwrap(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        return (request.results ?? []).compactMap(\.payloadStringValue)
    }

    func testLargePrintQRStarterAndExplicitURLPasteDecodeWithAppleVision() throws {
        let starter = try XCTUnwrap(StarterTemplates.named("large-print-qr"))
        let starterBitmap = try Renderer.render(starter, record: starter.sample ?? [:]).bitmap
        XCTAssertEqual(try decodeQR(from: starterBitmap), [starter.sample?["qr"] ?? ""])

        let url = "https://router.local/admin"
        let qrTemplate = try XCTUnwrap(QuickLabel.urlQRTemplate(for: url))
        let qrBitmap = try Renderer.render(qrTemplate).bitmap
        XCTAssertEqual(try decodeQR(from: qrBitmap), [url])
    }

    // MARK: Explicit URL-to-QR Paste Preserves Queue, Preview & Regular Text

    @MainActor
    func testExplicitURLToQRPastePreservesQueueAndRegularTextWithoutPrinting() throws {
        let defaults = UserDefaults.standard
        let previousRecent = defaults.object(forKey: "recentQuick")
        defer { defaults.set(previousRecent, forKey: "recentQuick") }
        let model = AppModel(persist: false)
        model.addTestPattern()
        let initialID = try XCTUnwrap(model.selection)

        // Invalid URL must not alter queue or selection.
        XCTAssertFalse(model.pasteURLAsQR("Just ordinary text"))
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertEqual(model.selection, initialID)
        XCTAssertNotNil(model.message)

        // Explicit URL-to-QR paste appends and selects the rendered QR label without printing.
        let url = "https://example.com/manual"
        XCTAssertTrue(model.pasteURLAsQR(url))
        XCTAssertEqual(model.queue.count, 2)
        XCTAssertFalse(model.busy)
        XCTAssertNil(model.message)

        let staged = model.queue[1]
        XCTAssertEqual(model.selection, staged.id)
        XCTAssertTrue(staged.designed)
        XCTAssertEqual(staged.requiredTape, .continuous)
        let expected = try Renderer.render(try XCTUnwrap(QuickLabel.urlQRTemplate(for: url)))
        XCTAssertEqual(staged.image, expected.bitmap)

        // Regular Quick Label staging preserves URL as regular text unless QR is explicitly passed.
        let regularError = model.stageQuickLabel(url)
        XCTAssertNil(regularError)
        XCTAssertEqual(model.queue.count, 3)
        let regularExpected = try Renderer.render(QuickLabel.template(url))
        XCTAssertEqual(model.queue[2].image, regularExpected.bitmap)
        XCTAssertNotEqual(model.queue[2].image, staged.image)
    }

    @MainActor
    func testStageQuickLabelSupportsMultilineIconAndQRWithoutPrinting() throws {
        let defaults = UserDefaults.standard
        let previousRecent = defaults.object(forKey: "recentQuick")
        defer { defaults.set(previousRecent, forKey: "recentQuick") }
        let model = AppModel(persist: false)
        let text = "Router\nCloset B\nDo not unplug"
        let qr = "https://router.local"
        let err = model.stageQuickLabel(text, icon: "router", qr: qr)
        XCTAssertNil(err)
        XCTAssertEqual(model.workspacePage, .queue)
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertFalse(model.busy)

        let expected = try Renderer.render(QuickLabel.template(text, icon: "router", qr: qr))
        XCTAssertEqual(model.queue[0].image, expected.bitmap)
        XCTAssertEqual(model.queue[0].lengthMM, LabelLayout.lengthMM(forWidth: expected.bitmap.width))
        XCTAssertEqual(model.selection, model.queue[0].id)
    }

    // MARK: Household Kits Normal Entrypoint & Ordered Staging

    @MainActor
    func testHouseholdKitsEntrypointAndOrderedCablePairsStaging() throws {
        let model = AppModel(persist: false)
        model.addTestPattern()
        model.queue[0].copies = 1
        XCTAssertEqual(model.queue.count, 1)
        let baselineEstimate = model.estimate

        // Normal app entrypoint opens Designer and presents the Household Kits sheet.
        model.openHouseholdKits()
        XCTAssertEqual(model.workspacePage, .designer)
        XCTAssertTrue(model.designer.showHouseholdKits)

        let pairs: [HouseholdKits.CablePair] = [
            .init(endA: "NAS-01 eth0", endB: "SW1 p7", cableID: "C-01"),
            .init(endA: "Router WAN", endB: "ONT"),
            .init(endA: "Desk Dock", endB: "MacBook"),
        ]
        let plan = try HouseholdKits.cablePairs(pairs, lengthMM: 70, copiesPerEnd: 1)
        let rendered = try plan.renderAll()
        model.add(rendered: rendered, requiredTape: plan.requiredTape)
        model.workspacePage = .queue

        XCTAssertEqual(model.queue.count, 7, "Existing queue row preserved plus 6 paired cable flags")
        let staged = Array(model.queue.dropFirst())
        XCTAssertEqual(staged.map(\.displayName), [
            "C-01: NAS-01 eth0 -> SW1 p7 (End A)",
            "C-01: SW1 p7 -> NAS-01 eth0 (End B)",
            "Router WAN -> ONT (End A)",
            "ONT -> Router WAN (End B)",
            "Desk Dock -> MacBook (End A)",
            "MacBook -> Desk Dock (End B)",
        ])
        XCTAssertTrue(staged.allSatisfy { $0.designed && $0.lengthMM == 70 && $0.requiredTape == .continuous })
        let kitEstimate = plan.estimate(gapMM: model.estimatedGapMM)
        XCTAssertEqual(model.estimate.labels, baselineEstimate.labels + kitEstimate.labels)
        XCTAssertEqual(model.estimate.tapeMM, baselineEstimate.tapeMM + kitEstimate.tapeMM)
        XCTAssertFalse(model.busy)
    }

    @MainActor
    func testAccessibleStartersOpenInDesignerAndStageThroughNormalQueuePath() throws {
        let model = AppModel(persist: false)
        for starterID in ["large-print", "large-print-qr"] {
            model.designer.openTemplate(starterID)
            XCTAssertEqual(model.designer.problems, [], starterID)
            model.designer.addToQueue(model)
            XCTAssertEqual(model.workspacePage, .queue)
        }
        XCTAssertEqual(model.queue.count, 2)
        XCTAssertEqual(model.queue[0].displayName, "Large print")
        XCTAssertEqual(model.queue[1].displayName, "Large print, QR inventory")
        XCTAssertEqual(model.queue[0].lengthMM, 70)
        XCTAssertEqual(model.queue[1].lengthMM, 80)
    }
}
#endif
