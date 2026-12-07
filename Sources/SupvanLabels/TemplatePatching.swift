// Template inspection, atomic non-destructive patching backed by TemplateEditor,
// and scoped draft edit command parsing. Pure Foundation + SupvanCore; builds
// and tests identically on macOS and Linux.

import Foundation
import SupvanCore

/// Detailed geometric and diagnostic snapshot of a template for MCP and Mac tooling.
public struct TemplateInspection: Equatable, Sendable {
    public struct LayerInfo: Equatable, Sendable, Identifiable {
        public let index: Int
        public var id: String { "el-\(index)" }
        public let type: String
        public let summary: String
        public let bounds: DotRect
        public let rotation: Template.Element.Rotation
        public let outOfBounds: Bool
        public let fields: [String]
        public let textSize: Int?
        public let iconName: String?
    }

    public let name: String
    public let lengthMM: Int
    public let widthDots: Int
    public let heightDots: Int
    public let printableBounds: DotRect
    public let tape: String?
    public let fields: [String]
    public let elements: [LayerInfo]
    public let unusedRegions: [DotRect]
    public let warnings: [String]
}

/// Result of inspecting a template including its rendered 1-bit dots.
public struct TemplateInspectOutcome: Sendable {
    public let inspection: TemplateInspection
    public let bitmap: Bitmap
    public let printed: Bitmap

    public init(inspection: TemplateInspection, bitmap: Bitmap, printed: Bitmap) {
        self.inspection = inspection
        self.bitmap = bitmap
        self.printed = printed
    }
}

/// Result of applying atomic patch operations to a template via TemplateEditor.
public struct TemplatePatchOutcome: Sendable {
    public let template: Template
    public let changedIndices: [Int]
    public let changes: [String]
    public let inspection: TemplateInspection
    public let bitmap: Bitmap
    public let printed: Bitmap
    public var warnings: [String] { inspection.warnings }

    public init(template: Template, changedIndices: [Int], changes: [String],
                inspection: TemplateInspection, bitmap: Bitmap, printed: Bitmap) {
        self.template = template
        self.changedIndices = changedIndices
        self.changes = changes
        self.inspection = inspection
        self.bitmap = bitmap
        self.printed = printed
    }
}

public enum TemplatePatch {
    public enum Edge: String, Codable, CaseIterable, Sendable {
        case left
        case right
        case top
        case bottom
        case horizontalCentre = "horizontal_centre"
        case verticalCentre = "vertical_centre"
    }

    public struct FieldUpdates: Equatable, Sendable {
        public var text: String?
        public var data: String?
        public var size: Int?
        public var weight: FontWeight?
        public var align: Template.HAlign?
        public var valign: Template.VAlign?
        public var fit: Bool?
        public var invert: Bool?
        public var ecc: String?
        public var moduleDots: Int?
        public var w: Int?
        public var h: Int?
        public var thickness: Int?
        public var fill: Bool?

        public init(text: String? = nil, data: String? = nil, size: Int? = nil, weight: FontWeight? = nil,
                    align: Template.HAlign? = nil, valign: Template.VAlign? = nil, fit: Bool? = nil,
                    invert: Bool? = nil, ecc: String? = nil, moduleDots: Int? = nil,
                    w: Int? = nil, h: Int? = nil, thickness: Int? = nil, fill: Bool? = nil) {
            self.text = text; self.data = data; self.size = size; self.weight = weight
            self.align = align; self.valign = valign; self.fit = fit; self.invert = invert
            self.ecc = ecc; self.moduleDots = moduleDots; self.w = w; self.h = h
            self.thickness = thickness; self.fill = fill
        }
    }

    public enum Operation: Equatable, Sendable {
        case nudge(indices: [Int], dx: Int, dy: Int)
        case move(index: Int, x: Int?, y: Int?)
        case placeAtEdge(indices: [Int], edge: Edge, margin: Int = 2)
        case resizeText(index: Int, size: Int? = nil, deltaSteps: Int? = nil, fit: Bool? = nil, w: Int? = nil, h: Int? = nil)
        case updateField(index: Int, updates: FieldUpdates)
        case resizeLength(lengthMM: Int)
        case align(indices: [Int], alignment: TemplateEditor.LayerAlignment)
        case swapIcon(index: Int, name: String, size: Int? = nil)
        case setBorder(enabled: Bool, thickness: Int = 2, inset: Int = 0)
        case rotate(indices: [Int], clockwise: Bool)
        case add(element: Template.Element)
        case delete(indices: [Int])
        case reorder(indices: [Int], up: Bool)
    }

    // MARK: Preview record & printable geometry

    public static func printableBounds(for template: Template, profile: ProtocolProfile) -> DotRect {
        let edge = profile.edgeLoss
        let offsetY = (headDots - template.heightDots) / 2
        let top = max(0, edge.top - offsetY)
        let bottom = max(top, template.heightDots - max(0, edge.bottom - (headDots - template.heightDots - offsetY)))
        let left = min(template.widthDots, edge.left)
        let right = max(left, template.widthDots - edge.right)
        return DotRect(x: left, y: top, w: right - left, h: bottom - top)
    }

    public static func resolvedRecord(for template: Template, values: [String: String], fallbackToSamples: Bool) -> [String: String] {
        guard fallbackToSamples else { return values }
        var out = values
        for field in template.fields where out[field] == nil {
            out[field] = template.savedValues?[field] ?? template.sample?[field] ?? "[\(field)]"
        }
        return out
    }

    // MARK: Inspection

    public static func inspect(_ template: Template, record: [String: String] = [:],
                               profile: ProtocolProfile = .eSeries,
                               dateContext: LabelDateContext = .init(),
                               fallbackToSamples: Bool = true) throws -> TemplateInspectOutcome {
        let previewRecord = resolvedRecord(for: template, values: record, fallbackToSamples: fallbackToSamples)
        let editor = TemplateEditor(template)
        let outSet = Set(editor.outOfBounds(record: previewRecord))
        let render = try Renderer.render(template, record: previewRecord, dateContext: dateContext)
        let layout = LabelLayout(labelLengthMM: template.lengthMM, profile: profile)
        let printed = try layout.printedDots(for: render.bitmap)

        let layerInfos: [TemplateInspection.LayerInfo] = template.elements.indices.map { index in
            let el = template.elements[index]
            return TemplateInspection.LayerInfo(
                index: index,
                type: typeKey(of: el),
                summary: summary(of: el),
                bounds: editor.bounds(at: index, record: previewRecord),
                rotation: el.rotation,
                outOfBounds: outSet.contains(index),
                fields: placeholders(in: el),
                textSize: textSize(of: el),
                iconName: iconName(of: el)
            )
        }

        let printable = printableBounds(for: template, profile: profile)
        let occupied = occupiedRectangles(in: template, editor: editor, record: previewRecord)
        let unused = computeUnusedRegions(in: printable, subtracting: occupied)

        var warnings: [String] = []
        func appendUnique(_ list: [String]) {
            for item in list where !warnings.contains(item) { warnings.append(item) }
        }
        appendUnique(render.warnings)
        appendUnique(layout.warnings(for: render.bitmap))
        for index in editor.outOfBounds(record: previewRecord) {
            let el = template.elements[index]
            if case .image = el { continue }
            appendUnique(["\(el.kindName) \(index + 1) runs off the label"])
        }

        let inspection = TemplateInspection(
            name: template.name,
            lengthMM: template.lengthMM,
            widthDots: template.widthDots,
            heightDots: template.heightDots,
            printableBounds: printable,
            tape: template.tape,
            fields: template.fields,
            elements: layerInfos,
            unusedRegions: unused,
            warnings: warnings
        )
        return TemplateInspectOutcome(inspection: inspection, bitmap: render.bitmap, printed: printed)
    }

    // MARK: Atomic patching via TemplateEditor

    public static func apply(_ operations: [Operation], to template: Template,
                             record: [String: String] = [:],
                             profile: ProtocolProfile = .eSeries,
                             dateContext: LabelDateContext = .init(),
                             fallbackToSamples: Bool = true) throws -> TemplatePatchOutcome {
        guard !operations.isEmpty else {
            throw LabelError.template("Provide at least one patch operation.")
        }
        var editor = TemplateEditor(template)
        var changed = Set<Int>()
        var changes: [String] = []
        var currentRecord = resolvedRecord(for: template, values: record, fallbackToSamples: fallbackToSamples)

        func validateIndices(_ indices: [Int]) throws -> [Int] {
            guard !indices.isEmpty else { throw LabelError.template("Select at least one layer to edit.") }
            var unique: [Int] = []
            for idx in indices {
                guard editor.template.elements.indices.contains(idx) else {
                    throw LabelError.template("Layer index \(idx) is out of range (0..<\(editor.template.elements.count)).")
                }
                if !unique.contains(idx) { unique.append(idx) }
            }
            return unique
        }

        func selectSet(_ indices: [Int]) {
            editor.select(nil)
            for (offset, idx) in indices.enumerated() {
                editor.select(idx, toggling: offset > 0)
            }
        }

        for op in operations {
            switch op {
            case .nudge(let rawIndices, let dx, let dy):
                let indices = try validateIndices(rawIndices)
                selectSet(indices)
                editor.nudge(dx: dx, dy: dy)
                changed.formUnion(indices)
                let label = indices.map { "\(editor.template.elements[$0].kindName) \($0 + 1)" }.joined(separator: ", ")
                changes.append("Moved \(label) by (\(dx), \(dy)) dots")

            case .move(let index, let targetX, let targetY):
                let indices = try validateIndices([index])
                let i = indices[0]
                let b = editor.bounds(at: i, record: currentRecord)
                let dx = (targetX ?? b.x) - b.x
                let dy = (targetY ?? b.y) - b.y
                editor.select(i)
                editor.nudge(dx: dx, dy: dy)
                changed.insert(i)
                let nb = editor.bounds(at: i, record: currentRecord)
                changes.append("Moved \(editor.template.elements[i].kindName) \(i + 1) to (\(nb.x), \(nb.y))")

            case .placeAtEdge(let rawIndices, let edge, let margin):
                guard margin >= 0 else { throw LabelError.template("Edge margin must be 0 or greater.") }
                let indices = try validateIndices(rawIndices)
                let frames = indices.map { editor.bounds(at: $0, record: currentRecord) }
                let group = frames.dropFirst().reduce(frames[0]) { $0.union($1) }
                let area = printableBounds(for: editor.template, profile: profile)
                var dx = 0, dy = 0
                switch edge {
                case .left: dx = (area.x + margin) - group.x
                case .right: dx = (area.right - margin - group.w) - group.x
                case .top: dy = (area.y + margin) - group.y
                case .bottom: dy = (area.bottom - margin - group.h) - group.y
                case .horizontalCentre: dx = area.x + (area.w - group.w) / 2 - group.x
                case .verticalCentre: dy = area.y + (area.h - group.h) / 2 - group.y
                }
                selectSet(indices)
                editor.nudge(dx: dx, dy: dy)
                changed.formUnion(indices)
                let label = indices.map { "\(editor.template.elements[$0].kindName) \($0 + 1)" }.joined(separator: ", ")
                changes.append("Placed \(label) at \(edge.rawValue.replacingOccurrences(of: "_", with: " "))")

            case .resizeText(let index, let size, let deltaSteps, let fit, let w, let h):
                _ = try validateIndices([index])
                guard case .text(var tx) = editor.template.elements[index] else {
                    throw LabelError.template("Layer \(index) is \(editor.template.elements[index].kindName), not Text.")
                }
                let oldSize = tx.size
                if let size {
                    guard (8...96).contains(size) else {
                        throw LabelError.template("Text size must be between 8 and 96 px.")
                    }
                    tx.size = size
                } else if let deltaSteps {
                    let sizes = BitmapFont.named(tx.weight ?? .bold).sizes
                    let currentFaceSize = BitmapFont.named(tx.weight ?? .bold).face(atMost: tx.size).pixelSize
                    let currentIdx = sizes.firstIndex(of: currentFaceSize) ?? 0
                    let nextIdx = min(sizes.count - 1, max(0, currentIdx + deltaSteps))
                    tx.size = sizes[nextIdx]
                }
                if let fit { tx.fit = fit }
                if let w {
                    guard w >= 4 else { throw LabelError.template("Text box width must be at least 4 dots.") }
                    tx.w = w
                }
                if let h {
                    guard h >= 8 else { throw LabelError.template("Text box height must be at least 8 dots.") }
                    tx.h = h
                }
                editor.select(index)
                editor.update(.text(tx))
                changed.insert(index)
                changes.append("Resized \(editor.template.elements[index].kindName) \(index + 1) from \(oldSize) px to \(tx.size) px")

            case .updateField(let index, let updates):
                _ = try validateIndices([index])
                let updated = try applyFieldUpdates(updates, to: editor.template.elements[index], index: index)
                editor.select(index)
                editor.update(updated)
                changed.insert(index)
                currentRecord = resolvedRecord(for: editor.template, values: record, fallbackToSamples: fallbackToSamples)
                changes.append("Updated \(updated.kindName) \(index + 1)")

            case .resizeLength(let lengthMM):
                guard (5...Template.maximumLengthMM).contains(lengthMM) else {
                    throw LabelError.template("lengthMM must be 5 to \(Template.maximumLengthMM).")
                }
                let oldLen = editor.template.lengthMM
                editor.setTemplate { $0.lengthMM = lengthMM }
                changes.append("Resized label length from \(oldLen) mm to \(lengthMM) mm")

            case .align(let rawIndices, let alignment):
                let indices = try validateIndices(rawIndices)
                if indices.count == 1 {
                    let edge: Edge
                    switch alignment {
                    case .left: edge = .left
                    case .horizontalCentre: edge = .horizontalCentre
                    case .right: edge = .right
                    case .top: edge = .top
                    case .verticalCentre: edge = .verticalCentre
                    case .bottom: edge = .bottom
                    }
                    let b = editor.bounds(at: indices[0], record: currentRecord)
                    let area = printableBounds(for: editor.template, profile: profile)
                    var dx = 0, dy = 0
                    switch edge {
                    case .left: dx = area.x - b.x
                    case .horizontalCentre: dx = area.x + (area.w - b.w) / 2 - b.x
                    case .right: dx = area.right - b.w - b.x
                    case .top: dy = area.y - b.y
                    case .verticalCentre: dy = area.y + (area.h - b.h) / 2 - b.y
                    case .bottom: dy = area.bottom - b.h - b.y
                    }
                    editor.select(indices[0])
                    editor.nudge(dx: dx, dy: dy)
                } else {
                    selectSet(indices)
                    editor.alignSelection(alignment, record: currentRecord)
                }
                changed.formUnion(indices)
                changes.append("Aligned \(indices.count) layer\(indices.count == 1 ? "" : "s") to \(alignment.rawValue.lowercased())")

            case .swapIcon(let index, let name, let size):
                _ = try validateIndices([index])
                guard case .icon(var icon) = editor.template.elements[index] else {
                    throw LabelError.template("Layer \(index) is \(editor.template.elements[index].kindName), not Icon.")
                }
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw LabelError.template("Icon name cannot be empty.") }
                if !trimmed.contains("{{") {
                    guard Icons.find(trimmed) != nil else {
                        let near = Icons.search(trimmed, limit: 3).map(\.identifier)
                        throw LabelError.template("No icon named “\(trimmed)”" + (near.isEmpty ? "." : ". Did you mean \(near.joined(separator: ", "))?"))
                    }
                }
                let previousName = icon.name
                icon.name = trimmed
                if let size {
                    guard (8...headDots).contains(size) else {
                        throw LabelError.template("Icon size must be 8 to \(headDots) dots.")
                    }
                    icon.size = size
                }
                editor.select(index)
                editor.update(.icon(icon))
                changed.insert(index)
                currentRecord = resolvedRecord(for: editor.template, values: record, fallbackToSamples: fallbackToSamples)
                changes.append("Swapped Icon \(index + 1) from \(previousName) to \(trimmed)")

            case .setBorder(let enabled, let thickness, let inset):
                guard (1...20).contains(thickness) else {
                    throw LabelError.template("Border thickness must be 1 to 20 dots.")
                }
                guard inset >= 0 else { throw LabelError.template("Border inset must be 0 or greater.") }
                let existingBorder = findOuterBorderIndex(in: editor.template)
                if enabled {
                    let area = printableBounds(for: editor.template, profile: profile)
                    let x = area.x + inset
                    let y = area.y + inset
                    let w = area.w - 2 * inset
                    let h = area.h - 2 * inset
                    guard w >= thickness * 2 + 2, h >= thickness * 2 + 2 else {
                        throw LabelError.template("Label is too small for that border inset and thickness.")
                    }
                    let box = Template.Element.box(.init(x: x, y: y, w: w, h: h, thickness: thickness, fill: false))
                    if let idx = existingBorder {
                        editor.select(idx)
                        editor.update(box)
                        changed.insert(idx)
                        changes.append("Updated border (thickness \(thickness) dots)")
                    } else {
                        editor.edit { $0.elements.insert(box, at: 0) }
                        changed = Set(changed.map { $0 + 1 })
                        changed.insert(0)
                        changes.append("Added border (thickness \(thickness) dots)")
                    }
                } else if let idx = existingBorder {
                    editor.select(idx)
                    editor.deleteSelection()
                    changed = Set(changed.compactMap { $0 == idx ? nil : ($0 > idx ? $0 - 1 : $0) })
                    changes.append("Removed border")
                } else {
                    changes.append("No outer border to remove")
                }

            case .rotate(let rawIndices, let clockwise):
                let indices = try validateIndices(rawIndices)
                selectSet(indices)
                editor.rotateSelection(clockwise: clockwise, record: currentRecord)
                changed.formUnion(indices)
                changes.append("Rotated \(indices.count) layer\(indices.count == 1 ? "" : "s") \(clockwise ? "clockwise" : "counterclockwise") 90°")

            case .add(let element):
                guard element.hasValidGeometry else {
                    throw LabelError.template("Added \(element.kindName) geometry is out of range.")
                }
                editor.add(element)
                let idx = editor.template.elements.count - 1
                changed.insert(idx)
                currentRecord = resolvedRecord(for: editor.template, values: record, fallbackToSamples: fallbackToSamples)
                changes.append("Added \(element.kindName) at layer \(idx + 1)")

            case .delete(let rawIndices):
                let indices = try validateIndices(rawIndices)
                selectSet(indices)
                editor.deleteSelection()
                let removed = Set(indices)
                changed = Set(changed.compactMap { old in
                    if removed.contains(old) { return nil }
                    return old - removed.filter { $0 < old }.count
                })
                changes.append("Deleted \(indices.count) layer\(indices.count == 1 ? "" : "s")")

            case .reorder(let rawIndices, let up):
                let indices = try validateIndices(rawIndices)
                selectSet(indices)
                editor.reorder(up: up)
                changed.formUnion(editor.selectedIndices)
                changes.append("Reordered selection \(up ? "forward" : "backward")")
            }
        }

        let inspected = try inspect(editor.template, record: record, profile: profile,
                                    dateContext: dateContext, fallbackToSamples: fallbackToSamples)
        return TemplatePatchOutcome(
            template: editor.template,
            changedIndices: changed.sorted(),
            changes: changes,
            inspection: inspected.inspection,
            bitmap: inspected.bitmap,
            printed: inspected.printed
        )
    }

    // MARK: Helpers

    private static func applyFieldUpdates(_ u: FieldUpdates, to element: Template.Element, index: Int) throws -> Template.Element {
        switch element {
        case .text(var v):
            if let text = u.text {
                v.text = text
                if v.dateField != nil { v.dateField = nil }
            }
            if let size = u.size {
                guard (8...96).contains(size) else { throw LabelError.template("Text size must be 8 to 96 px.") }
                v.size = size
            }
            if let weight = u.weight { v.weight = weight }
            if let align = u.align { v.align = align }
            if let valign = u.valign { v.valign = valign }
            if let fit = u.fit { v.fit = fit }
            if let invert = u.invert { v.invert = invert }
            if let w = u.w { guard w >= 4 else { throw LabelError.template("Width must be at least 4 dots.") }; v.w = w }
            if let h = u.h { guard h >= 8 else { throw LabelError.template("Height must be at least 8 dots.") }; v.h = h }
            return .text(v)
        case .box(var v):
            if let w = u.w { guard w >= 1 else { throw LabelError.template("Width must be at least 1 dot.") }; v.w = w }
            if let h = u.h { guard h >= 1 else { throw LabelError.template("Height must be at least 1 dot.") }; v.h = h }
            if let t = u.thickness { guard (1...20).contains(t) else { throw LabelError.template("Thickness must be 1 to 20 dots.") }; v.thickness = t }
            if let fill = u.fill { v.fill = fill }
            return .box(v)
        case .line(var v):
            if let t = u.thickness { guard (1...20).contains(t) else { throw LabelError.template("Thickness must be 1 to 20 dots.") }; v.thickness = t }
            return .line(v)
        case .barcode(var v):
            if let data = u.data ?? u.text { v.data = data }
            if let h = u.h { guard (8...headDots).contains(h) else { throw LabelError.template("Barcode height must be 8 to \(headDots) dots.") }; v.h = h }
            if let w = u.w { guard w >= 1 else { throw LabelError.template("Barcode width must be positive.") }; v.w = w }
            if let m = u.moduleDots { guard (1...6).contains(m) else { throw LabelError.template("Barcode moduleDots must be 1 to 6.") }; v.moduleDots = m }
            return .barcode(v)
        case .qr(var v):
            if let data = u.data ?? u.text { v.data = data }
            if let size = u.size { guard (21...headDots).contains(size) else { throw LabelError.template("QR size must be 21 to \(headDots) dots.") }; v.size = size }
            if let ecc = u.ecc {
                let upper = ecc.uppercased()
                guard ["L", "M", "Q", "H"].contains(upper) else { throw LabelError.template("QR ecc must be L, M, Q or H.") }
                v.ecc = upper
            }
            return .qr(v)
        case .icon(var v):
            if let name = u.data ?? u.text {
                if !name.contains("{{") && Icons.find(name) == nil {
                    throw LabelError.template("No icon named “\(name)”.")
                }
                v.name = name
            }
            if let size = u.size { guard (8...headDots).contains(size) else { throw LabelError.template("Icon size must be 8 to \(headDots) dots.") }; v.size = size }
            if let invert = u.invert { v.invert = invert }
            return .icon(v)
        case .frame(var frame):
            frame.w = u.w ?? frame.w
            frame.h = u.h ?? frame.h
            frame.thickness = u.thickness ?? frame.thickness
            guard (1...Template.Element.Frame.maximumSide).contains(frame.w),
                  (1...Template.Element.Frame.maximumSide).contains(frame.h),
                  Template.Element.Frame.thicknessRange.contains(frame.thickness ?? 2) else {
                throw LabelError.template("Choose a supported frame size and thickness.")
            }
            return .frame(frame)
        case .image:
            throw LabelError.template("Image \(index + 1) supports move, nudge, align, rotate or delete.")
        }
    }

    private static func findOuterBorderIndex(in template: Template) -> Int? {
        template.elements.indices.first { index in
            guard case .box(let b) = template.elements[index], b.fill != true else { return false }
            let coversWidth = b.w >= Int(Double(template.widthDots) * 0.85)
            let coversHeight = b.h >= Int(Double(template.heightDots) * 0.75)
            return coversWidth && coversHeight
        }
    }

    private static func typeKey(of element: Template.Element) -> String {
        switch element {
        case .text(let t): return t.dateField == nil ? "text" : "date"
        case .box: return "box"
        case .line: return "line"
        case .barcode: return "barcode"
        case .qr: return "qr"
        case .icon: return "icon"
        case .frame: return "frame"
        case .image: return "image"
        }
    }

    private static func summary(of element: Template.Element) -> String {
        switch element {
        case .text(let t): return t.dateField?.format.rawValue ?? t.text
        case .box(let b): return "\(b.w) × \(b.h)\(b.fill == true ? " filled" : "")"
        case .line(let l): return "(\(l.x1),\(l.y1))→(\(l.x2),\(l.y2))"
        case .barcode(let b): return b.data
        case .qr(let q): return q.data
        case .icon(let i): return i.name
        case .frame(let f): return f.style.displayName
        case .image(let i): return "\(i.bitmap.width) × \(i.bitmap.height)"
        }
    }

    private static func placeholders(in element: Template.Element) -> [String] {
        switch element {
        case .text(let t) where t.dateField == nil: return Template.placeholders(in: t.text)
        case .barcode(let b): return Template.placeholders(in: b.data)
        case .qr(let q): return Template.placeholders(in: q.data)
        case .icon(let i): return Template.placeholders(in: i.name)
        default: return []
        }
    }

    private static func textSize(of element: Template.Element) -> Int? {
        if case .text(let t) = element { return t.size }
        return nil
    }

    private static func iconName(of element: Template.Element) -> String? {
        if case .icon(let i) = element { return i.name }
        return nil
    }

    private static func occupiedRectangles(in template: Template, editor: TemplateEditor, record: [String: String]) -> [DotRect] {
        var rects: [DotRect] = []
        for (index, element) in template.elements.enumerated() {
            let b = editor.bounds(at: index, record: record)
            if case .box(let box) = element, box.fill != true {
                let t = max(1, box.thickness ?? 2)
                // Decompose outline box into four edge strokes so interior whitespace stays discoverable.
                rects.append(DotRect(x: b.x, y: b.y, w: b.w, h: min(t, b.h)))
                rects.append(DotRect(x: b.x, y: max(b.y, b.bottom - t), w: b.w, h: min(t, b.h)))
                rects.append(DotRect(x: b.x, y: b.y, w: min(t, b.w), h: b.h))
                rects.append(DotRect(x: max(b.x, b.right - t), y: b.y, w: min(t, b.w), h: b.h))
            } else {
                rects.append(b)
            }
        }
        return rects
    }

    /// Deterministically compute open non-overlapping regions inside `area` (at least 8 × 8 dots).
    static func computeUnusedRegions(in area: DotRect, subtracting obstacles: [DotRect]) -> [DotRect] {
        guard area.w >= 8, area.h >= 8 else { return [] }
        var free: [DotRect] = [area]
        for obs in obstacles where obs.w > 0 && obs.h > 0 {
            var next: [DotRect] = []
            for r in free {
                guard r.x < obs.right && r.right > obs.x && r.y < obs.bottom && r.bottom > obs.y else {
                    next.append(r)
                    continue
                }
                // Split around the intersection (left, right, top-middle, bottom-middle).
                if obs.x > r.x {
                    next.append(DotRect(x: r.x, y: r.y, w: obs.x - r.x, h: r.h))
                }
                if obs.right < r.right {
                    next.append(DotRect(x: obs.right, y: r.y, w: r.right - obs.right, h: r.h))
                }
                let midLeft = max(r.x, obs.x)
                let midRight = min(r.right, obs.right)
                if midRight > midLeft {
                    if obs.y > r.y {
                        next.append(DotRect(x: midLeft, y: r.y, w: midRight - midLeft, h: obs.y - r.y))
                    }
                    if obs.bottom < r.bottom {
                        next.append(DotRect(x: midLeft, y: obs.bottom, w: midRight - midLeft, h: r.bottom - obs.bottom))
                    }
                }
            }
            free = next.filter { $0.w >= 8 && $0.h >= 8 }
            if free.count > 64 {
                free.sort { ($0.w * $0.h) > ($1.w * $1.h) }
                free = Array(free.prefix(64))
            }
        }
        return Array(free.sorted { a, b in
            let areaA = a.w * a.h, areaB = b.w * b.h
            if areaA != areaB { return areaA > areaB }
            if a.x != b.x { return a.x < b.x }
            return a.y < b.y
        }.prefix(8))
    }
}

// MARK: Non-destructive scoped draft edit command parser

/// Parses natural-language scoped edits (e.g. "make text bigger", "resize text to 32",
/// "move right 8 dots", "push to right edge") into atomic TemplatePatch operations
/// that preserve every unrelated layer.
public enum ScopedDraftCommand {
    public static func parse(_ prompt: String, template: Template, selectedIndices: IndexSet) throws -> [TemplatePatch.Operation] {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw LabelError.template("Enter a scoped edit, such as “resize text to 32” or “move right 8 dots”.")
        }
        let clauses = splitClauses(trimmed)
        var operations: [TemplatePatch.Operation] = []
        for clause in clauses {
            operations.append(try parseClause(clause, template: template, selectedIndices: selectedIndices))
        }
        return operations
    }

    private static func splitClauses(_ text: String) -> [String] {
        let replaced = text.replacingOccurrences(of: #"\s*(?:;|\band\b|\bthen\b)\s*"#, with: "\n", options: [.regularExpression, .caseInsensitive])
        return replaced.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private static func parseClause(_ raw: String, template: Template, selectedIndices: IndexSet) throws -> TemplatePatch.Operation {
        let lower = raw.lowercased()
        let selected = Array(selectedIndices).sorted()

        func requireSelection() throws -> [Int] {
            guard !selected.isEmpty else {
                throw LabelError.template("Select a layer first before running “\(raw)”.")
            }
            return selected
        }

        func resolveTextTarget() throws -> Int {
            let selectedText = selected.filter { idx in
                if case .text = template.elements[idx] { return true }
                return false
            }
            if selectedText.count == 1 { return selectedText[0] }
            if selectedText.count > 1 {
                throw LabelError.template("Select a single text layer to resize its text.")
            }
            if !selected.isEmpty {
                throw LabelError.template("The selected layer is not a text layer. Select a text layer to resize it.")
            }
            let allText = template.elements.indices.filter { idx in
                if case .text = template.elements[idx] { return true }
                return false
            }
            if allText.count == 1 { return allText[0] }
            throw LabelError.template("Select the text layer you want to resize.")
        }

        // 1. Border toggle
        if matches(#"\b(?:remove|drop|delete|no|without)\s+(?:the\s+|a\s+)?(?:border|frame)\b"#, lower) {
            return .setBorder(enabled: false)
        }
        if matches(#"\b(?:add|enable|set|show)\s+(?:a\s+|the\s+)?(?:\d+\s*(?:dot|dots|px)\s+)?(?:border|frame)\b"#, lower) {
            let thickness = firstInt(in: lower, pattern: #"(\d+)\s*(?:dot|dots|px)"#) ?? 2
            return .setBorder(enabled: true, thickness: min(20, max(1, thickness)))
        }

        // 2. Label length
        if matches(#"\b(?:length|label)\b.*\b\d+\s*mm\b"#, lower),
           let mm = firstInt(in: lower, pattern: #"(\d+)\s*mm"#) {
            return .resizeLength(lengthMM: mm)
        }

        // 3. Resize text (explicit px or bigger/smaller)
        if matches(#"\b(?:resize|set|make|change)?\s*(?:the\s+)?(?:text|font|type)\s*(?:size\s*)?(?:to\s*)?(\d+)\s*(?:px|pt|dots?)?\b"#, lower),
           let size = firstInt(in: lower, pattern: #"(?:text|font|type)\s*(?:size\s*)?(?:to\s*)?(\d+)"#) {
            return .resizeText(index: try resolveTextTarget(), size: size)
        }
        if matches(#"\b(?:enlarge|bigger|larger|increase|grow)\b"#, lower) && (matches(#"\b(?:text|font|type|size)\b"#, lower) || selected.contains(where: { if case .text = template.elements[$0] { return true }; return false })) {
            let steps = firstInt(in: lower, pattern: #"by\s+(\d+)"#) ?? 1
            return .resizeText(index: try resolveTextTarget(), deltaSteps: max(1, steps))
        }
        if matches(#"\b(?:shrink|smaller|decrease|reduce)\b"#, lower) && (matches(#"\b(?:text|font|type|size)\b"#, lower) || selected.contains(where: { if case .text = template.elements[$0] { return true }; return false })) {
            let steps = firstInt(in: lower, pattern: #"by\s+(\d+)"#) ?? 1
            return .resizeText(index: try resolveTextTarget(), deltaSteps: -max(1, steps))
        }

        // 4. Swap icon
        if matches(#"\b(?:swap|change|set)\s+(?:the\s+)?icon\s+(?:to\s+)?([a-z0-9:_-]+)\b"#, lower),
           let name = firstMatch(in: lower, pattern: #"icon\s+(?:to\s+)?([a-z0-9:_-]+)"#) {
            let iconTargets = selected.filter { idx in
                if case .icon = template.elements[idx] { return true }
                return false
            }
            let target: Int
            if iconTargets.count == 1 {
                target = iconTargets[0]
            } else if selected.isEmpty {
                let allIcons = template.elements.indices.filter { if case .icon = template.elements[$0] { return true }; return false }
                guard allIcons.count == 1 else { throw LabelError.template("Select an icon layer to swap its icon.") }
                target = allIcons[0]
            } else {
                throw LabelError.template("Select a single icon layer to swap its icon.")
            }
            return .swapIcon(index: target, name: name)
        }

        // 5. Rotate
        if matches(#"\brotate\b"#, lower) {
            let targets = try requireSelection()
            let ccw = matches(#"\b(?:left|counter\s*-?\s*clockwise|ccw)\b"#, lower)
            return .rotate(indices: targets, clockwise: !ccw)
        }

        // 6. Place at edge / centre
        if matches(#"\b(?:push|snap|move|place|align)\b.*\b(?:right\s+edge|far\s+right)\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .right)
        }
        if matches(#"\b(?:push|snap|move|place|align)\b.*\b(?:left\s+edge|far\s+left)\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .left)
        }
        if matches(#"\b(?:push|snap|move|place|align)\b.*\b(?:top\s+edge|top)\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .top)
        }
        if matches(#"\b(?:push|snap|move|place|align)\b.*\b(?:bottom\s+edge|bottom)\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .bottom)
        }
        if matches(#"\bcent(?:re|er)\s+vertically\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .verticalCentre)
        }
        if matches(#"\bcent(?:re|er)(?:\s+horizontally)?\b"#, lower) {
            return .placeAtEdge(indices: try requireSelection(), edge: .horizontalCentre)
        }

        // 7. Absolute move: "move to x 120 y 16" or "move to 120, 16"
        if let coords = twoInts(in: lower, pattern: #"(?:move|place)\s+(?:layer\s+)?to\s+x\s*[:=]?\s*(-?\d+)\s*,?\s*y\s*[:=]?\s*(-?\d+)"#)
            ?? twoInts(in: lower, pattern: #"(?:move|place)\s+(?:layer\s+)?to\s+(-?\d+)\s*,\s*(-?\d+)"#) {
            let targets = try requireSelection()
            guard targets.count == 1 else {
                throw LabelError.template("Select one layer to move it to exact coordinates.")
            }
            return .move(index: targets[0], x: coords.0, y: coords.1)
        }

        // 8. Relative move / nudge: "move right 8 dots", "nudge left 2 mm", "move up 4", or chained "down 4"
        if matches(#"\b(?:move|nudge|shift)\b"#, lower) || matches(#"^(?:left|right|up|down)\s+\d+"#, lower) {
            let targets = try requireSelection()
            let amount = firstInt(in: lower, pattern: #"(\d+)\s*(?:mm|dots?|px)?"#) ?? 8
            let isMM = matches(#"\d+\s*mm\b"#, lower)
            let dots = isMM ? amount * dotsPerMM : amount
            if matches(#"\bright\b"#, lower) { return .nudge(indices: targets, dx: dots, dy: 0) }
            if matches(#"\bleft\b"#, lower) { return .nudge(indices: targets, dx: -dots, dy: 0) }
            if matches(#"\bdown\b"#, lower) { return .nudge(indices: targets, dx: 0, dy: dots) }
            if matches(#"\bup\b"#, lower) { return .nudge(indices: targets, dx: 0, dy: -dots) }
        }

        // 9. Multi-layer alignment
        if matches(#"\balign\b"#, lower) {
            let targets = try requireSelection()
            if matches(#"\bleft\b"#, lower) { return .align(indices: targets, alignment: .left) }
            if matches(#"\bright\b"#, lower) { return .align(indices: targets, alignment: .right) }
            if matches(#"\btop\b"#, lower) { return .align(indices: targets, alignment: .top) }
            if matches(#"\bbottom\b"#, lower) { return .align(indices: targets, alignment: .bottom) }
        }

        throw LabelError.template("Could not interpret “\(raw)”. Try “resize text to 32”, “make text bigger”, “move right 8 dots”, “push to right edge” or “add border”.")
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func firstInt(in text: String, pattern: String) -> Int? {
        firstMatch(in: text, pattern: pattern).flatMap(Int.init)
    }

    private static func twoInts(in text: String, pattern: String) -> (Int, Int)? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 2,
              let r1 = Range(match.range(at: 1), in: text),
              let r2 = Range(match.range(at: 2), in: text),
              let a = Int(text[r1]), let b = Int(text[r2]) else { return nil }
        return (a, b)
    }
}
