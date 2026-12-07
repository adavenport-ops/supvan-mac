import XCTest
@testable import SupvanCore
@testable import SupvanLabels
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Fixture-only: invented requests in temporary directories and an injected clock. Nothing here
/// prints, connects to a printer, reads a real folder or touches a real ledger.
final class RequestInboxTests: XCTestCase {
    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Date
        init(_ start: Date) { value = start }
        var now: Date { lock.lock(); defer { lock.unlock() }; return value }
        func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
        func set(_ date: Date) { lock.lock(); value = date; lock.unlock() }
    }

    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)

    private func directory(_ name: String = "support") throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-requests-\(UUID().uuidString)/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        return url
    }

    private struct Rig {
        let support: URL
        let folder: URL
        let clock: Clock
        var inbox: RequestInbox { RequestInbox(store: RequestInboxStore(directory: support), now: { [clock] in clock.now }) }
        func watcher() -> RequestFolderWatcher { RequestFolderWatcher(inbox: inbox, now: { [clock] in clock.now }) }
        var ledger: RequestInboxLedger { get throws { try RequestInboxStore(directory: support).load() } }

        /// Write a file whose modification time is `age` seconds before the rig's clock.
        @discardableResult
        func put(_ content: String, as name: String, age: TimeInterval = 3600) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(content.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: clock.now.addingTimeInterval(-age)], ofItemAtPath: url.path)
            return url
        }
    }

    private func rig() throws -> Rig {
        let support = try directory("support")
        let folder = try directory("requests")
        return Rig(support: support, folder: folder, clock: Clock(epoch))
    }

    private func request(_ text: String = "Red lentils", id: String? = nil, copies: Int = 1) -> LabelRequest {
        LabelRequest(id: id, requester: "Sam", text: text, copies: copies)
    }

    private func json(_ text: String = "Red lentils", id: String? = nil, copies: Int = 1) -> String {
        let idPart = id.map { "\"id\":\"\($0)\"," } ?? ""
        return "{\"version\":1,\(idPart)\"text\":\"\(text)\",\"copies\":\(copies)}"
    }

    // MARK: Ledger: idempotency and decisions

    func testTheSameRequestTwiceIsOneRequest() throws {
        let rig = try rig()
        let first = try rig.inbox.submit(request(id: "a"), source: .shortcut)
        guard case .queued(let entry) = first else { return XCTFail("\(first)") }
        let second = try rig.inbox.submit(request(id: "a"), source: .shortcut)
        XCTAssertEqual(second, .duplicate(entry))
        XCTAssertEqual(try rig.ledger.pending.count, 1)
    }

    func testDuplicatesAreRecognisedAfterARestart() throws {
        let rig = try rig()
        _ = try rig.inbox.submit(request(id: "a"), source: .shortcut)
        // A fresh inbox over the same directory is what a relaunch looks like.
        guard case .duplicate = try RequestInbox(store: RequestInboxStore(directory: rig.support)).submit(request(id: "a"), source: .shortcut) else {
            return XCTFail("a relaunch must not forget what it has seen")
        }
        XCTAssertEqual(try rig.ledger.entries.count, 1)
    }

    func testAnIDReusedForADifferentLabelIsAConflictAndTheFirstStands() throws {
        let rig = try rig()
        guard case .queued(let original) = try rig.inbox.submit(request("Flour", id: "a"), source: .shortcut) else { return XCTFail() }
        guard case .conflict(let existing, let reason) = try rig.inbox.submit(request("Sugar", id: "a"), source: .shortcut) else { return XCTFail() }
        XCTAssertEqual(existing, original)
        XCTAssertTrue(reason.contains("already used"))
        XCTAssertEqual(try rig.ledger.entries.count, 1)
        XCTAssertEqual(try rig.ledger.entries["id:a"]?.request?.text, "Flour")
    }

    func testTheSameLabelWithoutAnIDWhileItWaitsIsOneRequestButAfterADecisionItIsNew() throws {
        let rig = try rig()
        guard case .queued(let first) = try rig.inbox.submit(request("Flour"), source: .shortcut) else { return XCTFail() }
        guard case .duplicate = try rig.inbox.submit(request("Flour"), source: .shortcut) else { return XCTFail("same label still waiting") }
        try rig.inbox.decide(key: first.key, .declined)
        guard case .queued(let again) = try rig.inbox.submit(request("Flour"), source: .shortcut) else { return XCTFail("a deliberate repeat is a new request") }
        XCTAssertNotEqual(again.key, first.key)
    }

    func testDifferentIDsForTheSameLabelAreSeparateRequests() throws {
        let rig = try rig()
        _ = try rig.inbox.submit(request("Flour", id: "a"), source: .shortcut)
        guard case .queued = try rig.inbox.submit(request("Flour", id: "b"), source: .shortcut) else { return XCTFail() }
        XCTAssertEqual(try rig.ledger.pending.count, 2)
    }

    func testAPendingRequestIsDecidedExactlyOnce() throws {
        let rig = try rig()
        guard case .queued(let entry) = try rig.inbox.submit(request(id: "a"), source: .shortcut) else { return XCTFail() }
        let staged = try rig.inbox.decide(key: entry.key, .staged, expectedProof: entry.proofDigest)
        XCTAssertEqual(staged.disposition, .staged)
        XCTAssertNotNil(staged.decidedAt)
        XCTAssertThrowsError(try rig.inbox.decide(key: entry.key, .staged)) { XCTAssertEqual($0 as? InboxError, .notPending(.staged)) }
        XCTAssertThrowsError(try rig.inbox.decide(key: entry.key, .declined)) { XCTAssertEqual($0 as? InboxError, .notPending(.staged)) }
        XCTAssertThrowsError(try rig.inbox.decide(key: "id:nothing", .staged)) { XCTAssertEqual($0 as? InboxError, .notFound) }
    }

    func testStagingRefusesAProofThatNoLongerMatches() throws {
        let rig = try rig()
        guard case .queued(let entry) = try rig.inbox.submit(request(id: "a"), source: .shortcut) else { return XCTFail() }
        XCTAssertThrowsError(try rig.inbox.decide(key: entry.key, .staged, expectedProof: String(repeating: "0", count: 64))) {
            XCTAssertEqual($0 as? InboxError, .proofChanged)
        }
        XCTAssertTrue(try XCTUnwrap(rig.ledger.entries[entry.key]).isPending, "a refused approval changes nothing")
    }

    func testConcurrentDecisionsStageARequestOnce() throws {
        let rig = try rig()
        guard case .queued(let entry) = try rig.inbox.submit(request(id: "a"), source: .shortcut) else { return XCTFail() }
        let inbox = rig.inbox
        let wins = NSLock()
        var count = 0
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            if (try? inbox.decide(key: entry.key, .staged)) != nil { wins.lock(); count += 1; wins.unlock() }
        }
        XCTAssertEqual(count, 1)
    }

    func testADamagedLedgerIsNeverOverwritten() throws {
        let rig = try rig()
        let bytes = Data("{not a ledger".utf8)
        try bytes.write(to: rig.support.appendingPathComponent(RequestInboxStore.fileName))
        XCTAssertThrowsError(try rig.inbox.submit(request(), source: .shortcut)) { XCTAssertTrue(($0 as? InboxError).map { "\($0)".contains("damaged") } ?? false) }
        XCTAssertEqual(try Data(contentsOf: rig.support.appendingPathComponent(RequestInboxStore.fileName)), bytes)
    }

    func testARequestThatCannotBeDrawnIsNeverRecorded() throws {
        let rig = try rig()
        XCTAssertThrowsError(try rig.inbox.submit(LabelRequest(text: "A", icon: "no-such-icon"), source: .shortcut))
        XCTAssertThrowsError(try rig.inbox.submit(LabelRequest(text: "A", copies: 0), source: .shortcut))
        XCTAssertTrue(try rig.ledger.entries.isEmpty)
    }

    func testOldDecisionsAreForgottenButPendingRequestsAreNot() throws {
        let rig = try rig()
        guard case .queued(let keep) = try rig.inbox.submit(request("Keep", id: "keep"), source: .shortcut) else { return XCTFail() }
        try rig.inbox.store.update { ledger in
            for n in 0..<(RequestInboxLedger.decidedLimit + 20) {
                var e = ledger.entries[keep.key]!
                e = InboxEntry(key: "id:old-\(n)", source: .shortcut, fileName: nil, fileDigest: nil, contentDigest: "d\(n)", requestID: nil,
                               requester: nil, request: keep.request, summary: "old", lengthMM: 20, copies: 1, proofDigest: nil, warnings: [],
                               folderID: nil, sourceMissing: false, firstSeenAt: epoch, decidedAt: epoch.addingTimeInterval(Double(n)), disposition: .declined)
                ledger.entries[e.key] = e
            }
        }
        let ledger = try rig.ledger
        XCTAssertEqual(ledger.entries.values.filter(\.isDecided).count, RequestInboxLedger.decidedLimit)
        XCTAssertNotNil(ledger.entries[keep.key], "a request nobody has decided is never pruned")
        XCTAssertNil(ledger.entries["id:old-0"], "the oldest decision goes first")
    }

    // MARK: Folder: ingest, duplicates, moves

    func testAFinishedFileBecomesOnePendingRequestAndRescansAddNothing() throws {
        let rig = try rig()
        try rig.put(json(id: "a"), as: "lentils.supvanrequest")
        let watcher = rig.watcher()
        let first = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(first.added.count, 1)
        XCTAssertEqual(first.added.first?.disposition, .pending)
        XCTAssertEqual(first.added.first?.fileName, "lentils.supvanrequest")
        let second = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(second.added.isEmpty)
        XCTAssertEqual(try rig.ledger.entries.count, 1)
    }

    func testARelaunchDoesNotRecordTheSameFilesAgain() throws {
        let rig = try rig()
        try rig.put(json(id: "a"), as: "a.supvanrequest")
        try rig.put(json("Sugar"), as: "b.supvanrequest")
        XCTAssertEqual(rig.watcher().scan(folder: rig.folder, folderID: "F").added.count, 2)
        let relaunched = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(relaunched.added.isEmpty)
        XCTAssertEqual(relaunched.duplicates, 2)
        XCTAssertEqual(try rig.ledger.pending.count, 2)
    }

    func testADecisionSurvivesTheSameFileBeingDroppedAgain() throws {
        let rig = try rig()
        let url = try rig.put(json(id: "a"), as: "a.supvanrequest")
        let entry = try XCTUnwrap(rig.watcher().scan(folder: rig.folder, folderID: "F").added.first)
        try rig.inbox.decide(key: entry.key, .declined)
        try FileManager.default.removeItem(at: url)
        try rig.put(json(id: "a"), as: "a.supvanrequest")                   // saved again
        try rig.put(json(id: "a"), as: "a copy.supvanrequest")              // copied by Finder
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(try rig.ledger.entries["id:a"]?.disposition, .declined, "reimporting does not reopen a declined request")
        XCTAssertEqual(try rig.ledger.entries.count, 1)
    }

    func testACopyUnderAnotherNameIsNotASecondRequest() throws {
        let rig = try rig()
        try rig.put(json("Flour"), as: "flour.supvanrequest")
        try rig.put(json("Flour"), as: "flour (1).supvanrequest")
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(report.added.count, 1)
        XCTAssertEqual(report.duplicates, 1)
        XCTAssertEqual(try rig.ledger.pending.count, 1)
    }

    func testARenamedFileKeepsItsPendingRequestAndFollowsTheNewName() throws {
        let rig = try rig()
        let url = try rig.put(json("Flour"), as: "flour.supvanrequest")
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        try FileManager.default.moveItem(at: url, to: rig.folder.appendingPathComponent("renamed.supvanrequest"))
        let report = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.added.isEmpty)
        let pending = try rig.ledger.pending
        XCTAssertEqual(pending.count, 1)
        XCTAssertEqual(pending.first?.fileName, "renamed.supvanrequest")
        XCTAssertEqual(pending.first?.sourceMissing, false)
    }

    func testARequestMovedOutOfTheFolderStaysReviewableAndIsFlagged() throws {
        let rig = try rig()
        let url = try rig.put(json("Flour"), as: "flour.supvanrequest")
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        let elsewhere = try directory("archive").appendingPathComponent("flour.supvanrequest")
        try FileManager.default.moveItem(at: url, to: elsewhere)
        _ = watcher.scan(folder: rig.folder, folderID: "F")
        let entry = try XCTUnwrap(rig.ledger.pending.first)
        XCTAssertTrue(entry.sourceMissing)
        XCTAssertTrue(entry.isPending, "moving the file does not decide anything")
        // Moved back: the same request, no duplicate.
        try FileManager.default.moveItem(at: elsewhere, to: rig.folder.appendingPathComponent("flour.supvanrequest"))
        let back = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(back.added.isEmpty)
        XCTAssertEqual(try rig.ledger.pending.count, 1)
        XCTAssertEqual(try rig.ledger.pending.first?.sourceMissing, false)
    }

    func testAFileEditedUnderAnIDAlreadyUsedCannotChangeTheRequestBeingReviewed() throws {
        let rig = try rig()
        let url = try rig.put(json("Flour", id: "a"), as: "a.supvanrequest")
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        try FileManager.default.removeItem(at: url)
        try rig.put(json("Sugar", id: "a"), as: "a.supvanrequest")
        let report = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(report.conflicts.count, 1)
        XCTAssertEqual(try rig.ledger.entries["id:a"]?.request?.text, "Flour")
        XCTAssertTrue(try XCTUnwrap(rig.ledger.entries["id:a"]).isPending)
        // And the refused edit is not judged again on every scan.
        XCTAssertTrue(watcher.scan(folder: rig.folder, folderID: "F").conflicts.isEmpty)
    }

    func testAnEditedFileWithNewContentAndNoIDIsANewRequest() throws {
        let rig = try rig()
        let url = try rig.put(json("Flour"), as: "a.supvanrequest")
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        try FileManager.default.removeItem(at: url)
        try rig.put(json("Sugar"), as: "a.supvanrequest")
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        XCTAssertEqual(try rig.ledger.pending.count, 2)
    }

    // MARK: Folder: partial and unsuitable files

    func testAFileStillBeingWrittenWaitsAndIsNotJudged() throws {
        let rig = try rig()
        try rig.put(#"{"version":1,"text":"Red len"#, as: "slow.supvanrequest", age: 0.2)
        let watcher = rig.watcher()
        let first = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(first.waiting, ["slow.supvanrequest"])
        XCTAssertTrue(first.rejected.isEmpty)
        XCTAssertTrue(try rig.ledger.entries.isEmpty, "a half-written file leaves no trace")

        // The writer finishes within the settle window: still waiting, still nothing recorded.
        try rig.put(json("Red lentils"), as: "slow.supvanrequest", age: 0.1)
        rig.clock.advance(1)
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").waiting, ["slow.supvanrequest"])
        XCTAssertTrue(try rig.ledger.entries.isEmpty)

        // Quiet for long enough: it is read, and it is the finished version.
        rig.clock.advance(Self.settle + 1)
        let done = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(done.added.map(\.summary), ["Red lentils"])
        XCTAssertTrue(done.rejected.isEmpty)
    }

    private static var settle: TimeInterval { RequestFolderWatcher.settleSeconds }

    func testATruncatedFileThatStopsChangingIsRejectedOnceAndTheFinishedVersionStillWorks() throws {
        let rig = try rig()
        try rig.put(#"{"version":1,"text":"Red len"#, as: "stalled.supvanrequest", age: 0.2)
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").waiting.count, 1)
        rig.clock.advance(Self.settle + 1)                       // unchanged since the last look, and past the settle window
        let rejected = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(rejected.rejected.count, 1)
        XCTAssertEqual(rejected.rejected.first?.reason, LabelRequestError.notJSON.description)
        XCTAssertTrue(watcher.scan(folder: rig.folder, folderID: "F").rejected.isEmpty, "the same bytes are not judged twice")
        XCTAssertEqual(try rig.ledger.rejected.count, 1)

        try rig.put(json("Red lentils"), as: "stalled.supvanrequest", age: 0.1)   // the writer comes back and finishes
        rig.clock.advance(1)
        _ = watcher.scan(folder: rig.folder, folderID: "F")
        rig.clock.advance(Self.settle + 1)
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1, "new bytes are a fresh decision")
    }

    func testAnAlreadyOldFileIsTrustedWithoutASecondLook() throws {
        let rig = try rig()
        try rig.put(json(), as: "old.supvanrequest", age: RequestFolderWatcher.quietSeconds + 5)
        XCTAssertEqual(rig.watcher().scan(folder: rig.folder, folderID: "F").added.count, 1)
    }

    func testEmptyHiddenAndTemporaryFilesAreLeftAlone() throws {
        let rig = try rig()
        try rig.put("", as: "empty.supvanrequest")
        try rig.put(json("A"), as: ".hidden.supvanrequest")
        try rig.put(json("B"), as: "draft.supvanrequest.tmp")
        try rig.put(json("C"), as: ".draft.supvanrequest.icloud")
        try rig.put(json("D"), as: "~lock.supvanrequest")
        try rig.put(json("E"), as: "notes.txt")
        try rig.put(json("F"), as: "request.json")
        try rig.put(json("G"), as: ".supvanrequest")
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(report.waiting, ["empty.supvanrequest"])
        XCTAssertTrue(try rig.ledger.entries.isEmpty)
    }

    func testTheExtensionMatchIgnoresCase() throws {
        let rig = try rig()
        try rig.put(json(), as: "Shouty.SUPVANREQUEST")
        XCTAssertEqual(rig.watcher().scan(folder: rig.folder, folderID: "F").added.count, 1)
    }

    func testAnOversizeFileIsSkippedWithoutBeingReadIntoTheLedger() throws {
        let rig = try rig()
        let big = #"{"version":1,"text":"A","requester":""# + String(repeating: "x", count: LabelRequest.maxBytes) + #""}"#
        try rig.put(big, as: "big.supvanrequest")
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(report.skipped.map(\.fileName), ["big.supvanrequest"])
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertTrue(try rig.ledger.entries.isEmpty)
    }

    func testALinkIsNeverFollowed() throws {
        let rig = try rig()
        let outside = try directory("outside")
        let target = outside.appendingPathComponent("secret.supvanrequest")
        try Data(json("Leaked").utf8).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: epoch.addingTimeInterval(-3600)], ofItemAtPath: target.path)
        try FileManager.default.createSymbolicLink(at: rig.folder.appendingPathComponent("link.supvanrequest"), withDestinationURL: target)
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertEqual(report.skipped.map(\.fileName), ["link.supvanrequest"])
        XCTAssertTrue(try rig.ledger.entries.isEmpty)
    }

    func testFoldersAreNotDescendedAndTheProofsFolderIsNeverRead() throws {
        let rig = try rig()
        let inner = rig.folder.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        try Data(json("Nested").utf8).write(to: inner.appendingPathComponent("a.supvanrequest"))
        let proofs = rig.folder.appendingPathComponent(RequestFolderWatcher.proofsFolderName, isDirectory: true)
        try FileManager.default.createDirectory(at: proofs, withIntermediateDirectories: true)
        try Data(json("Echo").utf8).write(to: proofs.appendingPathComponent("a.supvanrequest"))
        try FileManager.default.createDirectory(at: rig.folder.appendingPathComponent("folder.supvanrequest"), withIntermediateDirectories: true)
        XCTAssertTrue(rig.watcher().scan(folder: rig.folder, folderID: "F").added.isEmpty)
    }

    func testAScanLooksAtABoundedNumberOfFiles() throws {
        let rig = try rig()
        let limit = RequestFolderWatcher.maxEntriesPerScan
        for n in 0..<(limit + 5) { try rig.put(json("L\(n)"), as: String(format: "r%04d.supvanrequest", n)) }
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertTrue(report.truncated)
        XCTAssertEqual(report.added.count, limit)
    }

    // MARK: Folder: revoked, missing, replaced

    func testAMissingFolderIsReportedAndNothingIsLost() throws {
        let rig = try rig()
        try rig.put(json("Flour"), as: "a.supvanrequest")
        let watcher = rig.watcher()
        XCTAssertEqual(watcher.scan(folder: rig.folder, folderID: "F").added.count, 1)
        try FileManager.default.removeItem(at: rig.folder)
        let report = watcher.scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(report.folderProblem, .missing)
        XCTAssertTrue(report.added.isEmpty)
        let pending = try rig.ledger.pending
        XCTAssertEqual(pending.count, 1, "an unreachable folder does not discard or decide anything")
        XCTAssertFalse(pending[0].sourceMissing, "and does not claim the file was moved")
    }

    func testAFolderReplacedByAFileIsReported() throws {
        let rig = try rig()
        try FileManager.default.removeItem(at: rig.folder)
        try Data("x".utf8).write(to: rig.folder)
        XCTAssertEqual(rig.watcher().scan(folder: rig.folder, folderID: "F").folderProblem, .notADirectory)
    }

    func testAFolderThatCannotBeReadIsReported() throws {
        try XCTSkipIf(getuid() == 0, "root bypasses permissions")
        let rig = try rig()
        try rig.put(json("Flour"), as: "a.supvanrequest")
        XCTAssertEqual(chmod(rig.folder.path, 0o000), 0)
        defer { _ = chmod(rig.folder.path, 0o755) }
        let report = rig.watcher().scan(folder: rig.folder, folderID: "F")
        XCTAssertEqual(report.folderProblem, .noPermission)
        XCTAssertTrue(report.added.isEmpty)
        XCTAssertTrue(try rig.ledger.entries.isEmpty)
    }

    func testAFileInTheBinCountsAsMissing() throws {
        let rig = try rig()
        let bin = rig.folder.appendingPathComponent(".Trash/requests", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try rig.put(json("Flour"), as: "a.supvanrequest")
        XCTAssertEqual(rig.watcher().scan(folder: bin, folderID: "F").folderProblem, .missing)
    }

    func testChangingFolderSetsPendingRequestsAsideAndTheyReturnWhenTheirFilesAreFoundAgain() throws {
        let rig = try rig()
        try rig.put(json("Flour"), as: "a.supvanrequest")
        let watcher = rig.watcher()
        let entry = try XCTUnwrap(watcher.scan(folder: rig.folder, folderID: "F1").added.first)
        XCTAssertEqual(try rig.inbox.withdrawFolderRequests(keeping: "F2", reason: "The request folder was changed."), 1)
        XCTAssertEqual(try rig.ledger.entries[entry.key]?.disposition, .withdrawn(reason: "The request folder was changed."))
        XCTAssertTrue(try rig.ledger.pending.isEmpty)
        XCTAssertThrowsError(try rig.inbox.decide(key: entry.key, .staged)) // a withdrawn request is not approvable

        // The same file turns up in the new folder: it was never decided, so it is reviewable again, once.
        let revived = watcher.scan(folder: rig.folder, folderID: "F2")
        XCTAssertEqual(revived.added.map(\.key), [entry.key])
        XCTAssertEqual(try rig.ledger.pending.first?.folderID, "F2")
        XCTAssertEqual(try rig.ledger.entries.count, 1)
    }

    func testWithdrawingLeavesShortcutRequestsAndDecisionsAlone() throws {
        let rig = try rig()
        _ = try rig.inbox.submit(request("Flour", id: "s"), source: .shortcut)
        try rig.put(json("Sugar"), as: "a.supvanrequest")
        let folderEntry = try XCTUnwrap(rig.watcher().scan(folder: rig.folder, folderID: "F").added.first)
        try rig.inbox.decide(key: folderEntry.key, .declined)
        XCTAssertEqual(try rig.inbox.withdrawFolderRequests(keeping: nil, reason: "x"), 0)
        XCTAssertEqual(try rig.ledger.pending.map(\.key), ["id:s"])
    }

    // MARK: Proofs written back

    func testProofsAreWrittenWithSafeNamesInsideTheProofsFolderOnly() throws {
        let rig = try rig()
        try rig.put(json("Flour", id: "Pantry.0042"), as: "a.supvanrequest")
        let entry = try XCTUnwrap(rig.watcher().scan(folder: rig.folder, folderID: "F").added.first)
        let outbox = RequestProofOutbox(folder: rig.folder)
        XCTAssertNil(outbox.write(entry, now: epoch))
        let proofs = rig.folder.appendingPathComponent("Proofs")
        let names = try FileManager.default.contentsOfDirectory(atPath: proofs.path).sorted()
        XCTAssertEqual(names.count, 2)
        XCTAssertTrue(names.allSatisfy { $0.range(of: "^[a-z0-9._-]+$", options: .regularExpression) != nil }, "\(names)")
        let png = try Data(contentsOf: proofs.appendingPathComponent(names.first { $0.hasSuffix(".png") }!))
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let status = try JSONDecoder().decode(RequestProofOutbox.Status.self, from: Data(contentsOf: proofs.appendingPathComponent(names.first { $0.hasSuffix(".status.json") }!)))
        XCTAssertEqual(status.status, "waiting-for-review")
        XCTAssertEqual(status.id, "Pantry.0042")
        XCTAssertEqual(status.proofDigest, entry.proofDigest)
        // Nothing but Proofs/ was added to the folder, and Proofs/ is not read back in.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).sorted(), ["Proofs", "a.supvanrequest"])
        XCTAssertTrue(rig.watcher().scan(folder: rig.folder, folderID: "F").added.isEmpty)
    }

    func testTheStatusFileFollowsTheDecision() throws {
        let rig = try rig()
        let entry: InboxEntry
        guard case .queued(let queued) = try rig.inbox.submit(request("Flour", id: "a"), source: .folder, fileName: "a.supvanrequest", fileDigest: "d", folderID: "F") else { return XCTFail() }
        entry = queued
        let outbox = RequestProofOutbox(folder: rig.folder)
        let staged = try rig.inbox.decide(key: entry.key, .staged)
        XCTAssertNil(outbox.write(staged))
        let proofs = rig.folder.appendingPathComponent("Proofs")
        let statusName = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: proofs.path).first { $0.hasSuffix(".status.json") })
        let status = try JSONDecoder().decode(RequestProofOutbox.Status.self, from: Data(contentsOf: proofs.appendingPathComponent(statusName)))
        XCTAssertEqual(status.status, "added-to-queue")
    }

    func testProofsAreNotWrittenThroughALinkInPlaceOfTheProofsFolder() throws {
        let rig = try rig()
        let outside = try directory("elsewhere")
        try FileManager.default.createSymbolicLink(at: rig.folder.appendingPathComponent("Proofs"), withDestinationURL: outside)
        guard case .queued(let entry) = try rig.inbox.submit(request("Flour", id: "a"), source: .folder, fileName: "a.supvanrequest", fileDigest: "d", folderID: "F") else { return XCTFail() }
        XCTAssertNotNil(RequestProofOutbox(folder: rig.folder).write(entry))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    func testProofNamesDoNotCollideForIDsThatDifferOnlyByCase() throws {
        let rig = try rig()
        guard case .queued(let a) = try rig.inbox.submit(request("A", id: "Abc"), source: .shortcut),
              case .queued(let b) = try rig.inbox.submit(request("B", id: "abc"), source: .shortcut) else { return XCTFail() }
        XCTAssertNotEqual(RequestProofOutbox.baseName(for: a), RequestProofOutbox.baseName(for: b))
    }
}
