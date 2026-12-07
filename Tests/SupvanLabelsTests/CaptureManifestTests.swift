import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

final class CaptureManifestTests: XCTestCase {
    private func fixture(_ name: String, _ ext: String) throws -> Data {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }

    private let id1 = "11111111-1111-4111-8111-111111111111"
    private let id2 = "22222222-2222-4222-8222-222222222222"
    private let id3 = "33333333-3333-4333-8333-333333333333"
    private let stamp = "2026-12-06T18:30:00Z"

    private func make(_ items: [CaptureManifest.Item], title: String = "Test list") throws -> CaptureManifest {
        try CaptureManifest(id: id1, title: title, createdAt: stamp, items: items)
    }
    private func item(_ name: String, _ q: Int = 1, date: String? = nil, note: String? = nil, id: String? = nil) -> CaptureManifest.Item {
        .init(id: id ?? UUID().uuidString.lowercased(), name: name, quantity: q, date: date, note: note)
    }
    private func assertInvalid(_ items: [CaptureManifest.Item], _ needle: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try make(items), file: file, line: line) { error in
            XCTAssertTrue(String(describing: error).contains(needle), "\(error) should mention “\(needle)”", file: file, line: line)
        }
    }

    // MARK: The file a phone exports

    func testPageExportedFixtureOpensAndKeepsEveryValueAsEntered() throws {
        let data = try fixture("capture-manifest-v1", "json")
        let request = try CaptureManifest.decode(data)
        XCTAssertEqual(request.title, "Pantry walk")
        XCTAssertEqual(request.createdAt, "2026-12-07T02:40:42Z")
        XCTAssertEqual(request.items.count, 6)
        XCTAssertEqual(request.totalLabels, 17)
        XCTAssertEqual(request.items[0].date, "2027-03-01")
        XCTAssertEqual(request.items[0].labelText, "Smoked Paprika\n2027-03-01")
        XCTAssertEqual(request.items[1].name, "007 Bond Spice Mix", "leading zeros are text, not a number")
        XCTAssertEqual(request.items[4].name, "Café – 烧")
        XCTAssertEqual(request.items[4].note, "Pantry")
        XCTAssertEqual(request.items[2].date, "2027-06-01", "the same name with another date is a different item")
    }

    func testSwiftEncoderWritesTheSameBytesAsTheCapturePage() throws {
        let data = try fixture("capture-manifest-v1", "json")
        XCTAssertEqual(try CaptureManifest.decode(data).encoded(), data)
    }

    func testRoundTripThroughATemporaryDirectoryKeepsTheRequestByteForByte() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-capture-manifest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let request = try make([item("Back \"quote\" \\ slash", 3, date: "2028-02-29", note: "تجربة"), item("🧂 Salt", 1)])
        let file = dir.appendingPathComponent("walk.supvanmanifest.json")
        try request.encoded().write(to: file, options: .atomic)
        let back = try CaptureManifest.decode(try Data(contentsOf: file))
        XCTAssertEqual(back, request)
        XCTAssertEqual(back.encoded(), request.encoded())
        // Reading it as a dropped file goes the same way and reports nothing merged.
        let read = try CaptureManifest.read(try Data(contentsOf: file), fileName: file.lastPathComponent)
        XCTAssertEqual(read.request, request)
        XCTAssertEqual(read.notices, [])
    }

    func testAnAlteredFileIsRejectedNotOpened() throws {
        let text = String(decoding: try fixture("capture-manifest-v1", "json"), as: UTF8.self)
        let quantity = text.replacingOccurrences(of: "\"quantity\": 5, \"date\"", with: "\"quantity\": 6, \"date\"")
        XCTAssertNotEqual(quantity, text)
        XCTAssertThrowsError(try CaptureManifest.decode(Data(quantity.utf8))) { XCTAssertEqual($0 as? CaptureManifestError, .digestMismatch) }
        let renamed = text.replacingOccurrences(of: "Smoked Paprika", with: "Smoked Paprika!")
        XCTAssertThrowsError(try CaptureManifest.decode(Data(renamed.utf8))) { XCTAssertEqual($0 as? CaptureManifestError, .digestMismatch) }
        let title = text.replacingOccurrences(of: "Pantry walk", with: "Garage walk")
        XCTAssertThrowsError(try CaptureManifest.decode(Data(title.utf8))) { XCTAssertEqual($0 as? CaptureManifestError, .digestMismatch) }
    }

    func testDamagedAndForeignFilesGetAReasonNotACrash() throws {
        let data = try fixture("capture-manifest-v1", "json")
        XCTAssertThrowsError(try CaptureManifest.decode(data.prefix(data.count / 2))) {
            XCTAssertTrue(String(describing: $0).contains("not valid JSON"))
        }
        XCTAssertThrowsError(try CaptureManifest.decode(Data("{\"schema\":\"supvan.capture-manifest/2\"}".utf8))) {
            XCTAssertEqual($0 as? CaptureManifestError, .unsupportedSchema("supvan.capture-manifest/2"))
        }
        let fractional = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"quantity\": 4", with: "\"quantity\": 4.5")
        XCTAssertThrowsError(try CaptureManifest.decode(Data(fractional.utf8))) { XCTAssertTrue(String(describing: $0).contains("whole numbers"), "\($0)") }
        let stringy = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"quantity\": 4", with: "\"quantity\": \"4\"")
        XCTAssertThrowsError(try CaptureManifest.decode(Data(stringy.utf8)))
        let missing = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"digest\"", with: "\"sum\"")
        XCTAssertThrowsError(try CaptureManifest.decode(Data(missing.utf8))) { XCTAssertTrue(String(describing: $0).contains("digest")) }
        XCTAssertThrowsError(try CaptureManifest.decode(Data(repeating: 0x20, count: CaptureManifest.Limits.maxFileBytes + 1))) {
            XCTAssertEqual($0 as? CaptureManifestError, .tooLarge(bytes: CaptureManifest.Limits.maxFileBytes + 1))
        }
    }

    func testRoutingTellsARequestFromATemplate() throws {
        XCTAssertTrue(CaptureManifest.looksLikeCaptureManifest(try fixture("capture-manifest-v1", "json")))
        XCTAssertFalse(CaptureManifest.looksLikeCaptureManifest(Data("{\"name\":\"t\",\"lengthMM\":40,\"elements\":[]}".utf8)))
        XCTAssertFalse(CaptureManifest.looksLikeCaptureManifest(Data("not json".utf8)))
        XCTAssertThrowsError(try CaptureManifest.read(Data("{\"name\":\"t\"}".utf8), fileName: "t.json"))
    }

    // MARK: Sizes, dates and duplicates

    func testSizeLimits() throws {
        let long = String(repeating: "n", count: CaptureManifest.Limits.maxNameCharacters)
        XCTAssertNoThrow(try make([item(long)]))
        assertInvalid([item(long + "n")], "limit is 60")
        assertInvalid([item("Salt", note: String(repeating: "n", count: 81))], "limit is 80")
        XCTAssertThrowsError(try make([item("Salt")], title: String(repeating: "t", count: 61)))
        assertInvalid([item("Salt", 0)], "1 to 50")
        assertInvalid([item("Salt", 51)], "1 to 50")
        XCTAssertNoThrow(try make([item("Salt", 50)]))
        let hundred = (1...100).map { item("Item \($0)") }
        XCTAssertNoThrow(try make(hundred))
        assertInvalid(hundred + [item("One more")], "limit is 100")
        assertInvalid((1...11).map { item("Bulk \($0)", 50) }, "limit is 500")
        XCTAssertThrowsError(try make([])) { XCTAssertEqual($0 as? CaptureManifestError, .empty) }
        // Counted in characters people see as code points: an emoji is one.
        XCTAssertNoThrow(try make([item(String(repeating: "🧂", count: 60))]))
        assertInvalid([item(String(repeating: "🧂", count: 61))], "limit is 60")
    }

    func testDatesAreCalendarDatesKeptAsTyped() throws {
        for ok in ["2026-12-06", "2028-02-29", "1970-01-01", "2199-12-31", "2026-04-30"] {
            XCTAssertTrue(CaptureManifest.isCalendarDate(ok), ok)
        }
        for bad in ["2027-02-29", "2026-02-30", "2026-13-01", "2026-00-10", "2026-04-31", "2026-1-1", "12/31/2026", "2026-12-06T00:00:00Z",
                    "1969-12-31", "2200-01-01", "2026-12-6 ", "", "٢٠٢٦-١٢-٠٦"] {
            XCTAssertFalse(CaptureManifest.isCalendarDate(bad), bad)
        }
        assertInvalid([item("Milk", date: "2026-02-30")], "real date")
        let request = try make([item("Milk", 2, date: "2026-12-31")])
        XCTAssertEqual(request.items[0].labelText, "Milk\n2026-12-31", "the date prints as entered, in no time zone")
        // A different local time zone never moves a calendar date: nothing here is a Date.
        XCTAssertEqual(String(decoding: request.encoded(), as: UTF8.self).contains("\"date\": \"2026-12-31\""), true)
    }

    func testDuplicatesAreFoundByNameAndDate() throws {
        assertInvalid([item("Salt"), item("salt")], "more than once")
        assertInvalid([item("Salt", date: "2027-01-01"), item("SALT", date: "2027-01-01")], "more than once")
        assertInvalid([item("Café"), item("Cafe\u{301}")], "more than once")   // composed and decomposed é
        XCTAssertNoThrow(try make([item("Salt", date: "2027-01-01"), item("Salt", date: "2027-02-01"), item("Salt")]))
        assertInvalid([item("A", id: id2), item("B", id: id2)], "share the identifier")
        assertInvalid([item("A", id: "not-a-uuid")], "identifier")
        assertInvalid([item("A", id: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")], "identifier")
    }

    func testHiddenCharactersAndEdgeSpacesAreRefusedInsteadOfPrintedOrChanged() throws {
        assertInvalid([item("Sa\u{07}lt")], "control character")
        assertInvalid([item("Sa\nlt")], "control character")
        assertInvalid([item("Sa\tlt")], "control character")
        assertInvalid([item("Sa\u{2028}lt")], "control character")
        assertInvalid([item(" Salt")], "starts or ends")
        assertInvalid([item("Salt\u{00A0}")], "starts or ends")
        assertInvalid([item("")], "empty")
        XCTAssertNoThrow(try make([item("Zero\u{200D}width"), item("a  b")]))   // inner spaces are the person's
    }

    // MARK: Typed lists

    func testTypedListReadsCommonShapesAndSaysWhatItMerged() throws {
        let data = try fixture("capture-manifest-notes", "txt")
        let read = try CaptureManifest.read(data, fileName: "Pantry walk.txt", now: Date(timeIntervalSince1970: 1_796_581_800))
        XCTAssertEqual(read.request.title, "Pantry walk")
        XCTAssertEqual(read.request.createdAt, "2026-12-06T18:30:00Z")
        XCTAssertEqual(read.request.items.map(\.name), ["Smoked Paprika", "007 Bond Spice", "Salt", "Café – 烧", "Oregano"])
        XCTAssertEqual(read.request.items.map(\.quantity), [2, 3, 3, 4, 2])
        XCTAssertEqual(read.request.items[0].date, "2027-03-01")
        XCTAssertEqual(read.request.items[0].note, "Shelf 3")
        XCTAssertEqual(read.request.items[2].name, "Salt", "the first spelling wins")
        XCTAssertEqual(read.notices.count, 1)
        XCTAssertTrue(read.notices[0].contains("line 6"), read.notices[0])
        // The result is an ordinary request: it round-trips like any other.
        XCTAssertEqual(try CaptureManifest.decode(read.request.encoded()), read.request)
    }

    func testTypedListErrorsNameTheLine() throws {
        func fails(_ text: String, _ needle: String, line: UInt = #line) {
            XCTAssertThrowsError(try CaptureManifest.fromText(text, title: "t"), line: line) {
                XCTAssertTrue(String(describing: $0).contains(needle), "\($0)", line: line)
            }
        }
        fails("Salt\nPepper, two", "Line 2: the quantity “two”")
        fails("Salt\nPepper, 0", "Line 2")
        fails("Salt\nMilk, 1, 2026-02-30", "Line 2")
        fails("Salt, 1, 2026-12-31, ok\nMilk x100", "Line 2")
        fails("# only a comment\n\n", "no items")
        XCTAssertEqual(try CaptureManifest.fromText("\u{FEFF}Salt\r\nPepper x2\r\n", title: "t").request.items.map(\.quantity), [1, 2])
        XCTAssertEqual(try CaptureManifest.fromText("Quantity\nName", title: "t").request.items.map(\.name), ["Quantity", "Name"], "no header unless both words are there")
        XCTAssertEqual(try CaptureManifest.fromText("\"Soup, tomato\", 2", title: "t").request.items.first?.name, "Soup, tomato")
    }

    // MARK: Fit with the local request inbox

    /// Mirrors docs/LABEL-REQUESTS.md (version 1): known keys only, an id of letters, digits and `._-` up to 64,
    /// text of up to three lines and 200 characters, 1 to 50 copies, a requester up to 60 characters, under 16 KB.
    func testEachItemIsAValidSingleLabelRequestForTheInbox() throws {
        let list = try make([item("Smoked Paprika", 2, date: "2027-03-01"), item("007 Bond Spice", 50, id: id2), item("🧂 Salt \"x\" \\", 1, id: id3)], title: String(repeating: "t", count: 60))
        let allowed: Set<String> = ["version", "id", "requester", "text", "icon", "qr", "lengthMM", "copies"]
        for item in list.items {
            let data = item.inboxRequestJSON(requester: list.title)
            XCTAssertLessThan(data.count, 16 * 1024)
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertTrue(Set(object.keys).isSubset(of: allowed), "\(object.keys)")
            XCTAssertEqual(object["version"] as? Int, 1)
            let id = try XCTUnwrap(object["id"] as? String)
            XCTAssertNotNil(id.range(of: #"^[A-Za-z0-9._-]{1,64}$"#, options: .regularExpression), id)
            XCTAssertEqual(id, item.id, "asking again with the same id is the same request")
            let text = try XCTUnwrap(object["text"] as? String)
            XCTAssertLessThanOrEqual(text.split(separator: "\n", omittingEmptySubsequences: false).count, 3)
            XCTAssertLessThanOrEqual(text.count, 200)
            XCTAssertEqual(text, item.labelText)
            XCTAssertTrue((1...50).contains(try XCTUnwrap(object["copies"] as? Int)))
            XCTAssertLessThanOrEqual((try XCTUnwrap(object["requester"] as? String)).count, 60)
        }
        XCTAssertEqual(CaptureManifest.Limits.maxQuantity, 50, "no item can ask for more copies than the inbox allows")
    }

    private func inboxFixture() throws -> [[String: Any]] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("capture-manifest-v1.inbox-requests", "json")) as? [[String: Any]])
    }

    /// The expected requests were derived from the manifest fixture by a separate script, as plain JSON in the
    /// shape docs/LABEL-REQUESTS.md documents and are read by the production inbox parser.
    func testSelectedItemsBecomeTheExactInboxJSONWithStableIDs() throws {
        let manifest = try CaptureManifest.decode(try fixture("capture-manifest-v1", "json"))
        let expected = try inboxFixture()
        let all = manifest.inboxRequests()
        XCTAssertEqual(all.count, expected.count)
        for (request, want) in zip(all, expected) {
            let parsed = try LabelRequest.parse(request.data)
            let item = try XCTUnwrap(manifest.items.first { $0.id == request.itemID })
            XCTAssertEqual(parsed.id, item.id)
            XCTAssertEqual(parsed.copies, item.quantity)
            XCTAssertEqual(parsed.text, item.labelText)
            let got = try XCTUnwrap(JSONSerialization.jsonObject(with: request.data) as? [String: Any])
            XCTAssertEqual(NSDictionary(dictionary: got), NSDictionary(dictionary: want), request.itemID)
            XCTAssertEqual(request.fileName, "\(request.itemID).supvanrequest")
        }
        // A selection keeps list order and only those items.
        let picked = Set([manifest.items[4].id, manifest.items[1].id])
        XCTAssertEqual(manifest.inboxRequests(selecting: picked).map(\.itemID), [manifest.items[1].id, manifest.items[4].id])
        XCTAssertEqual(manifest.inboxRequests(selecting: []).count, 0)
        XCTAssertEqual(manifest.inboxRequests(selecting: ["not-an-item"]).count, 0)
        // Sorted keys: the same bytes on every run.
        XCTAssertEqual(String(decoding: all[1].data, as: UTF8.self),
                       "{\"copies\":5,\"id\":\"\(manifest.items[1].id)\",\"requester\":\"Pantry walk\",\"text\":\"007 Bond Spice Mix\",\"version\":1}")
    }

    func testTransferringTheSameManifestAgainHasTheSameRequestIdentity() throws {
        let data = try fixture("capture-manifest-v1", "json")
        let first = try CaptureManifest.decode(data)
        let again = try CaptureManifest.decode(first.encoded())          // saved and sent on
        let viaRead = try CaptureManifest.read(data, fileName: "other-name.json").request   // a different file name
        XCTAssertEqual(first.inboxRequests().map(\.data), again.inboxRequests().map(\.data))
        XCTAssertEqual(first.inboxRequests().map(\.data), viaRead.inboxRequests().map(\.data))
        // Re-exporting an unchanged list later changes only the time, so the content digest is unchanged.
        let reexported = try CaptureManifest(id: first.id, title: first.title, createdAt: "2030-01-01T00:00:00Z", items: first.items)
        XCTAssertNotEqual(reexported.digest, first.digest)
        XCTAssertEqual(reexported.contentDigest, first.contentDigest)
        XCTAssertEqual(reexported.inboxRequests().map(\.data), first.inboxRequests().map(\.data))
    }

    func testTypedListsGetStableIdentitiesFromTheirContent() throws {
        let text = String(decoding: try fixture("capture-manifest-notes", "txt"), as: UTF8.self)
        let a = try CaptureManifest.fromText(text, title: "Pantry", now: Date(timeIntervalSince1970: 1_796_581_800)).request
        let b = try CaptureManifest.fromText(text.replacingOccurrences(of: "\n", with: "\r\n"), title: "Pantry", now: Date(timeIntervalSince1970: 1_800_000_000)).request
        XCTAssertEqual(a.id, b.id, "line endings and import time do not change identity")
        XCTAssertEqual(a.items.map(\.id), b.items.map(\.id))
        XCTAssertEqual(a.contentDigest, b.contentDigest)
        XCTAssertEqual(a.inboxRequests().map(\.data), b.inboxRequests().map(\.data))
        XCTAssertTrue(a.items.allSatisfy { CaptureManifest.isIdentifier($0.id) })
        let other = try CaptureManifest.fromText(text + "Pepper\n", title: "Pantry").request
        XCTAssertNotEqual(a.id, other.id)
        XCTAssertTrue(Set(a.items.map(\.id)).isDisjoint(with: other.items.map(\.id)), "another list never reuses an inbox request id")
    }

    // MARK: Review and staging

    func testPlanRendersEveryItemAtItsQuantityWithTheDateOnTheLabel() throws {
        let request = try make([item("Smoked Paprika", 2, date: "2027-03-01"), item("007", 3), item("Café – 烧", 1)])
        let plan = request.plan()
        XCTAssertEqual(plan.items.map(\.copies), [2, 3, 1])
        XCTAssertEqual(plan.estimate().labels, request.totalLabels)
        let labels = try plan.renderAll()
        XCTAssertEqual(labels.map(\.copies), [2, 3, 1])
        XCTAssertEqual(labels.map(\.name), ["Smoked Paprika", "007", "Café – 烧"])
        XCTAssertTrue(labels.allSatisfy { $0.bitmap.height == headDots })
        let fixed = try request.plan(lengthMM: 60).renderAll()
        XCTAssertTrue(fixed.allSatisfy { $0.bitmap.width == 60 * dotsPerMM })
    }

    func testTimestampIsUTCAndFixedWidth() {
        XCTAssertEqual(CaptureManifest.timestamp(Date(timeIntervalSince1970: 0)), "1970-01-01T00:00:00Z")
        XCTAssertEqual(CaptureManifest.timestamp(Date(timeIntervalSince1970: 1_796_581_800)), "2026-12-06T18:30:00Z")
    }

    // MARK: What this Mac has already staged

    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-ledger-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    func testLedgerRemembersAStagingAcrossRelaunchAndSeparatesRepeatsFromEdits() throws {
        let dir = try temporaryDirectory()
        let request = try make([item("Salt", 2)])
        let ledger = CaptureManifestLedger(directory: dir)
        XCTAssertEqual(try ledger.status(of: request), .new)
        try ledger.record(request, labels: 2, at: Date(timeIntervalSince1970: 1_796_581_800))

        let relaunched = CaptureManifestLedger(directory: dir)
        guard case .alreadyStaged(let entry) = try relaunched.status(of: request) else { return XCTFail("expected a repeat") }
        XCTAssertEqual(entry.labels, 2)
        XCTAssertEqual(entry.stagedAt, Date(timeIntervalSince1970: 1_796_581_800))

        let reexported = try CaptureManifest(id: id1, title: "Test list", createdAt: "2027-01-01T00:00:00Z", items: request.items)
        guard case .alreadyStaged = try relaunched.status(of: reexported) else { return XCTFail("an unchanged re-export is a repeat") }
        let edited = try CaptureManifest(id: id1, title: "Test list", createdAt: stamp, items: [item("Salt", 3)])
        guard case .changedSinceStaged = try relaunched.status(of: edited) else { return XCTFail("expected a changed request") }
        let other = try CaptureManifest(id: id2, title: "Test list", createdAt: stamp, items: request.items)
        XCTAssertEqual(try relaunched.status(of: other), .new)
    }

    func testLedgerNeverReplacesAFileItCannotRead() throws {
        let dir = try temporaryDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ledger = CaptureManifestLedger(directory: dir)
        let request = try make([item("Salt")])
        for damaged in ["{ not json", "{\"version\":9,\"entries\":[]}"] {
            try Data(damaged.utf8).write(to: ledger.file)
            XCTAssertThrowsError(try ledger.status(of: request))
            XCTAssertThrowsError(try ledger.record(request, labels: 1))
            XCTAssertEqual(try String(contentsOf: ledger.file, encoding: .utf8), damaged, "the unreadable file is left as it was")
        }
    }

    func testLedgerKeepsOnlyTheNewestEntries() throws {
        let dir = try temporaryDirectory()
        let ledger = CaptureManifestLedger(directory: dir)
        for index in 0..<(CaptureManifestLedger.maxEntries + 5) {
            let request = try CaptureManifest(id: UUID().uuidString.lowercased(), title: "List \(index)", createdAt: stamp, items: [item("Salt")])
            try ledger.record(request, labels: 1, at: Date(timeIntervalSince1970: Double(index)))
        }
        let entries = try ledger.entries()
        XCTAssertEqual(entries.count, CaptureManifestLedger.maxEntries)
        XCTAssertEqual(entries.first?.title, "List 5")
        XCTAssertEqual(entries.last?.title, "List \(CaptureManifestLedger.maxEntries + 4)")
    }
}
