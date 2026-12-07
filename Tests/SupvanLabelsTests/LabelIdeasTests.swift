import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class LabelIdeasTests: XCTestCase {
    private let fixedDate = LabelDateContext(
        instant: Date(timeIntervalSince1970: 1_796_600_000),
        timeZone: TimeZone(secondsFromGMT: 0)!
    )
    private let blank = Template(name: "Idea", lengthMM: 50, elements: [], tape: "continuous")

    func testLooseDescriptionNeedsNoQuotes() {
        let intent = LabelIdeas.read("smoked paprika, opened today")
        XCTAssertEqual(intent.subject, "Smoked paprika")
        XCTAssertEqual(intent.kind, "spice")
        XCTAssertEqual(intent.dateWord, "Opened")
        XCTAssertTrue(intent.wantsDate)
        XCTAssertEqual(intent.icon, "home:pantry-jar")

        let ideas = LabelIdeas.suggest("smoked paprika, opened today", on: blank, dateContext: fixedDate)
        XCTAssertGreaterThanOrEqual(ideas.count, 3)
        let dated = ideas.first { $0.id == "everyday" }
        XCTAssertEqual(dated?.draft.title, "Smoked paprika")
        XCTAssertEqual(dated?.draft.subtitle, "Opened")
        XCTAssertEqual(dated?.draft.dateField?.daysOffset, 0)
    }

    func testPlaceBecomesSubtitleAndCategoryPicksIcon() {
        let intent = LabelIdeas.read("batteries in the hall cupboard")
        XCTAssertEqual(intent.subject, "Batteries")
        XCTAssertEqual(intent.place, "Hall cupboard")
        XCTAssertEqual(intent.kind, "batteries")
        XCTAssertEqual(intent.icon, "battery")

        let keys = LabelIdeas.read("spare keys for the shed")
        XCTAssertEqual(keys.subject, "Spare keys")
        XCTAssertEqual(keys.place, "Shed")
        XCTAssertEqual(keys.icon, "key")
    }

    func testUseByOffsetsAndCodes() {
        let soup = LabelIdeas.read("chicken soup, use within 3 days")
        XCTAssertEqual(soup.subject, "Chicken soup")
        XCTAssertEqual(soup.kind, "freezer")
        XCTAssertEqual(soup.daysOffset, 3)

        let weeks = LabelIdeas.read("pesto, keeps for two weeks")
        XCTAssertEqual(weeks.daysOffset, 14)

        let laptop = LabelIdeas.read("design laptop, serial C02XK1ABJG5H")
        XCTAssertEqual(laptop.code, "C02XK1ABJG5H")
        XCTAssertEqual(laptop.kind, "asset")
        let ideas = LabelIdeas.ideas(for: laptop, on: blank, dateContext: fixedDate)
        let tag = ideas.first { $0.id == "code" }
        XCTAssertEqual(tag?.draft.qr, "C02XK1ABJG5H")
        XCTAssertEqual(tag?.name, "Asset tag")
    }

    func testLinksStayVerbatimAsQRData() {
        let link = "https://example.org/a%2Fb?x=01+02"
        let intent = LabelIdeas.read("router admin page \(link)")
        XCTAssertEqual(intent.qr, link)
        XCTAssertEqual(intent.subject, "Router admin page")
    }

    func testPhotoTextSuppliesTheSubject() {
        let hints = LabelIdeaHints(recognisedText: ["NET WT 75g", "SMOKED PAPRIKA", "Spanish"], objects: ["jar"])
        let intent = LabelIdeas.read("", hints: hints)
        XCTAssertEqual(intent.subject, "Smoked paprika")
        XCTAssertEqual(intent.note, "Spanish")
        XCTAssertTrue(intent.fromPhoto)
        XCTAssertEqual(intent.kind, "spice")
        let ideas = LabelIdeas.suggest("", hints: hints, on: blank, dateContext: fixedDate)
        XCTAssertFalse(ideas.isEmpty)
        XCTAssertTrue(ideas.allSatisfy { $0.source == .photo })
    }

    func testEveryIdeaRendersAtTheLabelSizeAndReadableOnesComeFirst() throws {
        for lengthMM in [25, 40, 75] {
            let label = Template(name: "Idea", lengthMM: lengthMM, elements: [], tape: "continuous")
            for request in ["spare keys for the shed", "USB-C charger for the desk monitor", "red lentils, opened today",
                            "assorted Christmas decorations in the loft"] {
                let ideas = LabelIdeas.suggest(request, on: label, dateContext: fixedDate)
                XCTAssertFalse(ideas.isEmpty, "\(request) at \(lengthMM) mm")
                XCTAssertEqual(Set(ideas.map(\.id)).count, ideas.count)
                for idea in ideas {
                    XCTAssertEqual(idea.preview.width, label.widthDots)
                    XCTAssertEqual(idea.preview.height, label.heightDots)
                    XCTAssertFalse(idea.reason.isEmpty)
                    let rendered = try Renderer.render(idea.template, dateContext: fixedDate)
                    XCTAssertEqual(rendered.bitmap, idea.preview)
                }
                if ideas.contains(where: { !$0.isSmall && $0.warnings.isEmpty }) {
                    XCTAssertFalse(ideas[0].isSmall, "\(request) at \(lengthMM) mm")
                    XCTAssertTrue(ideas[0].warnings.isEmpty)
                }
            }
        }
    }

    func testModelProposalsAreCheckedBeforeTheyAreShown() {
        let proposals = [
            LabelIdeaProposal(title: "Red lentils", iconKeyword: "zzzz-not-an-icon", dateWord: "Opened"),
            LabelIdeaProposal(title: "   "),
            LabelIdeaProposal(title: "Lentils", subtitle: "Dry goods", iconKeyword: "pantry jar", daysOffset: 99_999),
        ]
        let ideas = LabelIdeas.suggest("lentils", proposals: proposals, on: blank, dateContext: fixedDate, limit: 10)
        let suggested = ideas.filter { $0.source == .onDevice }
        XCTAssertEqual(suggested.count, 2)
        XCTAssertEqual(suggested.first?.draft.title, "Red lentils")
        XCTAssertNotNil(suggested.first?.draft.dateField)
        for idea in ideas {
            XCTAssertFalse(idea.draft.title.trimmingCharacters(in: .whitespaces).isEmpty)
            if let icon = idea.draft.icon {
                let found = Icons.find(icon)
                XCTAssertNotNil(found, icon)
                XCTAssertNotEqual(found?.0.id, "brands")
            }
            if let date = idea.draft.dateField {
                XCTAssertTrue(LabelDateField.allowedDayOffsets.contains(date.daysOffset))
            }
        }
        XCTAssertEqual(suggested.last?.draft.icon, "home:pantry-jar")
    }

    func testQuotedTextKeepsTheVerbatimPath() {
        let ideas = LabelIdeas.suggest("A label reading “NO BORDER” with “Drawer 02” below", on: blank, dateContext: fixedDate, limit: 10)
        let literal = ideas.first { $0.source == .quoted }
        XCTAssertEqual(literal?.draft.title, "NO BORDER")
        XCTAssertEqual(literal?.draft.subtitle, "Drawer 02")
    }

    func testEveryExampleGivesSeveralIdeasOnCommonLengths() {
        for example in LabelIdeas.examples {
            for lengthMM in [40, 50] {
                let label = Template(name: "Idea", lengthMM: lengthMM, elements: [], tape: "continuous")
                let ideas = LabelIdeas.suggest(example.prompt, on: label, dateContext: fixedDate)
                XCTAssertGreaterThanOrEqual(ideas.count, 3, "\(example.name) at \(lengthMM) mm")
                XCTAssertFalse(ideas[0].isSmall, "\(example.name) at \(lengthMM) mm")
            }
        }
    }

    func testShortTitlesAndCase() {
        XCTAssertEqual(LabelIdeas.shortened("Assorted Christmas decorations"), "Xmas decs")
        XCTAssertEqual(LabelIdeas.shortened("Spare keys"), "Keys")
        XCTAssertNil(LabelIdeas.shortened("Keys"))
        XCTAssertEqual(LabelIdeas.sentenceCase("usb-c charger"), "USB-C charger")
        XCTAssertEqual(LabelIdeas.sentenceCase("SMOKED PAPRIKA"), "Smoked paprika")
        XCTAssertNil(LabelIdeas.resolveIcon("zzqx"))
        XCTAssertEqual(LabelIdeas.resolveIcon("pantry jar"), "home:pantry-jar")
    }
}
