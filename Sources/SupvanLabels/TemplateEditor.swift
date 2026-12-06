// Editing model for the label designer: selection, hit testing, moves with
// snapping, add/delete/duplicate/reorder, and undo/redo. No UI, so it runs and
// is tested on Linux; the macOS designer is a thin view over it.

public struct DotRect: Equatable, Sendable {
    public var x: Int, y: Int, w: Int, h: Int
    public init(x: Int, y: Int, w: Int, h: Int) { self.x = x; self.y = y; self.w = w; self.h = h }
    public func contains(_ px: Int, _ py: Int, slop: Int = 0) -> Bool {
        px >= x - slop && px < x + w + slop && py >= y - slop && py < y + h + slop
    }
}

extension Template.Element {
    /// Short human name for lists and the inspector.
    public var kindName: String {
        switch self {
        case .text: return "Text"
        case .box: return "Box"
        case .line: return "Line"
        case .barcode: return "Barcode"
        case .qr: return "QR code"
        case .icon: return "Icon"
        case .image: return "Image"
        }
    }

    public func offset(dx: Int, dy: Int) -> Self {
        switch self {
        case .text(var t): t.x += dx; t.y += dy; return .text(t)
        case .box(var b): b.x += dx; b.y += dy; return .box(b)
        case .line(var l): l.x1 += dx; l.x2 += dx; l.y1 += dy; l.y2 += dy; return .line(l)
        case .barcode(var b): b.x += dx; b.y += dy; return .barcode(b)
        case .qr(var q): q.x += dx; q.y += dy; return .qr(q)
        case .icon(var i): i.x += dx; i.y += dy; return .icon(i)
        case .image(var i):
            i.x += Int(Int32(clamping: dx))
            i.y += Int(Int32(clamping: dy))
            return .image(i)
        }
    }

    /// Defaults for a new element of each kind, placed at (x, y).
    public static func new(_ kind: String, x: Int = 8, y: Int = 8) -> Self? {
        switch kind {
        case "text": return .text(.init(x: x, y: y, w: 200, h: 40, text: "Text", size: 32, fit: true))
        case "box": return .box(.init(x: x, y: y, w: 120, h: 60))
        case "line": return .line(.init(x1: x, y1: y, x2: x + 120, y2: y))
        case "barcode": return .barcode(.init(x: x, y: y, h: 40, data: "12345678"))
        case "qr": return .qr(.init(x: x, y: y, size: 80, data: "https://example.com"))
        case "icon": return .icon(.init(x: x, y: y, size: 48, name: "star"))
        default: return nil
        }
    }
}

public struct TemplateEditor: Sendable {
    public private(set) var template: Template
    public var selection: Int?
    /// Moves round to multiples of this many dots (1 = every dot, 8 = 1 mm on the E11).
    public var snap = 1
    private var undoStack: [(Template, Int?)] = []
    private var redoStack: [(Template, Int?)] = []
    private var dragOrigin: Template?
    public static let undoLimit = 200

    public init(_ t: Template) { template = t }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var selected: Template.Element? { selection.flatMap { template.elements.indices.contains($0) ? template.elements[$0] : nil } }

    /// Any change that should be one undo step.
    public mutating func edit(_ change: (inout Template) -> Void) {
        var t = template
        change(&t)
        guard t != template else { return }
        undoStack.append((template, selection))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
        template = t
        if let s = selection, !template.elements.indices.contains(s) { selection = nil }
    }

    public mutating func undo() {
        guard let (t, s) = undoStack.popLast() else { return }
        redoStack.append((template, selection))
        template = t; selection = s
    }

    public mutating func redo() {
        guard let (t, s) = redoStack.popLast() else { return }
        undoStack.append((template, selection))
        template = t; selection = s
    }

    /// Topmost element under the dot, or nil. Thin elements get a few dots of slop.
    public func hit(x: Int, y: Int, record: [String: String] = [:]) -> Int? {
        template.elements.indices.reversed().first { i in
            let b = bounds(at: i, record: record)
            return b.contains(x, y, slop: min(b.w, b.h) < 6 ? 3 : 0)
        }
    }

    func snapped(_ v: Int) -> Int { snap <= 1 ? v : Int((Double(v) / Double(snap)).rounded()) * snap }

    /// Arrow-key nudge of the selection: one undo step per press.
    public mutating func nudge(dx: Int, dy: Int) {
        guard let s = selection else { return }
        edit { $0.elements[s] = $0.elements[s].offset(dx: dx, dy: dy) }
    }

    // Dragging: call begin, then drag with the total offset so far, then end.
    // The whole drag is a single undo step; the top-left corner snaps.
    public mutating func beginDrag() { dragOrigin = template }

    public mutating func drag(dx: Int, dy: Int, record: [String: String] = [:]) {
        guard let origin = dragOrigin, let s = selection, origin.elements.indices.contains(s) else { return }
        let e = origin.elements[s], b = e.bounds(record: record)
        let nx = snapped(b.x + dx), ny = snapped(b.y + dy)
        template.elements[s] = e.offset(dx: nx - b.x, dy: ny - b.y)
    }

    public mutating func endDrag() {
        guard let origin = dragOrigin else { return }
        dragOrigin = nil
        guard origin != template else { return }
        undoStack.append((origin, selection))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    public mutating func add(_ e: Template.Element) {
        edit { $0.elements.append(e) }
        selection = template.elements.count - 1
    }

    public mutating func deleteSelection() {
        guard let s = selection else { return }
        edit { $0.elements.remove(at: s) }
        selection = nil
    }

    public mutating func duplicateSelection(offset: Int = 8) {
        guard let e = selected else { return }
        add(e.offset(dx: offset, dy: offset))
    }

    /// Move the selection one step up (toward the top of the drawing order) or down.
    public mutating func reorder(up: Bool) {
        guard let s = selection else { return }
        let t = up ? s + 1 : s - 1
        guard template.elements.indices.contains(t) else { return }
        edit { $0.elements.swapAt(s, t) }
        selection = t
    }

    /// Replace the selected element (inspector edits).
    public mutating func update(_ e: Template.Element) {
        guard let s = selection else { return }
        edit { $0.elements[s] = e }
    }

    /// Replace the whole template, e.g. on open; clears history.
    public mutating func load(_ t: Template) {
        template = t; selection = nil; undoStack = []; redoStack = []; dragOrigin = nil
    }

    /// Metadata edits (name, length, samples) as one undo step.
    public mutating func setTemplate(_ change: (inout Template) -> Void) { edit(change) }

    /// Rotate the selected element by one quarter turn as one undo step.
    public mutating func rotateSelection(clockwise: Bool) {
        guard let e = selected else { return }
        update(e.withRotation(e.rotation.turned(clockwise: clockwise)))
    }

    public func bounds(at index: Int, record: [String: String] = [:]) -> DotRect {
        template.elements[index].bounds(record: record)
    }

    /// Elements that stick out of the label, by index.
    public var outOfBounds: [Int] { outOfBounds(record: [:]) }

    public func outOfBounds(record: [String: String]) -> [Int] {
        let label = DotRect(x: 0, y: 0, w: template.widthDots, h: template.heightDots)
        return template.elements.indices.filter { !label.contains(bounds(at: $0, record: record)) }
    }
}
