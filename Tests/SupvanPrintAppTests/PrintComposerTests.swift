#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class PrintComposerTests: XCTestCase {
    @MainActor
    func testPreviewDoesNotTouchQueueAndStagePreservesProof() async throws {
        let suite = "PrintComposerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(persist: false, printDefaults: defaults)
        let composer = PrintComposer()
        composer.description = "A label reading “Spare cables”"
        composer.preview(on: app)
        await composer.waitForPreview()
        let review = try XCTUnwrap(composer.review(for: app))
        let dots = try XCTUnwrap(review.rows.first?.dots)
        XCTAssertTrue(app.queue.isEmpty)

        XCTAssertTrue(composer.stage(on: app))
        let item = try XCTUnwrap(app.queue.first)
        XCTAssertEqual(try app.layout(for: item).printedDots(for: item.image), dots)
        XCTAssertEqual(app.selection, item.id)
        XCTAssertEqual(composer.addedCount, 1)
        XCTAssertFalse(composer.stage(on: app))
    }

    @MainActor
    func testEditingOrChangingStockContextInvalidatesPreview() async throws {
        let suite = "PrintComposerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(persist: false, printDefaults: defaults)
        let composer = PrintComposer()
        composer.description = "A label reading “Spare cables”"
        composer.preview(on: app)
        await composer.waitForPreview()
        XCTAssertNotNil(composer.review(for: app))
        app.profile = app.profile == .eSeries ? .g15 : .eSeries
        XCTAssertFalse(composer.stage(on: app))

        composer.preview(on: app)
        await composer.waitForPreview()
        XCTAssertNotNil(composer.review(for: app))
        composer.description = "A label reading “Bolts”"
        XCTAssertFalse(composer.stage(on: app))
        XCTAssertTrue(app.queue.isEmpty)
    }

    @MainActor
    func testEveryFamilyHelpRouteLandsOnPublishedSection() throws {
        let suite = "PrintComposerTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(persist: false, printDefaults: defaults)
        let library = HelpLibrary.bundled
        for family in Family.allCases {
            app.showPrinterHelp(family: family)
            let request = try XCTUnwrap(app.helpRequest)
            let article = try XCTUnwrap(library.article(request.article))
            XCTAssertTrue(article.sections.contains { $0.anchor == request.anchor }, family.rawValue)
            XCTAssertEqual(app.windowRequest?.scene, .help)
        }
    }
}
#endif
