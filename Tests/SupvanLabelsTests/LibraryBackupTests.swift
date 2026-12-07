import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

/// Backup, preview and selective restore. Every library lives in a temporary directory.
final class LibraryBackupTests: XCTestCase {
    private let fixed = Date(timeIntervalSince1970: 1_796_000_000)

    private func makeDirectory() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-backup-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeLibrary() -> (library: PersonalTemplateLibrary, directory: URL) {
        let dir = makeDirectory().appendingPathComponent("Templates", isDirectory: true)
        return (PersonalTemplateLibrary(directory: dir), dir)
    }

    private func dots(_ seed: Int, side: Int = 16) -> Bitmap {
        Bitmap(width: side, height: side, ink: { x, y in (x * seed + y) % 3 == 0 || x == y })
    }

    private func template(_ name: String, field: String = "item", art: Bitmap? = nil,
                          savedValues: [String: String]? = nil) -> Template {
        var elements: [Template.Element] = [.text(.init(x: 8, y: 12, w: 300, h: 40, text: "{{\(field)}}", size: 24, fit: true))]
        if let art { elements.append(.image(.init(x: 320, y: 8, bitmap: PackedBitmap(art)))) }
        var t = Template(name: name, lengthMM: 50, elements: elements, summary: "Label for \(name)", tape: "continuous", sample: [field: "Example"])
        t.savedValues = savedValues
        return t
    }

    private func stampLibrary(_ named: [(String, Int)]) throws -> StampLibrary {
        var library = StampLibrary()
        for (name, seed) in named { try library.save(name: name, bitmap: dots(seed), now: fixed) }
        return library
    }

    /// A source library: three templates (one pinned, one with embedded art) and two stamps.
    private func makeSource() throws -> (templates: PersonalTemplateLibrary, stamps: StampLibrary) {
        let (library, _) = makeLibrary()
        try library.save(template("Lunchbox", field: "child"), tags: ["Kids", "Kitchen"], pinned: true, now: fixed)
        try library.save(template("Cable Flag", field: "cable", art: dots(5, side: 24)), tags: ["Cables"], now: fixed)
        try library.save(template("Soup"), now: fixed)
        return (library, try stampLibrary([("Greenhouse Key", 2), ("Star", 4)]))
    }

    private func backup(of source: (templates: PersonalTemplateLibrary, stamps: StampLibrary), includeSavedValues: Bool = true) throws -> LibraryBackup {
        try LibraryBackup.make(templates: source.templates.list(), stamps: source.stamps, includeSavedValues: includeSavedValues, now: fixed)
    }

    private func restoreAll(_ backup: LibraryBackup, into library: PersonalTemplateLibrary, stamps: inout StampLibrary) -> LibraryRestoreResult {
        let selection = LibraryRestore.preview(backup, templates: library, stamps: stamps).defaultSelection
        var result = LibraryRestore.restoreTemplates(backup, selection: selection, into: library)
        let stampResult = LibraryRestore.restoreStamps(backup, selection: selection, into: &stamps)
        result.added += stampResult.added
        result.skippedDuplicates += stampResult.skippedDuplicates
        result.failures += stampResult.failures
        return result
    }

    private func mutate(_ backup: LibraryBackup, _ edit: (inout [String: Any]) -> Void) throws -> Data {
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: try backup.encoded()) as? [String: Any])
        edit(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }

    private func assertRejected(_ data: Data, contains expected: String? = nil, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try LibraryBackup.decode(data), file: file, line: line) { error in
            if let expected { XCTAssertTrue("\(error)".contains(expected), "\(error)", file: file, line: line) }
        }
    }

    private func directoryListing(_ url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    // MARK: Round trip

    func testRoundTripRestoresTemplatesTagsPinsAndEmbeddedArt() throws {
        let source = try makeSource()
        let file = try LibraryBackup.decode(try backup(of: source).encoded())
        XCTAssertEqual(file.counts, .init(templates: 3, stamps: 2))

        let (target, _) = makeLibrary()
        var stamps = StampLibrary()
        let preview = LibraryRestore.preview(file, templates: target, stamps: stamps)
        XCTAssertEqual(preview.count(.new), 5)
        XCTAssertEqual(preview.count(.duplicate), 0)
        XCTAssertEqual(preview.count(.conflict), 0)

        let result = restoreAll(file, into: target, stamps: &stamps)
        XCTAssertEqual(result.addedCount(.template), 3)
        XCTAssertEqual(result.addedCount(.stamp), 2)
        XCTAssertTrue(result.failures.isEmpty)

        let expected = source.templates.list()
        let restored = target.list()
        XCTAssertEqual(restored.map(\.slug), expected.map(\.slug))
        for (a, b) in zip(restored, expected) {
            XCTAssertEqual(a.template, b.template, a.slug)
            XCTAssertEqual(a.tags, b.tags, a.slug)
            XCTAssertEqual(a.pinned, b.pinned, a.slug)
            XCTAssertEqual(a.updatedAt, b.updatedAt, a.slug)
        }
        XCTAssertEqual(target.pinnedTemplates().map(\.slug), ["lunchbox"])
        let withArt = try XCTUnwrap(target.list().first { $0.slug == "cable-flag" })
        guard case .image(let image) = withArt.template.elements.last else { return XCTFail("embedded art is missing") }
        XCTAssertEqual(image.bitmap.bitmap, dots(5, side: 24))

        XCTAssertEqual(stamps.stamps.map(\.slug), source.stamps.stamps.map(\.slug))
        XCTAssertEqual(stamps.stamp(slug: "greenhouse-key")?.dots, dots(2))
        XCTAssertEqual(stamps.stamp(slug: "star")?.dots, dots(4))
    }

    func testTheSameLibrariesGiveTheSameFile() throws {
        let source = try makeSource()
        XCTAssertEqual(try backup(of: source).encoded(), try backup(of: source).encoded())
    }

    /// Every string value in a JSON document, with JSON's `\/` escapes already undone.
    private func allStrings(in value: Any) -> [String] {
        if let string = value as? String { return [string] }
        if let array = value as? [Any] { return array.flatMap(allStrings) }
        if let object = value as? [String: Any] { return object.flatMap { [$0.key] + allStrings(in: $0.value) } }
        return []
    }

    func testBackupHoldsNoPathsOrUnrelatedPersonalData() throws {
        let source = try makeSource()
        let data = try backup(of: source).encoded()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["format", "version", "exportedAt", "counts", "templates", "stamps"])

        let directory = source.templates.directory.path
        let strings = allStrings(in: object)
        XCTAssertGreaterThan(strings.count, 20)
        for forbidden in [directory, NSTemporaryDirectory(), NSHomeDirectory(), "file:", "/Users/", "/private/", "/var/", ".json", "library-index"] {
            XCTAssertFalse(strings.contains { $0.contains(forbidden) }, "backup must not contain \(forbidden)")
        }
        for entry in try XCTUnwrap(object["templates"] as? [[String: Any]]) {
            XCTAssertEqual(Set(entry.keys), ["slug", "template", "tags", "pinned", "updatedAt"])
        }
    }

    func testSavedFieldValuesCanBeLeftOut() throws {
        let (library, _) = makeLibrary()
        try library.save(template("Wi-Fi", field: "ssid", savedValues: ["ssid": "Home", "password": "correct horse"]), now: fixed)
        let source = (templates: library, stamps: StampLibrary())

        let with = try backup(of: source)
        XCTAssertEqual(with.templates.first?.template.savedValues?["password"], "correct horse")

        let without = try backup(of: source, includeSavedValues: false)
        XCTAssertNil(without.templates.first?.template.savedValues)
        XCTAssertEqual(without.templates.first?.template.sample, ["ssid": "Example"], "example values stay")
        XCTAssertFalse(String(decoding: try without.encoded(), as: UTF8.self).contains("correct horse"))
    }

    // MARK: Preview

    func testPreviewChangesNothing() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, directory) = makeLibrary()
        try target.save(template("Soup", field: "different"), now: fixed)
        let stamps = try stampLibrary([("Star", 9)])
        let before = directoryListing(directory)
        let beforeData = try Data(contentsOf: directory.appendingPathComponent("soup.json"))

        let preview = LibraryRestore.preview(file, templates: target, stamps: stamps)
        XCTAssertEqual(preview.items.count, 5)
        XCTAssertEqual(directoryListing(directory), before)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("soup.json")), beforeData)
        XCTAssertEqual(stamps.stamps.count, 1)
    }

    func testPreviewReportsNewDuplicateAndConflict() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, _) = makeLibrary()
        try target.save(template("Lunchbox", field: "child"), now: fixed)     // identical to the backup's
        try target.save(template("Soup", field: "different"), now: fixed)     // same id, different content
        var stamps = StampLibrary()
        try stamps.save(name: "Star", bitmap: dots(4), now: fixed)             // identical
        try stamps.save(name: "Greenhouse Key", bitmap: dots(7), now: fixed)   // same name, different dots

        let preview = LibraryRestore.preview(file, templates: target, stamps: stamps)
        func item(_ id: String) throws -> LibraryRestorePreview.Item { try XCTUnwrap(preview.items.first { $0.id == id }) }
        XCTAssertEqual(try item("template:lunchbox").status, .duplicate)
        XCTAssertEqual(try item("template:lunchbox").matchID, "my:lunchbox")
        XCTAssertEqual(try item("template:cable-flag").status, .new)
        XCTAssertEqual(try item("template:soup").status, .conflict)
        XCTAssertEqual(try item("template:soup").restoredName, "Soup (imported)")
        XCTAssertEqual(try item("template:soup").matchID, "my:soup")
        XCTAssertEqual(try item("stamp:star").status, .duplicate)
        XCTAssertEqual(try item("stamp:greenhouse-key").status, .conflict)
        XCTAssertEqual(try item("stamp:greenhouse-key").restoredName, "Greenhouse Key (imported)")
        XCTAssertEqual(try item("template:cable-flag").embeddedImages, 1)
        XCTAssertEqual(try item("template:lunchbox").tags, ["Kids", "Kitchen"])
        XCTAssertTrue(try item("template:lunchbox").pinned)
        XCTAssertEqual(try item("stamp:star").dotsWidth, 16)
        XCTAssertEqual(preview.defaultSelection, ["template:cable-flag", "template:soup", "stamp:greenhouse-key"])
        XCTAssertEqual(preview.restorableCount, 3)
    }

    // MARK: Repeat import, duplicates and conflicts

    func testRestoringTheSameFileAgainAddsNothing() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, directory) = makeLibrary()
        var stamps = StampLibrary()
        _ = restoreAll(file, into: target, stamps: &stamps)
        let templatesAfterFirst = target.list()
        let listing = directoryListing(directory)

        let preview = LibraryRestore.preview(file, templates: target, stamps: stamps)
        XCTAssertEqual(preview.count(.duplicate), 5)
        XCTAssertTrue(preview.defaultSelection.isEmpty)

        let second = restoreAll(file, into: target, stamps: &stamps)
        XCTAssertTrue(second.added.isEmpty)
        XCTAssertTrue(second.failures.isEmpty)
        XCTAssertEqual(target.list().map(\.slug), templatesAfterFirst.map(\.slug))
        XCTAssertEqual(directoryListing(directory), listing)
        XCTAssertEqual(stamps.stamps.count, 2)

        // Choosing a duplicate by hand does not add it either.
        let forced = LibraryRestore.restoreTemplates(file, selection: Set(file.templates.map { "template:\($0.slug)" }), into: target)
        XCTAssertTrue(forced.added.isEmpty)
        XCTAssertEqual(forced.skippedDuplicates, 3)
    }

    func testConflictKeepsBothAndRepeatingDoesNotAddAThirdCopy() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, _) = makeLibrary()
        let mine = template("Soup", field: "my-version")
        try target.save(mine, tags: ["Kitchen"], pinned: true, now: fixed)

        let selection: Set<String> = ["template:soup"]
        let first = LibraryRestore.restoreTemplates(file, selection: selection, into: target)
        XCTAssertEqual(first.added.map(\.name), ["Soup (imported)"])
        XCTAssertEqual(first.added.first?.keptBoth, true)
        XCTAssertEqual(first.added.first?.slug, "soup-imported")

        let kept = try target.load(slug: "soup")
        XCTAssertEqual(kept.template, { var t = mine; t.name = "Soup"; return t }(), "the existing template is untouched")
        XCTAssertEqual(kept.tags, ["Kitchen"])
        XCTAssertTrue(kept.pinned)
        let copy = try target.load(slug: "soup-imported")
        XCTAssertEqual(copy.template.name, "Soup (imported)")
        XCTAssertEqual(copy.template.fields, ["item"])

        let again = LibraryRestore.restoreTemplates(file, selection: selection, into: target)
        XCTAssertTrue(again.added.isEmpty)
        XCTAssertEqual(again.skippedDuplicates, 1)
        XCTAssertEqual(target.list().map(\.slug).sorted(), ["soup", "soup-imported"])
        XCTAssertEqual(LibraryRestore.preview(file, templates: target, stamps: StampLibrary()).templates.first { $0.slug == "soup" }?.status, .duplicate)
    }

    func testTheSameNameUnderAnotherIdIsAConflictAndIdenticalContentUnderAnotherIdIsADuplicate() throws {
        let (sourceLibrary, _) = makeLibrary()
        try sourceLibrary.save(template("Soup", field: "a"), slug: "soup-a", now: fixed)
        try sourceLibrary.save(template("Stew", field: "b"), slug: "stew", now: fixed)
        let file = try backup(of: (sourceLibrary, StampLibrary()))

        let (target, _) = makeLibrary()
        try target.save(template("Soup", field: "z"), slug: "soup", now: fixed)       // same name, other id, other content
        try target.save(template("Stew", field: "b"), slug: "stew-2", now: fixed)     // same content and name, other id

        let preview = LibraryRestore.preview(file, templates: target, stamps: StampLibrary())
        XCTAssertEqual(preview.items.first { $0.slug == "soup-a" }?.status, .conflict)
        XCTAssertEqual(preview.items.first { $0.slug == "stew" }?.status, .duplicate)
        XCTAssertEqual(preview.items.first { $0.slug == "stew" }?.matchID, "my:stew-2")
    }

    func testSecondCopyOfTheSameNameInOneBackupIsKeptAsAnImportedCopy() throws {
        let (sourceLibrary, _) = makeLibrary()
        try sourceLibrary.save(template("Soup", field: "a"), slug: "soup", now: fixed)
        try sourceLibrary.save(template("Soup", field: "b"), slug: "soup-2", now: fixed)
        let file = try backup(of: (sourceLibrary, StampLibrary()))
        let (target, _) = makeLibrary()

        let preview = LibraryRestore.preview(file, templates: target, stamps: StampLibrary())
        XCTAssertEqual(preview.items.map(\.status), [.new, .conflict])
        XCTAssertEqual(preview.items.map(\.restoredName), ["Soup", "Soup (imported)"])

        let result = LibraryRestore.restoreTemplates(file, selection: preview.defaultSelection, into: target)
        XCTAssertEqual(result.added.map(\.name), ["Soup", "Soup (imported)"])
        XCTAssertEqual(Set(target.list().map(\.template.name)), ["Soup", "Soup (imported)"])
    }

    func testStampConflictKeepsBothAndRepeatingAddsNothing() throws {
        let file = try backup(of: (makeLibrary().library, try stampLibrary([("Star", 4)])))
        var stamps = try stampLibrary([("Star", 8)])

        let first = LibraryRestore.restoreStamps(file, selection: ["stamp:star"], into: &stamps)
        XCTAssertEqual(first.added.map(\.name), ["Star (imported)"])
        XCTAssertEqual(first.added.first?.slug, "star-imported")
        XCTAssertEqual(stamps.stamp(slug: "star")?.dots, dots(8), "the existing stamp is untouched")
        XCTAssertEqual(stamps.stamp(slug: "star-imported")?.dots, dots(4))

        let again = LibraryRestore.restoreStamps(file, selection: ["stamp:star"], into: &stamps)
        XCTAssertTrue(again.added.isEmpty)
        XCTAssertEqual(again.skippedDuplicates, 1)
        XCTAssertEqual(stamps.stamps.count, 2)
    }

    func testLongNamesThatGetTruncatedAreStillRecognisedOnTheSecondRestore() throws {
        let longName = String(repeating: "Tall", count: 14) + "!!"       // 58 characters, near the 60 limit
        let file = try backup(of: (makeLibrary().library, try stampLibrary([(longName, 4)])))
        var stamps = try stampLibrary([(longName, 8)])
        let id = "stamp:\(file.stamps[0].slug)"

        let first = LibraryRestore.restoreStamps(file, selection: [id], into: &stamps)
        XCTAssertEqual(first.added.count, 1)
        XCTAssertLessThanOrEqual(try XCTUnwrap(first.added.first).name.count, StampLibrary.maximumNameLength)
        let again = LibraryRestore.restoreStamps(file, selection: [id], into: &stamps)
        XCTAssertTrue(again.added.isEmpty)
        XCTAssertEqual(stamps.stamps.count, 2)
    }

    // MARK: Selective import

    func testOnlySelectedItemsAreImported() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, _) = makeLibrary()
        var stamps = StampLibrary()

        let selection: Set<String> = ["template:cable-flag", "stamp:star", "template:does-not-exist"]
        let templateResult = LibraryRestore.restoreTemplates(file, selection: selection, into: target)
        let stampResult = LibraryRestore.restoreStamps(file, selection: selection, into: &stamps)
        XCTAssertEqual(templateResult.added.map(\.slug), ["cable-flag"])
        XCTAssertEqual(stampResult.added.map(\.slug), ["star"])
        XCTAssertEqual(target.list().map(\.slug), ["cable-flag"])
        XCTAssertEqual(stamps.stamps.map(\.slug), ["star"])
        XCTAssertEqual(target.list().first?.tags, ["Cables"])

        XCTAssertTrue(LibraryRestore.restoreTemplates(file, selection: [], into: target).added.isEmpty)
    }

    func testAStampLibraryThatIsFullReportsTheFailureAndCarriesOn() throws {
        let file = try backup(of: (makeLibrary().library, try stampLibrary([("Star", 4)])))
        var stamps = StampLibrary()
        for n in 0..<StampLibrary.maximumStamps { try stamps.save(name: "Filler \(n)", bitmap: dots(n + 100), now: fixed) }
        let result = LibraryRestore.restoreStamps(file, selection: ["stamp:star"], into: &stamps)
        XCTAssertTrue(result.added.isEmpty)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.failures[0].contains("full"), result.failures[0])
        XCTAssertEqual(stamps.stamps.count, StampLibrary.maximumStamps)
    }

    // MARK: Invalid input

    func testRejectsFilesThatAreNotBackups() throws {
        let valid = try backup(of: try makeSource())
        assertRejected(Data(), contains: "not a Supvan")
        assertRejected(Data("not json".utf8), contains: "not a Supvan")
        assertRejected(Data("[1,2,3]".utf8), contains: "not a Supvan")
        assertRejected(try StampLibrary().encoded(), contains: "not a Supvan")
        assertRejected(try mutate(valid) { $0["format"] = "something-else" }, contains: "not a Supvan")
        assertRejected(try mutate(valid) { $0["version"] = 2 }, contains: "newer version")
        assertRejected(try mutate(valid) { $0["version"] = 0 }, contains: "version")
        assertRejected(try mutate(valid) { $0["version"] = "1" })
        assertRejected(try mutate(valid) { $0.removeValue(forKey: "templates") }, contains: "damaged")
        assertRejected(try mutate(valid) { $0["exportedAt"] = "yesterday" }, contains: "damaged")
        XCTAssertNoThrow(try LibraryBackup.decode(try valid.encoded()))
    }

    func testRejectsTruncatedAndEditedFiles() throws {
        let valid = try backup(of: try makeSource())
        let data = try valid.encoded()
        assertRejected(data.prefix(data.count / 2), contains: "not a Supvan")
        assertRejected(try mutate(valid) { $0["counts"] = ["templates": 99, "stamps": 2] }, contains: "counts")
        assertRejected(try mutate(valid) { object in
            object["templates"] = Array((object["templates"] as? [Any] ?? []).dropLast())
        }, contains: "counts")
    }

    func testRejectsBadIdsDuplicatesAndTraversal() throws {
        let valid = try backup(of: try makeSource())
        for bad in ["../evil", "a/b", "Soup", " soup", "-soup", "soup-", "", "so up", "..", String(repeating: "a", count: 81)] {
            assertRejected(try mutate(valid) { object in
                var list = object["templates"] as? [[String: Any]] ?? []
                list[0]["slug"] = bad
                object["templates"] = list
            }, contains: "invalid id")
            assertRejected(try mutate(valid) { object in
                var list = object["stamps"] as? [[String: Any]] ?? []
                list[0]["slug"] = bad
                object["stamps"] = list
            }, contains: "invalid id")
        }
        assertRejected(try mutate(valid) { object in
            var list = object["templates"] as? [[String: Any]] ?? []
            list[1]["slug"] = list[0]["slug"]
            object["templates"] = list
        }, contains: "twice")
        assertRejected(try mutate(valid) { object in
            var list = object["stamps"] as? [[String: Any]] ?? []
            list[1]["slug"] = list[0]["slug"]
            object["stamps"] = list
        }, contains: "twice")
    }

    func testRejectsInvalidTemplatesTagsAndStamps() throws {
        let valid = try backup(of: try makeSource())
        func editTemplate(_ edit: @escaping (inout [String: Any]) -> Void) throws -> Data {
            try mutate(valid) { object in
                var list = object["templates"] as? [[String: Any]] ?? []
                edit(&list[0])
                object["templates"] = list
            }
        }
        func editStamp(_ edit: @escaping (inout [String: Any]) -> Void) throws -> Data {
            try mutate(valid) { object in
                var list = object["stamps"] as? [[String: Any]] ?? []
                edit(&list[0])
                object["stamps"] = list
            }
        }
        func withTemplate(_ edit: @escaping (inout [String: Any]) -> Void) throws -> Data {
            try editTemplate { entry in
                var template = entry["template"] as? [String: Any] ?? [:]
                edit(&template)
                entry["template"] = template
            }
        }
        assertRejected(try withTemplate { $0["lengthMM"] = 1 }, contains: "not valid")
        assertRejected(try withTemplate { $0["lengthMM"] = 100_000 }, contains: "not valid")
        assertRejected(try withTemplate { $0["heightDots"] = 4 }, contains: "not valid")
        assertRejected(try withTemplate { $0["version"] = 7 }, contains: "not valid")
        assertRejected(try withTemplate { $0["tape"] = "holographic" }, contains: "not valid")
        assertRejected(try withTemplate { $0["name"] = "   " }, contains: "name")
        assertRejected(try withTemplate { $0["name"] = String(repeating: "x", count: 201) }, contains: "name")
        assertRejected(try withTemplate { $0["elements"] = [["type": "image", "x": 0, "y": 0, "bitmap": ["width": 8, "height": 8, "bits": "AAAA"]]] })
        assertRejected(try withTemplate { $0["elements"] = [["type": "hologram"]] })
        assertRejected(try editTemplate { $0["tags"] = (0..<25).map { "tag\($0)" } }, contains: "tags")
        assertRejected(try editTemplate { $0["tags"] = [String(repeating: "t", count: 51)] }, contains: "tags")
        assertRejected(try editTemplate { $0["tags"] = [" "] }, contains: "tags")
        assertRejected(try editTemplate { $0["pinned"] = "yes" })

        assertRejected(try editStamp { $0["name"] = "" }, contains: "name")
        assertRejected(try editStamp { $0["name"] = String(repeating: "n", count: 61) }, contains: "name")
        assertRejected(try editStamp { $0["bitmap"] = ["width": 16, "height": 16, "bits": "not base64!"] }, contains: "dots")
        assertRejected(try editStamp { $0["bitmap"] = ["width": 16, "height": 16, "bits": "AAAA"] }, contains: "dots")
        assertRejected(try editStamp { $0["bitmap"] = ["width": 4, "height": 4, "bits": "gA=="] }, contains: "dots")          // under the 16-dot minimum
        assertRejected(try editStamp { $0["bitmap"] = ["width": 200, "height": 16, "bits": "AAAA"] }, contains: "dots")
        assertRejected(try editStamp {                                                                                    // blank
            $0["bitmap"] = ["width": 16, "height": 16, "bits": Data(count: 32).base64EncodedString()]
        }, contains: "dots")
    }

    func testRejectsTooManyItemsAndOversizedFiles() throws {
        let valid = try backup(of: try makeSource())
        let one = try XCTUnwrap(valid.templates.first)
        var many = valid
        many.templates = (0...LibraryBackup.maximumTemplates).map {
            LibraryBackup.TemplateEntry(slug: "t\($0)", template: one.template, tags: [], pinned: false, updatedAt: fixed)
        }
        many.counts.templates = many.templates.count
        XCTAssertThrowsError(try many.validate()) { XCTAssertTrue("\($0)".contains("more than"), "\($0)") }
        assertRejected(try many.encoded(), contains: "more than")

        assertRejected(Data(repeating: 0x20, count: LibraryBackup.maximumBytes + 1), contains: "limit")
    }

    func testExportRefusesTooManyTemplates() throws {
        let (library, _) = makeLibrary()
        let one = try library.save(template("Soup"), now: fixed)
        let items = (0...LibraryBackup.maximumTemplates).map {
            PersonalTemplate(slug: "t\($0)", template: one.template, tags: [], pinned: false, updatedAt: fixed, fileURL: one.fileURL)
        }
        XCTAssertThrowsError(try LibraryBackup.make(templates: items, stamps: StampLibrary(), now: fixed))
    }

    // MARK: Reading from disk

    func testReadFromDiskIsBoundedAndOnlyAcceptsRegularFiles() throws {
        let valid = try backup(of: try makeSource())
        let dir = makeDirectory()

        let good = dir.appendingPathComponent("library.json")
        try valid.encoded().write(to: good)
        XCTAssertEqual(try LibraryBackup.read(from: good), valid)

        let link = dir.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: good)
        XCTAssertEqual(try LibraryBackup.read(from: link), valid)

        XCTAssertThrowsError(try LibraryBackup.read(from: dir), "a folder is not a backup")
        XCTAssertThrowsError(try LibraryBackup.read(from: dir.appendingPathComponent("missing.json")))

        let big = dir.appendingPathComponent("big.json")
        try Data(repeating: 0x20, count: LibraryBackup.maximumBytes + 1).write(to: big)
        XCTAssertThrowsError(try LibraryBackup.read(from: big)) { XCTAssertTrue("\($0)".contains("limit"), "\($0)") }

        let junk = dir.appendingPathComponent("junk.json")
        try Data("{\"hello\":1}".utf8).write(to: junk)
        XCTAssertThrowsError(try LibraryBackup.read(from: junk))
    }

    func testRestoreNeverWritesOutsideTheLibraryDirectory() throws {
        let source = try makeSource()
        let file = try backup(of: source)
        let (target, directory) = makeLibrary()
        let parent = directory.deletingLastPathComponent()
        var stamps = StampLibrary()
        _ = restoreAll(file, into: target, stamps: &stamps)
        XCTAssertEqual(directoryListing(parent), ["Templates"])
        for name in directoryListing(directory) {
            XCTAssertTrue(name.hasSuffix(".json") || name == ".library.lock", name)
        }
    }
}
