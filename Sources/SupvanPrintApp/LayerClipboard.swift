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
              examples.values.allSatisfy({ $0.utf8.count <= 8192 }),
              defaults.values.allSatisfy({ $0.utf8.count <= 8192 }) else {
            throw LabelError.template("These layers exceed the supported clipboard format or size.")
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
                && t.text.utf8.count <= 8192
        case .box(let b):
            return positioned(b.x, b.y) && side.contains(b.w) && side.contains(b.h) && side.contains(b.thickness ?? 2)
        case .line(let l):
            return positioned(l.x1, l.y1) && positioned(l.x2, l.y2)
                && (0...96).contains(l.thickness ?? 2)
        case .barcode(let b):
            return positioned(b.x, b.y) && side.contains(b.h) && side.contains(b.w ?? 0)
                && (1...16).contains(b.moduleDots ?? 2) && b.data.utf8.count <= 8192
        case .qr(let q):
            return positioned(q.x, q.y) && side.contains(q.size) && q.data.utf8.count <= 8192
        case .icon(let i):
            return positioned(i.x, i.y) && side.contains(i.size) && i.name.utf8.count <= 8192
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
            var fields = template
            fields.elements = payload.elements
            let destination = template
            let newFields = Set(fields.fields).subtracting(destination.fields).filter { key in
                values[key] == nil && destination.savedValues?[key] == nil && destination.sample?[key] == nil
            }
            editor.add(payload.elements) { label in
                for key in newFields {
                    if let example = payload.examples[key] {
                        if label.sample == nil { label.sample = [:] }
                        label.sample?[key] = example
                    }
                    if let value = payload.defaults[key] {
                        if label.savedValues == nil { label.savedValues = [:] }
                        label.savedValues?[key] = value
                    }
                }
            }
        } catch {
            reportClipboardProblem(error)
        }
    }
}
#endif
