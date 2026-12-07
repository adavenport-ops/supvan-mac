#if os(macOS)
import Foundation
import SupvanCore
@testable import SupvanLabels
@testable import SupvanPrintApp
import SupvanMac
import XCTest

@MainActor
final class FormStationModelTests: XCTestCase {
    private var library: PersonalTemplateLibrary!
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-form-app-\(UUID().uuidString)", isDirectory: true)
        library = PersonalTemplateLibrary(directory: directory)
        addTeardownBlock { [directory] in if let directory { try? FileManager.default.removeItem(at: directory) } }
    }

    private func save(_ id: String, as name: String? = nil, pinned: Bool = false) throws -> PersonalTemplate {
        var template = try XCTUnwrap(StarterTemplates.named(id))
        if let name { template.name = name }
        return try library.save(template, pinned: pinned)
    }

    private let jar = ["item": "Rice", "opened": "2026-12-06", "best_before": "2027-06-06"]

    private func fill(_ model: FormStationModel, _ values: [String: String]) { for (k, v) in values { model.values[k] = v } }

    func testPinnedTemplateOpensFirstAndStartsEmptyNotFromTheExample() throws {
        _ = try save("food-date")
        let pinned = try save("pantry-jar", pinned: true)
        let model = FormStationModel(library: library)
        XCTAssertEqual(model.selection, pinned.id)
        XCTAssertEqual(model.station?.fields.map(\.name), ["item", "opened", "best_before"])
        XCTAssertEqual(model.values, [:], "the example values are prompts, never prefilled")
        XCTAssertFalse(model.canStage)
        XCTAssertEqual(model.review?.fieldErrors.keys.sorted(), ["best_before", "item", "opened"])
        XCTAssertNotNil(model.proofLabel, "a draft is shown while fields are empty")
        XCTAssertNil(model.review?.label)
        XCTAssertEqual(model.choices.filter { $0.source == .personal }.map(\.id), ["my:pantry-jar", "my:food-date"])
        XCTAssertTrue(model.choices.contains { $0.id == "radio-unit-tag" && $0.source == .example })
    }

    func testStagingAddsOneReviewedLabelToTheQueueAndNothingElse() throws {
        let saved = try save("pantry-jar")
        let before = try Data(contentsOf: saved.fileURL)
        let app = AppModel(persist: false)
        let model = FormStationModel(library: library, initial: saved.id)
        fill(model, jar)
        model.copiesText = "6"
        XCTAssertTrue(model.canStage, "\(String(describing: model.review?.errors))")
        let reviewed = try XCTUnwrap(model.review?.label)
        XCTAssertTrue(model.stage { labels, tape in app.add(rendered: labels, requiredTape: tape) })
        XCTAssertEqual(app.queue.count, 1)
        let item = try XCTUnwrap(app.queue.first)
        XCTAssertEqual(item.copies, 6)
        XCTAssertEqual(item.image, reviewed.bitmap, "the queue holds exactly the dots that were reviewed")
        XCTAssertEqual(item.state, .ready, "staged, not printing")
        XCTAssertEqual(item.requiredTape, .continuous)
        XCTAssertEqual(item.displayName, "Pantry jar — Rice")
        XCTAssertTrue(item.designed)
        XCTAssertFalse(app.busy)
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), before, "the saved template is byte-identical")
        XCTAssertEqual(model.station?.template, saved.template)
    }

    func testEditsInTheFormNeverReachTheTemplate() throws {
        let saved = try save("radio-unit-tag")
        let before = try Data(contentsOf: saved.fileURL)
        let index = try Data(contentsOf: directory.appendingPathComponent("library-index.json"))
        let model = FormStationModel(library: library, initial: saved.id)
        fill(model, ["unit": "R-12", "channel": "Channel 7", "holder": "Studio B"])
        model.blankAllowed = ["holder"]
        model.copiesText = "3"
        XCTAssertEqual(model.station?.template, saved.template)
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), before)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("library-index.json")), index)
        model.select("pantry-jar")
        XCTAssertEqual(model.values, [:], "another template starts with its own empty form")
        XCTAssertEqual(model.copiesText, "1")
        XCTAssertEqual(try library.load(slug: saved.slug).template, saved.template)
    }

    func testCopiesMustBeAWholeNumberFromOneToNinetyNine() throws {
        let model = FormStationModel(library: library, initial: "pantry-jar")
        fill(model, jar)
        XCTAssertTrue(model.canStage)
        for bad in ["0", "-1", "100", "", "two", "1.5"] {
            model.copiesText = bad
            XCTAssertFalse(model.canStage, bad)
            XCTAssertEqual(model.copiesProblem, "Copies must be a whole number from 1 to 99.")
            XCTAssertFalse(model.stage { _, _ in XCTFail("must not stage \(bad)") })
        }
        model.copiesText = "99"
        XCTAssertTrue(model.canStage)
        XCTAssertNil(model.copiesProblem)
        XCTAssertEqual(model.review?.copies, 99)
    }

    func testOversizedCodeBlocksStagingUntilTheValueIsShortened() throws {
        let model = FormStationModel(library: library, initial: "radio-unit-tag")
        fill(model, ["unit": String(repeating: "r", count: 300), "channel": "c", "holder": "h"])
        XCTAssertFalse(model.canStage)
        XCTAssertTrue(try XCTUnwrap(model.review?.fieldErrors["unit"]).contains("QR code"))
        XCTAssertFalse(model.stage { _, _ in XCTFail("an unscannable code must not stage") })
        model.values["unit"] = "R-07"
        XCTAssertTrue(model.canStage)
        XCTAssertNil(model.review?.fieldErrors["unit"])
    }

    func testAmbiguousFieldNamesCannotBeFilledAndPointToTheOriginal() throws {
        let ambiguous = Template(name: "Ambiguous", lengthMM: 40, elements: [
            .text(.init(x: 4, y: 4, w: 150, h: 30, text: "{{Item}} {{item}}", size: 24)),
        ])
        let saved = try library.save(ambiguous)
        let model = FormStationModel(library: library, initial: saved.id)
        XCTAssertFalse(model.canStage)
        XCTAssertEqual(model.station?.templateProblems.count, 1)
        XCTAssertEqual(model.selection, "my:ambiguous", "the original stays selected so the form can offer to edit it")
        XCTAssertFalse(model.stage { _, _ in XCTFail("must not stage") })
    }

    func testTemplateEditedAfterReviewIsReloadedAndNotStaged() throws {
        let saved = try save("pantry-jar")
        let model = FormStationModel(library: library, initial: saved.id)
        fill(model, jar)
        model.copiesText = "4"
        var edited = saved.template
        edited.name = "Pantry jar v2"
        _ = try library.save(edited, slug: saved.slug)
        XCTAssertFalse(model.stage { _, _ in XCTFail("the proof the operator saw is out of date") })
        XCTAssertEqual(model.station?.template.name, "Pantry jar v2")
        XCTAssertEqual(model.values, jar, "typed values survive the reload")
        XCTAssertEqual(model.copiesText, "4")
        XCTAssertTrue(try XCTUnwrap(model.notice).contains("edited since you opened it"))
        var staged: [LabelBatch.Label] = []
        XCTAssertTrue(model.stage { labels, _ in staged = labels })
        XCTAssertEqual(staged.map(\.name), ["Pantry jar v2 — Rice"])
    }

    func testDeletedTemplateClosesTheFormWithAnExplanation() throws {
        let saved = try save("pantry-jar")
        let model = FormStationModel(library: library, initial: saved.id)
        fill(model, jar)
        try library.delete(slug: saved.slug)
        XCTAssertFalse(model.stage { _, _ in XCTFail("nothing to stage") })
        XCTAssertNil(model.selection)
        XCTAssertNil(model.station)
        XCTAssertTrue(try XCTUnwrap(model.notice).contains("no longer saved"))
        XCTAssertFalse(model.choices.contains { $0.id == saved.id })
    }

    func testDateRollingOverAfterReviewRequiresAFreshLook() throws {
        var template = Template(name: "Dated jar", lengthMM: 50, elements: [
            .text(.init(x: 4, y: 4, w: 380, h: 36, text: "{{item}}", size: 32)),
            .text(.init(x: 4, y: 44, w: 380, h: 36, text: "", size: 24, dateField: .init(format: .isoDate, daysOffset: 0))),
        ])
        template.tape = "die-cut"
        let saved = try library.save(template)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        var day = 6
        let clock: () -> LabelDateContext = {
            LabelDateContext(instant: calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 23, minute: 59))!, timeZone: calendar.timeZone)
        }
        let model = FormStationModel(library: library, clock: clock, initial: saved.id)
        model.values["item"] = "Soup"
        XCTAssertEqual(model.review?.automaticDates, ["Layer 2: 2026-12-06"])
        day = 7
        XCTAssertFalse(model.stage { _, _ in XCTFail("the date changed under the operator") })
        XCTAssertTrue(try XCTUnwrap(model.notice).contains("date on the label changed"))
        XCTAssertEqual(model.review?.automaticDates, ["Layer 2: 2026-12-07"])
        var tape: TapeKind?
        XCTAssertTrue(model.stage { _, kind in tape = kind })
        XCTAssertEqual(tape, .dieCut)
    }

    func testSearchFiltersTheChoices() throws {
        _ = try save("pantry-jar")
        let model = FormStationModel(library: library)
        model.query = "radio unit"
        XCTAssertEqual(model.visibleChoices.map(\.id), ["radio-unit-tag"])
        model.query = "pantry"
        XCTAssertEqual(Set(model.visibleChoices.map(\.id)), ["my:pantry-jar", "pantry-jar"])
        model.query = "zzz"
        XCTAssertTrue(model.visibleChoices.isEmpty)
    }

    func testPatchStripIsFilledPortByPortInTheSameForm() throws {
        let spec = PatchPanelStrip.Spec(ports: 6, pitchHundredthsMM: 1450)
        let saved = try library.save(try PatchPanelStrip.template(for: spec, labels: ["NAS", "Switch"]), overwrite: false)
        let model = FormStationModel(library: library, initial: saved.id)
        XCTAssertEqual(model.values, ["port_01": "NAS", "port_02": "Switch"])
        XCTAssertFalse(model.canStage, "ports 3 to 6 still need a value")
        for port in 3...6 { model.values[PatchPanelStrip.fieldName(port: port, ports: 6)] = "P\(port)" }
        XCTAssertTrue(model.canStage, "\(String(describing: model.review?.errors))")
        XCTAssertEqual(model.review?.label?.bitmap.width, model.station!.template.lengthMM * 8)
    }

    // MARK: Entry points and the route to edit the original

    func testEntryPointsOpenTheFormAndPatchStripSheets() throws {
        let app = AppModel(persist: false)
        XCTAssertNil(app.formStationRoute)
        app.workspacePage = .history
        app.openFormStation()
        XCTAssertEqual(app.formStationRoute?.kind, .fill(reference: nil))
        XCTAssertEqual(app.workspacePage, .history, "the form opens over whichever page is showing")
        XCTAssertEqual(app.windowRequest?.scene, .workspace)
        app.openFormStation(template: "my:pantry-jar")
        XCTAssertEqual(app.formStationRoute?.kind, .fill(reference: "my:pantry-jar"))
        app.openPatchPanelStrip()
        XCTAssertEqual(app.formStationRoute?.kind, .patchStrip)
    }

    func testEditingTheOriginalLeavesTheFormForTheDesignerWithoutChangingIt() throws {
        let saved = try save("pantry-jar")
        let app = AppModel(persist: false)
        app.openFormStation(template: saved.id)
        app.editFormStationOriginal(saved.id)
        XCTAssertNil(app.formStationRoute, "the form closes")
        XCTAssertEqual(app.workspacePage, .designer)
        XCTAssertEqual(app.pendingTemplate, saved.id)
        let designer = DesignerModel(templateLibrary: library)
        designer.openTemplate(saved.id)
        XCTAssertEqual(designer.template, saved.template)
        XCTAssertEqual(designer.personalTemplateSlug, saved.slug)
        XCTAssertFalse(designer.hasUnsavedChanges)
    }

    // MARK: Simulator

    func testStagedFormLabelPrintsFromTheQueueOnTheSimulatedPrinterWithTheRequestedCopies() async throws {
        let saved = try save("radio-unit-tag")
        let before = try Data(contentsOf: saved.fileURL)
        let log = directory.appendingPathComponent("frames.log")
        let suite = "form-station-queue-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppModel(persist: false, log: FrameLogFile(url: log), printDefaults: defaults)
        XCTAssertEqual(app.cutMode, .continuous)
        app.forceSimulator = true
        let model = FormStationModel(library: library, initial: saved.id)
        fill(model, ["unit": "R-07", "channel": "Channel 4", "holder": "Front desk"])
        model.copiesText = "3"
        XCTAssertTrue(model.stage { labels, tape in app.add(rendered: labels, requiredTape: tape) })
        let starts: () -> Int = {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").components(separatedBy: " TX START_PRINT(").count - 1
        }
        XCTAssertEqual(starts(), 0, "staging alone sends nothing to the printer")
        await app.connect()
        defer { app.disconnect() }
        XCTAssertEqual(app.pending.count, 1)
        app.printAll()
        let clock = SuspendingClock()
        let deadline = clock.now.advanced(by: .seconds(30))
        while app.busy || app.pending.count > 0 {
            XCTAssertLessThan(clock.now, deadline, "the simulated print finished")
            if clock.now >= deadline { break }
            try await clock.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(starts(), 3, "one print per requested copy, none before the queue was printed")
        XCTAssertEqual(app.queue.first?.state, .done)
        XCTAssertEqual(app.queue.first?.copies, 3)
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), before, "printing never touched the template")
    }
}
#endif
