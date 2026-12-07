#if os(macOS)
import Foundation
@testable import SupvanPrintApp
import XCTest

final class HelpLibraryTests: XCTestCase {
    func testDirectoryIncludesEveryGuideAndOfflineScreenshots() throws {
        let library = HelpLibrary.bundled
        let listed = library.groups.flatMap(\.articles)
        XCTAssertEqual(Set(listed), Set(library.articles.map(\.id)))
        XCTAssertEqual(Set(listed).count, listed.count)
        XCTAssertGreaterThan(listed.count, 30)
        XCTAssertNotNil(library.imageURL("help-images/help-queue-light.png", from: "HELP.md"))
        XCTAssertNotNil(library.imageURL("help-images/project-pantry-review-light.png", from: "HOUSEHOLD.md"))
    }

    func testLibraryLoadsFromAnAliasedMacOSPath() throws {
        let root = URL(fileURLWithPath: "/tmp/supvan-help-test-\(UUID().uuidString)", isDirectory: true)
        let notes = root.appendingPathComponent("adr", isDirectory: true)
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let path = "adr/0001-sample.md"
        try "# Sample Help\n\nPrinter notes".write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        let library = HelpLibrary(root: root)
        XCTAssertEqual(library.article(path)?.title, "Sample Help")
        XCTAssertEqual(library.search("printer notes").first?.article.id, path)
        XCTAssertEqual(library.destination(for: try XCTUnwrap(URL(string: path)), from: "HELP.md"), .init(path))
    }

    func testBodySearchReturnsSectionsAndSupportsPartialWords() throws {
        let library = HelpLibrary.bundled
        let matches = library.search("TRUSTED wif")
        let local = try XCTUnwrap(matches.first { $0.article.id == "PHONE-PROJECT.md" && $0.section.heading == "Local connection" })
        XCTAssertTrue(local.excerpt.contains("Wi-Fi"))
        XCTAssertFalse(library.search("repri").isEmpty)
        XCTAssertTrue(library.search("unusedkeyword123454321").isEmpty)
        XCTAssertTrue(library.search("  ").isEmpty)
    }

    func testMarkdownLinkOpensTheSpecifiedSection() throws {
        let parsed = try AttributedString(markdown: "[Network requirements](PHONE-PROJECT.md#local-connection)",
                                          options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        let link = try XCTUnwrap(parsed.runs.first?.link)
        let library = HelpLibrary.bundled
        let article = try XCTUnwrap(library.article("PHONE-PROJECT.md"))
        let section = try XCTUnwrap(article.sections.first { $0.anchor == "local-connection" })
        XCTAssertEqual(library.destination(for: link, from: "HELP.md"), .init(article.id, section: section.id))
        XCTAssertEqual(library.destination(for: try XCTUnwrap(URL(string: "#local-connection")), from: article.id),
                       .init(article.id, section: section.id))
        XCTAssertNil(library.destination(for: try XCTUnwrap(URL(string: "file:///etc/hosts")), from: article.id))
        XCTAssertNil(library.imageURL("../Resources/AppIcon.icns", from: "HELP.md"))
    }

    func testTechnicalLinksStayInThePublicRepository() throws {
        let library = HelpLibrary.bundled
        let source = try XCTUnwrap(URL(string: "../Sources/SupvanCore/Lineup.swift#L1"))
        let resolved = try XCTUnwrap(library.repositoryURL(for: source, from: "PRINTER-CAPABILITIES.md"))
        XCTAssertEqual(resolved.host, "github.com")
        XCTAssertTrue(resolved.path.hasSuffix("/Sources/SupvanCore/Lineup.swift"))
        XCTAssertEqual(resolved.fragment, "L1")
        let outside = try XCTUnwrap(URL(string: "../../../../outside"))
        XCTAssertNil(library.repositoryURL(for: outside, from: "HELP.md"))
    }

    func testMarkdownBlocksKeepFencedHeadingsAndRenderTablesAndImages() {
        let article = HelpLibrary.Article(id: "example.md", markdown: """
        # Example

        ## First section

        | Job | Copies |
        | --- | --- |
        | Pantry | 3 |

        ![Simulated batch](help-images/batch.png)

        ```sh
        ## This is code
        echo 1
        ```
        """)
        XCTAssertEqual(article.sections.compactMap(\.heading), ["First section"])
        guard let body = article.sections.last?.body else { return XCTFail("No section body") }
        XCTAssertEqual(HelpBlock.parse(body), [
            .table([["Job", "Copies"], ["Pantry", "3"]]),
            .image(alt: "Simulated batch", path: "help-images/batch.png"),
            .code("## This is code\necho 1"),
        ])
    }
}
#endif
