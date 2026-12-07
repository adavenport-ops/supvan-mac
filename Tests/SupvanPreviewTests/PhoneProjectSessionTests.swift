import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP
import XCTest
@testable import SupvanPreview

final class PhoneProjectSessionTests: XCTestCase {
    func testEditedPhoneReviewReachesMacWithTheExactPNGAndCanBeTakenOnce() async throws {
        let clock = Clock()
        let session = PhoneProjectSession(profile: .eSeries, existing: ["Brown rice"], now: { clock.now })
        addTeardownBlock { await session.close() }
        let link = try await session.listen(host: "127.0.0.1")
        let port = UInt16(try XCTUnwrap(link.port))
        let origin = "http://127.0.0.1:\(port)"
        let token = try XCTUnwrap(link.fragment)
        XCTAssertEqual(RawHTTP.request("GET", "/", port: port)?.status, 200)
        XCTAssertEqual(RawHTTP.request("GET", "/phone-project.js", port: port)?.status, 200)

        func post(_ path: String, _ args: JSON) throws -> RawHTTP.Response {
            try XCTUnwrap(RawHTTP.request("POST", path, port: port, token: token, json: args, extra: ["Origin": origin]))
        }
        let project = "I’m organising my pantry"
        let initial = try post("/preview", ["project": .string(project), "items": [
            ["name": "Red lentils", "detail": "", "copies": 1], ["name": " red lentils ", "detail": "", "copies": 1]
        ]])
        let firstID = try XCTUnwrap(JSON.parse(initial.body)["review_id"])
        clock.advance(1)
        let updated = try post("/preview", ["project": .string(project), "items": [
            ["name": "Red lentils", "detail": "Dry goods", "copies": 2],
            ["name": "Flour", "detail": "", "copies": 1],
            ["name": " flour ", "detail": "", "copies": 1],
            ["name": "Brown rice", "detail": "", "copies": 1]
        ]])
        XCTAssertEqual(updated.status, 200)
        let preview = try JSON.parse(updated.body)
        XCTAssertEqual(preview["label_count"], 3)
        XCTAssertEqual(preview["tape_mm"], 135)
        XCTAssertEqual(preview["rows"]?.array?[2]["duplicate_of"], 2)
        XCTAssertEqual(preview["rows"]?.array?[3]["existing"], true)
        let before = await session.submission()
        XCTAssertNil(before)
        XCTAssertEqual(try post("/submit", ["review_id": firstID]).status, 409)

        let id = try XCTUnwrap(preview["review_id"])
        XCTAssertEqual(try post("/submit", ["review_id": id]).status, 200)
        XCTAssertEqual(try post("/submit", ["review_id": id]).status, 200)
        let received = await session.submission()
        let submission = try XCTUnwrap(received)
        XCTAssertEqual(submission.estimate.tapeMM, 135)
        XCTAssertEqual(submission.rows.map(\.label.copies), [2, 1])
        XCTAssertEqual(submission.rows.map(\.label.name), ["Red lentils · Dry goods", "Flour"])
        for row in submission.rows {
            let phonePNG = try XCTUnwrap(preview["rows"]?.array?[row.id - 1]["preview"]?.string)
            XCTAssertEqual(Data(base64Encoded: phonePNG), row.png)
            let layout = LabelLayout(labelLengthMM: 45, profile: submission.profile)
            XCTAssertEqual(row.png, PNG.encode(try layout.printedDots(for: row.label.bitmap), scale: 1))
        }
        let wrong = await session.take(id: submission.id, profile: .g15)
        XCTAssertNil(wrong)
        let approved = await session.take(id: submission.id, profile: .eSeries)
        XCTAssertEqual(approved?.id, submission.id)
        let repeated = await session.take(id: submission.id, profile: .eSeries)
        XCTAssertNil(repeated)
    }

    func testSessionRejectsInvalidOriginMissingTokenWrongHostAndExpiredCalls() async throws {
        let clock = Clock()
        let session = PhoneProjectSession(profile: .eSeries, existing: [], now: { clock.now })
        addTeardownBlock { await session.close() }
        XCTAssertFalse(PhoneProjectSession.isPrivateIPv4("0.0.0.0"))
        XCTAssertFalse(PhoneProjectSession.isPrivateIPv4("8.8.8.8"))
        XCTAssertFalse(PhoneProjectSession.isPrivateIPv4("172.32.0.1"))
        XCTAssertTrue(PhoneProjectSession.isPrivateIPv4("172.19.1.10"))
        let link = try await session.listen(host: "127.0.0.1")
        let port = UInt16(try XCTUnwrap(link.port))
        let origin = "http://127.0.0.1:\(port)"
        let token = try XCTUnwrap(link.fragment)
        let args: JSON = ["project": "Pantry", "items": [["name": "Tea", "detail": "", "copies": 1]]]
        XCTAssertEqual(RawHTTP.request("POST", "/preview", port: port, json: args, extra: ["Origin": origin])?.status, 403)
        XCTAssertEqual(RawHTTP.request("POST", "/preview", port: port, token: token, json: args,
                                      extra: ["Origin": "https://example.test"])?.status, 403)
        XCTAssertEqual(RawHTTP.request("GET", "/", port: port, hostHeader: "example.test")?.status, 403)
        XCTAssertEqual(RawHTTP.request("POST", "/mcp", port: port, token: token, json: args, extra: ["Origin": origin])?.status, 404)
        clock.advance(PhoneProjectSession.lifetime + 1)
        XCTAssertEqual(RawHTTP.request("POST", "/preview", port: port, token: token, json: args, extra: ["Origin": origin])?.status, 410)
    }
}
