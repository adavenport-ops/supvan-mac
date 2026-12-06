import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class BringUpTests: XCTestCase {
    /// The setup checklist and the issue form must name the same checks, or a
    /// prefilled report would not match the boxes a reader sees.
    func testChecksMatchIssueForm() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let form = try String(contentsOf: root.appendingPathComponent(".github/ISSUE_TEMPLATE/printer_bringup_report.yml"), encoding: .utf8)
        let boxes = form.split(separator: "\n").compactMap { line -> String? in
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("- label: ") ? String(t.dropFirst("- label: ".count)) : nil
        }
        XCTAssertEqual(BringUp.checks.map(\.report), boxes)
        XCTAssertEqual(Set(BringUp.checks.map(\.id)).count, BringUp.checks.count)
    }

    func testExamplesShowTheirFault() {
        let ex = Dictionary(uniqueKeysWithValues: BringUp.examples().map { ($0.id, $0.bitmap) })
        let good = try! XCTUnwrap(ex["good"])
        XCTAssertEqual(good, TestPattern.borderAndGrid(lengthMM: 50))
        XCTAssertTrue(good[0, 0] && good[2, 20])                          // wedge at the leading end
        let mirrored = ex["mirrored"]!
        XCTAssertFalse(mirrored[2, 20]); XCTAssertTrue(mirrored[good.width - 3, 20])
        let clipped = ex["clipped"]!
        XCTAssertFalse((0..<good.width).contains { clipped[$0, 0] || clipped[$0, good.height - 1] })
        XCTAssertTrue(clipped[0, 4])                                       // dashed band rows survive
        let offset = ex["offset"]!
        XCTAssertTrue(offset[good.width / 2, good.height / 2 + 8])        // diamond moved by 1 mm
        XCTAssertEqual(BringUp.examples().filter(\.good).count, 1)
    }

    func testReportURL() throws {
        let u = BringUp.reportURL(model: "Katasymbol E11 (G15)", profile: "e-series", tape: "15 mm continuous",
                                  passed: ["printed", "wedge"], notes: "Density 5+")
        let c = try XCTUnwrap(URLComponents(url: u, resolvingAgainstBaseURL: false))
        XCTAssertEqual(c.host, "github.com")
        XCTAssertEqual(c.path, "/adavenport-ops/supvan-mac/issues/new")
        let q = Dictionary(uniqueKeysWithValues: (c.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(q["template"], "printer_bringup_report.yml")
        XCTAssertEqual(q["profile"], "e-series")
        XCTAssertEqual(q["tape"], "15 mm continuous")
        let notes = try XCTUnwrap(q["notes"])
        XCTAssertTrue(notes.contains("- [x] Printed at all"))
        XCTAssertTrue(notes.contains("- [ ] Border complete on all four sides"))
        XCTAssertTrue(notes.hasSuffix("Density 5+"))                      // "+" survives the query
        XCTAssertFalse(u.absoluteString.contains("+"))
    }
}
