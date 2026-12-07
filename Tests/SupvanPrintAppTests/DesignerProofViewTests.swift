#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI
@testable import SupvanPrintApp
import XCTest

final class DesignerProofViewTests: XCTestCase {
    private let macbook = DisplayIdentity(hardwareKey: "610-40000-0-builtin", pointsWide: 1512, pointsHigh: 982, name: "Built-in")

    @MainActor
    private func isolatedModel(reportedMM: Double? = 302, probe: DisplayIdentity? = nil) throws -> (DisplayScaleModel, UserDefaults, () -> DisplayScaleModel) {
        let suite = ThrowawayDefaults.suite("supvan-proof")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { ThrowawayDefaults.remove(suite) }
        let id = probe ?? macbook
        let make = { DisplayScaleModel(store: .init(defaults: defaults), probe: DisplayProbe(identity: id, reportedWidthMM: reportedMM)) }
        return (make(), defaults, make)
    }

    // MARK: Size modes

    func testActualSizeUsesTheDisplayScaleAndMultiplesScaleIt() throws {
        let scale = PhysicalScale(pointsPerMillimetre: 5, basis: .reported)
        let viewport = CGSize(width: 900, height: 400)
        XCTAssertEqual(try XCTUnwrap(ProofZoom.actual.pointsPerDot(scale: scale, width: 400, height: 96, viewport: viewport)), 5.0 / 8, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ProofZoom.double.pointsPerDot(scale: scale, width: 400, height: 96, viewport: viewport)), 10.0 / 8, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(ProofZoom.quadruple.pointsPerDot(scale: scale, width: 400, height: 96, viewport: viewport)), 20.0 / 8, accuracy: 1e-9)
        // A 35 mm label (280 dots) is 175 points wide at actual size on this display.
        XCTAssertEqual(280 * CGFloat(5.0 / 8), 175, accuracy: 1e-9)
    }

    func testPhysicalModesRefuseToGuessWithoutAScale() {
        for zoom in [ProofZoom.actual, .double, .quadruple] {
            XCTAssertNil(zoom.pointsPerDot(scale: nil, width: 400, height: 96, viewport: CGSize(width: 900, height: 400)))
        }
        // Fit never needs a scale.
        let fit = ProofZoom.fit.pointsPerDot(scale: nil, width: 400, height: 96, viewport: CGSize(width: 900, height: 400))
        XCTAssertEqual(try XCTUnwrap(fit), (900 - 2 * DesignerZoom.canvasPadding) / 400, accuracy: 1e-9)
        let tiny = ProofZoom.fit.pointsPerDot(scale: nil, width: 20, height: 20, viewport: CGSize(width: 900, height: 400))
        XCTAssertEqual(try XCTUnwrap(tiny), 12, accuracy: 1e-9, "capped at 12 points per dot like the editor")
        let long = ProofZoom.fit.pointsPerDot(scale: nil, width: 2400, height: 96, viewport: CGSize(width: 520, height: 300))
        XCTAssertEqual(try XCTUnwrap(long), (520 - 2 * DesignerZoom.canvasPadding) / 2400, accuracy: 1e-9)
    }

    func testStoredProofPreferencesKeepTheirRawValues() {
        XCTAssertEqual(ProofZoom.allCases.map(\.rawValue), ["actual", "double", "quadruple", "fit"])
        XCTAssertEqual(ProofLook.allCases.map(\.rawValue), ["paper", "rawDots"])
    }

    // MARK: Display calibration

    @MainActor
    func testReportedSizeIsUsedUnverifiedAndCalibrationReplacesItPerDisplay() throws {
        let (model, _, remake) = try isolatedModel()
        let reported = try XCTUnwrap(model.scale)
        XCTAssertEqual(reported.basis, .reported)
        XCTAssertFalse(model.isCalibrated)
        XCTAssertTrue(model.statusLine.contains("Not verified"))

        XCTAssertTrue(model.calibrate(reference: .bankCard, matchedPoints: 85.6 * 5.1))
        XCTAssertTrue(model.isCalibrated)
        XCTAssertEqual(try XCTUnwrap(model.scale).pointsPerMillimetre, 5.1, accuracy: 1e-9)
        XCTAssertTrue(model.statusLine.contains("your measurement"))
        XCTAssertFalse(model.statusLine.contains("Not verified"))

        // Survives a relaunch (a new model over the same defaults) and is specific to this display mode.
        XCTAssertEqual(try XCTUnwrap(remake().scale).pointsPerMillimetre, 5.1, accuracy: 1e-9)
        let otherSuite = ThrowawayDefaults.suite("supvan-proof-none")
        defer { ThrowawayDefaults.remove(otherSuite) }
        let other = DisplayScaleModel(store: .init(defaults: try XCTUnwrap(UserDefaults(suiteName: otherSuite))),
                                      probe: DisplayProbe(identity: DisplayIdentity(hardwareKey: macbook.hardwareKey, pointsWide: 1728, pointsHigh: 1117, name: "Built-in"),
                                                          reportedWidthMM: 302))
        XCTAssertEqual(try XCTUnwrap(other.scale).basis, .reported)

        model.clearCalibration()
        XCTAssertEqual(try XCTUnwrap(model.scale).basis, .reported)
        XCTAssertEqual(try XCTUnwrap(remake().scale).basis, .reported)
    }

    @MainActor
    func testDisplayWithNoUsableReportNeedsCalibration() throws {
        let (model, _, _) = try isolatedModel(reportedMM: nil)
        XCTAssertNil(model.scale)
        XCTAssertEqual(model.statusLine, PhysicalScale.unavailableStatus)
        XCTAssertFalse(model.calibrate(reference: .bankCard, matchedPoints: 10), "an impossible measurement is refused")
        XCTAssertNil(model.scale)
        XCTAssertTrue(model.calibrate(reference: .ruler100, matchedPoints: 430))
        XCTAssertEqual(try XCTUnwrap(model.scale).pointsPerMillimetre, 4.3, accuracy: 1e-9)
    }

    @MainActor
    func testCorruptStoredCalibrationFallsBackToTheReportedSize() throws {
        let suite = ThrowawayDefaults.suite("supvan-proof")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { ThrowawayDefaults.remove(suite) }
        defaults.set(Data("{ broken".utf8), forKey: DisplayCalibrationStore.defaultsKey)
        let model = DisplayScaleModel(store: .init(defaults: defaults), probe: DisplayProbe(identity: macbook, reportedWidthMM: 302))
        XCTAssertEqual(try XCTUnwrap(model.scale).basis, .reported)
    }

    @MainActor
    func testProbeReadsTheRealMainDisplayWhenOneIsAttached() throws {
        guard let screen = NSScreen.main else { throw XCTSkip("no display attached") }
        let probe = try XCTUnwrap(DisplayProbe(screen: screen))
        XCTAssertGreaterThan(probe.identity.pointsWide, 0)
        XCTAssertTrue(probe.identity.key.contains("@\(probe.identity.pointsWide)x\(probe.identity.pointsHigh)"))
        XCTAssertFalse(probe.identity.name.isEmpty)
        if let mm = probe.reportedWidthMM { XCTAssertGreaterThan(mm, 0) }
    }

    // MARK: Proof never touches the design

    @MainActor
    func testProofRenderingLeavesTheDesignAndQueuedDotsUntouched() throws {
        let model = DesignerModel()
        model.load(try Template.load("wifi-qr"))
        let before = model.bitmap
        let beforeTemplate = model.template
        for look in ProofLook.allCases {
            for substrate in PaperSubstrate.allCases {
                for scale in [1, 2, 3] { _ = ProofImageCache.shared.image(before, look, substrate, scale) }
            }
        }
        XCTAssertEqual(model.bitmap, before)
        XCTAssertEqual(try model.renderedPreview().bitmap, before)
        XCTAssertEqual(model.template, beforeTemplate)
        XCTAssertFalse(model.hasUnsavedChanges)
    }

    @MainActor
    func testProofImageCacheReusesImagesAndIgnoresTapeInRawDots() throws {
        let b = Bitmap(width: 20, height: 10) { x, y in x == y }
        let cache = ProofImageCache.shared
        XCTAssertTrue(cache.image(b, .paper, .yellowTape, 2) === cache.image(b, .paper, .yellowTape, 2))
        XCTAssertFalse(cache.image(b, .paper, .yellowTape, 2) === cache.image(b, .paper, .whiteTape, 2))
        XCTAssertTrue(cache.image(b, .rawDots, .yellowTape, 2) === cache.image(b, .rawDots, .pastelBlue, 2))
        let image = cache.image(b, .rawDots, .whiteTape, 3)
        XCTAssertEqual(image.representations.first?.pixelsWide, 60)
        XCTAssertEqual(image.representations.first?.pixelsHigh, 30)
    }

    @MainActor
    func testProofViewAndCalibrationSheetBuildWithoutADisplay() throws {
        let model = DesignerModel()
        model.load(try Template.load("asset-tag-qr"))
        let (display, _, _) = try isolatedModel()
        let host = NSHostingView(rootView: DesignerProofView(m: model, display: display).frame(width: 900, height: 560))
        host.frame = CGRect(x: 0, y: 0, width: 900, height: 560)
        host.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(host.fittingSize.width, 0)
        let sheet = NSHostingView(rootView: DisplayCalibrationView(model: display))
        sheet.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(sheet.fittingSize.height, 100)
    }

    // MARK: Typeface and text artwork in the Designer

    @MainActor
    func testTextArtworkLayerCarriesTheExactShapedDotsThroughSaveAndReopen() throws {
        let model = DesignerModel()
        model.load(Template(name: "Tin", lengthMM: 40, elements: []))
        let art = try TextArtworkDraft(text: "お茶", pixelSize: 40, language: .japanese).render().get()
        model.addTextArtwork(art.bitmap)
        guard case .image(let layer) = model.template.elements.last else { return XCTFail("expected an image layer") }
        XCTAssertEqual(layer.bitmap.bitmap, art.bitmap)
        XCTAssertEqual(layer.y, (96 - art.bitmap.height) / 2)
        XCTAssertEqual(layer.x, 8)
        XCTAssertEqual(model.editor.selected?.kindName, "Image")
        XCTAssertTrue(model.problems.isEmpty, "\(model.problems)")

        // The canvas bitmap is the shaped dots at the layer's position, nothing resampled.
        let canvas = model.bitmap
        for y in 0..<art.bitmap.height { for x in 0..<art.bitmap.width {
            XCTAssertEqual(canvas[layer.x + x, layer.y + y], art.bitmap[x, y])
        } }
        XCTAssertEqual(canvas.data.reduce(0) { $0 + Int($1) }, art.bitmap.data.reduce(0) { $0 + Int($1) })

        // Saved JSON embeds the dots, so reopening needs neither CoreText nor the font.
        let reopened = try Template.decode(try model.template.encoded())
        XCTAssertEqual(try Renderer.render(reopened).bitmap, canvas)
    }

    @MainActor
    func testTextArtworkIsClampedOntoShortLabelsAndUndoesInOneStep() throws {
        let model = DesignerModel()
        model.load(Template(name: "Tiny", lengthMM: 12, elements: []))
        let art = try TextArtworkDraft(text: "Tea", pixelSize: 24).render().get()
        model.addTextArtwork(art.bitmap)
        guard case .image(let layer) = model.template.elements.last else { return XCTFail("expected an image layer") }
        XCTAssertGreaterThanOrEqual(layer.x, 0)
        model.editor.undo()
        XCTAssertTrue(model.template.elements.isEmpty)
    }

    func testTextArtworkDraftReportsProblemsInsteadOfThrowing() throws {
        XCTAssertEqual(TextArtworkDraft(text: "").render().failure, .empty)
        XCTAssertEqual(TextArtworkDraft(text: "Tea", pixelSize: 200).render().failure, .badSize(200))
        guard case .tooWide? = TextArtworkDraft(text: String(repeating: "Wide ", count: 80), pixelSize: 96).render().failure else {
            return XCTFail("expected tooWide")
        }
        let options = TextArtworkDraft(text: "x", language: .chineseSimplified).options
        XCTAssertEqual(options.language, "zh-Hans")
        XCTAssertEqual(options.maximumHeight, Template.Element.Image.maximumHeight)
        XCTAssertNil(TextArtworkDraft(text: "x").options.language)
        XCTAssertEqual(TextArtworkLanguage.allCases.map(\.rawValue), ["automatic", "ja", "zh-Hans", "zh-Hant", "ko"])
    }

    @MainActor
    func testBitmapFontWarningPointsToTextArtworkAndTypefaceSurvivesSave() throws {
        let model = DesignerModel()
        model.load(Template(name: "Wi-Fi", lengthMM: 50, elements: [
            .text(.init(x: 4, y: 4, w: 390, h: 40, text: "Il10O-9x 日本", size: 32, weight: .regular, font: .hyperlegible)),
        ]))
        XCTAssertTrue(model.problems.contains { $0.contains("Text as Artwork") }, "\(model.problems)")
        let saved = try model.template.encoded()
        XCTAssertTrue(String(decoding: saved, as: UTF8.self).contains("\"hyperlegible\""))
        guard case .text(let text) = try Template.decode(saved).elements[0] else { return XCTFail("expected text") }
        XCTAssertEqual(text.font, .hyperlegible)
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let e) = self { return e } else { return nil } }
}
#endif
