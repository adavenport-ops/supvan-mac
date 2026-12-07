// Editing model for the label designer: selection, hit testing, moves with
// snapping, add/delete/duplicate/reorder, and undo/redo. No UI, so it runs and
// is tested on Linux; the macOS designer is a thin view over it.

import Foundation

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
        case .text(let text): return text.dateField == nil ? "Text" : "Date"
        case .box: return "Box"
        case .line: return "Line"
        case .barcode: return "Barcode"
        case .qr: return "QR code"
        case .icon: return "Icon"
        case .image: return "Image"
        case .frame: return "Frame"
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
        case .frame(var f): f.x += dx; f.y += dy; return .frame(f)
        }
    }

    /// Defaults for a new element of each kind, placed at (x, y).
    public static func new(_ kind: String, x: Int = 8, y: Int = 8) -> Self? {
        switch kind {
        case "text": return .text(.init(x: x, y: y, w: 200, h: 40, text: "Text", size: 32, fit: true))
        case "date": return .text(.init(x: x, y: y, w: 240, h: 40, text: "", size: 24, fit: true, dateField: .init()))
        case "box": return .box(.init(x: x, y: y, w: 120, h: 60))
        case "line": return .line(.init(x1: x, y1: y, x2: x + 120, y2: y))
        case "barcode": return .barcode(.init(x: x, y: y, h: 40, data: "12345678"))
        case "qr": return .qr(.init(x: x, y: y, size: 80, data: "https://example.com"))
        case "icon": return .icon(.init(x: x, y: y, size: 48, name: "star"))
        case "frame": return .frame(.init(x: x, y: y, w: 160, h: 80, style: .rounded))
        default: return nil
        }
    }
}

public struct TemplateEditor: Sendable {
    private struct Snapshot: Equatable, Sendable {
        var template: Template
        var selection: IndexSet
    }

    private struct Edit: Sendable {
        let before: Snapshot
        let after: Snapshot
    }

    public private(set) var template: Template
    public private(set) var selectedIndices = IndexSet()
    /// The selected index when exactly one element is selected.
    public var selection: Int? {
        get { selectedIndices.count == 1 ? selectedIndices.first : nil }
        set { select(newValue) }
    }
    /// Moves round to multiples of this many dots (1 = every dot, 8 = 1 mm on the E11).
    public var snap = 1
    private var undoStack: [Edit] = []
    private var redoStack: [Edit] = []
    private var dragOrigin: (snapshot: Snapshot, x: Int, y: Int)?
    public static let undoLimit = 200

    public init(_ t: Template) { template = t }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var selected: Template.Element? { selection.map { template.elements[$0] } }

    private var snapshot: Snapshot { Snapshot(template: template, selection: selectedIndices) }

    /// Replace the selection, toggle one element, or clear the selection on a background click.
    public mutating func select(_ index: Int?, toggling: Bool = false) {
        endDrag()
        guard let index, template.elements.indices.contains(index) else {
            selectedIndices.removeAll()
            return
        }
        if !toggling {
            selectedIndices = IndexSet(integer: index)
        } else if selectedIndices.contains(index) {
            selectedIndices.remove(index)
        } else {
            selectedIndices.insert(index)
        }
    }

    /// Step through the stack from front to back with the same order as the Layers inspector.
    public mutating func selectAdjacentLayer(forward: Bool) {
        let count = template.elements.count
        guard count > 0 else { return }
        let next = forward ? (selectedIndices.first ?? count) - 1 : (selectedIndices.last ?? -1) + 1
        select((next + count) % count)
    }

    public mutating func selectAll() {
        endDrag()
        selectedIndices = IndexSet(integersIn: template.elements.indices)
    }

    private mutating func restore(_ state: Snapshot) {
        template = state.template
        selectedIndices = state.selection
    }

    private mutating func recordEdit(from before: Snapshot, to after: Snapshot) {
        guard before != after else { return }
        undoStack.append(Edit(before: before, after: after))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    private mutating func commit(_ after: Snapshot) {
        endDrag()
        recordEdit(from: snapshot, to: after)
        restore(after)
    }

    /// Any change that should be one undo step.
    public mutating func edit(_ change: (inout Template) -> Void) {
        var next = snapshot
        change(&next.template)
        next.selection.formIntersection(IndexSet(integersIn: next.template.elements.indices))
        commit(next)
    }

    public mutating func undo() {
        endDrag()
        guard let edit = undoStack.popLast() else { return }
        redoStack.append(edit)
        restore(edit.before)
    }

    public mutating func redo() {
        endDrag()
        guard let edit = redoStack.popLast() else { return }
        undoStack.append(edit)
        restore(edit.after)
    }

    /// Topmost element under the dot, or nil. Thin elements get a few dots of slop.
    public func hit(x: Int, y: Int, record: [String: String] = [:]) -> Int? {
        template.elements.indices.reversed().first { i in
            let b = bounds(at: i, record: record)
            guard b.contains(x, y, slop: min(b.w, b.h) < 6 ? 3 : 0) else { return false }
            // A frame is hit on its border only, so the layers inside it stay selectable.
            if case .frame(let f) = template.elements[i] {
                let dot = ElementTransform(frame: f.unrotatedFrame, rotation: f.rotation ?? .upright)
                    .sourceRect(for: DotRect(x: x, y: y, w: 1, h: 1))
                return !f.interior.contains(dot.x, dot.y)
            }
            return true
        }
    }

    func snapped(_ v: Int) -> Int { snap <= 1 ? v : Int((Double(v) / Double(snap)).rounded()) * snap }

    /// Arrow-key nudge of the selection, one undo step per press.
    public mutating func nudge(dx: Int, dy: Int) {
        let indices = selectedIndices
        edit { template in
            for i in indices {
                template.elements[i] = template.elements[i].offset(dx: dx, dy: dy)
            }
        }
    }

    // Drag with the total offset since beginDrag. Snap the group's top-left
    // corner and apply the same offset to each layer to preserve its position in the group.
    public mutating func beginDrag(record: [String: String] = [:]) {
        guard dragOrigin == nil, let frame = enclosingFrame(selectedIndices.map({ bounds(at: $0, record: record) })) else { return }
        dragOrigin = (snapshot, frame.x, frame.y)
    }

    public mutating func drag(dx: Int, dy: Int) {
        guard let origin = dragOrigin else { return }
        let x = snapped(origin.x + dx) - origin.x
        let y = snapped(origin.y + dy) - origin.y
        for i in origin.snapshot.selection {
            template.elements[i] = origin.snapshot.template.elements[i].offset(dx: x, dy: y)
        }
    }

    public mutating func endDrag() {
        guard let origin = dragOrigin else { return }
        dragOrigin = nil
        recordEdit(from: origin.snapshot, to: snapshot)
    }

    public mutating func add(_ e: Template.Element) { add([e]) }

    /// Append layers in drawing order and select them as one undoable edit.
    public mutating func add(_ elements: [Template.Element], updatingTemplate: (inout Template) -> Void = { _ in }) {
        guard !elements.isEmpty else { return }
        var next = snapshot
        updatingTemplate(&next.template)
        let start = next.template.elements.count
        next.template.elements.append(contentsOf: elements)
        next.selection = IndexSet(integersIn: start..<next.template.elements.count)
        commit(next)
    }

    /// Insert a horizontal row of monochrome icon marks in one undoable edit and select them together.
    public mutating func insertMonochromeMarks(_ icons: [String], size: Int = 24, spacing: Int = 4,
                                               x: Int = 8, y: Int = 8, invert: Bool = false) {
        let elements = MonochromeMarks.rowElements(icons: icons, size: size, spacing: spacing, x: x, y: y, invert: invert)
        guard !elements.isEmpty else { return }
        add(elements)
    }

    /// Translate supported emoji in the selected text layer into editable monochrome icon layers
    /// as a single undoable edit, preserving selection across undo and redo.
    @discardableResult
    public mutating func convertEmojiInSelectedText(spacing: Int = 4) -> MonochromeMarks.Translation? {
        guard let index = selection, case .text(let original) = template.elements[index],
              original.dateField == nil else { return nil }
        let font = BitmapFont.named(original.weight ?? .bold)
        let translation = MonochromeMarks.translate(original.text, font: font)
        guard !translation.marks.isEmpty else { return translation }

        let safeSpacing = max(0, min(MonochromeMarks.allowedSpacing.upperBound, spacing))
        let iconSize = MonochromeMarks.allowedSizes.last(where: { $0 <= min(original.h, 48) }) ?? 16
        let row = MonochromeMarks.rowDimensions(count: translation.marks.count, size: iconSize, spacing: safeSpacing)
        let iconY = original.y + max(0, (original.h - iconSize) / 2)
        var next = snapshot

        if translation.cleanedText.isEmpty {
            let icons = MonochromeMarks.rowElements(icons: translation.marks, size: iconSize, spacing: safeSpacing,
                                                    x: original.x, y: iconY, invert: original.invert == true)
            next.template.elements.remove(at: index)
            next.template.elements.insert(contentsOf: icons, at: index)
            next.selection = IndexSet(integersIn: index..<(index + icons.count))
        } else {
            var updated = original
            updated.text = translation.cleanedText
            let iconX: Int
            if original.w > row.width + safeSpacing + 24 {
                updated.w = original.w - row.width - safeSpacing
                iconX = updated.x + updated.w + safeSpacing
            } else {
                iconX = original.x + original.w + safeSpacing
            }
            let icons = MonochromeMarks.rowElements(icons: translation.marks, size: iconSize, spacing: safeSpacing,
                                                    x: iconX, y: iconY, invert: original.invert == true)
            let start = next.template.elements.count
            next.template.elements[index] = .text(updated)
            next.template.elements.append(contentsOf: icons)
            next.selection = IndexSet(integersIn: start..<(start + icons.count))
        }
        commit(next)
        return translation
    }

    public mutating func deleteSelection() {
        guard !selectedIndices.isEmpty else { return }
        var next = snapshot
        next.template.elements = template.elements.enumerated().compactMap { index, element in
            selectedIndices.contains(index) ? nil : element
        }
        next.selection.removeAll()
        commit(next)
    }

    public mutating func duplicateSelection(offset: Int = 8) {
        add(selectedIndices.map { template.elements[$0].offset(dx: offset, dy: offset) })
    }

    /// Move each selected layer one step toward the front or back, keeping selected layers in order.
    public mutating func reorder(up: Bool) {
        var next = snapshot
        let indices = up ? Array(selectedIndices.reversed()) : Array(selectedIndices)
        for index in indices {
            let neighbour = up ? index + 1 : index - 1
            guard template.elements.indices.contains(neighbour), !next.selection.contains(neighbour) else { continue }
            next.template.elements.swapAt(index, neighbour)
            next.selection.remove(index)
            next.selection.insert(neighbour)
        }
        commit(next)
    }

    /// Replace the selected element (inspector edits).
    public mutating func update(_ e: Template.Element) {
        guard let s = selection else { return }
        edit { $0.elements[s] = e }
    }

    /// Replace the whole template, e.g. on open; clears history.
    public mutating func load(_ t: Template) {
        restore(Snapshot(template: t, selection: IndexSet()))
        undoStack = []
        redoStack = []
        dragOrigin = nil
    }

    /// Metadata edits (name, length, samples) as one undo step.
    public mutating func setTemplate(_ change: (inout Template) -> Void) { edit(change) }

    /// Turn the selected layers together around their top-left bounds as one undo step.
    public mutating func rotateSelection(clockwise: Bool, record: [String: String] = [:]) {
        let indices = Array(selectedIndices)
        let frames = indices.map { bounds(at: $0, record: record) }
        guard let pivot = enclosingFrame(frames) else { return }
        let transform = ElementTransform(frame: pivot, rotation: clockwise ? .clockwise : .counterclockwise)
        edit { template in
            for (index, frame) in zip(indices, frames) {
                let position = transform.apply(to: frame)
                let element = template.elements[index]
                template.elements[index] = element.withRotation(element.rotation.turned(clockwise: clockwise))
                    .offset(dx: position.x - frame.x, dy: position.y - frame.y)
            }
        }
    }

    public enum LayerAlignment: String, CaseIterable, Sendable {
        case left = "Left Edges"
        case horizontalCentre = "Horizontal Centres"
        case right = "Right Edges"
        case top = "Top Edges"
        case verticalCentre = "Vertical Centres"
        case bottom = "Bottom Edges"
    }

    /// Align the visible bounds to the selection. Half-dot centres round toward its top-left.
    public mutating func alignSelection(_ alignment: LayerAlignment, record: [String: String] = [:]) {
        guard selectedIndices.count > 1 else { return }
        let indices = selectedIndices
        let frames = indices.map { bounds(at: $0, record: record) }
        guard let group = enclosingFrame(frames) else { return }
        edit { label in
            for (i, frame) in zip(indices, frames) {
                var dx = 0, dy = 0
                switch alignment {
                case .left: dx = group.x - frame.x
                case .horizontalCentre: dx = group.x + (group.w - frame.w) / 2 - frame.x
                case .right: dx = group.right - frame.right
                case .top: dy = group.y - frame.y
                case .verticalCentre: dy = group.y + (group.h - frame.h) / 2 - frame.y
                case .bottom: dy = group.bottom - frame.bottom
                }
                label.elements[i] = label.elements[i].offset(dx: dx, dy: dy)
            }
        }
    }

    private func enclosingFrame(_ frames: [DotRect]) -> DotRect? {
        guard let first = frames.first else { return nil }
        return frames.dropFirst().reduce(first) { $0.union($1) }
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
