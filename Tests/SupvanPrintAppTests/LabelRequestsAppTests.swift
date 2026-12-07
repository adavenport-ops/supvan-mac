#if os(macOS)
import AppIntents
import Foundation
@testable import SupvanCore
@testable import SupvanLabels
@testable import SupvanMac
@testable import SupvanPrintApp
import XCTest

/// Fixture-only: invented requests in temporary directories, isolated defaults, a private ledger and
/// the simulator. Nothing here prints, reads a real folder, or touches the real queue or Shortcuts.
@MainActor
final class LabelRequestsAppTests: XCTestCase {
    private struct Rig {
        let support: URL
        let folder: URL
        let defaults: UserDefaults
    }

    private func rig() throws -> Rig {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-request-app-\(UUID().uuidString)")
        let support = root.appendingPathComponent("support", isDirectory: true)
        let folder = root.appendingPathComponent("requests", isDirectory: true)
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = ThrowawayDefaults.suite("label-requests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let previousInbox = LabelRequestEnvironment.inbox
        LabelRequestEnvironment.inbox = RequestInbox(store: RequestInboxStore(directory: support))
        addTeardownBlock {
            LabelRequestEnvironment.inbox = previousInbox
            ThrowawayDefaults.remove(name)
            _ = chmod(folder.path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        return Rig(support: support, folder: folder, defaults: defaults)
    }

    private func app(_ rig: Rig) -> AppModel {
        let model = AppModel(persist: true, log: FrameLogFile(url: rig.support.appendingPathComponent("frames.log")),
                             store: QueueStore(directory: rig.support), printDefaults: rig.defaults,
                             reminderClient: DisabledReminderClient(), bridgeCredentialStore: InMemoryBridgeCredentialStore())
        model.forceSimulator = true
        model.statusPollIntervalNanoseconds = 3_600_000_000_000
        return model
    }

    /// An old file, so a scan reads it straight away instead of waiting for it to settle.
    @discardableResult
    private func drop(_ json: String, as name: String, in rig: Rig) throws -> URL {
        let url = rig.folder.appendingPathComponent(name)
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: url.path)
        return url
    }

    private func json(_ text: String, id: String? = nil, copies: Int = 1) -> String {
        "{\"version\":1,\(id.map { "\"id\":\"\($0)\"," } ?? "")\"text\":\"\(text)\",\"copies\":\(copies)}"
    }

    // MARK: Entry points

    func testLabelRequestsAreReachedFromNormalPlacesWithNoSetup() throws {
        let rig = try rig()
        let model = app(rig)
        XCTAssertFalse(model.showingRequestReview)
        model.showWorkspace(.designer)
        model.showRequestReview()
        XCTAssertEqual(model.workspacePage, .queue, "the review sheet opens over the Queue")
        XCTAssertTrue(model.showingRequestReview)
        XCTAssertEqual(model.windowRequest?.scene, .workspace)
        XCTAssertEqual(model.requestInbox.folder, .none, "no folder is read until a person chooses one")
        XCTAssertTrue(model.requestInbox.pending.isEmpty)

        // The same action is on the File menu, the Queue's More Actions menu and the menu bar extra.
        let sources = try ["main.swift", "Views.swift", "QuickLabel.swift"].map {
            try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
                .appendingPathComponent("../../Sources/SupvanPrintApp/\($0)").standardized)
        }
        XCTAssertTrue(sources[0].contains("Button(\"Label Requests…\") { model.showRequestReview() }"))
        XCTAssertTrue(sources[1].contains("Button(\"Label Requests…\") { m.showRequestReview() }"))
        XCTAssertTrue(sources[2].contains("RequestStatusMenuItem(inbox: app.requestInbox)"))
    }

    func testAnUnconfiguredAppStartsNothingAndWritesNothing() throws {
        let rig = try rig()
        let model = app(rig)
        model.requestInbox.startWatching()
        XCTAssertNil(rig.defaults.data(forKey: RequestInboxModel.folderKey))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.support.appendingPathComponent(RequestInboxStore.fileName).path))
    }

    func testTheInfoPlistDeclaresRequestFilesSoDoubleClickOpensThem() throws {
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Resources/App-Info.plist").standardized
        let info = try XCTUnwrap(NSDictionary(contentsOf: plist) as? [String: Any])
        let types = try XCTUnwrap(info["UTExportedTypeDeclarations"] as? [[String: Any]])
        let declared = types.first { $0["UTTypeIdentifier"] as? String == "dev.adavenport.supvan-mac.label-request" }
        let tags = (declared?["UTTypeTagSpecification"] as? [String: Any])?["public.filename-extension"] as? [String]
        XCTAssertEqual(tags, [LabelRequest.fileExtension])
        let documents = try XCTUnwrap(info["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertTrue(documents.contains { ($0["LSItemContentTypes"] as? [String])?.contains("dev.adavenport.supvan-mac.label-request") == true })
    }

    // MARK: Folder to review to queue

    func testAFolderRequestIsReviewedThenAddedToTheQueueOnceAndNothingPrints() async throws {
        let rig = try rig()
        let model = app(rig)
        await model.connect()                    // the simulator, so any print would show in the log
        XCTAssertTrue(model.simulatedConnection)
        let frames = model.logLines.count
        try drop(json("Red lentils", id: "pantry-1", copies: 2), as: "lentils.supvanrequest", in: rig)

        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        XCTAssertEqual(inbox.pending.count, 1)
        XCTAssertTrue(model.queue.isEmpty, "a received request is not queued by arriving")
        let entry = try XCTUnwrap(inbox.pending.first)
        XCTAssertEqual(entry.copies, 2)
        XCTAssertEqual(inbox.proof(for: entry)?.digest, entry.proofDigest)

        XCTAssertTrue(inbox.addToQueue(entry))
        XCTAssertEqual(model.queue.count, 1)
        let item = try XCTUnwrap(model.queue.first)
        XCTAssertEqual(item.state, .ready)
        XCTAssertEqual(item.copies, 2)
        XCTAssertEqual(item.displayName, "Red lentils")
        XCTAssertEqual(item.image, inbox.proof(for: entry)?.bitmap, "the queue holds exactly the dots that were shown")
        XCTAssertTrue(inbox.pending.isEmpty)

        // A second click, or a second window, cannot add it again.
        XCTAssertFalse(inbox.addToQueue(entry))
        XCTAssertEqual(model.queue.count, 1)
        XCTAssertTrue(inbox.problem?.contains("already added") == true, inbox.problem ?? "")

        // Nothing touched the printer: no jobs, no history, no usage, no frames.
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.progress.total, 0)
        XCTAssertNil(model.batchOutcome)
        XCTAssertTrue(model.history.isEmpty)
        XCTAssertEqual(model.printUsage, PrintUsage())
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(model.logLines.count, frames)
    }

    func testReceivingAndReviewingDoNotNeedAPrinterAtAll() async throws {
        let rig = try rig()
        let model = app(rig)
        try drop(json("Sugar"), as: "a.supvanrequest", in: rig)
        model.requestInbox.use(folder: rig.folder)
        await model.requestInbox.scanNow()
        XCTAssertFalse(model.connected)
        XCTAssertFalse(model.connecting)
        XCTAssertNil(model.printerName)
        XCTAssertTrue(model.requestInbox.addToQueue(try XCTUnwrap(model.requestInbox.pending.first)))
        XCTAssertFalse(model.connected, "adding to the queue does not connect to a printer")
        XCTAssertFalse(model.connecting)
    }

    func testDecliningStagesNothingAndAFileOpenedAgainDoesNotReopenIt() async throws {
        let rig = try rig()
        let model = app(rig)
        let url = try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        XCTAssertTrue(inbox.decline(try XCTUnwrap(inbox.pending.first)))
        XCTAssertTrue(inbox.pending.isEmpty)
        XCTAssertTrue(model.queue.isEmpty)

        // Opened by hand, dropped again, saved again, copied: still declined, still not queued.
        model.open([url])
        try drop(json("Sugar", id: "s1"), as: "again.supvanrequest", in: rig)
        await inbox.scanNow()
        XCTAssertTrue(inbox.pending.isEmpty)
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertTrue(inbox.notice?.contains("already declined") == true, inbox.notice ?? "")
        XCTAssertEqual(inbox.recent.first?.disposition, .declined)
    }

    func testDecisionsAndPendingRequestsSurviveARelaunch() async throws {
        let rig = try rig()
        let first = app(rig)
        try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        try drop(json("Flour", id: "f1"), as: "b.supvanrequest", in: rig)
        first.requestInbox.use(folder: rig.folder)
        await first.requestInbox.scanNow()
        let sugar = try XCTUnwrap(first.requestInbox.pending.first { $0.requestID == "s1" })
        XCTAssertTrue(first.requestInbox.addToQueue(sugar))

        let second = app(rig)                                   // a relaunch over the same files
        XCTAssertEqual(second.requestInbox.hasFolder, true, "the folder is remembered")
        XCTAssertEqual(second.requestInbox.pending.map(\.requestID), ["f1"])
        await second.requestInbox.scanNow()
        XCTAssertEqual(second.requestInbox.pending.map(\.requestID), ["f1"], "nothing is recorded twice")
        XCTAssertEqual(second.requestInbox.recent.map(\.disposition), [.staged])
    }

    // MARK: Folder trouble

    func testAnUnreachableFolderBlocksAddingButNotDecliningAndLosesNothing() async throws {
        let rig = try rig()
        let model = app(rig)
        try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        try drop(json("Flour", id: "f1"), as: "b.supvanrequest", in: rig)
        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        XCTAssertEqual(inbox.pending.count, 2)

        try FileManager.default.removeItem(at: rig.folder)       // revoked: the folder is gone
        await inbox.scanNow()
        guard case .unavailable(_, let problem) = inbox.folder else { return XCTFail("\(inbox.folder)") }
        XCTAssertEqual(problem, .missing)
        XCTAssertEqual(inbox.pending.count, 2, "nothing is discarded or decided by the folder disappearing")
        let sugar = try XCTUnwrap(inbox.pending.first { $0.requestID == "s1" })
        XCTAssertNotNil(inbox.addProblem(for: sugar))
        XCTAssertFalse(inbox.addToQueue(sugar))
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertTrue(inbox.problem?.contains("Reconnect") == true, inbox.problem ?? "")
        XCTAssertTrue(inbox.decline(try XCTUnwrap(inbox.pending.first { $0.requestID == "f1" })), "declining touches only this Mac's list")

        // Back again (the folder is recreated and the file restored): the same request, still one.
        try FileManager.default.createDirectory(at: rig.folder, withIntermediateDirectories: true)
        try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        await inbox.scanNow()
        XCTAssertEqual(inbox.folder, .ready(rig.folder.standardizedFileURL))
        XCTAssertEqual(inbox.pending.map(\.requestID), ["s1"])
        XCTAssertTrue(inbox.addToQueue(try XCTUnwrap(inbox.pending.first)))
        XCTAssertEqual(model.queue.count, 1)
    }

    func testAFolderThatCanNoLongerBeReadIsReportedAndNotCrashedOn() async throws {
        try XCTSkipIf(getuid() == 0, "root bypasses permissions")
        let rig = try rig()
        let model = app(rig)
        try drop(json("Sugar"), as: "a.supvanrequest", in: rig)
        model.requestInbox.use(folder: rig.folder)
        await model.requestInbox.scanNow()
        XCTAssertEqual(chmod(rig.folder.path, 0o000), 0)
        await model.requestInbox.scanNow()
        guard case .unavailable(_, let problem) = model.requestInbox.folder else { return XCTFail("\(model.requestInbox.folder)") }
        XCTAssertEqual(problem, .noPermission)
        XCTAssertEqual(model.requestInbox.pending.count, 1)
        _ = chmod(rig.folder.path, 0o755)
        await model.requestInbox.scanNow()
        XCTAssertEqual(model.requestInbox.folder, .ready(rig.folder.standardizedFileURL))
    }

    func testAMovedFolderIsFoundThroughItsBookmark() async throws {
        let rig = try rig()
        let model = app(rig)
        try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        model.requestInbox.use(folder: rig.folder)
        await model.requestInbox.scanNow()
        let moved = rig.folder.deletingLastPathComponent().appendingPathComponent("renamed-requests")
        try FileManager.default.moveItem(at: rig.folder, to: moved)
        await model.requestInbox.scanNow()
        XCTAssertEqual(model.requestInbox.folder.readyURL?.lastPathComponent, "renamed-requests")
        XCTAssertEqual(model.requestInbox.pending.map(\.requestID), ["s1"], "the same request, not a new one")
        XCTAssertEqual(model.requestInbox.pending.first?.sourceMissing, false)
    }

    func testStoppingOrChangingTheFolderSetsItsPendingRequestsAsideWithoutTouchingTheFiles() async throws {
        let rig = try rig()
        let model = app(rig)
        let url = try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        let entry = try XCTUnwrap(inbox.pending.first)

        inbox.stopUsingFolder()
        XCTAssertEqual(inbox.folder, .none)
        XCTAssertTrue(inbox.pending.isEmpty)
        XCTAssertFalse(inbox.addToQueue(entry), "a request from a folder no longer in use cannot be added")
        XCTAssertTrue(model.queue.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "stopping never deletes or edits the person's files")
        XCTAssertNil(rig.defaults.data(forKey: RequestInboxModel.folderKey))
        let before = try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).sorted()
        await inbox.scanNow()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: rig.folder.path).sorted(), before, "an unused folder is not read or written")

        // Choose the folder again: the same file is a request again, once.
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        XCTAssertEqual(inbox.pending.map(\.requestID), ["s1"])
    }

    func testAChosenFolderThatIsNotAFolderIsRefusedAndNotRemembered() throws {
        let rig = try rig()
        let model = app(rig)
        let file = rig.folder.appendingPathComponent("not-a-folder")
        try Data("x".utf8).write(to: file)
        model.requestInbox.use(folder: file)
        XCTAssertNotNil(model.requestInbox.problem)
        XCTAssertEqual(model.requestInbox.folder, .none)
        XCTAssertNil(rig.defaults.data(forKey: RequestInboxModel.folderKey))
    }

    // MARK: Partial and changed files

    func testAPartiallyWrittenFileIsNotAddedUntilItIsFinished() async throws {
        let rig = try rig()
        let model = app(rig)
        let url = rig.folder.appendingPathComponent("slow.supvanrequest")
        try Data(#"{"version":1,"text":"Red len"#.utf8).write(to: url)       // modified just now: still being saved
        model.requestInbox.use(folder: rig.folder)
        await model.requestInbox.scanNow()
        XCTAssertTrue(model.requestInbox.pending.isEmpty)
        XCTAssertTrue(model.requestInbox.unusable.isEmpty, "a half-written file is not reported as broken")
        XCTAssertEqual(model.requestInbox.lastReport?.waiting, ["slow.supvanrequest"])

        try Data(json("Red lentils").utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: url.path)
        await model.requestInbox.scanNow()
        XCTAssertEqual(model.requestInbox.pending.map(\.summary), ["Red lentils"])
    }

    func testAnEditedRequestUnderTheSameIDCannotChangeWhatIsBeingReviewed() async throws {
        let rig = try rig()
        let model = app(rig)
        let url = try drop(json("Flour", id: "a"), as: "a.supvanrequest", in: rig)
        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        let shown = try XCTUnwrap(inbox.pending.first)
        try FileManager.default.removeItem(at: url)
        try drop(json("Sugar", id: "a"), as: "a.supvanrequest", in: rig)
        await inbox.scanNow()
        XCTAssertEqual(inbox.pending.map(\.proofDigest), [shown.proofDigest])
        XCTAssertEqual(inbox.unusable.count, 1)
        XCTAssertTrue(inbox.addToQueue(try XCTUnwrap(inbox.pending.first)))
        XCTAssertEqual(model.queue.first?.displayName, "Flour")
    }

    func testARequestFileOpenedFromFinderIsReviewedNotQueuedAndOpensTheSheet() throws {
        let rig = try rig()
        let model = app(rig)
        let url = try drop(json("Sugar", id: "s1"), as: "opened.supvanrequest", in: rig)
        model.open([url])
        XCTAssertTrue(model.showingRequestReview)
        XCTAssertEqual(model.requestInbox.pending.map(\.source), [.opened])
        XCTAssertTrue(model.queue.isEmpty, "opening a request file never queues it")
        XCTAssertFalse(model.connected)

        // Opened again: still the one request.
        model.open([url])
        XCTAssertEqual(model.requestInbox.pending.count, 1)
        XCTAssertTrue(model.requestInbox.notice?.contains("already received") == true, model.requestInbox.notice ?? "")
    }

    func testABrokenOrOversizeOpenedFileIsExplainedAndRecordsNothing() throws {
        let rig = try rig()
        let model = app(rig)
        let broken = try drop(#"{"version":1,"text":"A","path":"/etc/hosts"}"#, as: "broken.supvanrequest", in: rig)
        model.open([broken])
        XCTAssertTrue(model.requestInbox.problem?.contains("path") == true, model.requestInbox.problem ?? "")
        let big = try drop(String(repeating: " ", count: LabelRequest.maxBytes + 10), as: "big.supvanrequest", in: rig)
        model.open([big])
        XCTAssertTrue(model.requestInbox.problem?.contains("limit") == true, model.requestInbox.problem ?? "")
        XCTAssertTrue(model.requestInbox.pending.isEmpty)
        XCTAssertTrue(model.queue.isEmpty)
    }

    // MARK: Proofs written back

    func testProofsAreWrittenBackOnlyInsideTheFolderAndCanBeSwitchedOff() async throws {
        let rig = try rig()
        let model = app(rig)
        try drop(json("Sugar", id: "s1"), as: "a.supvanrequest", in: rig)
        let inbox = model.requestInbox
        inbox.use(folder: rig.folder)
        await inbox.scanNow()
        try await Task.sleep(nanoseconds: 300_000_000)
        let proofs = rig.folder.appendingPathComponent("Proofs")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: proofs.path).count, 2)
        XCTAssertTrue(inbox.addToQueue(try XCTUnwrap(inbox.pending.first)))
        let statusFile = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: proofs.path).first { $0.hasSuffix(".status.json") })
        let status = try JSONDecoder().decode(RequestProofOutbox.Status.self, from: Data(contentsOf: proofs.appendingPathComponent(statusFile)))
        XCTAssertEqual(status.status, "added-to-queue")

        inbox.writesProofs = false
        try drop(json("Flour", id: "f1"), as: "b.supvanrequest", in: rig)
        await inbox.scanNow()
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: proofs.path).count, 2, "switched off: no new proof files")
    }

    // MARK: Shortcuts actions

    func testPreviewDrawsTheProofAndChangesNothing() async throws {
        let rig = try rig()
        let model = app(rig)
        let intent = PreviewLabelIntent()
        intent.text = "Red lentils"
        intent.icon = "wheat"
        _ = try await intent.perform()
        let drawn = try LabelIntentCore.preview(text: "Red lentils", icon: "wheat", qr: nil)
        XCTAssertEqual(drawn.proof, try LabelRequest(text: "Red lentils", icon: "wheat").render())
        XCTAssertEqual(Array(drawn.file.data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.support.appendingPathComponent(RequestInboxStore.fileName).path),
                       "a preview records nothing")
        XCTAssertTrue(model.queue.isEmpty)
    }

    func testLabelIdeasActionDrawsProofsAndRecordsNothing() async throws {
        let rig = try rig()
        let model = app(rig)
        let intent = SuggestLabelIdeasIntent()
        intent.details = "smoked paprika, opened today"
        intent.photo = nil
        _ = try await intent.perform()

        let label = Template(name: "Label idea", lengthMM: 50, elements: [], tape: "continuous")
        let result = try LabelIdeasIntentCore.ideas(description: "smoked paprika, opened today", photo: nil,
                                                    original: label, profile: .eSeries)
        XCTAssertFalse(result.ideas.isEmpty)
        XCTAssertLessThanOrEqual(result.ideas.count, 3)
        XCTAssertEqual(result.files.count, result.ideas.count)
        for file in result.files {
            XCTAssertEqual(Array(file.data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        }
        XCTAssertTrue(result.dialog.hasSuffix("Nothing was queued or printed."), result.dialog)
        XCTAssertTrue(result.dialog.contains(result.ideas[0].name), result.dialog)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.support.appendingPathComponent(RequestInboxStore.fileName).path),
                       "ideas record nothing")
        XCTAssertTrue(model.queue.isEmpty)

        XCTAssertThrowsError(try LabelIdeasIntentCore.ideas(description: "   ", photo: nil, original: label, profile: .eSeries),
                             "no words and no photo: ask what is being labelled")
        let empty = SuggestLabelIdeasIntent()
        empty.details = "  "
        empty.photo = nil
        do {
            _ = try await empty.perform()
            XCTFail("Siri should ask what is being labelled")
        } catch {}
    }

    func testDescribeLinkOpensDescribeALabelWithIdeasAndQueuesNothing() throws {
        let rig = try rig()
        let model = app(rig)
        model.handle(.describe(text: "  spare keys for the shed  "))
        XCTAssertEqual(model.workspacePage, .designer)
        XCTAssertEqual(model.designer.draftRequest?.ideasRequest, "spare keys for the shed")
        XCTAssertTrue(model.queue.isEmpty)

        model.designer.draftRequest = nil
        model.handle(.describe(text: ""))
        XCTAssertNotNil(model.designer.draftRequest, "an empty description opens the sheet alone")
        XCTAssertNil(model.designer.draftRequest?.ideasRequest)
    }

    func testRequestingFromShortcutsUsesTheSameValidationAndTheSameIdempotency() async throws {
        let rig = try rig()
        let model = app(rig)
        let intent = RequestLabelIntent()
        intent.text = "Red lentils"
        intent.icon = nil
        intent.qr = nil
        intent.copies = 2
        intent.requester = "Sam"
        intent.requestID = "sc-1"
        _ = try await intent.perform()
        _ = try await intent.perform()                                  // Shortcuts ran it twice
        model.requestInbox.reload()
        XCTAssertEqual(model.requestInbox.pending.count, 1)
        XCTAssertEqual(model.requestInbox.pending.first?.source, .shortcut)
        XCTAssertEqual(model.requestInbox.pending.first?.requester, "Sam")
        XCTAssertTrue(model.queue.isEmpty, "a request is never queued by being made")

        // The same request id arriving as a file is the same request.
        try drop(json("Red lentils", id: "sc-1", copies: 2), as: "same.supvanrequest", in: rig)
        model.requestInbox.use(folder: rig.folder)
        await model.requestInbox.scanNow()
        XCTAssertEqual(model.requestInbox.pending.count, 1)

        // The same id for a different label is refused, and the first request stands.
        let other = RequestLabelIntent()
        other.text = "Something else"
        other.copies = 1
        other.requestID = "sc-1"
        do { _ = try await other.perform(); XCTFail("a reused id must be refused") }
        catch let error as LabelIntentError { XCTAssertTrue(error.message.contains("already used"), error.message) }
        XCTAssertEqual(model.requestInbox.pending.first?.summary, "Red lentils")
    }

    func testShortcutsValidationMatchesTheFolderRules() async throws {
        let rig = try rig()
        _ = rig
        for (text, copies, icon) in [("", 1, nil), ("1\n2\n3\n4", 1, nil), (String(repeating: "a", count: 201), 1, nil),
                                     ("A", 0, nil), ("A", 51, nil), ("A", 1, "no-such-icon")] as [(String, Int, String?)] {
            let intent = RequestLabelIntent()
            intent.text = text
            intent.icon = icon
            intent.copies = copies
            do { _ = try await intent.perform(); XCTFail("expected a refusal for \(text.prefix(10)) \(copies) \(String(describing: icon))") }
            catch is LabelIntentError {}
            let file = LabelRequest(text: text, icon: icon, copies: copies)
            XCTAssertThrowsError(try file.validated(), "the file path refuses the same request")
        }
        XCTAssertTrue(try LabelRequestEnvironment.inbox.store.load().entries.isEmpty, "every refusal left the list empty")
        // The largest count the action offers is the largest the file path accepts.
        let largest = RequestLabelIntent()
        largest.text = "A"
        largest.copies = LabelRequest.maxCopies
        largest.requestID = "largest"
        _ = try await largest.perform()
    }

    func testThereAreFourActionsAndNoneIsAPrintOrQueueAction() {
        // Four actions, none of which names a print or queue operation. Adding one means adding it here.
        let shortcuts = SupvanPrintShortcuts.appShortcuts
        XCTAssertEqual(shortcuts.count, 4)
        let titles = [String(localized: PreviewLabelIntent.title), String(localized: RequestLabelIntent.title),
                      String(localized: SuggestLabelIdeasIntent.title), String(localized: DescribeLabelIntent.title)]
        XCTAssertEqual(titles, ["Preview Label", "Request a Label", "Suggest Label Ideas", "Describe a Label"])
        for title in titles {
            XCTAssertFalse(title.localizedCaseInsensitiveContains("print"), title)
            XCTAssertFalse(title.localizedCaseInsensitiveContains("queue"), title)
        }
    }
}

private extension RequestInboxModel.FolderState {
    var readyURL: URL? { if case .ready(let url) = self { return url } else { return nil } }
}
#endif
