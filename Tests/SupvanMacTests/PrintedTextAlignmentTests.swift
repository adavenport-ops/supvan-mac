#if os(macOS)
import CoreGraphics
import XCTest
@testable import SupvanMac

final class PrintedTextAlignmentTests: XCTestCase {
    typealias Word = PrintedTextAlignment.Word
    private let words = [
        Word(text: "pantry", left: .init(x: 0.1, y: 0.3), right: .init(x: 0.35, y: 0.3)),
        Word(text: "lentils", left: .init(x: 0.4, y: 0.3), right: .init(x: 0.7, y: 0.3)),
        Word(text: "dry", left: .init(x: 0.1, y: 0.6), right: .init(x: 0.25, y: 0.6))
    ]

    func testFindsArtworkInsideUnevenHandCutMargins() throws {
        func place(_ p: CGPoint) -> CGPoint {
            .init(x: 0.3 + 0.5 * p.x + 0.02 * p.y, y: 0.45 - 0.03 * p.x + 0.15 * p.y)
        }
        let inPhoto = words.reversed().map { Word(text: $0.text, left: place($0.left), right: place($0.right)) }
        let quad = try XCTUnwrap(PrintedTextAlignment.quad(source: words, photo: inPhoto))
        XCTAssertEqual(quad.topLeft.x, 0.3, accuracy: 0.0001)
        XCTAssertEqual(quad.topLeft.y, 0.45, accuracy: 0.0001)
        XCTAssertEqual(quad.bottomRight.x, 0.82, accuracy: 0.0001)
        XCTAssertEqual(quad.bottomRight.y, 0.57, accuracy: 0.0001)
    }

    func testRepeatedMissingAndSingleLineWordsDoNotGuessAPosition() {
        XCTAssertNil(PrintedTextAlignment.quad(source: words, photo: []))
        XCTAssertNil(PrintedTextAlignment.quad(source: words, photo: words + [words[0]]))
        var inconsistent = words
        inconsistent[0] = Word(text: "pantry", left: .init(x: 0.7, y: 0.8), right: .init(x: 0.9, y: 0.8))
        XCTAssertNil(PrintedTextAlignment.quad(source: words, photo: inconsistent))
        let line = words.map { Word(text: $0.text, left: .init(x: $0.left.x, y: 0.3), right: .init(x: $0.right.x, y: 0.3)) }
        XCTAssertNil(PrintedTextAlignment.quad(source: line, photo: line))
    }
}
#endif
