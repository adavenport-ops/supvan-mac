#if os(macOS)
import SupvanCore
import SupvanLabels
@testable import SupvanPrintApp
import XCTest

final class LabelDescriptionExampleTests: XCTestCase {
    func testVisiblePromptsGenerateTheirAdvertisedContentAndFitTheTape() throws {
        for example in LabelDescriptionExample.allCases {
            let draft = try DescriptionDraft.interpreting(example.prompt)
            switch example {
            case .pantry:
                XCTAssertEqual(draft.title, "Red lentils")
                XCTAssertEqual(draft.subtitle, "Dry goods")
            case .linen:
                XCTAssertEqual(draft.title, "Guest towels")
                XCTAssertEqual(draft.subtitle, "Top shelf")
            case .workshop:
                XCTAssertEqual(draft.title, "M4 screws")
                XCTAssertEqual(draft.subtitle, "Drawer 3")
                XCTAssertEqual(draft.qr, "parts:M4")
            case .storage:
                XCTAssertEqual(draft.title, "Batteries")
                XCTAssertEqual(draft.subtitle, "Hall cupboard")
                XCTAssertTrue(draft.style.framed)
            case .cable:
                XCTAssertEqual(draft.title, "USB-C")
                XCTAssertEqual(draft.subtitle, "Desk monitor")
                XCTAssertEqual(draft.icon, "cable")
            case .inventory:
                XCTAssertEqual(draft.title, "Cat supplies")
                XCTAssertEqual(draft.subtitle, "Pantry shelf")
                XCTAssertEqual(draft.icon, "cat")
                XCTAssertEqual(draft.qr, "pantry:07")
            case .bilingual:
                XCTAssertEqual(draft.title, "Red lentils")
                XCTAssertEqual(draft.subtitle, "Lentejas rojas")
            }

            for lengthMM in [44, 50] {
                let original = Template(name: "Blank", lengthMM: lengthMM, elements: [], tape: "continuous")
                for profile in ProtocolProfile.allCases {
                    let template = try draft.template(on: original, profile: profile)
                    let proof = try Renderer.render(template)
                    let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
                    XCTAssertEqual(template.lengthMM, lengthMM)
                    XCTAssertTrue(proof.warnings.isEmpty, "\(example.rawValue): \(proof.warnings)")
                    XCTAssertEqual(try layout.printedDots(for: proof.bitmap), proof.bitmap)
                }
            }
        }
    }
}
#endif
