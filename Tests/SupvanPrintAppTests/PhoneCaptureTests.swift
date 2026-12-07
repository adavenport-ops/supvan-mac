#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import XCTest
@testable import SupvanPrintApp

@MainActor
final class PhoneCaptureTests: XCTestCase {
    private let stamp = "2026-12-06T18:30:00Z"
    private let id = "11111111-1111-4111-8111-111111111111"

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-capture-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func request(_ items: [(String, Int, String?)] = [("Smoked Paprika", 2, "2027-03-01"), ("007 Bond Spice", 3, nil)]) throws -> CaptureManifest {
        try CaptureManifest(id: id, title: "Pantry walk", createdAt: stamp, items: items.enumerated().map { index, entry in
            .init(id: String(format: "00000000-0000-4000-8000-%012d", index), name: entry.0, quantity: entry.1, date: entry.2)
        })
    }

    private func write(_ request: CaptureManifest, to dir: URL, name: String = "pantry.supvanmanifest.json") throws -> URL {
        let url = dir.appendingPathComponent(name)
        try request.encoded().write(to: url)
        return url
    }

    func testReviewThenStageQueuesExactCopiesAndRemembersIt() async throws {
        let dir = try directory()
        let file = try write(try request(), to: dir)
        let app = AppModel(persist: false)
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir))
        model.load(url: file)
        XCTAssertEqual(model.phase, .review)
        XCTAssertEqual(model.request?.totalLabels, 5)
        XCTAssertTrue(model.canStage)
        XCTAssertEqual(app.pending.count, 0, "opening a request stages nothing")

        let note = try await model.stage { labels, tape in app.add(rendered: labels, requiredTape: tape) }
        XCTAssertNil(note)
        XCTAssertEqual(app.pending.map(\.displayName), ["Smoked Paprika", "007 Bond Spice"])
        XCTAssertEqual(app.pending.map(\.copies), [2, 3])
        XCTAssertEqual(app.pending.first?.requiredTape, .continuous)
        XCTAssertEqual(app.estimate.labels, 5)
        XCTAssertFalse(app.busy, "staging never starts a print")

        // A relaunch: the same file is now a repeat and is held back until asked for again.
        let relaunched = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir))
        relaunched.load(url: file)
        XCTAssertTrue(relaunched.blockedAsRepeat)
        XCTAssertFalse(relaunched.canStage)
        XCTAssertNotNil(relaunched.stagedBeforeText)
        do {
            _ = try await relaunched.stage { _, _ in XCTFail("a repeat must not stage") }
            XCTFail("expected the repeat to be refused")
        } catch { XCTAssertTrue(String(describing: error).contains("already staged")) }
        relaunched.stageAgain = true
        XCTAssertTrue(relaunched.canStage)
        _ = try await relaunched.stage { labels, tape in app.add(rendered: labels, requiredTape: tape) }
        XCTAssertEqual(app.pending.count, 4)
    }

    func testAnEditedRequestWarnsButStages() async throws {
        let dir = try directory()
        let ledger = CaptureManifestLedger(directory: dir)
        try ledger.record(try request(), labels: 5)
        let edited = try request([("Smoked Paprika", 4, "2027-03-01")])
        let model = PhoneCaptureModel(ledger: ledger)
        model.load(data: edited.encoded(), fileName: "edited.json")
        XCTAssertTrue(model.canStage)
        XCTAssertTrue(model.stagedBeforeText?.contains("differs") == true, model.stagedBeforeText ?? "nil")
    }

    func testBadFilesFailWithAReasonAndLeaveTheQueueAlone() throws {
        let dir = try directory()
        let app = AppModel(persist: false)
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir))

        let tampered = String(decoding: try request().encoded(), as: UTF8.self).replacingOccurrences(of: "\"quantity\": 2", with: "\"quantity\": 9")
        model.load(data: Data(tampered.utf8), fileName: "tampered.json")
        guard case .failed(let reason) = model.phase else { return XCTFail("expected failure") }
        XCTAssertTrue(reason.contains("changed after it was exported"), reason)
        XCTAssertNil(model.request)

        let big = dir.appendingPathComponent("big.txt")
        try Data(repeating: 0x61, count: CaptureManifest.Limits.maxFileBytes + 10).write(to: big)
        model.load(url: big)
        guard case .failed(let tooBig) = model.phase else { return XCTFail("expected failure") }
        XCTAssertTrue(tooBig.contains("KiB"), tooBig)

        model.load(url: dir.appendingPathComponent("missing.json"))
        guard case .failed = model.phase else { return XCTFail("expected failure") }
        XCTAssertEqual(app.pending.count, 0)
    }

    func testSelectedItemsAreWrittenAsInboxRequestsOnceAndNeverOverwritten() throws {
        let dir = try directory()
        let folder = dir.appendingPathComponent("requests", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let app = AppModel(persist: false)
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir))
        let manifest = try request()
        model.load(data: manifest.encoded(), fileName: "m.json")
        XCTAssertEqual(model.selectedItemCount, 2, "nothing selected means every item")

        model.selection = [manifest.items[1].id]
        XCTAssertEqual(model.selectedItemCount, 1)
        let first = try model.writeInboxRequests(to: folder)
        XCTAssertEqual(first.written, [manifest.items[1].id])
        let name = "\(manifest.items[1].id).supvanrequest"
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [name])
        let written = try Data(contentsOf: folder.appendingPathComponent(name))
        XCTAssertEqual(written, manifest.items[1].inboxRequestJSON(requester: "Pantry walk"))

        // Sending everything later: the first is the same request and is left alone.
        model.selection = []
        let second = try model.writeInboxRequests(to: folder)
        XCTAssertEqual(second.alreadyThere, [manifest.items[1].id])
        XCTAssertEqual(second.written, [manifest.items[0].id])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 2)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), written)

        // The same item edited later has the same id but different content: the folder keeps the first.
        let edited = try CaptureManifest(id: id, title: "Pantry walk", createdAt: stamp, items: [
            .init(id: manifest.items[1].id, name: "007 Bond Spice", quantity: 9)])
        model.load(data: edited.encoded(), fileName: "edited.json")
        let third = try model.writeInboxRequests(to: folder)
        XCTAssertEqual(third.differing, [manifest.items[1].id])
        XCTAssertTrue(third.written.isEmpty)
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name)), written)
        XCTAssertTrue(third.summary.contains("not replaced"))

        XCTAssertThrowsError(try model.writeInboxRequests(to: dir.appendingPathComponent("missing")))
        XCTAssertEqual(app.pending.count, 0, "writing requests queues and prints nothing")
        XCTAssertFalse(app.busy)
    }

    func testATypedListOpensLikeAnyOtherRequestAndSaysWhatItMerged() throws {
        let dir = try directory()
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir), now: { Date(timeIntervalSince1970: 1_796_581_800) })
        model.load(data: Data("Salt, 2\nsalt\nOregano x3\n".utf8), fileName: "Spices.txt")
        XCTAssertEqual(model.phase, .review)
        XCTAssertEqual(model.request?.title, "Spices")
        XCTAssertEqual(model.request?.items.map(\.quantity), [3, 3])
        XCTAssertEqual(model.notices.count, 1)
    }

    func testFixedLengthAppliesToEveryLabel() async throws {
        let dir = try directory()
        let app = AppModel(persist: false)
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: dir))
        model.load(data: try request().encoded(), fileName: "r.json")
        model.lengthChoice = .fixed
        model.fixedLengthMM = 60
        _ = try await model.stage { labels, tape in app.add(rendered: labels, requiredTape: tape) }
        XCTAssertEqual(app.pending.map(\.image.width), [60 * dotsPerMM, 60 * dotsPerMM])
    }

    func testTimesAreShownLocalWithAZoneAnd24Hours() throws {
        let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: try directory()))
        model.load(data: try request().encoded(), fileName: "r.json")
        let text = try XCTUnwrap(model.createdText)
        XCTAssertNotNil(text.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2} \S+$"#, options: .regularExpression), text)
    }

    func testDroppedJSONRoutesByContentNotByExtension() throws {
        let dir = try directory()
        let requestFile = try write(try request(), to: dir)
        let template = dir.appendingPathComponent("label.json")
        try Data("{\"name\":\"t\",\"lengthMM\":30,\"elements\":[]}".utf8).write(to: template)
        XCTAssertTrue(AppModel.isCaptureManifestFile(requestFile))
        XCTAssertFalse(AppModel.isCaptureManifestFile(template))

        let app = AppModel(persist: false)
        app.open([requestFile])
        XCTAssertEqual(app.phoneCapture?.file, requestFile)
        XCTAssertNil(app.pendingTemplate)
        XCTAssertEqual(app.workspacePage, .queue)

        let other = AppModel(persist: false)
        other.open([template])
        XCTAssertNil(other.phoneCapture)
        XCTAssertEqual(other.pendingTemplate, template.path)
    }

    func testTheMenuOpensTheStartPageAndTheCapturePageShipsInTheApp() throws {
        let app = AppModel(persist: false)
        app.openPhoneCapture()
        XCTAssertNotNil(app.phoneCapture)
        XCTAssertNil(app.phoneCapture?.file)
        let page = String(decoding: try PhoneCaptureModel.capturePageData(), as: UTF8.self)
        XCTAssertTrue(page.contains("supvan-capture-page"))
        XCTAssertTrue(page.contains("Share or save file"))
    }
}
#endif
