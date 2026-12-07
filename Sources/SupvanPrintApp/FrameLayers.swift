#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

// Decorative frames in the Designer: the Add Layer > Frame presets and the
// inspector fields for a selected frame. Drawing and resizing live in
// SupvanLabels (Frames.swift); this file only places and edits them.

extension DesignerModel {
    /// Add a frame sized to the printable part of the label for the current profile.
    /// It follows the label, so a later length change keeps its margins.
    func addFrame(_ style: Template.Element.Frame.Style) {
        editor.add(.frame(.fitting(template, style: style, printable: profile.edgeLoss)))
    }
}

struct FrameInspectorFields: View {
    let frame: Template.Element.Frame
    let apply: (Template.Element.Frame) -> Void

    var body: some View {
        let b = Bind(frame, apply)
        Picker("Style", selection: b[\.style]) {
            ForEach(Template.Element.Frame.Style.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        LabeledContent("Position") {
            HStack { number("X", "X position", b[\.x]); number("Y", "Y position", b[\.y]) }
        }
        LabeledContent("Size") {
            HStack { number("W", "Width", b[\.w]); number("H", "Height", b[\.h]) }
        }
        Stepper("Line \(frame.thickness ?? 2) dots", value: b[\.thickness, default: 2], in: Template.Element.Frame.thicknessRange)
        Toggle("Resize with label length", isOn: b[\.followsLabel, default: false])
            .help("Keep this frame's margins when the label length changes")
        let inner = frame.interior
        if inner.w > 0, inner.h > 0 {
            Text("Clear inside: \(inner.w) × \(inner.h) dots").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func number(_ axis: String, _ name: String, _ value: Binding<Int>) -> some View {
        HStack(spacing: 3) {
            Text(axis).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(name, value: value, format: .number.grouping(.never))
                .labelsHidden()
                .accessibilityLabel("\(name) in dots")
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(width: 46)
        }
    }
}
#endif
