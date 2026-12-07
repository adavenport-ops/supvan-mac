#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

// Pixel stamp editor: draw a small 1-bit symbol one printer dot per cell, save it
// to a personal library on this Mac, and insert it into the open label as an
// embedded image layer. Drawing rules (tools, mirror, speckle cleaner, undo)
// live in SupvanLabels (PixelStamp.swift); the library file is StampStore.

@MainActor
final class StampEditorModel: ObservableObject {
    @Published var editor: StampEditor
    @Published var tool = StampTool.pencil
    @Published var name = ""
    @Published private(set) var library: StampLibrary
    /// The saved stamp being edited; nil for a new drawing.
    @Published private(set) var editingSlug: String?
    @Published private(set) var message: String?

    let store: StampStore
    private var savedDots: Bitmap?
    private let confirmDiscard: @MainActor () -> Bool

    nonisolated static func defaultStore() -> StampStore {
        StampStore(url: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SupvanMac", isDirectory: true).appendingPathComponent("stamps.json"))
    }

    static func askToDiscard() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Discard the stamp you are drawing?"
        alert.informativeText = "It has changes that are not saved to your stamps."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    init(store: StampStore = StampEditorModel.defaultStore(),
         confirmDiscard: @escaping @MainActor () -> Bool = { StampEditorModel.askToDiscard() }) {
        self.store = store
        self.confirmDiscard = confirmDiscard
        let loaded = store.load()
        library = loaded.library
        editor = StampEditor(width: 32, height: 32)
        if let aside = loaded.movedAside {
            message = "Your stamp file could not be read. It was kept as \(aside.lastPathComponent) and a new library started."
        }
    }

    var hasUnsavedChanges: Bool { !editor.grid.isBlank && editor.bitmap != savedDots }

    var mirrorLeftRight: Bool {
        get { editor.symmetry.contains(.leftRight) }
        set { if newValue { editor.symmetry.insert(.leftRight) } else { editor.symmetry.remove(.leftRight) } }
    }

    var mirrorTopBottom: Bool {
        get { editor.symmetry.contains(.topBottom) }
        set { if newValue { editor.symmetry.insert(.topBottom) } else { editor.symmetry.remove(.topBottom) } }
    }

    /// Display scale: as large as fits in about 420 points, never below 4.
    var pointsPerDot: CGFloat { max(4, min(24, floor(420 / CGFloat(max(editor.width, editor.height))))) }

    // MARK: Documents

    /// Start a blank square drawing.
    func newStamp(side: Int) {
        guard discardOK() else { return }
        let symmetry = editor.symmetry
        editor = StampEditor(width: side, height: side)
        editor.symmetry = symmetry
        name = ""; editingSlug = nil; savedDots = nil; message = nil
    }

    func open(_ stamp: PersonalStamp) {
        guard let dots = stamp.dots, discardOK() else { return }
        let symmetry = editor.symmetry
        guard var next = StampEditor(dots) else { message = "\"\(stamp.name)\" cannot be edited."; return }
        next.symmetry = symmetry
        editor = next
        name = stamp.name; editingSlug = stamp.slug; savedDots = dots; message = nil
    }

    @discardableResult
    func save(asNew: Bool = false) -> Bool {
        var next = library
        do {
            let stamp = try next.save(name: name, bitmap: editor.bitmap, replacing: asNew ? nil : editingSlug)
            try store.save(next)
            library = next
            editingSlug = stamp.slug; name = stamp.name; savedDots = editor.bitmap
            message = "Saved as custom:\(stamp.slug)"
            return true
        } catch {
            message = "Could not save the stamp: \(error)"
            return false
        }
    }

    func delete(_ stamp: PersonalStamp) {
        var next = library
        next.remove(slug: stamp.slug)
        do {
            try store.save(next)
            library = next
            if editingSlug == stamp.slug { editingSlug = nil; savedDots = nil }
            message = "Deleted \"\(stamp.name)\". Labels that already use it are unchanged."
        } catch { message = "Could not delete the stamp: \(error)" }
    }

    /// Replace the saved library with one that has stamps restored from a backup, writing the file first so
    /// a failed write leaves the library as it was.
    func adoptRestored(_ next: StampLibrary) throws {
        try store.save(next)
        library = next
        message = nil
    }

    func removeSpeckles() {
        let removed = editor.removeSpeckles()
        message = removed == 0 ? "No single dots to remove." : "Removed \(removed) single dot\(removed == 1 ? "" : "s")."
    }

    /// The dots to embed: the drawing on screen, saved or not.
    func dotsToInsert() -> Bitmap? {
        guard !editor.grid.isBlank else { message = "The stamp is blank. Draw something first."; return nil }
        return editor.bitmap
    }

    private func discardOK() -> Bool { !hasUnsavedChanges || confirmDiscard() }
}

extension DesignerModel {
    /// Embed stamp dots as an image layer at their native size.
    func insertStamp(_ bitmap: Bitmap) {
        let x = max(0, min(8, template.widthDots - bitmap.width))
        let y = max(0, min(8, template.heightDots - bitmap.height))
        editor.add(.image(.init(x: x, y: y, bitmap: PackedBitmap(bitmap))))
    }
}

struct StampEditorView: View {
    @ObservedObject var model: StampEditorModel
    let insert: (Bitmap) -> Void
    let close: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            StampLibraryList(model: model, insert: insert)
                .frame(width: 190)
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                toolbar
                ScrollView([.horizontal, .vertical]) { StampCanvas(model: model).padding(2) }
                    .frame(minWidth: 300, minHeight: 300)
                    .background(Color(nsColor: .underPageBackgroundColor))
                options
                saveRow
                if let message = model.message {
                    Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Done", action: close).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Insert in Label") { if let dots = model.dotsToInsert() { insert(dots) } }
                        .keyboardShortcut(.defaultAction)
                        .help("Embed these dots in the label as an image layer")
                }
            }
            .padding(12)
        }
        .frame(minWidth: 720, minHeight: 560)
    }

    private var toolbar: some View {
        HStack {
            Picker("Tool", selection: $model.tool) {
                ForEach(StampTool.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().accessibilityLabel("Drawing tool")
            Spacer()
            Button { model.editor.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .labelStyle(.iconOnly).disabled(!model.editor.canUndo).keyboardShortcut("z")
            Button { model.editor.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .labelStyle(.iconOnly).disabled(!model.editor.canRedo).keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                Toggle("Mirror left/right", isOn: Binding(get: { model.mirrorLeftRight }, set: { model.mirrorLeftRight = $0 }))
                Toggle("Mirror top/bottom", isOn: Binding(get: { model.mirrorTopBottom }, set: { model.mirrorTopBottom = $0 }))
                Spacer()
                Button("Remove 1-Dot Speckles") { model.removeSpeckles() }
                    .disabled(model.editor.speckleCount == 0)
                    .help("Delete single dots with no inked neighbour; thermal heads print them unevenly")
            }
            HStack(spacing: 14) {
                Stepper("Width \(model.editor.width)", value: Binding(get: { model.editor.width },
                        set: { model.editor.resize(width: $0, height: model.editor.height) }), in: StampEditor.sideRange)
                Stepper("Height \(model.editor.height)", value: Binding(get: { model.editor.height },
                        set: { model.editor.resize(width: model.editor.width, height: $0) }), in: StampEditor.sideRange)
                Spacer()
                Button("Clear") { model.editor.clear() }.disabled(model.editor.grid.isBlank)
                Menu("New") {
                    ForEach([16, 24, 32, 48, 64, 88], id: \.self) { side in
                        Button("\(side) × \(side) dots") { model.newStamp(side: side) }
                    }
                }.fixedSize()
            }
        }
    }

    private var saveRow: some View {
        HStack {
            TextField("Stamp name", text: $model.name).textFieldStyle(.roundedBorder)
            Button(model.editingSlug == nil ? "Save Stamp" : "Save Changes") { model.save() }
                .disabled(model.name.trimmingCharacters(in: .whitespaces).isEmpty || model.editor.grid.isBlank)
            if model.editingSlug != nil {
                Button("Save as New") { model.save(asNew: true) }
                    .disabled(model.name.trimmingCharacters(in: .whitespaces).isEmpty || model.editor.grid.isBlank)
            }
        }
    }
}

private struct StampLibraryList: View {
    @ObservedObject var model: StampEditorModel
    let insert: (Bitmap) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("My Stamps").font(.headline).padding([.top, .horizontal], 12)
            if model.library.stamps.isEmpty {
                Text("Draw a symbol, name it and choose Save Stamp. It stays here for every label.")
                    .font(.callout).foregroundStyle(.secondary).padding(.horizontal, 12)
                Spacer()
            } else {
                List(model.library.recentFirst) { stamp in
                    HStack {
                        if let dots = stamp.dots {
                            DotsImage(bitmap: dots, pointsPerDot: min(2, 32 / CGFloat(max(dots.width, dots.height))))
                                .frame(width: 36, height: 36)
                        }
                        VStack(alignment: .leading) {
                            Text(stamp.name).lineLimit(1)
                            Text("\(stamp.bitmap.width) × \(stamp.bitmap.height)").font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { model.open(stamp) }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(stamp.name), \(stamp.bitmap.width) by \(stamp.bitmap.height) dots")
                    .accessibilityAddTraits(model.editingSlug == stamp.slug ? [.isButton, .isSelected] : .isButton)
                    .contextMenu {
                        Button("Edit") { model.open(stamp) }
                        Button("Insert in Label") { if let dots = stamp.dots { insert(dots) } }
                        Divider()
                        Button("Delete", role: .destructive) { model.delete(stamp) }
                    }
                }
                .listStyle(.sidebar)
                Text("Click to edit. Control-click to insert or delete.").font(.caption2).foregroundStyle(.secondary).padding([.horizontal, .bottom], 12)
            }
        }
    }
}

/// One cell per printer dot. The pointer position maps to a cell with the same arithmetic the Designer uses.
struct StampCanvas: View {
    @ObservedObject var model: StampEditorModel

    var body: some View {
        let z = model.pointsPerDot
        let grid = model.editor.grid
        SwiftUI.Canvas { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            for y in 0..<grid.height {
                for x in 0..<grid.width where grid[x, y] {
                    ctx.fill(Path(CGRect(x: CGFloat(x) * z, y: CGFloat(y) * z, width: z, height: z)), with: .color(.black))
                }
            }
            if z >= 6 {
                for x in 0...grid.width {
                    ctx.stroke(Path { $0.move(to: CGPoint(x: CGFloat(x) * z, y: 0)); $0.addLine(to: CGPoint(x: CGFloat(x) * z, y: size.height)) },
                               with: .color(.gray.opacity(x % 8 == 0 ? 0.45 : 0.18)), lineWidth: 0.5)
                }
                for y in 0...grid.height {
                    ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: CGFloat(y) * z)); $0.addLine(to: CGPoint(x: size.width, y: CGFloat(y) * z)) },
                               with: .color(.gray.opacity(y % 8 == 0 ? 0.45 : 0.18)), lineWidth: 0.5)
                }
            }
            let axis = StrokeStyle(lineWidth: 1, dash: [4, 3])
            if model.mirrorLeftRight {
                ctx.stroke(Path { $0.move(to: CGPoint(x: size.width / 2, y: 0)); $0.addLine(to: CGPoint(x: size.width / 2, y: size.height)) },
                           with: .color(.accentColor), style: axis)
            }
            if model.mirrorTopBottom {
                ctx.stroke(Path { $0.move(to: CGPoint(x: 0, y: size.height / 2)); $0.addLine(to: CGPoint(x: size.width, y: size.height / 2)) },
                           with: .color(.accentColor), style: axis)
            }
        }
        .frame(width: CGFloat(grid.width) * z, height: CGFloat(grid.height) * z)
        .border(Color.secondary.opacity(0.5))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { gesture in
                let cell = (Int(floor(gesture.location.x / z)), Int(floor(gesture.location.y / z)))
                if model.editor.isDrawing {
                    model.editor.continueStroke(to: cell.0, cell.1)
                } else {
                    let start = (Int(floor(gesture.startLocation.x / z)), Int(floor(gesture.startLocation.y / z)))
                    model.editor.beginStroke(model.tool, at: start.0, start.1)
                    model.editor.continueStroke(to: cell.0, cell.1)
                }
            }
            .onEnded { _ in model.editor.endStroke() })
        .accessibilityElement()
        .accessibilityLabel("Stamp canvas, \(grid.width) by \(grid.height) dots, \(grid.inkCount) inked")
    }
}
#endif
