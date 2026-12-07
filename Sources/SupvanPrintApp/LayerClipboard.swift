#if os(macOS)
import AppKit
import SupvanLabels
import UniformTypeIdentifiers

/// Editable layers in back-to-front order, including embedded artwork and the fields they use.
private struct CopiedLayers: Codable {
    let version: Int
    let elements: [Template.Element]
    let examples: [String: String]
    let defaults: [String: String]

    private static let maximumLayerTextBytes = 8192
    private static let maximumTotalTextBytes = 512 * 1024
    private static let maximumDrawingWork = 32 * 1024 * 1024
    static let maximumFieldCount = 512

    init(template: Template, selection: IndexSet) {
        version = 1
        elements = selection.map { template.elements[$0] }
        var selected = template
        selected.elements = elements
        let keys = Set(selected.fields)
        examples = (template.sample ?? [:]).filter { keys.contains($0.key) }
        defaults = (template.savedValues ?? [:]).filter { keys.contains($0.key) }
    }

    // Pasteboard items can originate in another application. Check geometry before
    // constructing bounds, drawing text surfaces or expanding barcode modules.
    func validate() throws {
        guard version == 1, !elements.isEmpty, elements.count <= 1024,
              elements.allSatisfy(Self.canRender),
              examples.values.allSatisfy({ $0.utf8.count <= Self.maximumLayerTextBytes }),
              defaults.values.allSatisfy({ $0.utf8.count <= Self.maximumLayerTextBytes }) else {
            throw LabelError.template("These layers exceed the supported clipboard format or size.")
        }
    }

    // Bound the main-thread render work in addition to the size of the encoded clipboard.
    func validateRenderBudget(destination: Template, fieldUTF8Count: (String) -> Int?) throws {
        let labelSpan = max(destination.widthDots, destination.heightDots)
        let tooLarge = LabelError.template("These layers are too large to render together.")
        var remainingBytes = Self.maximumTotalTextBytes
        var remainingWork = Self.maximumDrawingWork

        func chargeText(_ text: String) throws {
            let limit = min(Self.maximumLayerTextBytes, remainingBytes)
            guard text.utf8.count <= remainingBytes,
                  let count = Template.resolvedUTF8Count(of: text, upTo: limit, fieldUTF8Count: fieldUTF8Count) else {
                throw tooLarge
            }
            remainingBytes -= max(text.utf8.count, count)
        }

        for element in elements {
            switch element {
            case .text(let t):
                try chargeText(t.dateField?.format.rawValue ?? t.text)
                // This also covers the full temporary surface in the original renderer.
                remainingWork -= t.w * t.h
            case .line(let l):
                let steps = max(abs(l.x2 - l.x1), abs(l.y2 - l.y1)) + 1
                let pen = max(1, l.thickness ?? 2)
                // The original renderer walks the full line. Painting is clipped to the label.
                remainingWork -= steps + min(steps, labelSpan + pen) * pen * pen
            case .barcode(let b):
                try chargeText(b.data)
            case .qr(let q):
                try chargeText(q.data)
            case .icon(let i):
                try chargeText(i.name)
            case .image(let i):
                remainingWork -= i.bitmap.width * i.bitmap.height
            case .frame:
                // Drawing visits only the dots on the label.
                remainingWork -= destination.widthDots * destination.heightDots
            case .box:
                break
            }
            guard remainingWork >= 0 else { throw tooLarge }
        }
    }

    private static func canRender(_ element: Template.Element) -> Bool {
        let maxSide = Template.Element.Image.maximumWidth
        let side = 0...maxSide
        let coordinate = -65536...65536
        func positioned(_ x: Int, _ y: Int) -> Bool { coordinate.contains(x) && coordinate.contains(y) }
        switch element {
        case .text(let t):
            return positioned(t.x, t.y) && side.contains(t.w) && side.contains(t.h)
                && t.text.utf8.count <= maximumLayerTextBytes
        case .box(let b):
            return positioned(b.x, b.y) && side.contains(b.w) && side.contains(b.h) && side.contains(b.thickness ?? 2)
        case .line(let l):
            return positioned(l.x1, l.y1) && positioned(l.x2, l.y2)
                && (0...96).contains(l.thickness ?? 2)
        case .barcode(let b):
            return positioned(b.x, b.y) && side.contains(b.h) && side.contains(b.w ?? 0)
                && (1...16).contains(b.moduleDots ?? 2) && b.data.utf8.count <= maximumLayerTextBytes
        case .qr(let q):
            return positioned(q.x, q.y) && side.contains(q.size) && q.data.utf8.count <= maximumLayerTextBytes
        case .icon(let i):
            return positioned(i.x, i.y) && side.contains(i.size) && i.name.utf8.count <= maximumLayerTextBytes
        case .frame(let f):
            return positioned(f.x, f.y) && (1...Template.Element.Frame.maximumSide).contains(f.w)
                && (1...Template.Element.Frame.maximumSide).contains(f.h)
                && Template.Element.Frame.thicknessRange.contains(f.thickness ?? 2)
        case .image:
            return true // Template.Element's decoder verifies packed data and native dimensions.
        }
    }
}

extension DesignerModel {
    static let layerType = UTType(exportedAs: "dev.adavenport.supvan-mac.label-layers", conformingTo: .data)
    static var layerPasteboardType: NSPasteboard.PasteboardType { .init(layerType.identifier) }
    private static let maximumClipboardBytes = 16 * 1024 * 1024

    func copiedLayerData() -> Data? {
        guard !editor.selectedIndices.isEmpty else { return nil }
        do {
            let payload = CopiedLayers(template: template.updatingSavedValues(with: values), selection: editor.selectedIndices)
            try payload.validate()
            let data = try JSONEncoder().encode(payload)
            guard data.count <= Self.maximumClipboardBytes else { throw LabelError.template("The copied layers exceed 16 MB.") }
            return data
        } catch {
            reportClipboardProblem(error)
            return nil
        }
    }

    func copyLayers(to board: NSPasteboard = .general) {
        guard let data = copiedLayerData() else { return }
        board.clearContents()
        if !board.setData(data, forType: Self.layerPasteboardType) {
            reportClipboardProblem(LabelError.template("Could not copy the selected layers."))
        }
    }

    func layerProviders() -> [NSItemProvider] {
        guard let data = copiedLayerData() else { return [] }
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.layerType.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        return [provider]
    }

    func pasteLayers(from board: NSPasteboard = .general) {
        guard let data = board.data(forType: Self.layerPasteboardType) else {
            reportClipboardProblem(LabelError.template("Copy layers from a label in the designer first."))
            return
        }
        pasteLayerData(data)
    }

    func pasteLayers(from provider: NSItemProvider) {
        let document = documentID
        provider.loadDataRepresentation(forTypeIdentifier: Self.layerType.identifier) { data, error in
            Task { @MainActor in
                guard self.documentID == document else { return }
                if let data { self.pasteLayerData(data) }
                else { self.reportClipboardProblem(error ?? LabelError.template("Could not read the copied layers.")) }
            }
        }
    }

    private func pasteLayerData(_ data: Data) {
        do {
            guard data.count <= Self.maximumClipboardBytes else { throw LabelError.template("The copied layers exceed 16 MB.") }
            let payload = try JSONDecoder().decode(CopiedLayers.self, from: data)
            try payload.validate()
            let destination = template
            let existingFields = Set(destination.fields)
            var examples: [String: String] = [:]
            var defaults: [String: String] = [:]
            var byteCounts: [String: Int] = [:]
            try payload.validateRenderBudget(destination: destination) { key in
                if let count = byteCounts[key] { return count }
                guard byteCounts.count < CopiedLayers.maximumFieldCount else { return nil }
                let existing = values[key] ?? destination.savedValues?[key] ?? destination.sample?[key]
                if existing == nil, !existingFields.contains(key) {
                    examples[key] = payload.examples[key]
                    defaults[key] = payload.defaults[key]
                }
                let value = existing ?? defaults[key] ?? examples[key]
                let count = value?.utf8.count ?? (key.utf8.count + 2)
                byteCounts[key] = count
                return count
            }
            editor.add(payload.elements) { label in
                if !examples.isEmpty {
                    label.sample = (label.sample ?? [:]).merging(examples) { original, _ in original }
                }
                label = label.updatingSavedValues(with: defaults)
            }
        } catch {
            reportClipboardProblem(error)
        }
    }
}
#endif
