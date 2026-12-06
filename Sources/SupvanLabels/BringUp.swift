// First-run setup support (#28): the test-pattern checks, illustrations of
// what common faults look like, and the prefilled bring-up report link.
// Pure data, so the wording and the URL are tested on Linux; the app draws it.

import Foundation
import SupvanCore

public enum BringUp {
    /// One row of docs/HARDWARE-TEST.md. `report` is the matching checkbox in
    /// .github/ISSUE_TEMPLATE/printer_bringup_report.yml.
    public struct Check: Identifiable, Hashable, Sendable {
        public let id: String
        public let title: String
        public let pass: String
        public let failMeans: String
        public let report: String
    }

    public static let checks: [Check] = [
        Check(id: "printed", title: "Printed", pass: "A 50 mm strip came out with the pattern on it.",
              failMeans: "Nothing printed: check the tape, the density and the frame log.", report: "Printed at all"),
        Check(id: "wedge", title: "Wedge", pass: "The solid wedge is at the end that came out first, on the top edge, as on screen.",
              failMeans: "Rows or columns are reversed: the image is mirrored or flipped.", report: "Wedge at the leading end, not mirrored"),
        Check(id: "border", title: "Border", pass: "The border is unbroken on all four sides.",
              failMeans: "A missing long edge means the head clips rows; a missing short edge means margins or end trim are wrong.",
              report: "Border complete on all four sides"),
        Check(id: "band", title: "Dashed rows", pass: "Two dashed lines run just inside the top and bottom edges.",
              failMeans: "If only these survive at the edges, the printer clips to the 88-dot band.", report: "Dashed 88-dot band rows visible"),
        Check(id: "centre", title: "Centre", pass: "The diamond sits in the middle of the tape, within half a millimetre.",
              failMeans: "The print is offset across the tape (the g15 profile has offsets).", report: "Centred across the tape"),
        Check(id: "grid", title: "Grid", pass: "The grid squares measure 5 mm.",
              failMeans: "Scale is wrong: the printer is not 8 dots per mm.", report: "5 mm grid measures 5 mm"),
    ]

    /// What the pattern looks like when it is right, and when a common fault
    /// hits it. Illustrations, made by transforming the real pattern; not photos.
    public struct Example: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let caption: String
        public let bitmap: Bitmap
        public let good: Bool
    }

    public static func examples(lengthMM: Int = 50) -> [Example] {
        let p = TestPattern.borderAndGrid(lengthMM: lengthMM)
        let w = p.width, h = p.height
        let mirrored = Bitmap(width: w, height: h) { x, y in p[w - 1 - x, y] }
        let clipped = Bitmap(width: w, height: h) { x, y in y >= 4 && y < h - 4 && p[x, y] }
        let offset = Bitmap(width: w, height: h) { x, y in y >= 8 && p[x, y - 8] }
        return [
            Example(id: "good", title: "Good", caption: "Wedge top left, full border, diamond centred.", bitmap: p, good: true),
            Example(id: "mirrored", title: "Mirrored", caption: "Wedge at the wrong end.", bitmap: mirrored, good: false),
            Example(id: "clipped", title: "Clipped", caption: "Top and bottom border missing.", bitmap: clipped, good: false),
            Example(id: "offset", title: "Offset", caption: "Pattern pushed across the tape; bottom edge lost.", bitmap: offset, good: false),
        ]
    }

    /// A new-issue link with the bring-up report form prefilled. The frame log
    /// is too large for a URL; the person pastes it from the clipboard.
    public static func reportURL(model: String, profile: String, tape: String, passed: Set<String>, notes: String = "",
                                 repo: String = "adavenport-ops/supvan-mac") -> URL {
        let lines = checks.map { "- [\(passed.contains($0.id) ? "x" : " ")] \($0.report)" }
        let body = (["Test pattern result:"] + lines + (notes.isEmpty ? [] : ["", notes])).joined(separator: "\n")
        var c = URLComponents(string: "https://github.com/\(repo)/issues/new")!
        c.queryItems = [
            URLQueryItem(name: "template", value: "printer_bringup_report.yml"),
            URLQueryItem(name: "title", value: "Bring-up: \(model), \(profile)"),
            URLQueryItem(name: "model", value: model),
            URLQueryItem(name: "profile", value: profile),
            URLQueryItem(name: "tape", value: tape),
            URLQueryItem(name: "notes", value: body),
        ]
        // URLComponents leaves "+" alone, which a query reads as a space.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }
}
