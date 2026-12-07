// Resize the selected layer along the visible canvas axes. Imported images and
// stamps keep their approved printer dots, and Code 128 retains its module width.
import SupvanCore

extension TemplateEditor {
    @discardableResult
    public mutating func resizeSelectedLayer(horizontal: Bool, step: Int) -> Bool {
        guard let element = selected, [-8, -1, 1, 8].contains(step), element.hasValidGeometry else { return false }
        let turned = element.rotation == .clockwise || element.rotation == .counterclockwise
        let widthAxis = turned ? !horizontal : horizontal
        let maxSide = Template.maximumLengthMM * dotsPerMM
        func resized(_ value: Int, min lower: Int = 1, max upper: Int = Template.maximumLengthMM * dotsPerMM) -> Int {
            Swift.min(upper, Swift.max(lower, value + step))
        }
        let next: Template.Element
        switch element {
        case .text(var t):
            if widthAxis { t.w = resized(t.w, min: 4) } else { t.h = resized(t.h, min: 8) }
            next = .text(t)
        case .box(var b):
            if widthAxis { b.w = resized(b.w) } else { b.h = resized(b.h) }
            next = .box(b)
        case .frame(var f):
            if widthAxis { f.w = resized(f.w, min: 8) } else { f.h = resized(f.h, min: 8) }
            next = .frame(f)
        case .line(var l):
            if widthAxis { l.x2 = min(maxSide, max(-maxSide, l.x2 + step)) }
            else { l.y2 = min(maxSide, max(-maxSide, l.y2 + step)) }
            next = .line(l)
        case .qr(var q):
            q.size = resized(q.size, min: 21, max: headDots)
            next = .qr(q)
        case .icon(var i):
            let sizes = [16, 24, 32, 48, 64, 88]
            i.size = step > 0 ? sizes.first { $0 > i.size } ?? i.size : sizes.last { $0 < i.size } ?? i.size
            next = .icon(i)
        case .barcode(var b):
            guard !widthAxis else { return false }
            b.h = resized(b.h, min: 8, max: headDots)
            next = .barcode(b)
        case .image:
            return false
        }
        if next != element { update(next) }
        return true
    }
}
