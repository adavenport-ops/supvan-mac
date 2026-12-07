// Parametric decorative frames: rounded and double borders, apothecary notches,
// dashed cut guides, corner brackets and corner flourishes. A frame is stored as
// a style and a rectangle, never as dots, so one definition draws cleanly at any
// size. A frame marked `followsLabel` grows and shrinks with the label: change
// the label length (or height) and the frame keeps its margins. Drawing is
// whole dots only; nothing is anti-aliased or scaled.

import SupvanCore

extension Template.Element {
    public struct Frame: Codable, Equatable, Sendable {
        public enum Style: String, Codable, CaseIterable, Sendable {
            /// Single line with rounded corners.
            case rounded
            /// Two concentric square-cornered lines.
            case double
            /// Ticket outline with quarter-circle bites out of the corners.
            case notched
            /// Dashed line with a dash at every corner, for cut guides.
            case dashed
            /// Four L-shaped corner brackets and nothing between them.
            case corners
            /// Corner brackets, beads, diamonds and a hairline joining them.
            case flourish

            public var displayName: String {
                switch self {
                case .rounded: return "Rounded Border"
                case .double: return "Double Line"
                case .notched: return "Apothecary Notch"
                case .dashed: return "Dashed Cut Guide"
                case .corners: return "Corner Brackets"
                case .flourish: return "Corner Flourish"
                }
            }
        }

        public static let maximumSide = Image.maximumWidth
        public static let thicknessRange = 1...20
        /// Smallest frame the Designer will create or shrink a following frame to.
        public static let minimumSide = 8

        public var rotation: Rotation?
        public var x: Int, y: Int, w: Int, h: Int
        public var style: Style
        /// Line weight in dots (default 2). Larger values are limited to half the shorter side.
        public var thickness: Int?
        /// Resize with the label: a longer label stretches the frame and a shorter one shrinks it,
        /// keeping the margins the frame had when it was placed.
        public var followsLabel: Bool?

        public init(x: Int, y: Int, w: Int, h: Int, style: Style, thickness: Int? = nil,
                    followsLabel: Bool? = nil, rotation: Rotation? = nil) {
            self.x = x; self.y = y; self.w = w; self.h = h; self.style = style
            self.thickness = thickness; self.followsLabel = followsLabel; self.rotation = rotation
        }

        /// A frame sized to the printable part of `template`, `margin` dots inside `printable`.
        /// Pass the profile's `edgeLoss` and no ink lands on dots the head does not print.
        public static func fitting(_ template: Template, style: Style, thickness: Int = 2,
                                   printable: EdgeLoss = EdgeLoss(top: 0, bottom: 0, left: 0, right: 0),
                                   margin: Int = 1) -> Frame {
            let left = printable.left + margin, top = printable.top + margin
            let right = printable.right + margin, bottom = printable.bottom + margin
            return Frame(x: left, y: top,
                         w: max(minimumSide, template.widthDots - left - right),
                         h: max(minimumSide, template.heightDots - top - bottom),
                         style: style, thickness: thickness, followsLabel: true)
        }

        var shape: FrameShape { FrameShape(self) }
        var unrotatedFrame: DotRect { DotRect(x: x, y: y, w: w, h: h) }

        /// The rectangle inside every inked dot, for placing text and artwork.
        /// Empty (zero size) when the frame is too small to leave any.
        public var interior: DotRect {
            let depth = shape.inkDepth
            return DotRect(x: x + depth, y: y + depth, w: max(0, w - 2 * depth), h: max(0, h - 2 * depth))
        }

        /// The frame after the label grew by `dx` dots along the tape and `dy` across it.
        /// Rotated frames follow the label axis they currently lie along.
        func following(labelGrowth dx: Int, _ dy: Int) -> Frame {
            guard followsLabel == true else { return self }
            var f = self
            let quarter = (rotation ?? .upright) == .clockwise || rotation == .counterclockwise
            let (dw, dh) = quarter ? (dy, dx) : (dx, dy)
            f.w = min(Self.maximumSide, max(Self.minimumSide, w + dw))
            f.h = min(Self.maximumSide, max(Self.minimumSide, h + dh))
            return f
        }
    }
}

extension Template {
    /// Stretch or shrink frames that follow the label. Everything else stays where it is.
    mutating func followLabelSize(growingBy dx: Int, _ dy: Int) {
        guard dx != 0 || dy != 0 else { return }
        for index in elements.indices {
            if case .frame(let frame) = elements[index], frame.followsLabel == true {
                elements[index] = .frame(frame.following(labelGrowth: dx, dy))
            }
        }
    }
}

/// The ink of one frame in its own coordinates: (0, 0) is the top-left dot.
/// Every style is mirror-symmetric left to right and top to bottom.
struct FrameShape {
    let style: Template.Element.Frame.Style
    let w: Int, h: Int
    /// Line weight after limiting it to half the shorter side.
    let t: Int
    private let short: Int
    private let radius: Int
    private let notch: Int
    private let arm: Int

    init(_ f: Template.Element.Frame) {
        style = f.style
        w = max(1, f.w); h = max(1, f.h)
        short = min(w, h)
        t = max(1, min(f.thickness ?? 2, max(1, short / 2)))
        radius = min(max(t + 2, short / 4), short / 2)
        notch = max(3, min(short / 6, short / 2 - t))
        arm = min(max(2 * t + 4, short / 3), max(1, short / 2))
    }

    func ink(_ x: Int, _ y: Int) -> Bool {
        guard x >= 0, y >= 0, x < w, y < h else { return false }
        switch style {
        case .rounded:
            return roundedRect(x, y, inset: 0, radius: radius) && !roundedRect(x, y, inset: t, radius: max(0, radius - t))
        case .double:
            return ring(x, y, inset: 0) || ring(x, y, inset: 2 * t)
        case .notched:
            return notchedRect(x, y, inset: 0, radius: notch) && !notchedRect(x, y, inset: t, radius: notch + t)
        case .dashed:
            let onTop = y < t || y >= h - t, onSide = x < t || x >= w - t
            return (onTop && dash(min(x, w - 1 - x))) || (onSide && dash(min(y, h - 1 - y)))
        case .corners:
            return bracket(x, y)
        case .flourish:
            return flourish(x, y)
        }
    }

    /// Greatest distance any inked dot sits from its nearest frame edge, plus one.
    var inkDepth: Int {
        var depth = 0
        for y in 0..<(h + 1) / 2 {
            for x in 0..<min((w + 1) / 2, short + 1) where ink(x, y) { depth = max(depth, min(x, y) + 1) }
        }
        return depth
    }

    private func rect(_ x: Int, _ y: Int, inset: Int) -> Bool {
        x >= inset && y >= inset && x < w - inset && y < h - inset
    }

    private func ring(_ x: Int, _ y: Int, inset: Int) -> Bool {
        rect(x, y, inset: inset) && !rect(x, y, inset: inset + t)
    }

    /// Rounded rectangle `inset` dots inside the frame, tested at dot centres.
    private func roundedRect(_ x: Int, _ y: Int, inset: Int, radius: Int) -> Bool {
        guard rect(x, y, inset: inset) else { return false }
        let r = min(radius, (w - 2 * inset) / 2, (h - 2 * inset) / 2)
        guard r > 0 else { return true }
        let cx = x < inset + r ? inset + r : (x >= w - inset - r ? w - inset - r : nil)
        let cy = y < inset + r ? inset + r : (y >= h - inset - r ? h - inset - r : nil)
        guard let cx, let cy else { return true }
        let dx = 2 * x + 1 - 2 * cx, dy = 2 * y + 1 - 2 * cy
        return dx * dx + dy * dy <= 4 * r * r
    }

    /// Rectangle `inset` dots in, minus a disc of `radius` centred on each frame corner.
    private func notchedRect(_ x: Int, _ y: Int, inset: Int, radius: Int) -> Bool {
        guard rect(x, y, inset: inset) else { return false }
        for cx in [0, w] {
            for cy in [0, h] {
                let dx = 2 * x + 1 - 2 * cx, dy = 2 * y + 1 - 2 * cy
                if dx * dx + dy * dy <= 4 * radius * radius { return false }
            }
        }
        return true
    }

    /// Dashes measured from either end, so both ends always start with a dash.
    private func dash(_ distanceFromEnd: Int) -> Bool {
        let on = max(6, 4 * t), off = max(3, 2 * t)
        return distanceFromEnd % (on + off) < on
    }

    /// Distances from the nearest corner along each axis.
    private func corner(_ x: Int, _ y: Int) -> (u: Int, v: Int) { (min(x, w - 1 - x), min(y, h - 1 - y)) }

    private func bracket(_ x: Int, _ y: Int) -> Bool {
        let (u, v) = corner(x, y)
        return (v < t && u < arm) || (u < t && v < arm)
    }

    private func flourish(_ x: Int, _ y: Int) -> Bool {
        let (u, v) = corner(x, y)
        if bracket(x, y) || u == 0 || v == 0 { return true }
        // Bead past the end of each arm, on the line of the brackets.
        let bead = (v < t && u >= arm + 2 && u < arm + 2 + t) || (u < t && v >= arm + 2 && v < arm + 2 + t)
        // Diamond tucked into the inside of each corner.
        let centre = 2 * t + 3
        return bead || abs(u - centre) + abs(v - centre) <= 2
    }
}

extension Renderer {
    static func drawFrame(_ f: Template.Element.Frame, on c: inout Canvas, index: Int) -> [String] {
        let shape = f.shape
        // Only the dots that can land on the label, whatever the frame's declared size.
        let visible = c.transform?.sourceRect(for: c.bounds) ?? c.bounds
        let x0 = max(f.x, visible.x), x1 = min(f.x + f.w, visible.right)
        let y0 = max(f.y, visible.y), y1 = min(f.y + f.h, visible.bottom)
        if x0 < x1, y0 < y1 {
            for y in y0..<y1 { for x in x0..<x1 where shape.ink(x - f.x, y - f.y) { c.set(x, y) } }
        }
        guard c.bounds.contains(c.mapped(DotRect(x: f.x, y: f.y, w: f.w, h: f.h))) else { return ["Frame \(index + 1) runs off the label"] }
        return []
    }
}
