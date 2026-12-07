#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

final class ArtworkQueueTests: XCTestCase {
    @MainActor
    func testArtworkReplacesOversizedItemInPlace() async throws {
        let directory = try temporaryDirectory()
        let source = try artwork(in: directory)
        let loaded = try ImageLoader.load(source)
        let proof = try prepareArtwork(source)
        let app = AppModel(persist: false)
        app.addTestPattern()
        let item = QueueItem(url: source, image: loaded.bitmap, warnings: loaded.warnings, state: .failed("old"),
                             edits: ImageEdits(invert: true), original: loaded.bitmap, copies: 3, skip: true)
        app.queue.append(item)
        app.addTestPattern()
        let order = app.queue.map(\.id)
        XCTAssertEqual(item.image.height, 104)
        XCTAssertFalse(item.warnings.isEmpty)

        app.applyArtwork([proof], replacing: item.id)

        XCTAssertEqual(app.queue.map(\.id), order)
        XCTAssertEqual(app.selection, item.id)
        let replaced = try XCTUnwrap(app.queue.first(where: { $0.id == item.id }))
        XCTAssertEqual(replaced.url, source)
        XCTAssertEqual(replaced.image, proof.dots)
        XCTAssertEqual(replaced.lengthMM, 55)
        XCTAssertEqual(replaced.copies, 3)
        XCTAssertTrue(replaced.skip)
        XCTAssertTrue(replaced.designed)
        XCTAssertEqual(replaced.state, .ready)
        XCTAssertTrue(replaced.warnings.isEmpty)
        XCTAssertTrue(replaced.edits.isIdentity)
        XCTAssertNil(replaced.original)
    }

    @MainActor
    func testApprovedDotsSurviveQueueRoundTripAndSourceChanges() async throws {
        let directory = try temporaryDirectory()
        let source = try artwork(in: directory)
        let proof = try prepareArtwork(source)
        let app = AppModel(persist: false)
        app.applyArtwork([proof], replacing: nil)
        XCTAssertEqual(app.selection, app.queue.first?.id)
        let approved = try XCTUnwrap(app.queue.first)
        let isolatedStore = QueueStore(directory: directory.appendingPathComponent("store"))
        try isolatedStore.saveQueue([app.saved(approved)])

        let defaults = UserDefaults.standard
        let originalArgs = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defaults.setVolatileDomain(originalArgs.merging(["threshold": 1, "autoLength": false, "labelLengthMM": 30]) { _, new in new },
                                   forName: UserDefaults.argumentDomain)
        defer { defaults.setVolatileDomain(originalArgs, forName: UserDefaults.argumentDomain) }
        try Data("The source has changed".utf8).write(to: source)
        let restored = AppModel(persist: false)
        XCTAssertEqual(restored.threshold, 1)
        XCTAssertFalse(restored.autoLength)

        restored.restore(isolatedStore.loadQueue(), asDone: false)
        try FileManager.default.removeItem(at: source)
        restored.reloadThreshold()

        XCTAssertNil(restored.message)
        let row = try XCTUnwrap(restored.queue.first)
        XCTAssertEqual(row.image, proof.dots)
        XCTAssertEqual(restored.layout(for: row).labelLengthMM, 55)
    }

    @MainActor
    func testSilhouettePreviewScaleAndStableQueueRoundTrip() async throws {
        XCTAssertEqual(ArtworkPreviewScale.native.pointsPerDot(pageWidth: 440, pageHeight: 96, viewport: CGSize(width: 576, height: 150)), 1)
        XCTAssertEqual(ArtworkPreviewScale.native.pointsPerDot(pageWidth: 1200, pageHeight: 96, viewport: CGSize(width: 576, height: 150)), 1)
        XCTAssertLessThan(ArtworkPreviewScale.fit.pointsPerDot(pageWidth: 1200, pageHeight: 96, viewport: CGSize(width: 576, height: 150)), 1)

        let directory = try temporaryDirectory()
        let source = directory.appendingPathComponent("wrench.png")
        let sample = Bitmap(width: 400, height: 96) { x, y in (60..<340).contains(x) && (20..<76).contains(y) }
        try PNG.encode(sample).write(to: source)
        let file = try XCTUnwrap(ArtworkFile.collect([source]).first)
        let dots = try file.prepare(heightDots: 88, mode: .silhouette, threshold: 144)
        XCTAssertFalse(dots[dots.width / 2, dots.height / 2], "silhouette interior stays hollow")
        XCTAssertTrue(dots.data.contains(1), "silhouette outline contains ink")

        let app = AppModel(persist: false)
        app.applyArtwork([(file, dots)], replacing: nil)
        let approved = try XCTUnwrap(app.queue.first)
        XCTAssertEqual(approved.image, dots)
        XCTAssertTrue(approved.designed)

        let isolatedStore = QueueStore(directory: directory.appendingPathComponent("silhouette-store"))
        try isolatedStore.saveQueue([app.saved(approved)])
        try FileManager.default.removeItem(at: source)

        let restored = AppModel(persist: false)
        restored.restore(isolatedStore.loadQueue(), asDone: false)
        restored.reloadThreshold()
        let row = try XCTUnwrap(restored.queue.first)
        XCTAssertEqual(row.image, dots)
        XCTAssertEqual(row.lengthMM, LabelLayout.lengthMM(forWidth: dots.width))
    }

    @MainActor
    func testInvalidReplacementAndBusyQueueMakeNoPartialChanges() async throws {
        let directory = try temporaryDirectory()
        let source = try artwork(in: directory)
        let proof = try prepareArtwork(source)
        let app = AppModel(persist: false)
        app.addTestPattern()
        let original = try XCTUnwrap(app.queue.first)

        app.applyArtwork([proof, proof], replacing: original.id)
        XCTAssertEqual(app.queue.map(\.id), [original.id])
        XCTAssertEqual(app.queue.first?.image, original.image)
        app.applyArtwork([proof], replacing: UUID())
        XCTAssertEqual(app.queue.map(\.id), [original.id])
        XCTAssertEqual(app.selection, original.id)

        app.busy = true
        app.applyArtwork([proof, proof], replacing: nil)
        XCTAssertEqual(app.queue.map(\.id), [original.id])
        XCTAssertEqual(app.selection, original.id)
    }

    @MainActor
    func testThresholdChangePreservesFinishedAndRepeatedRowsAndTheirCopies() async throws {
        let directory = try temporaryDirectory()
        let source = try artwork(in: directory)
        let m = AppModel(persist: false)
        m.add(urls: [source])
        m.addTestPattern()
        m.add(urls: [source])
        let ids = m.queue.map(\.id)
        m.update(ids[0]) { $0.state = .done; $0.copies = 1 }
        m.update(ids[2]) { $0.skip = true; $0.copies = 2 }
        m.setEdits(ImageEdits(invert: true), for: ids[2])
        m.selection = ids[2]
        let edited = m.queue[2].image
        m.reloadThreshold()
        XCTAssertEqual(m.selection, ids[2])
        XCTAssertEqual(m.queue.map(\.id), ids)
        XCTAssertEqual(m.queue[0].state, .done)
        XCTAssertEqual(m.queue[2].copies, 2)
        XCTAssertEqual(m.queue[2].image, edited)
        XCTAssertTrue(m.queue[2].skip)
        XCTAssertEqual(m.pending.map(\.id), [ids[1]])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func artwork(in directory: URL) throws -> URL {
        let file = directory.appendingPathComponent("source.png")
        let sample = Bitmap(width: 520, height: 104) { x, y in (4..<516).contains(x) && (16..<88).contains(y) && x % 8 < 4 }
        try PNG.encode(sample).write(to: file)
        return file
    }

    private func prepareArtwork(_ source: URL) throws -> (file: ArtworkFile, dots: Bitmap) {
        let file = try XCTUnwrap(ArtworkFile.collect([source]).first)
        return (file, try file.prepare(heightDots: 88, mode: .illustration, threshold: 144))
    }
}
#endif
