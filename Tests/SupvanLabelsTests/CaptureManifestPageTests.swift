#if canImport(JavaScriptCore)
import Foundation
import JavaScriptCore
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

/// The capture page carries its own copy of the request rules in JavaScript. These tests run that exact
/// script (the same bytes the phone gets) and hold it to the Swift implementation: same limits, same
/// accept/reject decisions, same digest, same file text.
final class CaptureManifestPageTests: XCTestCase {
    private var html = ""
    private var context: JSContext!
    private var failure: String?

    override func setUpWithError() throws {
        let url = try XCTUnwrap(LabelResources.url("walk-around-capture", "html", in: "Resources/Capture"))
        html = try String(contentsOf: url, encoding: .utf8)
        context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { [weak self] _, exception in self?.failure = exception?.toString() }
        context.setObject(try section(id: "limits"), forKeyedSubscript: "__SUPVAN_LIMITS__" as NSString)
        context.evaluateScript(try section(id: "core"))
        XCTAssertNil(failure, "the core script failed to load: \(failure ?? "")")
    }

    private func section(id: String) throws -> String {
        let open = try XCTUnwrap(html.range(of: "id=\"\(id)\">"), "no script \(id)")
        let close = try XCTUnwrap(html.range(of: "</script>", range: open.upperBound..<html.endIndex))
        return String(html[open.upperBound..<close.lowerBound])
    }

    /// Calls `SupvanCapture.<function>(JSON.parse(argument))` and returns the JSON of the result.
    private func call(_ function: String, _ argument: Any) throws -> Any {
        let input = String(decoding: try JSONSerialization.data(withJSONObject: [argument]), as: UTF8.self)
        context.setObject(input, forKeyedSubscript: "__input" as NSString)
        let value = context.evaluateScript("JSON.stringify(SupvanCapture.\(function).apply(null, JSON.parse(__input)))")
        XCTAssertNil(failure, failure ?? "")
        let text = try XCTUnwrap(value?.toString(), "\(function) returned nothing")
        return try JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])
    }

    private func callMany(_ function: String, _ arguments: [Any]) throws -> Any {
        let input = String(decoding: try JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        context.setObject(input, forKeyedSubscript: "__input" as NSString)
        let value = context.evaluateScript("JSON.stringify(SupvanCapture.\(function).apply(null, JSON.parse(__input)))")
        XCTAssertNil(failure, failure ?? "")
        return try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(value?.toString()).utf8), options: [.fragmentsAllowed])
    }

    private func fixtureText() throws -> String {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "capture-manifest-v1", withExtension: "json", subdirectory: "Fixtures"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private let id1 = "11111111-1111-4111-8111-111111111111"
    private let stamp = "2026-12-06T18:30:00Z"

    private func wire(_ items: [CaptureManifest.Item], title: String = "Test list") -> [String: Any] {
        ["id": id1, "title": title, "createdAt": stamp, "items": items.map { item -> [String: Any] in
            var o: [String: Any] = ["id": item.id, "name": item.name, "quantity": item.quantity]
            if let d = item.date { o["date"] = d }
            if let n = item.note { o["note"] = n }
            return o
        }]
    }

    private func item(_ name: String, _ q: Int = 1, date: String? = nil, note: String? = nil, n: Int = 0) -> CaptureManifest.Item {
        .init(id: String(format: "00000000-0000-4000-8000-%012d", n), name: name, quantity: q, date: date, note: note)
    }

    // MARK: Contract

    func testPublishedLimitsAreTheSwiftLimits() throws {
        let limits = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(try section(id: "limits").utf8)) as? [String: Any])
        typealias L = CaptureManifest.Limits
        let expected: [String: Any] = [
            "maxFileBytes": L.maxFileBytes, "maxItems": L.maxItems, "maxNameCharacters": L.maxNameCharacters,
            "maxNoteCharacters": L.maxNoteCharacters, "maxTitleCharacters": L.maxTitleCharacters, "minQuantity": L.minQuantity,
            "maxQuantity": L.maxQuantity, "maxTotalLabels": L.maxTotalLabels, "minYear": L.minYear, "maxYear": L.maxYear,
            "schema": CaptureManifest.schemaID,
        ]
        XCTAssertEqual(Set(limits.keys), Set(expected.keys))
        for (key, value) in expected { XCTAssertEqual("\(limits[key] ?? "")", "\(value)", key) }
    }

    func testPageUsesNoNetworkAndNoOutsideFiles() {
        XCTAssertTrue(html.contains("default-src 'none'"), "a content-security policy that forbids every network request")
        for forbidden in ["http://", "https://", "<link ", "src=\"", "@import", "fetch(", "XMLHttpRequest", "WebSocket", "sendBeacon", "navigator.serviceWorker"] {
            XCTAssertFalse(html.contains(forbidden), "the page must stand alone: \(forbidden)")
        }
        XCTAssertLessThan(html.utf8.count, 64 * 1024, "small enough to send in a message")
    }

    func testSHA256KnownAnswers() throws {
        XCTAssertEqual(try call("sha256Hex", "") as? String, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(try call("sha256Hex", "abc") as? String, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let long = String(repeating: "a", count: 1000)
        XCTAssertEqual(try call("sha256Hex", long) as? String, BridgeDigest.sha256Hex(Data(long.utf8)))
        XCTAssertEqual(try call("sha256Hex", "🧂 Café 烧 \u{0}") as? String, BridgeDigest.sha256Hex(Data("🧂 Café 烧 \u{0}".utf8)))
    }

    // MARK: Same file, both directions

    func testFixtureTheBrowserWroteIsValidToTheScriptAndToSwift() throws {
        let text = try fixtureText()
        let parsed = try XCTUnwrap(try call("parse", text) as? [String: Any])
        XCTAssertNil(parsed["error"], "\(parsed)")
        let request = try CaptureManifest.decode(Data(text.utf8))
        XCTAssertEqual((parsed["request"] as? [String: Any])?["digest"] as? String, request.digest)
    }

    func testScriptAndSwiftAgreeOnDigestAndFileTextForAwkwardInput() throws {
        let cases: [[CaptureManifest.Item]] = [
            [item("Salt")],
            [item("Smoked Paprika", 2, date: "2027-03-01", note: "Shelf 3"), item("007", 3, n: 1)],
            [item("quote \" and backslash \\ and slash /"), item("🧂 Salt", 1, n: 1), item("Café – 烧", 50, n: 2), item("مرحبا", 1, n: 3)],
            [item("Cafe\u{301}"), item("ZWJ 👨\u{200D}👩\u{200D}👧", 1, n: 1), item("tab-free a  b", 1, date: "2028-02-29", n: 2)],
            [item("é", 1, note: "ø æ å", n: 0), item(String(repeating: "🧂", count: 60), 1, n: 1)],
        ]
        for items in cases {
            let swiftRequest = try CaptureManifest(id: id1, title: "Walk · Ünï 🧂", createdAt: stamp, items: items)
            let built = try XCTUnwrap(try call("build", wire(items, title: "Walk · Ünï 🧂")) as? [String: Any])
            let request = try XCTUnwrap(built["request"] as? [String: Any], "\(built)")
            XCTAssertEqual(request["digest"] as? String, swiftRequest.digest, "digest for \(items.map(\.name))")
            let text = try XCTUnwrap(try call("serialise", request) as? String)
            XCTAssertEqual(text, String(decoding: swiftRequest.encoded(), as: UTF8.self), "file text for \(items.map(\.name))")
            XCTAssertEqual(try CaptureManifest.decode(Data(text.utf8)), swiftRequest)
            // And back: the script accepts what Swift wrote.
            let reparsed = try XCTUnwrap(try call("parse", String(decoding: swiftRequest.encoded(), as: UTF8.self)) as? [String: Any])
            XCTAssertNil(reparsed["error"], "\(reparsed)")
        }
    }

    func testScriptRejectsWhatSwiftRejectsOnATamperedFile() throws {
        let text = try fixtureText()
        for (from, to) in [("\"quantity\": 5, \"date\"", "\"quantity\": 6, \"date\""), ("Pantry walk", "Pantry walks"), ("2027-03-01", "2027-03-02")] {
            let changed = text.replacingOccurrences(of: from, with: to)
            XCTAssertNotEqual(changed, text)
            let parsed = try XCTUnwrap(try call("parse", changed) as? [String: Any])
            XCTAssertNotNil(parsed["error"], "\(from) → \(to)")
            XCTAssertThrowsError(try CaptureManifest.decode(Data(changed.utf8)))
        }
    }

    // MARK: Same decisions

    func testScriptAndSwiftAcceptTheSameNames() throws {
        let names = ["Salt", "007", "a  b", "Zero\u{200D}width", "\u{FEFF}x", "x\u{FEFF}", "ok\u{200B}", String(repeating: "🧂", count: 60), String(repeating: "🧂", count: 61),
                     String(repeating: "n", count: 60), String(repeating: "n", count: 61), "", " lead", "trail ", "tab\there", "line\nbreak", "bell\u{07}", "nul\u{0}",
                     "ls\u{2028}x", "ps\u{2029}x", "nbsp\u{00A0}", "\u{00A0}nbsp", "ideographic\u{3000}", "em\u{2003}", "Café", "Cafe\u{301}", "😀", "\u{1F9C2}"]
        for name in names {
            let swiftOK = (try? CaptureManifest.clean(name, field: "n", limit: 60)) != nil
            let script = try callMany("cleanError", [name, "n", 60]) as? String
            XCTAssertEqual(script == "", swiftOK, "name \(name.debugDescription): script “\(script ?? "nil")”, swift \(swiftOK)")
        }
    }

    func testScriptAndSwiftAcceptTheSameItems() throws {
        let cases: [(CaptureManifest.Item, String)] = [
            (item("Salt", 1), "ok"), (item("Salt", 50), "ok"), (item("Salt", 0), "quantity 0"), (item("Salt", 51), "quantity 51"), (item("Salt", -1), "negative"),
            (item("Salt", 1, date: "2028-02-29"), "leap"), (item("Salt", 1, date: "2027-02-29"), "not leap"), (item("Salt", 1, date: "2026-04-31"), "april 31"),
            (item("Salt", 1, date: "1970-01-01"), "min"), (item("Salt", 1, date: "1969-12-31"), "before min"), (item("Salt", 1, date: "2199-12-31"), "max"),
            (item("Salt", 1, date: "2200-01-01"), "after max"), (item("Salt", 1, date: "2026-1-1"), "short"), (item("Salt", 1, date: "12/31/2026"), "us"),
            (item("Salt", 1, date: "2026-12-06T00:00:00Z"), "instant"), (item("Salt", 1, date: "٢٠٢٦-١٢-٠٦"), "arabic-indic digits"),
            (item("Salt", 1, note: String(repeating: "n", count: 80)), "note 80"), (item("Salt", 1, note: String(repeating: "n", count: 81)), "note 81"),
            (item("Salt", 1, note: " pad"), "note edge space"), (item("Salt", 1, note: "a\nb"), "note newline"),
        ]
        for (entry, label) in cases {
            let swiftOK = (try? CaptureManifest(id: id1, title: "t", createdAt: stamp, items: [entry])) != nil
            let built = try XCTUnwrap(try call("build", wire([entry], title: "t")) as? [String: Any])
            XCTAssertEqual(built["request"] != nil, swiftOK, "\(label): script \(built), swift \(swiftOK)")
        }
        // Whole-request rules.
        let dups = [item("Salt", 1, n: 0), item("SALT", 1, n: 1)]
        XCTAssertNil((try? CaptureManifest(id: id1, title: "t", createdAt: stamp, items: dups)))
        XCTAssertNotNil((try callMany("build", [wire(dups)]) as? [String: Any])?["error"])
        let accents = [item("Café", 1, n: 0), item("Cafe\u{301}", 1, n: 1)]   // composed vs decomposed
        XCTAssertNil((try? CaptureManifest(id: id1, title: "t", createdAt: stamp, items: accents)))
        XCTAssertNotNil((try callMany("build", [wire(accents)]) as? [String: Any])?["error"])
        let sameNameDifferentDates = [item("Salt", 1, date: "2027-01-01", n: 0), item("Salt", 1, date: "2027-01-02", n: 1), item("Salt", 1, n: 2)]
        XCTAssertNotNil((try? CaptureManifest(id: id1, title: "t", createdAt: stamp, items: sameNameDifferentDates)))
        XCTAssertNil((try callMany("build", [wire(sameNameDifferentDates)]) as? [String: Any])?["error"])
        let bulk = (0..<11).map { item("Bulk \($0)", 50, n: $0) }
        XCTAssertNil((try? CaptureManifest(id: id1, title: "t", createdAt: stamp, items: bulk)))
        XCTAssertNotNil((try callMany("build", [wire(bulk)]) as? [String: Any])?["error"])
    }

    // MARK: What the page does when you add the same thing twice

    func testAddingTheSameItemAgainAddsToItsQuantityUnlessTheDateDiffers() throws {
        let existing: [[String: Any]] = [["id": item("x").id, "name": "Smoked Paprika", "quantity": 2, "date": "2027-03-01"]]
        let same: [String: Any] = ["id": item("y", n: 1).id, "name": "smoked paprika", "quantity": 3, "date": "2027-03-01"]
        let merged = try XCTUnwrap(try callMany("addOrMerge", [existing, same]) as? [String: Any])
        XCTAssertEqual(merged["merged"] as? Bool, true)
        XCTAssertEqual(((merged["items"] as? [[String: Any]])?.first?["quantity"] as? Int), 5)
        XCTAssertEqual(((merged["items"] as? [[String: Any]])?.first?["name"] as? String), "Smoked Paprika", "the first spelling stays")
        var otherDate = same; otherDate["date"] = "2027-06-01"
        let added = try XCTUnwrap(try callMany("addOrMerge", [existing, otherDate]) as? [String: Any])
        XCTAssertEqual(added["merged"] as? Bool, false)
        XCTAssertEqual((added["items"] as? [Any])?.count, 2)
        var tooMany = same; tooMany["quantity"] = 49
        let refused = try XCTUnwrap(try callMany("addOrMerge", [existing, tooMany]) as? [String: Any])
        XCTAssertNotNil(refused["error"])
        XCTAssertEqual((refused["items"] as? [Any])?.count, 1, "a refused add changes nothing")
        let full = (0..<100).map { ["id": item("i", n: $0).id, "name": "Item \($0)", "quantity": 1] as [String: Any] }
        let overflow = try XCTUnwrap(try callMany("addOrMerge", [full, ["id": item("z", n: 200).id, "name": "One more", "quantity": 1] as [String: Any]]) as? [String: Any])
        XCTAssertNotNil(overflow["error"])
    }
}
#endif
