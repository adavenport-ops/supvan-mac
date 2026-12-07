import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class StampEditorTests: XCTestCase {
    private func inked(_ g: PixelGrid) -> Set<[Int]> {
        var s = Set<[Int]>()
        for y in 0..<g.height { for x in 0..<g.width where g[x, y] { s.insert([x, y]) } }
        return s
    }

    func testPencilAndEraserMarkEveryCellBetweenPointerSamples() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.pencil, at: 2, 2)
        e.continueStroke(to: 8, 2)
        e.continueStroke(to: 8, 5)
        e.endStroke()
        XCTAssertEqual(inked(e.grid), Set((2...8).map { [$0, 2] } + (3...5).map { [8, $0] }))
        e.beginStroke(.eraser, at: 5, 2)
        e.continueStroke(to: 6, 2)
        e.endStroke()
        XCTAssertFalse(e.grid[5, 2]); XCTAssertFalse(e.grid[6, 2]); XCTAssertTrue(e.grid[4, 2]); XCTAssertTrue(e.grid[7, 2])
    }

    func testLineIncludesBothEndsAndIsOneDotWideInEveryDirection() {
        for (a, b) in [((1, 1), (14, 4)), ((14, 4), (1, 1)), ((3, 12), (3, 2)), ((2, 2), (12, 12)), ((12, 2), (2, 12))] {
            var e = StampEditor(width: 16, height: 16)
            e.beginStroke(.line, at: a.0, a.1)
            e.continueStroke(to: b.0, b.1)
            e.endStroke()
            XCTAssertTrue(e.grid[a.0, a.1]); XCTAssertTrue(e.grid[b.0, b.1])
            XCTAssertEqual(e.grid.inkCount, max(abs(a.0 - b.0), abs(a.1 - b.1)) + 1, "\(a) \(b)")
        }
    }

    func testRectanglePreviewFollowsThePointerAndFilledRectangleFills() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.rectangle, at: 2, 2)
        e.continueStroke(to: 10, 10)
        e.continueStroke(to: 5, 4)
        XCTAssertEqual(inked(e.grid).count, 2 * 4 + 2 * (3 - 2), "outline of 4 x 3 cells, not the abandoned larger preview")
        e.endStroke()
        XCTAssertTrue(e.grid[2, 2] && e.grid[5, 4]); XCTAssertFalse(e.grid[3, 3])
        e.clear()
        e.beginStroke(.filledRectangle, at: 6, 6)
        e.continueStroke(to: 3, 8)
        e.endStroke()
        XCTAssertEqual(e.grid.inkCount, 4 * 3)
    }

    func testStrokesOutsideTheGridClampToTheEdge() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.line, at: -10, 7)
        e.continueStroke(to: 40, 7)
        e.endStroke()
        XCTAssertEqual(e.grid.inkCount, 16)
    }

    func testMirrorsMarkAndEraseSymmetricallyInEachMode() {
        func draw(_ symmetry: StampSymmetry) -> StampEditor {
            var e = StampEditor(width: 20, height: 16)
            e.symmetry = symmetry
            e.beginStroke(.pencil, at: 3, 2)
            e.continueStroke(to: 6, 4)
            e.endStroke()
            return e
        }
        let plain = draw([]), lr = draw(.leftRight), tb = draw(.topBottom), both = draw([.leftRight, .topBottom])
        XCTAssertEqual(plain.grid.inkCount, 4)
        XCTAssertEqual(lr.grid.inkCount, 8); XCTAssertEqual(tb.grid.inkCount, 8); XCTAssertEqual(both.grid.inkCount, 16)
        for y in 0..<16 { for x in 0..<20 {
            XCTAssertEqual(lr.grid[x, y], lr.grid[19 - x, y])
            XCTAssertEqual(tb.grid[x, y], tb.grid[x, 15 - y])
            XCTAssertEqual(both.grid[x, y], both.grid[19 - x, 15 - y])
        } }
        var erase = both
        erase.beginStroke(.eraser, at: 3, 2)
        erase.endStroke()
        XCTAssertFalse(erase.grid[3, 2]); XCTAssertFalse(erase.grid[16, 2]); XCTAssertFalse(erase.grid[3, 13]); XCTAssertFalse(erase.grid[16, 13])
        // A cell on the axis of an odd-width grid is its own mirror.
        var odd = StampEditor(width: 17, height: 16)
        odd.symmetry = .leftRight
        odd.beginStroke(.pencil, at: 8, 3)
        odd.endStroke()
        XCTAssertEqual(odd.grid.inkCount, 1)
    }

    func testEachStrokeAndEditIsOneUndoStepAndANewEditClearsRedo() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.pencil, at: 1, 1); e.continueStroke(to: 9, 9); e.endStroke()
        let drawn = e.grid
        e.beginStroke(.line, at: 0, 15); e.continueStroke(to: 15, 15); e.endStroke()
        XCTAssertTrue(e.canUndo)
        e.undo()
        XCTAssertEqual(e.grid, drawn)
        e.redo()
        XCTAssertEqual(e.grid.inkCount, drawn.inkCount + 16)
        e.undo(); e.undo()
        XCTAssertTrue(e.grid.isBlank)
        XCTAssertFalse(e.canUndo)
        e.undo()
        XCTAssertTrue(e.canRedo)
        e.beginStroke(.pencil, at: 4, 4); e.endStroke()
        XCTAssertFalse(e.canRedo, "drawing after undo drops the redo history")
        e.undo()
        XCTAssertTrue(e.grid.isBlank)
    }

    func testStartingAnEditMidStrokeCommitsAndCancelRestores() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.pencil, at: 1, 1); e.continueStroke(to: 5, 1)
        e.cancelStroke()
        XCTAssertTrue(e.grid.isBlank)
        XCTAssertFalse(e.canUndo)
        e.beginStroke(.pencil, at: 1, 1); e.continueStroke(to: 5, 1)
        e.invert()
        XCTAssertEqual(e.grid.inkCount, 16 * 16 - 5)
        e.undo()
        XCTAssertEqual(e.grid.inkCount, 5)
        e.undo()
        XCTAssertTrue(e.grid.isBlank)
    }

    func testRemoveSpecklesDropsIsolatedDotsButKeepsDiagonalAndTouchingInk() {
        var e = StampEditor(width: 16, height: 16)
        e.beginStroke(.line, at: 2, 2); e.continueStroke(to: 8, 8); e.endStroke()          // diagonal line: dots touch at corners
        e.beginStroke(.filledRectangle, at: 10, 10); e.continueStroke(to: 12, 11); e.endStroke()
        for (x, y) in [(14, 1), (0, 15), (14, 8)] { e.beginStroke(.pencil, at: x, y); e.endStroke() }
        let kept = e.grid.inkCount - 3
        XCTAssertEqual(e.speckleCount, 3)
        let history = e.canUndo
        XCTAssertEqual(e.removeSpeckles(), 3)
        XCTAssertEqual(e.grid.inkCount, kept)
        XCTAssertFalse(e.grid[14, 1]); XCTAssertTrue(e.grid[5, 5]); XCTAssertTrue(e.grid[12, 11])
        XCTAssertEqual(e.speckleCount, 0)
        e.undo()
        XCTAssertEqual(e.grid.inkCount, kept + 3, "cleaning is undoable")
        e.redo()
        XCTAssertEqual(e.removeSpeckles(), 0)
        e.undo()
        XCTAssertEqual(e.grid.inkCount, kept + 3, "a clean pass that removed nothing records no step")
        XCTAssertTrue(history)
    }

    func testResizeKeepsTopLeftAndSizesStayWithinTheEditorRange() {
        var e = StampEditor(width: 4, height: 500)
        XCTAssertEqual(e.width, 16); XCTAssertEqual(e.height, 88)
        e.beginStroke(.pencil, at: 0, 0); e.continueStroke(to: 15, 15); e.endStroke()
        e.resize(width: 24, height: 16)
        XCTAssertEqual(e.grid.inkCount, 16)
        e.resize(width: 16, height: 16)
        XCTAssertEqual(e.grid.inkCount, 16)
        e.resize(width: 200, height: 3)
        XCTAssertEqual(e.width, 88); XCTAssertEqual(e.height, 16)
        e.undo()
        XCTAssertEqual(e.width, 16)
        XCTAssertNil(StampEditor(Bitmap(width: 8, height: 8, data: [UInt8](repeating: 1, count: 64))))
        XCTAssertNil(StampEditor(Bitmap(width: 16, height: 89, data: [UInt8](repeating: 1, count: 16 * 89))))
    }

    func testReopeningDotsRestoresTheGridWithFreshHistory() throws {
        var e = StampEditor(width: 32, height: 24)
        e.beginStroke(.rectangle, at: 2, 2); e.continueStroke(to: 20, 15); e.endStroke()
        var reopened = try XCTUnwrap(StampEditor(e.bitmap))
        XCTAssertEqual(reopened.grid, e.grid)
        XCTAssertFalse(reopened.canUndo)
        reopened.beginStroke(.eraser, at: 2, 2); reopened.endStroke()
        XCTAssertTrue(reopened.load(e.bitmap))
        XCTAssertEqual(reopened.grid, e.grid)
        XCTAssertFalse(reopened.canUndo)
    }
}
