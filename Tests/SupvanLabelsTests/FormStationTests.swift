import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class FormStationTests: XCTestCase {
    private func starter(_ id: String) throws -> Template { try XCTUnwrap(StarterTemplates.named(id), id) }

    private func temporaryLibrary() -> PersonalTemplateLibrary {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-form-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return PersonalTemplateLibrary(directory: dir)
    }

    // MARK: Fields

    func testDuplicateFieldNamesBecomeOneInputThatDrivesEveryLayer() throws {
        let station = FormStation(template: try starter("radio-unit-tag"))
        XCTAssertEqual(station.fields.map(\.name), ["unit", "channel", "holder"])
        let unit = try XCTUnwrap(station.fields.first)
        XCTAssertEqual(unit.layers, [2, 3], "the QR and the large text share one field")
        XCTAssertTrue(unit.feedsCode)
        XCTAssertTrue(unit.feedsText)
        XCTAssertFalse(unit.mayBeBlank)
        // Spacing inside the braces is the same name.
        let spaced = Template(name: "Spaced", lengthMM: 40, elements: [
            .text(.init(x: 4, y: 4, w: 150, h: 30, text: "{{ item }} and {{item}}", size: 24)),
            .qr(.init(x: 200, y: 4, size: 60, data: "{{item}}")),
        ])
        let one = FormStation(template: spaced)
        XCTAssertEqual(one.fields.map(\.name), ["item"])
        XCTAssertEqual(one.fields[0].layers, [1, 2])
        let review = one.review(values: ["item": "A-1"])
        XCTAssertTrue(review.canStage, "\(review.errors)")
        XCTAssertEqual(Set(review.record.keys), ["item"])
    }

    func testFieldNamesThatDifferOnlyByCaseOrPunctuationBlockTheForm() {
        let template = Template(name: "Ambiguous", lengthMM: 40, elements: [
            .text(.init(x: 4, y: 4, w: 150, h: 30, text: "{{Item}} {{item}} {{use-by}} {{use_by}}", size: 24)),
        ])
        let station = FormStation(template: template)
        XCTAssertEqual(station.templateProblems.count, 2)
        XCTAssertTrue(station.templateProblems.allSatisfy { $0.contains("differ only by case or punctuation") }, "\(station.templateProblems)")
        let review = station.review(values: ["Item": "a", "item": "b", "use-by": "c", "use_by": "d"])
        XCTAssertFalse(review.canStage)
        XCTAssertNil(review.label)
        XCTAssertEqual(review.errors, station.templateProblems)
    }

    func testEmptyFieldNameAndEmptyLayoutBlockTheForm() {
        let empty = FormStation(template: Template(name: "Empty braces", lengthMM: 40, elements: [
            .text(.init(x: 4, y: 4, w: 150, h: 30, text: "{{ }}", size: 24)),
        ]))
        XCTAssertEqual(empty.fields, [])
        XCTAssertTrue(empty.templateProblems.contains { $0.contains("empty {{ }}") })
        XCTAssertFalse(empty.review(values: [:]).canStage)
        XCTAssertTrue(FormStation(template: Template(name: "Nothing", lengthMM: 40, elements: [])).templateProblems
            .contains { $0.contains("no layers") })
    }

    func testPrefillIsOnlyWhatTheAuthorSavedNeverTheExample() throws {
        var template = try starter("food-date")
        XCTAssertNotNil(template.sample?["item"])
        XCTAssertEqual(FormStation(template: template).initialValues, [:])
        template.savedValues = ["use_by": "2027-03-06"]
        let station = FormStation(template: template)
        XCTAssertEqual(station.initialValues, ["use_by": "2027-03-06"])
        XCTAssertEqual(station.fields.first?.example, "Beef chilli", "examples are prompts only")
        let review = station.review(values: station.initialValues)
        XCTAssertFalse(review.canStage, "blank item and date fields are not printed from the examples")
        XCTAssertEqual(review.fieldErrors.keys.sorted(), ["item", "made"])
    }

    func testTitlesReadForPeople() {
        XCTAssertEqual(FormStation.title(for: "use_by"), "Use by")
        XCTAssertEqual(FormStation.title(for: "port_01"), "Port 01")
        XCTAssertEqual(FormStation.title(for: "SSID"), "SSID")
    }

    // MARK: Locked layers

    func testOnlyFieldRegionsChangeWhenValuesChange() throws {
        for id in ["radio-unit-tag", "pantry-jar", "asset-tag-qr", "food-date", "bin-label"] {
            let station = FormStation(template: try starter(id))
            func values(_ n: Int) -> [String: String] {
                Dictionary(uniqueKeysWithValues: station.fields.map { ($0.name, "V\(n)-\($0.name.prefix(3))") })
            }
            let a = station.review(values: values(1)), b = station.review(values: values(2))
            let first = try XCTUnwrap(a.label, "\(id) \(a.errors)").bitmap, second = try XCTUnwrap(b.label, "\(id) \(b.errors)").bitmap
            XCTAssertEqual(first.width, second.width)
            let regions = station.fieldRegions(record: a.record) + station.fieldRegions(record: b.record)
            var changed = 0
            for y in 0..<first.height {
                for x in 0..<first.width where first[x, y] != second[x, y] {
                    changed += 1
                    XCTAssertTrue(regions.contains { $0.contains(x, y) }, "\(id): locked dot (\(x), \(y)) changed")
                }
            }
            XCTAssertGreaterThan(changed, 0, "\(id) values reach the label")
        }
    }

    func testEveryLayerIsListedAndNoneIsEditable() throws {
        let template = try starter("radio-unit-tag")
        let station = FormStation(template: template)
        XCTAssertEqual(station.layers.count, template.elements.count)
        XCTAssertEqual(station.layers.map(\.kind).first, "Box")
        XCTAssertEqual(station.layers.filter(\.followsFields).map(\.number), [2, 3, 4, 5])
        XCTAssertEqual(station.layers[0].fields, [], "the border is locked artwork")
    }

    func testDateLayersAreLockedAndShownResolved() throws {
        let template = Template(name: "Dated", lengthMM: 50, elements: [
            .text(.init(x: 4, y: 4, w: 380, h: 30, text: "{{item}}", size: 24)),
            .text(.init(x: 4, y: 40, w: 380, h: 30, text: "", size: 24, dateField: .init(format: .isoDate, daysOffset: 90))),
        ])
        let station = FormStation(template: template)
        XCTAssertEqual(station.fields.map(\.name), ["item"], "a date layer is not an input")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let context = LabelDateContext(instant: calendar.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 12))!,
                                       timeZone: calendar.timeZone)
        let review = station.review(values: ["item": "Soup"], dateContext: context)
        XCTAssertEqual(review.automaticDates, ["Layer 2: 2027-03-06"])
        XCTAssertTrue(review.canStage, "\(review.errors)")
    }

    // MARK: Values

    func testBlankValuesNeedAnExplicitChoiceAndCodesCanNeverBeBlank() throws {
        let station = FormStation(template: try starter("radio-unit-tag"))
        let base = ["unit": "R-07", "channel": "Channel 4", "holder": ""]
        let blocked = station.review(values: base)
        XCTAssertFalse(blocked.canStage)
        XCTAssertEqual(blocked.fieldErrors.keys.sorted(), ["holder"])
        let allowed = station.review(values: base, blankAllowed: ["holder"])
        XCTAssertTrue(allowed.canStage, "\(allowed.errors)")
        XCTAssertTrue(allowed.warnings.contains("Holder is blank."))
        let noCode = station.review(values: ["unit": "   ", "channel": "x", "holder": "y"], blankAllowed: ["unit"])
        XCTAssertFalse(noCode.canStage)
        XCTAssertTrue(try XCTUnwrap(noCode.fieldErrors["unit"]).contains("required"))
        XCTAssertNotNil(noCode.draft, "the operator still sees a draft with [unit] in place")
        XCTAssertNil(noCode.label)
    }

    func testValuesAreCleanedLimitedAndLiteral() throws {
        let station = FormStation(template: try starter("food-date"))
        let literal = station.review(values: ["item": " {{made}}\nsoup\u{07} ", "made": "x", "use_by": "y"])
        XCTAssertEqual(literal.record["item"], "{{made}} soup", "line breaks become spaces, control characters go, braces stay literal")
        XCTAssertTrue(literal.canStage, "\(literal.errors)")
        let long = station.review(values: ["item": String(repeating: "é", count: 257), "made": "x", "use_by": "y"])
        XCTAssertFalse(long.canStage)
        XCTAssertTrue(try XCTUnwrap(long.fieldErrors["item"]).contains("514 bytes"))
        let typo = station.review(values: ["item": "a", "made": "b", "use_by": "c", "usebye": "d"])
        XCTAssertFalse(typo.canStage)
        XCTAssertTrue(typo.errors.contains { $0.contains("No field named “usebye”") && $0.contains("Fields: item, made, use_by") }, "\(typo.errors)")
    }

    func testLabelNamesTheFirstValueAndCarriesExpiryReminders() throws {
        var template = Template(name: "Jar", lengthMM: 50, elements: [
            .text(.init(x: 4, y: 4, w: 380, h: 30, text: "{{item}}", size: 24)),
            .text(.init(x: 4, y: 40, w: 380, h: 30, text: "", size: 24, dateField: .init(daysOffset: 30, remindDaysBefore: 3))),
        ])
        template.tape = "die-cut"
        let review = FormStation(template: template).review(values: ["item": "Plain flour"], copies: 4)
        XCTAssertEqual(review.label?.name, "Jar — Plain flour")
        XCTAssertEqual(review.label?.copies, 4)
        XCTAssertEqual(review.label?.reminder?.title, "Plain flour")
        XCTAssertEqual(review.requiredTape, .dieCut)
    }

    // MARK: Quantities

    func testCopiesAreWholeNumbersFromOneToNinetyNine() throws {
        XCTAssertEqual(try FormStation.copies(from: "1"), 1)
        XCTAssertEqual(try FormStation.copies(from: " 99 "), 99)
        for bad in ["", "0", "-1", "100", "1.5", "+3", "3x", "٣", "1e1", "0001", " "] {
            XCTAssertThrowsError(try FormStation.copies(from: bad), "“\(bad)”") { error in
                XCTAssertEqual("\(error)", "Copies must be a whole number from 1 to 99.")
            }
        }
        let station = FormStation(template: try starter("radio-unit-tag"))
        let values = ["unit": "R-07", "channel": "c", "holder": "h"]
        for copies in [0, -2, 100] {
            let review = station.review(values: values, copies: copies)
            XCTAssertFalse(review.canStage, "copies \(copies)")
            XCTAssertNil(review.label)
        }
        let review = station.review(values: values, copies: 12)
        XCTAssertEqual(review.estimate(gapMM: 2), QueuePlan.Estimate(labels: 12, tapeMM: 12 * (60 + 2), seconds: nil))
        XCTAssertEqual(review.label?.copies, 12)
    }

    // MARK: Oversized codes

    private func warningsMention(_ result: RenderResult, _ prefix: String) -> Bool {
        result.warnings.contains { $0.hasPrefix(prefix) }
    }

    func testOversizedQRCodesAreBlockedExactlyWhenTheRendererWouldWarnOrFail() throws {
        let template = try starter("radio-unit-tag")   // QR is layer 2, 76 dots
        let station = FormStation(template: template)
        var blockedAt: Int?
        var allowedAfterBlock = false
        for length in 1...200 {
            let value = String(repeating: "r", count: length)
            let record = ["unit": value, "channel": "c", "holder": "h"]
            let review = station.review(values: record)
            let rendered = try? Renderer.render(template, record: record)
            let rendererObjects = rendered == nil || warningsMention(rendered!, "QR 2")
            XCTAssertEqual(!review.canStage, rendererObjects, "length \(length): \(review.errors)")
            if !review.canStage { blockedAt = blockedAt ?? length } else if blockedAt != nil { allowedAfterBlock = true }
        }
        XCTAssertNotNil(blockedAt, "a long enough value is refused")
        XCTAssertFalse(allowedAfterBlock, "once refused, longer values stay refused")
        let tooLong = station.review(values: ["unit": String(repeating: "r", count: 400), "channel": "c", "holder": "h"])
        XCTAssertNil(tooLong.label)
        XCTAssertTrue(try XCTUnwrap(tooLong.fieldErrors["unit"]).contains("QR code (layer 2)"), "\(tooLong.fieldErrors)")
    }

    func testOversizedBarcodesAreBlocked() throws {
        let template = try starter("asset-tag-barcode")
        let station = FormStation(template: template)
        let barcodeLayer = try XCTUnwrap(station.layers.first { $0.kind == "Barcode" }).number
        var blocked = 0
        for length in 1...40 {
            let record = ["name": "Router", "asset": String(repeating: "A", count: length)]
            let review = station.review(values: record)
            let rendered = try? Renderer.render(template, record: record)
            let rendererObjects = rendered == nil || warningsMention(rendered!, "Barcode \(barcodeLayer)")
            XCTAssertEqual(!review.canStage, rendererObjects, "length \(length): \(review.errors)")
            if !review.canStage { blocked += 1 }
        }
        XCTAssertGreaterThan(blocked, 0)
        let bad = station.review(values: ["name": "Router", "asset": "Ünïcode"])
        XCTAssertFalse(bad.canStage, "Code 128 cannot hold this value")
        XCTAssertNotNil(bad.fieldErrors["asset"])
    }

    func testStaticCodesDoNotBlockAFormTheOperatorCannotChange() throws {
        let template = Template(name: "Fixed QR", lengthMM: 40, elements: [
            .qr(.init(x: 4, y: 4, size: 21, data: "HELLO")),   // 21 modules in 21 dots: 1-dot modules
            .text(.init(x: 40, y: 4, w: 270, h: 30, text: "{{item}}", size: 24)),
        ])
        let review = FormStation(template: template).review(values: ["item": "Shelf"])
        XCTAssertTrue(review.canStage, "\(review.errors)")
        XCTAssertTrue(review.warnings.contains { $0.contains("1-dot modules") }, "the renderer's warning stays visible")
    }

    // MARK: Unchanged template

    func testFillingNeverChangesTheSavedTemplateOnDisk() throws {
        let library = temporaryLibrary()
        let saved = try library.save(try starter("pantry-jar"), tags: ["Kitchen"], pinned: true)
        let before = try Data(contentsOf: saved.fileURL)
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: library.directory.path).sorted()
        let attributes = try FileManager.default.attributesOfItem(atPath: saved.fileURL.path)
        let indexBefore = try Data(contentsOf: library.directory.appendingPathComponent("library-index.json"))

        let loaded = try library.load(slug: saved.slug)
        let station = FormStation(template: loaded.template)
        let values = ["item": "Rice", "opened": "2026-12-06", "best_before": "2027-06-06"]
        for copies in [1, 7, 99] {
            let review = station.review(values: values, copies: copies)
            XCTAssertTrue(review.canStage, "\(review.errors)")
        }
        _ = station.review(values: ["item": ""])
        _ = station.review(values: ["item": String(repeating: "x", count: 600)])

        XCTAssertEqual(station.template, loaded.template)
        XCTAssertEqual(try Data(contentsOf: saved.fileURL), before, "template bytes")
        XCTAssertEqual(try Data(contentsOf: library.directory.appendingPathComponent("library-index.json")), indexBefore, "library index bytes")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: saved.fileURL.path)[.modificationDate] as? Date,
                       attributes[.modificationDate] as? Date)
        XCTAssertEqual(try library.load(slug: saved.slug).template, loaded.template)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.directory.path).sorted(), filesBefore, "no new files appear")
    }

    func testStagedDotsAreExactlyWhatTheRendererDraws() throws {
        let template = try starter("pantry-jar")
        let values = ["item": "Rice", "opened": "2026-12-06", "best_before": "2027-06-06"]
        let review = FormStation(template: template).review(values: values, copies: 2)
        XCTAssertEqual(review.label?.bitmap, try Renderer.render(template, record: values).bitmap)
        XCTAssertEqual(review.label?.bitmap.width, 45 * 8)
        XCTAssertEqual(review.lengthMM, 45)
    }

    func testBundledExamplesFillCleanly() throws {
        for (id, values) in [
            ("pantry-jar", ["item": "Plain flour", "opened": "2026-12-06", "best_before": "2027-06-06"]),
            ("radio-unit-tag", ["unit": "R-12", "channel": "Channel 7", "holder": "Studio B"]),
        ] {
            let template = try starter(id)
            let review = FormStation(template: template).review(values: values)
            XCTAssertTrue(review.canStage, "\(id): \(review.errors)")
            XCTAssertEqual(review.warnings, [], id)
            XCTAssertEqual(template.elements.compactMap { element -> Int? in
                if case .text(let t) = element, t.font == .hyperlegible { return t.size }; return nil
            }.min() ?? 0, 20, "\(id) keeps 20 px or larger text in the low-vision typeface")
        }
    }
}
