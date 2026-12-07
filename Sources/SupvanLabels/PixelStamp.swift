// Editing model for the pixel stamp editor: a small 1-bit grid, one cell per
// printer dot, with pencil, eraser, line and rectangle tools, left/right and
// top/bottom mirroring, a one-dot speckle cleaner and undo. No UI, so it runs
// and is tested on Linux. The saved stamp is the grid itself: inserting it into
// a label embeds exactly these dots, 1:1.

import SupvanCore

public struct PixelGrid: Equatable, Sendable {
    public let width: Int
    public let height: Int
    private var cells: [Bool]

    public init(width: Int, height: Int) {
        self.width = max(0, width); self.height = max(0, height)
        cells = [Bool](repeating: false, count: self.width * self.height)
    }

    public init(_ bitmap: Bitmap) {
        width = bitmap.width; height = bitmap.height
        cells = bitmap.data.map { $0 != 0 }
    }

    public func contains(_ x: Int, _ y: Int) -> Bool { x >= 0 && y >= 0 && x < width && y < height }

    public subscript(x: Int, y: Int) -> Bool {
        get { contains(x, y) && cells[y * width + x] }
        set { if contains(x, y) { cells[y * width + x] = newValue } }
    }

    public var inkCount: Int { cells.reduce(0) { $0 + ($1 ? 1 : 0) } }
    public var isBlank: Bool { !cells.contains(true) }

    public var bitmap: Bitmap { Bitmap(width: width, height: height, data: cells.map { $0 ? 1 : 0 }) }

    /// Neighbouring inked dots, counting diagonals.
    func inkedNeighbours(_ x: Int, _ y: Int) -> Int {
        var n = 0
        for dy in -1...1 { for dx in -1...1 where (dx != 0 || dy != 0) && self[x + dx, y + dy] { n += 1 } }
        return n
    }

    /// The grid at another size, keeping the top-left corner and cropping or padding with paper.
    func resized(width newWidth: Int, height newHeight: Int) -> PixelGrid {
        var g = PixelGrid(width: newWidth, height: newHeight)
        for y in 0..<min(height, g.height) { for x in 0..<min(width, g.width) { g[x, y] = self[x, y] } }
        return g
    }
}

public enum StampTool: String, CaseIterable, Sendable {
    case pencil, eraser, line, rectangle, filledRectangle

    public var displayName: String {
        switch self {
        case .pencil: return "Pencil"
        case .eraser: return "Eraser"
        case .line: return "Line"
        case .rectangle: return "Rectangle"
        case .filledRectangle: return "Filled Rectangle"
        }
    }
}

/// Mirror every mark across the vertical axis (left/right), the horizontal axis (top/bottom), or both.
public struct StampSymmetry: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let leftRight = StampSymmetry(rawValue: 1)
    public static let topBottom = StampSymmetry(rawValue: 2)
}

public struct StampEditor: Sendable {
    /// Each side, in dots. 88 is the tallest ink area on the 96-dot head with the unprintable rows left clear.
    public static let sideRange = 16...88
    public static let undoLimit = 200

    public private(set) var grid: PixelGrid
    public var symmetry: StampSymmetry = []

    private var undoStack: [PixelGrid] = []
    private var redoStack: [PixelGrid] = []
    private var stroke: (tool: StampTool, base: PixelGrid, start: (x: Int, y: Int), last: (x: Int, y: Int))?

    public init(width: Int = 32, height: Int = 32) {
        grid = PixelGrid(width: Self.clamp(width), height: Self.clamp(height))
    }

    /// Open existing dots for editing. Nil when the bitmap is outside the editor's size range.
    public init?(_ bitmap: Bitmap) {
        guard Self.sideRange.contains(bitmap.width), Self.sideRange.contains(bitmap.height) else { return nil }
        grid = PixelGrid(bitmap)
    }

    private static func clamp(_ side: Int) -> Int { min(sideRange.upperBound, max(sideRange.lowerBound, side)) }

    public var width: Int { grid.width }
    public var height: Int { grid.height }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var isDrawing: Bool { stroke != nil }
    public var bitmap: Bitmap { grid.bitmap }

    // MARK: Strokes

    /// Start a stroke at a cell. Pencil and eraser mark as the pointer moves; line and rectangle
    /// preview from the start cell to the latest cell. `endStroke` makes the whole stroke one undo step.
    public mutating func beginStroke(_ tool: StampTool, at x: Int, _ y: Int) {
        endStroke()
        let p = clampedPoint(x, y)
        stroke = (tool, grid, p, p)
        apply(tool, from: p, to: p, onto: &grid)
    }

    public mutating func continueStroke(to x: Int, _ y: Int) {
        guard let s = stroke else { return }
        let p = clampedPoint(x, y)
        switch s.tool {
        case .pencil, .eraser:
            apply(s.tool, from: s.last, to: p, onto: &grid)
        case .line, .rectangle, .filledRectangle:
            var next = s.base
            apply(s.tool, from: s.start, to: p, onto: &next)
            grid = next
        }
        stroke?.last = p
    }

    public mutating func endStroke() {
        guard let s = stroke else { return }
        stroke = nil
        record(before: s.base)
    }

    /// Abandon the stroke in progress and restore the grid as it was.
    public mutating func cancelStroke() {
        guard let s = stroke else { return }
        stroke = nil
        grid = s.base
    }

    private func clampedPoint(_ x: Int, _ y: Int) -> (x: Int, y: Int) {
        (min(max(0, x), grid.width - 1), min(max(0, y), grid.height - 1))
    }

    private func apply(_ tool: StampTool, from a: (x: Int, y: Int), to b: (x: Int, y: Int), onto g: inout PixelGrid) {
        let ink = tool != .eraser
        switch tool {
        case .pencil, .eraser, .line:
            Self.walk(from: a, to: b) { mark($0, $1, ink, &g) }
        case .rectangle:
            let (x0, x1, y0, y1) = (min(a.x, b.x), max(a.x, b.x), min(a.y, b.y), max(a.y, b.y))
            for x in x0...x1 { mark(x, y0, true, &g); mark(x, y1, true, &g) }
            for y in y0...y1 { mark(x0, y, true, &g); mark(x1, y, true, &g) }
        case .filledRectangle:
            for y in min(a.y, b.y)...max(a.y, b.y) { for x in min(a.x, b.x)...max(a.x, b.x) { mark(x, y, true, &g) } }
        }
    }

    /// Set one cell and its mirror images.
    private func mark(_ x: Int, _ y: Int, _ ink: Bool, _ g: inout PixelGrid) {
        g[x, y] = ink
        if symmetry.contains(.leftRight) { g[g.width - 1 - x, y] = ink }
        if symmetry.contains(.topBottom) { g[x, g.height - 1 - y] = ink }
        if symmetry.contains([.leftRight, .topBottom]) { g[g.width - 1 - x, g.height - 1 - y] = ink }
    }

    /// Every cell on the Bresenham line between two cells, both ends included.
    static func walk(from a: (x: Int, y: Int), to b: (x: Int, y: Int), _ visit: (Int, Int) -> Void) {
        let dx = abs(b.x - a.x), dy = -abs(b.y - a.y)
        let sx = a.x < b.x ? 1 : -1, sy = a.y < b.y ? 1 : -1
        var err = dx + dy, x = a.x, y = a.y
        while true {
            visit(x, y)
            if x == b.x && y == b.y { return }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x += sx }
            if e2 <= dx { err += dx; y += sy }
        }
    }

    // MARK: Whole-grid edits

    public mutating func clear() { change { $0 = PixelGrid(width: $0.width, height: $0.height) } }

    public mutating func invert() {
        change { g in for y in 0..<g.height { for x in 0..<g.width { g[x, y].toggle() } } }
    }

    /// Resize the grid, keeping the top-left corner. Sides are limited to `sideRange`.
    public mutating func resize(width: Int, height: Int) {
        let (w, h) = (Self.clamp(width), Self.clamp(height))
        guard (w, h) != (grid.width, grid.height) else { return }
        change { $0 = $0.resized(width: w, height: h) }
    }

    /// Remove inked dots with no inked neighbour, diagonals included: the single dots a thermal head
    /// prints unevenly. Returns how many were removed; nothing is recorded when there are none.
    @discardableResult
    public mutating func removeSpeckles() -> Int {
        var speckles: [(Int, Int)] = []
        for y in 0..<grid.height { for x in 0..<grid.width where grid[x, y] && grid.inkedNeighbours(x, y) == 0 { speckles.append((x, y)) } }
        guard !speckles.isEmpty else { return 0 }
        change { g in for (x, y) in speckles { g[x, y] = false } }
        return speckles.count
    }

    /// Count of isolated dots `removeSpeckles` would remove.
    public var speckleCount: Int {
        var n = 0
        for y in 0..<grid.height { for x in 0..<grid.width where grid[x, y] && grid.inkedNeighbours(x, y) == 0 { n += 1 } }
        return n
    }

    /// Replace the grid with another document (opening a saved stamp); clears history.
    public mutating func load(_ bitmap: Bitmap) -> Bool {
        guard Self.sideRange.contains(bitmap.width), Self.sideRange.contains(bitmap.height) else { return false }
        grid = PixelGrid(bitmap)
        undoStack = []; redoStack = []; stroke = nil
        return true
    }

    private mutating func change(_ edit: (inout PixelGrid) -> Void) {
        endStroke()
        let before = grid
        edit(&grid)
        record(before: before)
    }

    private mutating func record(before: PixelGrid) {
        guard before != grid else { return }
        undoStack.append(before)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    // MARK: History

    public mutating func undo() {
        endStroke()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(grid)
        grid = previous
    }

    public mutating func redo() {
        endStroke()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(grid)
        grid = next
    }
}
