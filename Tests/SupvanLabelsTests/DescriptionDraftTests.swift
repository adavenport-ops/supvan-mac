import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class DescriptionDraftTests: XCTestCase {
    private let original = Template(name: "Stock", lengthMM: 50, elements: [], tape: "continuous")

    func testLiteralsStayOutOfLayoutInstructionsAndQRBytesStayExact() throws {
        let payload = " HTTPS://Example.org/A%2fb?x=01+02 "
        let draft = try DescriptionDraft.interpreting("A centred label reading “NO BORDER” with “Drawer 02” below and QR for “\(payload)”")
        XCTAssertEqual(draft.title, "NO BORDER")
        XCTAssertEqual(draft.subtitle, "Drawer 02")
        XCTAssertFalse(draft.style.framed)
        XCTAssertTrue(draft.style.centred)
        for profile in ProtocolProfile.allCases {
            let template = try draft.template(on: original, profile: profile)
            let result = try Renderer.render(template)
            XCTAssertTrue(result.warnings.isEmpty)
            XCTAssertTrue(LabelLayout(labelLengthMM: template.lengthMM, profile: profile).warnings(for: result.bitmap).isEmpty)
            guard case .qr(let qr) = template.elements.first else { return XCTFail("Expected QR layer") }
            XCTAssertEqual(Array(qr.data.utf8), Array(payload.utf8))
            let code = try QRCode.encode(text: qr.data)
            let scale = qr.size / code.size
            XCTAssertGreaterThanOrEqual(scale, 2)
            let padding = scale * 4
            for y in (qr.y - padding)..<(qr.y + qr.size + padding) {
                for x in (qr.x - padding)..<(qr.x + qr.size + padding)
                    where !(qr.x..<(qr.x + qr.size)).contains(x) || !(qr.y..<(qr.y + qr.size)).contains(y) {
                    XCTAssertFalse(result.bitmap[x, y], "QR quiet zone at \(x), \(y)")
                }
            }
        }
    }

    func testRevisionsOnlyChangeRequestedDataAndExplicitLayoutWins() throws {
        let first = try DescriptionDraft.interpreting("framed label \"Cable kit\" with subtitle \"Box 2\" and QR code for \"ITEM-006\"")
        var revised = try DescriptionDraft.interpreting("Change the subtitle to “Shelf B” and remove the border", previous: first, suggested: .init(framed: true))
        XCTAssertEqual(revised, .init(title: "Cable kit", subtitle: "Shelf B", qr: "ITEM-006"))
        revised = try DescriptionDraft.interpreting("centre the text and remove the QR code", previous: revised)
        XCTAssertEqual(revised, .init(title: "Cable kit", subtitle: "Shelf B", style: .init(centred: true)))
    }

    func testBareTitleAndQRAlone() throws {
        XCTAssertEqual(try DescriptionDraft.interpreting("Make a label that says Spare Keys").title, "Spare Keys")
        let draft = try DescriptionDraft.interpreting("QR for “bin:07”")
        let template = try draft.template(on: original, profile: .eSeries)
        XCTAssertEqual(template.elements.count, 1)
        guard case .qr(let qr) = template.elements[0] else { return XCTFail("Expected QR layer") }
        XCTAssertEqual(qr.data, "bin:07")
    }

    func testModelSourceSpansSupportOrdinaryPhrasingAndRejectChangedValues() throws {
        let prompt = "Make a label for Spare keys with a subtitle Drawer 2 and a QR code for bin:07"
        let suggestion = DraftContentSuggestion(title: "Spare keys", subtitle: "Drawer 2", qr: "bin:07")
        let result = try DescriptionDraft.interpreting(prompt, content: suggestion)
        XCTAssertEqual(result, .init(title: "Spare keys", subtitle: "Drawer 2", qr: "bin:07"))
        for verb in ["titled", "named"] {
            let revision = "Make a framed label \(verb) Spare keys with subtitle Drawer 2 and a QR code for bin:07"
            let revised = try DescriptionDraft.interpreting(revision, previous: .init(title: "Before"), content: suggestion)
            XCTAssertEqual(revised, .init(title: "Spare keys", subtitle: "Drawer 2", qr: "bin:07", style: .init(framed: true)))
        }
        for changed in [
            DraftContentSuggestion(title: "Spare Keys", subtitle: "Drawer 2", qr: "bin:07"),
            DraftContentSuggestion(title: "Spare", subtitle: "Drawer 2", qr: "bin:07"),
            DraftContentSuggestion(title: "Spare keys", subtitle: "Drawer", qr: "bin:07"),
            DraftContentSuggestion(title: "Spare keys", subtitle: "2", qr: "bin:07"),
            DraftContentSuggestion(title: "Drawer 2", subtitle: "Spare keys", qr: "bin:07"),
            DraftContentSuggestion(title: "Spare", subtitle: "Drawer", qr: "2"),
            DraftContentSuggestion(title: "Spare keys", subtitle: "Invented 25 mg", qr: "bin:07"),
            DraftContentSuggestion(title: "Spare keys", subtitle: "Drawer 2", qr: "bin"),
            DraftContentSuggestion(title: "Spare keys", subtitle: "Drawer 2", qr: "Drawer"),
        ] {
            XCTAssertThrowsError(try DescriptionDraft.interpreting(prompt, content: changed))
        }
        XCTAssertThrowsError(try DescriptionDraft.interpreting("A label with QR for café", content:
            .init(title: nil, subtitle: nil, qr: "cafe\u{301}")))
        XCTAssertThrowsError(try DescriptionDraft.interpreting(prompt))
    }

    func testQuotedAndUnrequestedFieldsOverrideSuggestions() throws {
        let original = DescriptionDraft(title: "Title 01", subtitle: "Right", qr: "id:/02")
        let suggested = DraftContentSuggestion(title: "subtitle", subtitle: "Wrong", qr: "subtitle")
        let revised = try DescriptionDraft.interpreting("Change subtitle to “Drawers”", previous: original, content: suggested)
        XCTAssertEqual(revised, .init(title: "Title 01", subtitle: "Drawers", qr: "id:/02"))
    }

    func testAmbiguousDescriptionsRequireClarification() {
        let previous = DescriptionDraft(title: "Rope")
        for prompt in ["Add a QR code", "Use a logo", "Change the colour", "Title “unfinished",
                       "Label “one” with “two” and “three”", "Make up a subtitle", "Make a label for parts with a QR"] {
            XCTAssertThrowsError(try DescriptionDraft.interpreting(prompt, previous: previous), prompt)
        }
    }

    func testUnrenderableContentAndUnscannableDataCannotBeSubstituted() {
        for draft in [DescriptionDraft(title: "{{field}}"), DescriptionDraft(qr: "A{{x}}B"),
                      DescriptionDraft(title: "Parts 🧰"), DescriptionDraft(qr: String(repeating: "q", count: 220))] {
            XCTAssertThrowsError(try draft.template(on: original, profile: .eSeries))
        }
    }
}
