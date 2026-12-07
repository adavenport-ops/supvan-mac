// Label element geometry in printer dots, shared by drawing and editor hit testing.
extension DotRect {
    var right: Int { x + w }
    var bottom: Int { y + h }

    func contains(_ other: DotRect) -> Bool {
        other.x >= x && other.y >= y && other.right <= right && other.bottom <= bottom
    }

    func union(_ other: DotRect) -> DotRect {
        let left = min(x, other.x), top = min(y, other.y)
        return DotRect(x: left, y: top, w: max(right, other.right) - left, h: max(bottom, other.bottom) - top)
    }
}

struct ElementTransform: Sendable {
    let frame: DotRect
    let rotation: Template.Element.Rotation

    var bounds: DotRect { apply(to: frame) }

    func sourceRect(for rect: DotRect) -> DotRect {
        let inverse: Template.Element.Rotation
        switch rotation {
        case .upright, .halfTurn: inverse = rotation
        case .clockwise: inverse = .counterclockwise
        case .counterclockwise: inverse = .clockwise
        }
        return ElementTransform(frame: bounds, rotation: inverse).apply(to: rect)
    }

    /// Rotate a rectangle of dots relative to the element's top-left bounds.
    func apply(to rect: DotRect) -> DotRect {
        let x = rect.x - frame.x, y = rect.y - frame.y
        switch rotation {
        case .upright:
            return rect
        case .clockwise:
            return DotRect(x: frame.x + frame.h - y - rect.h, y: frame.y + x, w: rect.h, h: rect.w)
        case .halfTurn:
            return DotRect(x: frame.x + frame.w - x - rect.w, y: frame.y + frame.h - y - rect.h, w: rect.w, h: rect.h)
        case .counterclockwise:
            return DotRect(x: frame.x + y, y: frame.y + frame.w - x - rect.w, w: rect.h, h: rect.w)
        }
    }
}

extension Template.Element {
    /// Label-coordinate bounds. Pass the preview values for variable-length barcodes.
    public var bounds: DotRect { bounds(record: [:]) }

    public func bounds(record: [String: String]) -> DotRect {
        guard hasValidGeometry else { return DotRect(x: 0, y: 0, w: 0, h: 0) }
        let frame: DotRect
        if case .barcode(let b) = self {
            let data = record.isEmpty ? b.data : Template.fill(b.data, record)
            frame = b.frame(symbolWidth: try? Code128.symbol(data, moduleDots: b.moduleDots ?? 2).width)
        } else if case .icon(let i) = self {
            let label = record.isEmpty ? i.name : Template.fill(i.name, record)
            let sizes = Icons.find(label)?.0.sizes ?? []
            frame = i.frame(bitmapSize: sizes.last { $0 <= i.size } ?? sizes.first ?? i.size)
        } else {
            frame = unrotatedBounds
        }
        return ElementTransform(frame: frame, rotation: rotation).bounds
    }

    var unrotatedBounds: DotRect {
        switch self {
        case .text(let t): return DotRect(x: t.x, y: t.y, w: t.w, h: t.h)
        case .box(let b):
            let base = DotRect(x: b.x, y: b.y, w: b.w, h: b.h)
            guard b.fill != true else { return base }
            let thickness = max(1, b.thickness ?? 2)
            // The existing four strokes can extend past very small outline boxes.
            let horizontal = DotRect(x: b.x, y: min(b.y, b.y + b.h - thickness),
                                     w: b.w, h: max(b.h, 2 * thickness - b.h))
            let vertical = DotRect(x: min(b.x, b.x + b.w - thickness), y: b.y,
                                   w: max(b.w, 2 * thickness - b.w), h: b.h)
            return horizontal.union(vertical)
        case .line(let l):
            let thickness = max(1, l.thickness ?? 2)
            let pad = (thickness - 1) / 2
            return DotRect(x: min(l.x1, l.x2) - pad, y: min(l.y1, l.y2) - pad,
                           w: abs(l.x2 - l.x1) + thickness, h: abs(l.y2 - l.y1) + thickness)
        case .barcode(let b): return b.frame(symbolWidth: nil)
        case .qr(let q): return DotRect(x: q.x, y: q.y, w: q.size, h: q.size)
        case .icon(let i): return i.frame(bitmapSize: i.size)
        case .image(let i):
            return DotRect(x: i.x, y: i.y, w: i.hasValidDimensions ? i.bitmap.width : 0, h: i.hasValidDimensions ? i.bitmap.height : 0)
        case .frame(let f): return DotRect(x: f.x, y: f.y, w: f.w, h: f.h)
        }
    }

    /// Use the same coordinate range as embedded images and leave room for safe dot arithmetic.
    var hasValidGeometry: Bool {
        let numbers: [Int]
        switch self {
        case .text(let t): numbers = [t.x, t.y, t.w, t.h]
        case .box(let b): numbers = [b.x, b.y, b.w, b.h, b.thickness ?? 2]
        case .line(let l): numbers = [l.x1, l.y1, l.x2, l.y2, l.thickness ?? 2]
        case .barcode(let b): numbers = [b.x, b.y, b.h, b.w ?? 0]
        case .qr(let q): numbers = [q.x, q.y, q.size]
        case .icon(let i): numbers = [i.x, i.y, i.size]
        case .image: return true
        case .frame(let f):
            let side = 1...Frame.maximumSide
            guard side.contains(f.w), side.contains(f.h), Frame.thicknessRange.contains(f.thickness ?? 2) else { return false }
            numbers = [f.x, f.y]
        }
        return numbers.allSatisfy { Int32(exactly: $0) != nil }
    }
}

extension Template.Element.Barcode {
    func symbolStart(_ width: Int) -> Int { w.map { x + ($0 - width) / 2 } ?? x }

    func frame(symbolWidth: Int?) -> DotRect {
        let base = DotRect(x: x, y: y, w: w ?? symbolWidth ?? 120, h: h)
        guard let symbolWidth else { return base }
        return base.union(DotRect(x: symbolStart(symbolWidth), y: y, w: symbolWidth, h: h))
    }
}

extension Template.Element.Icon {
    func frame(bitmapSize: Int) -> DotRect {
        let offset = (size - bitmapSize) / 2
        return DotRect(x: x, y: y, w: size, h: size)
            .union(DotRect(x: x + offset, y: y + offset, w: bitmapSize, h: bitmapSize))
    }
}
