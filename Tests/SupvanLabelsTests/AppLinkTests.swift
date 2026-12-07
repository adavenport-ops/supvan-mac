import Foundation
import XCTest
@testable import SupvanLabels

final class AppLinkTests: XCTestCase {
    func link(_ s: String) -> AppLink? { URL(string: s).flatMap(AppLink.init) }

    func testParse() {
        XCTAssertEqual(link("supvanprint://quick?text=Spare%20cables"), .quick(text: "Spare cables", icon: nil))
        XCTAssertEqual(link("SUPVANPRINT://Quick?text=Router&icon=router"), .quick(text: "Router", icon: "router"))
        XCTAssertEqual(link("supvanprint://quick"), .quick(text: "", icon: nil))
        XCTAssertEqual(link("supvanprint://designer?template=wifi-qr"), .designer(template: "wifi-qr"))
        XCTAssertEqual(link("supvanprint://designer"), .designer(template: nil))
        XCTAssertEqual(link("supvanprint://setup"), .setup)
        XCTAssertEqual(link("supvanprint://describe?text=spare%20keys%20for%20the%20shed"), .describe(text: "spare keys for the shed"))
        XCTAssertEqual(link("supvanprint://describe"), .describe(text: ""))
        XCTAssertNil(link("supvanprint://print?text=x"))                 // no link prints
        XCTAssertNil(link("https://quick?text=x"))
    }

    func testLimits() {
        let long = String(repeating: "a", count: 500)
        guard case .quick(let t, _)? = link("supvanprint://quick?text=\(long)") else { return XCTFail() }
        XCTAssertEqual(t.count, 200)
        guard case .quick(let lines, _)? = link("supvanprint://quick?text=a%0Ab%0Ac%0Ad") else { return XCTFail() }
        XCTAssertEqual(lines, "a\nb\nc")
        let longer = String(repeating: "b", count: 700)
        guard case .describe(let described)? = link("supvanprint://describe?text=\(longer)") else { return XCTFail() }
        XCTAssertEqual(described.count, 500)
    }

    func testRoundTrip() {
        for l in [AppLink.quick(text: "Bin 4 & 5 / top", icon: "box"), .quick(text: "x", icon: nil), .designer(template: "/tmp/a b.json"), .designer(template: nil), .setup,
                  .describe(text: "smoked paprika, opened today"), .describe(text: "")] {
            XCTAssertEqual(AppLink(l.url), l, l.url.absoluteString)
        }
    }
}
