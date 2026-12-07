#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Right-hand panel: the label, its field values, then the selected element.
struct Inspector: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var m: DesignerModel
    let focusCanvas: () -> Void

    @State private var layers = false
    @State private var printingPrivate = false
    @State private var privatePrintFeedback: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("Inspector", selection: $layers) {
                Text("Label").tag(false)
                Text("Layers").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().padding(10)
            Divider()
            Form {
                if layers {
                    layerList
                    selectionControls
                } else {
                    labelControls
                }
            }
            .formStyle(.grouped)
        }
        .onChange(of: m.editor.selectedIndices) { _, selected in
            if !selected.isEmpty { layers = true }
        }
        .onChange(of: m.documentID) { _, _ in layers = false }
    }

    @ViewBuilder private var labelControls: some View {
        Section("Label") {
            TextField("Name", text: Binding(get: { m.template.name }, set: { v in m.editor.setTemplate { $0.name = v } }))
            Stepper(value: Binding(get: { m.template.lengthMM }, set: { v in m.editor.setTemplate { $0.lengthMM = v } }), in: 5...Template.maximumLengthMM) {
                Text("Length \(m.template.lengthMM) mm (\(m.template.widthDots) dots)")
            }
            Picker("Tape", selection: Binding(get: { m.template.tape }, set: { v in m.editor.setTemplate { $0.tape = v } })) {
                Text("Any tape").tag(nil as String?)
                Text("Continuous").tag("continuous" as String?)
                Text("Die-cut").tag("die-cut" as String?)
            }
            ContainerFitButton(m: m)
        }
        Section("Privacy") {
            Toggle(isOn: $m.sensitiveMode) {
                Label("Private label mode", systemImage: m.sensitiveMode ? "lock.fill" : "lock.open")
            }
            .help(SensitiveLabel.scopeSummary)
            if m.sensitiveMode {
                Text(SensitiveLabel.scopeSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                let stockProblem = app.connected ? app.stock.problem(for: m.template.tapeHint) : "Connect a printer to print privately."
                Button {
                    guard !printingPrivate else { return }
                    printingPrivate = true
                    privatePrintFeedback = nil
                    Task {
                        defer { printingPrivate = false }
                        if let err = await m.printPrivately(using: app) {
                            privatePrintFeedback = err
                        } else {
                            privatePrintFeedback = "Printed privately (not saved to history or frame logs)."
                        }
                    }
                } label: {
                    Label(printingPrivate ? "Printing…" : "Print Privately Now", systemImage: "lock.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(printingPrivate || app.busy || app.servicingPrinter || stockProblem != nil)
                .help(stockProblem ?? "Print directly without saving to queue, history, or frame logs")
                if let stockProblem {
                    Text(stockProblem).font(.caption).foregroundStyle(.secondary)
                }
                if let feedback = privatePrintFeedback {
                    Text(feedback).font(.caption).foregroundStyle(.secondary)
                }
            } else if let detection = m.sensitiveDetection {
                VStack(alignment: .leading, spacing: 6) {
                    Label(detection.reason, systemImage: "lock.shield")
                        .font(.caption.weight(.medium))
                    Text("Turn on Private label mode to keep passwords, field values and QR content out of history and protocol logs.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Enable Private Mode") {
                        m.sensitiveMode = true
                    }
                    .controlSize(.small)
                }
            } else {
                Text("Opt-in for Wi-Fi passwords, PINs or sensitive QR codes. Off by default.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        if !m.template.fields.isEmpty {
            Section("Fields") {
                ForEach(m.template.fields, id: \.self) { f in
                    TextField(f, text: Binding(get: { m.values[f] ?? "" }, set: { m.values[f] = $0.isEmpty ? nil : $0 }),
                              prompt: Text(m.template.savedValues?[f] ?? m.template.sample?[f] ?? f))
                }
                if m.sensitiveMode {
                    Text("Private mode: field values stay in memory only and are never written when saving this template.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Use {{name}} in any text, barcode, QR or icon name to add a field.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var selectionControls: some View {
        if let e = m.editor.selected {
            Section(e.kindName) {
                ElementInspector(element: e, apply: { m.editor.update($0) }, refreshDate: m.rerender,
                                 convertEmoji: {
                                     m.editor.convertEmojiInSelectedText()
                                     focusCanvas()
                                 })
            }
        } else if !m.editor.selectedIndices.isEmpty {
            Section("\(m.editor.selectedIndices.count) layers selected") {
                Menu("Align Layers") {
                    ForEach(TemplateEditor.LayerAlignment.allCases, id: \.self) { alignment in
                        Button(alignment.rawValue) {
                            m.editor.alignSelection(alignment, record: m.previewRecord)
                            focusCanvas()
                        }
                    }
                }
                .help("Align to the edges or centre of the selected group")
            }
        } else {
            Section {
                Text("Click a layer to edit it. Command-click or Shift-click to select several.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        if !m.editor.selectedIndices.isEmpty {
            Section {
                LabeledContent("Rotation") {
                    HStack {
                        Button { m.editor.rotateSelection(clockwise: false, record: m.previewRecord) } label: {
                            Label("Left", systemImage: "rotate.left")
                        }
                        .accessibilityLabel("Rotate counterclockwise 90 degrees")
                        .help("Rotate counterclockwise 90°")
                        Button { m.editor.rotateSelection(clockwise: true, record: m.previewRecord) } label: {
                            Label("Right", systemImage: "rotate.right")
                        }
                        .keyboardShortcut("r", modifiers: [.command, .option])
                        .accessibilityLabel("Rotate clockwise 90 degrees")
                        .help("Rotate clockwise 90°")
                        if let element = m.editor.selected {
                            Text("\(element.rotation.rawValue)°").monospacedDigit()
                                .accessibilityLabel("Rotation \(element.rotation.rawValue) degrees clockwise")
                        }
                    }
                    .buttonStyle(.bordered)
                }
                HStack {
                    Button { m.editor.reorder(up: false) } label: { Image(systemName: "square.2.layers.3d.bottom.filled") }.help("Send backward")
                    Button { m.editor.reorder(up: true) } label: { Image(systemName: "square.2.layers.3d.top.filled") }.help("Bring forward")
                    Button("Edit Selection…") { m.beginScopedEdit() }.help("Resize, move or align the selected layers")
                    Button { m.editor.duplicateSelection() } label: { Image(systemName: "plus.square.on.square") }.help("Duplicate (Command-D)")
                    Spacer()
                    Button(role: .destructive) { m.editor.deleteSelection() } label: { Image(systemName: "trash") }.help("Delete")
                }
            }
        }
    }

    private var layerList: some View {
        let outside = Set(m.outOfBounds)
        let resolved = try? m.template.filled(with: m.previewRecord, dateContext: m.renderedContext)
        return Section("Layers · \(m.template.elements.count)") {
            ForEach(Array(m.template.elements.enumerated().reversed()), id: \.offset) { i, e in
                let selected = m.editor.selectedIndices.contains(i)
                Button {
                    m.editor.select(i, toggling: DesignerModel.togglesLayerSelection)
                    focusCanvas()
                } label: {
                    HStack {
                        Image(systemName: symbol(for: e)).frame(width: 16).accessibilityHidden(true)
                        Text(e.kindName)
                        Text(summary(e)).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, 1)
                .background(selected ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
                .accessibilityLabel("\(e.kindName), \(summary(resolved?.elements[i] ?? e))")
                .accessibilityValue(layerPosition(i, outside: outside.contains(i)))
                .accessibilityHint("Select to edit. In the canvas, use the bracket keys to select layers and the arrow keys to move them.")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private func symbol(for element: Template.Element) -> String {
        switch element {
        case .text(let text): return text.dateField == nil ? "textformat" : "calendar"
        case .barcode: return "barcode"
        case .qr: return "qrcode"
        case .icon: return "star.square"
        case .box: return "rectangle"
        case .line: return "line.diagonal"
        case .image: return "photo"
        case .frame: return "square.dashed"
        }
    }

    private func layerPosition(_ index: Int, outside: Bool) -> String {
        let r = m.bounds(at: index)
        let x = (Double(r.x) / Double(dotsPerMM)).formatted(.number.precision(.fractionLength(0...3)))
        let y = (Double(r.y) / Double(dotsPerMM)).formatted(.number.precision(.fractionLength(0...3)))
        let angle = m.template.elements[index].rotation.rawValue
        let bounds = outside ? ", extends beyond label" : ""
        return "Layer \(index + 1) of \(m.template.elements.count), x \(x), y \(y) millimetres, \(r.w) by \(r.h) dots, \(angle) degrees\(bounds)"
    }

    func summary(_ e: Template.Element) -> String {
        switch e {
        case .text(let t): return t.dateField?.format.rawValue ?? t.text
        case .barcode(let b): return b.data
        case .qr(let q): return q.data
        case .icon(let i): return i.name
        case .box(let b): return "\(b.w) x \(b.h)"
        case .line(let l): return "\(l.x1),\(l.y1) to \(l.x2),\(l.y2)"
        case .image(let i): return "\(i.bitmap.width) × \(i.bitmap.height) dots"
        case .frame(let f): return "\(f.style.displayName), \(f.w) x \(f.h)"
        }
    }
}

private extension LabelDateField.Format {
    var example: String {
        switch self {
        case .isoDate: return "2026-12-31"
        case .dayFirst: return "31/12/2026"
        case .monthFirst: return "12/31/2026"
        case .isoDateTime: return "2026-12-31 14:30 PST"
        }
    }
}

/// Fields for one element. Each edit is applied (and undoable) immediately.
struct ElementInspector: View {
    let element: Template.Element
    let apply: (Template.Element) -> Void
    let refreshDate: () -> Void
    let convertEmoji: () -> Void
    @State private var showIcons = false

    var body: some View {
        switch element {
        case .text(let t):
            let b = Bind(t) { apply(.text($0)) }
            if let date = t.dateField {
                let dateBinding = Bind(date) { value in
                    var text = t
                    text.dateField = value
                    apply(.text(text))
                }
                Picker("Format", selection: dateBinding[\.format]) {
                    ForEach(LabelDateField.Format.allCases, id: \.self) { format in
                        Text(format.example).tag(format)
                    }
                }
                Stepper("Offset: \(date.daysOffset) days", value: dateBinding[\.daysOffset], in: LabelDateField.allowedDayOffsets)
                    .help("Add or subtract calendar days, for example +7 for a use-by date")
                Toggle("Remind before expiry", isOn: Binding(
                    get: { date.remindDaysBefore != nil },
                    set: { on in
                        var value = date
                        value.remindDaysBefore = on ? (date.remindDaysBefore ?? 2) : nil
                        var text = t
                        text.dateField = value
                        apply(.text(text))
                    }))
                    .help("Schedule one notification on this Mac when the label prints")
                if let lead = date.remindDaysBefore {
                    Stepper(lead == 0 ? "Remind on the day" : "Remind \(lead) \(lead == 1 ? "day" : "days") before",
                            value: dateBinding[\.remindDaysBefore, default: lead],
                            in: LabelDateField.allowedReminderLeads)
                    Text("Set when the label prints, at 09:00. Reprints never add another reminder.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Refresh Date", action: refreshDate)
                    .help("Update all date fields in this preview to the Mac’s current date and time")
            } else {
                TextField("Text", text: b[\.text], axis: .vertical).lineLimit(1...4)
                let translation = MonochromeMarks.translate(t.text, font: BitmapFont.named(t.weight ?? .bold))
                if !translation.marks.isEmpty {
                    Button("Convert Emoji to Monochrome Marks", action: convertEmoji)
                        .help("Replace supported emoji with \(translation.marks.count) editable monochrome icon layer\(translation.marks.count == 1 ? "" : "s")")
                        .accessibilityHint("Replaces supported emoji with editable monochrome icon layers in one undoable step")
                }
                if !translation.warnings.isEmpty {
                    Label(translation.warnings.joined(separator: " "), systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            BoundsFields(x: b[\.x], y: b[\.y], w: b[\.w], h: b[\.h])
            Picker("Text size", selection: b[\.size]) { ForEach(BitmapFont.bold.sizes, id: \.self) { Text("\($0) px").tag($0) } }
            Picker("Weight", selection: b[\.weight, default: .bold]) { Text("Bold").tag(FontWeight.bold); Text("Regular").tag(FontWeight.regular) }
            Picker("Typeface", selection: b[\.font, default: .sans]) { ForEach(FontFamily.allCases) { Text($0.title).tag($0) } }
                .help("Hyperlegible draws 0/O and 1/l/I differently, for passwords and serial numbers")
            Picker("Align", selection: b[\.align, default: .left]) {
                Text("Left").tag(Template.HAlign.left); Text("Centre").tag(Template.HAlign.center); Text("Right").tag(Template.HAlign.right)
            }.pickerStyle(.segmented)
            Toggle("Shrink to fit", isOn: b[\.fit, default: false])
            Toggle("White on black", isOn: b[\.invert, default: false])
        case .box(let v):
            let b = Bind(v) { apply(.box($0)) }
            BoundsFields(x: b[\.x], y: b[\.y], w: b[\.w], h: b[\.h])
            Stepper("Line \(v.thickness ?? 2) dots", value: b[\.thickness, default: 2], in: 1...20)
            Toggle("Filled", isOn: b[\.fill, default: false])
        case .line(let v):
            let b = Bind(v) { apply(.line($0)) }
            PositionFields(title: "From", xLabel: "Start X", yLabel: "Start Y", x: b[\.x1], y: b[\.y1])
            PositionFields(title: "To", xLabel: "End X", yLabel: "End Y", x: b[\.x2], y: b[\.y2])
            Stepper("Thickness \(v.thickness ?? 2) dots", value: b[\.thickness, default: 2], in: 1...20)
        case .barcode(let v):
            let b = Bind(v) { apply(.barcode($0)) }
            TextField("Data", text: b[\.data])
            PositionFields(x: b[\.x], y: b[\.y])
            Stepper("Height \(v.h) dots", value: b[\.h], in: 8...96)
            Stepper("Module \(v.moduleDots ?? 2) dots", value: b[\.moduleDots, default: 2], in: 1...6)
            Text("Code 128. Modules under 2 dots may not scan.").font(.caption).foregroundStyle(.secondary)
        case .qr(let v):
            let b = Bind(v) { apply(.qr($0)) }
            TextField("Data", text: b[\.data], axis: .vertical).lineLimit(1...4)
            PositionFields(x: b[\.x], y: b[\.y])
            Stepper("Size \(v.size) dots", value: b[\.size], in: 21...96)
            Toggle("Reserve QR quiet zone", isOn: b[\.includesQuietZone, default: false])
                .help("Fit four clear modules around the code inside this layer")
            Picker("Error correction", selection: b[\.ecc, default: "M"]) { ForEach(["L", "M", "Q", "H"], id: \.self) { Text($0).tag($0) } }
                .pickerStyle(.segmented)
        case .icon(let v):
            let b = Bind(v) { apply(.icon($0)) }
            HStack {
                TextField("Icon", text: b[\.name])
                Button("Choose…") { showIcons = true }
                    .popover(isPresented: $showIcons) {
                        IconPicker { name in
                            var icon = v
                            icon.name = name
                            apply(.icon(icon))
                            showIcons = false
                        }
                    }
            }
            PositionFields(x: b[\.x], y: b[\.y])
            Picker("Size", selection: b[\.size]) { ForEach([16, 24, 32, 48, 64, 88], id: \.self) { Text("\($0) dots").tag($0) } }
            Toggle("White on black", isOn: b[\.invert, default: false])
        case .image(let v):
            let b = Bind(v) { apply(.image($0)) }
            PositionFields(x: b[\.x], y: b[\.y])
            LabeledContent("Size", value: "\(element.bounds.w) × \(element.bounds.h) dots")
        case .frame(let v):
            FrameInspectorFields(frame: v) { apply(.frame($0)) }
        }
    }
}

/// Bindings into a value-type element that write back through `apply`.
struct Bind<V> {
    let value: V
    let apply: (V) -> Void
    init(_ value: V, _ apply: @escaping (V) -> Void) { self.value = value; self.apply = apply }

    subscript<T>(_ k: WritableKeyPath<V, T>) -> Binding<T> {
        Binding(get: { value[keyPath: k] }, set: { var v = value; v[keyPath: k] = $0; apply(v) })
    }

    subscript<T>(_ k: WritableKeyPath<V, T?>, default d: T) -> Binding<T> {
        Binding(get: { value[keyPath: k] ?? d }, set: { var v = value; v[keyPath: k] = $0; apply(v) })
    }
}

private struct DotField: View {
    let axis: String
    let name: String
    let value: Binding<Int>

    var body: some View {
        HStack(spacing: 3) {
            Text(axis)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField(name, value: value, format: .number.grouping(.never))
                .labelsHidden()
                .accessibilityLabel("\(name) in dots")
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 46)
        }
    }
}

private struct PositionFields: View {
    var title = "Position"
    var xLabel = "X position"
    var yLabel = "Y position"
    let x: Binding<Int>, y: Binding<Int>

    var body: some View {
        LabeledContent(title) {
            HStack {
                DotField(axis: "X", name: xLabel, value: x)
                DotField(axis: "Y", name: yLabel, value: y)
            }
        }
    }
}

private struct BoundsFields: View {
    let x: Binding<Int>, y: Binding<Int>, w: Binding<Int>, h: Binding<Int>
    var body: some View {
        PositionFields(x: x, y: y)
        LabeledContent("Size") {
            HStack {
                DotField(axis: "W", name: "Width", value: w)
                DotField(axis: "H", name: "Height", value: h)
            }
        }
    }
}
#endif
