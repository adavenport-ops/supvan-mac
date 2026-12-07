import XCTest
@testable import SupvanCore
@testable import SupvanLabels

/// Fixture-only: requests are strings and temporary directories. Nothing here prints.
final class LabelRequestTests: XCTestCase {
    private func parse(_ json: String) throws -> LabelRequest { try LabelRequest.parse(Data(json.utf8)) }

    private func failure(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> LabelRequestError? {
        do { _ = try parse(json); XCTFail("Expected \(json) to be refused", file: file, line: line); return nil }
        catch let error as LabelRequestError { return error }
        catch { XCTFail("Unexpected error \(error)", file: file, line: line); return nil }
    }

    func testAMinimalRequestAndAFullOneParse() throws {
        let minimal = try parse(#"{"version":1,"text":"Red lentils"}"#)
        XCTAssertEqual(minimal.text, "Red lentils")
        XCTAssertEqual(minimal.copies, 1)
        XCTAssertNil(minimal.id)

        let full = try parse(#"{"version":1,"id":"pantry-0042","requester":" Sam ","text":"Red lentils\r\nBest before 2027-03","icon":"wheat","qr":"https://example.com/a","lengthMM":60,"copies":3}"#)
        XCTAssertEqual(full.id, "pantry-0042")
        XCTAssertEqual(full.requester, "Sam")
        XCTAssertEqual(full.text, "Red lentils\nBest before 2027-03")
        XCTAssertEqual(full.lengthMM, 60)
        XCTAssertEqual(full.copies, 3)
    }

    func testARequestWithOnlyAQRValueIsAllowed() throws {
        XCTAssertNoThrow(try parse(#"{"version":1,"qr":"https://example.com"}"#))
        XCTAssertNotNil(failure(#"{"version":1}"#))
    }

    func testVersionIsRequiredAndMustBeSupported() {
        XCTAssertEqual(failure(#"{"text":"A"}"#), .invalid(field: "version", reason: "is required and must be 1."))
        XCTAssertEqual(failure(#"{"version":2,"text":"A"}"#), .unsupportedVersion(2))
        XCTAssertEqual(failure(#"{"version":"1","text":"A"}"#), .invalid(field: "version", reason: "has the wrong type."))
    }

    func testUnknownKeysAreRefusedSoARequestCannotCarryAPathOrACommand() {
        for key in ["path", "template", "folder", "url", "command", "print", "template_json", "Text"] {
            XCTAssertEqual(failure("{\"version\":1,\"text\":\"A\",\"\(key)\":\"/etc/passwd\"}"), .unknownKey(key), key)
        }
    }

    func testWrongTypesAreRefused() {
        XCTAssertNotNil(failure(#"{"version":1,"text":42}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","copies":"2"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","copies":true}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","copies":1.5}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","lengthMM":"50"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","icon":["wheat"]}"#))
    }

    func testTheTopLevelMustBeAnObject() {
        XCTAssertEqual(failure(#"["version",1]"#), .wrongShape("the top level must be an object."))
        XCTAssertEqual(failure(#""text""#), .notJSON, "a bare string is not an object either")
    }

    func testTruncatedAndEmptyInputIsNotJSON() {
        XCTAssertEqual(failure(#"{"version":1,"text":"Red len"#), .notJSON)
        XCTAssertEqual(failure(""), .notJSON)
    }

    func testBoundsAreEnforcedRatherThanQuietlyTruncated() {
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","copies":0}"#))
        XCTAssertNotNil(failure("{\"version\":1,\"text\":\"A\",\"copies\":\(LabelRequest.maxCopies + 1)}"))
        XCTAssertNoThrow(try parse("{\"version\":1,\"text\":\"A\",\"copies\":\(LabelRequest.maxCopies)}"))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","lengthMM":19}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","lengthMM":121}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"1\n2\n3\n4"}"#))
        XCTAssertNoThrow(try parse(#"{"version":1,"text":"1\n2\n3"}"#))
        XCTAssertNotNil(failure("{\"version\":1,\"text\":\"\(String(repeating: "a", count: 201))\"}"))
        XCTAssertNoThrow(try parse("{\"version\":1,\"text\":\"\(String(repeating: "a", count: 200))\"}"))
        XCTAssertNotNil(failure("{\"version\":1,\"qr\":\"\(String(repeating: "q", count: 301))\"}"))
        XCTAssertNotNil(failure("{\"version\":1,\"text\":\"A\",\"requester\":\"\(String(repeating: "r", count: 61))\"}"))
    }

    func testControlCharactersAreRefused() {
        XCTAssertNotNil(failure(#"{"version":1,"text":"A\u0000B"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A\u001bB"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","requester":"Sam\nSmith"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"qr":"a\tb"}"#))
    }

    func testIDsCannotCarryPathsOrHiddenNames() {
        for bad in ["../x", "a/b", "a b", ".hidden", "a\\b", String(repeating: "x", count: 65), "caf\u{e9}"] {
            XCTAssertNotNil(failure("{\"version\":1,\"text\":\"A\",\"id\":\"\(bad.replacingOccurrences(of: "\\", with: "\\\\"))\"}"), bad)
        }
        XCTAssertNoThrow(try parse(#"{"version":1,"text":"A","id":"Pantry_2026-12.06"}"#))
    }

    func testAnUnknownIconIsRefusedNotDropped() {
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","icon":"not-an-icon-at-all"}"#))
        XCTAssertNotNil(failure(#"{"version":1,"text":"A","icon":"../../x"}"#))
    }

    func testAFileOverTheSizeLimitIsRefusedBeforeParsing() {
        let padded = #"{"version":1,"text":"A","requester":""# + String(repeating: " ", count: LabelRequest.maxBytes) + #""}"#
        XCTAssertEqual(failure(padded), .tooLarge(bytes: padded.utf8.count, limit: LabelRequest.maxBytes))
    }

    func testIdentityIgnoresTheIDAndTheRequesterButNotTheLabel() throws {
        let a = try parse(#"{"version":1,"id":"a","requester":"Sam","text":"Flour"}"#)
        let b = try parse(#"{"version":1,"id":"b","requester":"Alex","text":"  Flour  "}"#)
        XCTAssertEqual(a.contentDigest, b.contentDigest)
        XCTAssertNotEqual(a.contentDigest, try parse(#"{"version":1,"text":"Flour","copies":2}"#).contentDigest)
        XCTAssertNotEqual(a.contentDigest, try parse(#"{"version":1,"text":"Flour","lengthMM":40}"#).contentDigest)
        XCTAssertNotEqual(a.contentDigest, try parse(#"{"version":1,"text":"Flour","qr":"x"}"#).contentDigest)
    }

    func testEncodingRoundTripsThroughTheStrictDecoder() throws {
        let request = try LabelRequest(id: "x", requester: "Sam", text: "A\nB", icon: "wheat", qr: "https://example.com", lengthMM: 70, copies: 4).validated()
        XCTAssertEqual(try LabelRequest.parse(try JSONEncoder().encode(request)), request)
    }

    func testRenderingMatchesTheQuickLabelDots() throws {
        let request = try parse(#"{"version":1,"text":"Red lentils\nBest before 2027-03","icon":"wheat","copies":2}"#)
        let proof = try request.render()
        let reference = try Renderer.render(QuickLabel.template("Red lentils\nBest before 2027-03", lengthMM: nil, minMM: 20, maxMM: 120, icon: "wheat", qr: nil))
        XCTAssertEqual(proof.bitmap, reference.bitmap)
        XCTAssertEqual(proof.bitmap.height, headDots)
        XCTAssertEqual(proof.bitmap.width, proof.lengthMM * dotsPerMM)
        XCTAssertEqual(proof.digest, BridgeDigest.sha256Hex(try XCTUnwrap(PackedBitmap(reference.bitmap).decodedPackedBytes)))
        XCTAssertEqual(try request.render(), proof, "drawing is deterministic")
    }

    func testAFixedLengthIsHonoured() throws {
        let proof = try parse(#"{"version":1,"text":"Flour","lengthMM":80}"#).render()
        XCTAssertEqual(proof.lengthMM, 80)
        XCTAssertEqual(proof.bitmap.width, 80 * dotsPerMM)
    }
}
