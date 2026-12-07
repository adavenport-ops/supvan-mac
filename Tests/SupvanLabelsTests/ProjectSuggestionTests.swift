import SupvanLabels
import XCTest

final class ProjectSuggestionTests: XCTestCase {
    func testProjectLanguageSelectsRealRenderableTemplatesAndSearchablePictograms() throws {
        XCTAssertEqual(ProjectSuggestion.matching("I want a wire label").first?.id, "wire-flag")
        XCTAssertEqual(ProjectSuggestion.matching("Reorganise kitchen jars and freezer portions").count, 2)
        XCTAssertTrue(ProjectSuggestion.matching("wireless billing").isEmpty)
        for item in ProjectSuggestion.catalogue {
            let t = try XCTUnwrap(StarterTemplates.named(item.id))
            let result = try Renderer.render(t, record: try XCTUnwrap(t.sample))
            XCTAssertTrue(result.bitmap.data.contains(1))
            XCTAssertNotNil(Icons.find(item.iconID))
        }
        XCTAssertTrue(Icons.search("ethernet", setID: "home").contains { $0.identifier == "home:wire-flag" })
    }

    func testSingleFieldFlagHasMatchingPrintedFacesAndBlankWrapZone() throws {
        let template = try XCTUnwrap(StarterTemplates.named("wire-flag"))
        XCTAssertEqual(template.fields, ["name"])
        let image = try Renderer.render(template, record: ["name": "Desk HDMI"]).bitmap
        for y in 0..<image.height {
            let row = y * image.width
            XCTAssertFalse(image.data[(row + 176)..<(row + 344)].contains(1))
            XCTAssertTrue(image.data[(row + 12)..<(row + 176)].elementsEqual(image.data[(row + 344)..<(row + 508)]))
        }
    }
}
