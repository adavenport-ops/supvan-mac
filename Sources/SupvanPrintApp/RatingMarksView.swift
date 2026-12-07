#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Accessible sheet for inserting repeated monochrome rating marks (e.g. three
/// chili peppers) or translating supported household emoji into native 1-bit icons.
struct RatingMarksSheet: View {
    let template: Template
    let onInsert: (_ icons: [String], _ text: String?, _ size: Int, _ spacing: Int, _ invert: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var preset = MonochromeMarks.ratingPresets[0]
    @State private var count = 3
    @State private var size = 24
    @State private var spacing = 4
    @State private var invert = false
    @State private var emojiInput = ""

    private var trimmedInput: String {
        emojiInput.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var translation: MonochromeMarks.Translation? {
        guard !trimmedInput.isEmpty else { return nil }
        return MonochromeMarks.translate(trimmedInput)
    }

    private var activeIcons: [String] {
        if let translation {
            return Array(translation.marks.prefix(MonochromeMarks.maximumEmojiMarks))
        }
        return Array(repeating: preset.id, count: count)
    }

    private var warnings: [String] {
        guard let translation else { return [] }
        var result = translation.warnings
        if translation.marks.count > MonochromeMarks.maximumEmojiMarks {
            result.append("Using the first \(MonochromeMarks.maximumEmojiMarks) translated marks.")
        }
        if translation.marks.isEmpty && translation.unsupportedGlyphs.isEmpty {
            result.append("Enter supported emoji such as 🌶️🌶️🌶️ or ⭐, or clear this field to use the preset mark.")
        }
        return result
    }

    static func fitProblem(template: Template, count: Int, size: Int, spacing: Int, hasText: Bool) -> String? {
        let row = MonochromeMarks.rowDimensions(count: count, size: size, spacing: spacing)
        // The caption layout reserves 8 dots at each end and at least 40 for text.
        let requiredWidth = row.width + (hasText ? 56 + spacing : 0)
        guard requiredWidth <= template.widthDots, row.height <= template.heightDots else {
            return "These marks need more room. Choose smaller marks, reduce the count or lengthen the label."
        }
        return nil
    }

    private var fitProblem: String? {
        Self.fitProblem(template: template, count: activeIcons.count, size: size, spacing: spacing,
                        hasText: !(translation?.cleanedText.isEmpty ?? true))
    }

    private var previewBitmap: Bitmap? {
        guard !activeIcons.isEmpty else { return nil }
        let row = MonochromeMarks.rowDimensions(count: activeIcons.count, size: size, spacing: spacing)
        let pad = 4
        var canvas = Canvas(width: row.width + 2 * pad, height: row.height + 2 * pad)
        for (index, name) in activeIcons.enumerated() {
            guard let (set, canonical) = Icons.find(name), let bm = set.bitmap(canonical, atMost: size) else { continue }
            let originX = pad + index * (size + spacing)
            let originY = pad
            if invert { canvas.fill(x: originX, y: originY, w: size, h: size) }
            let offset = (size - bm.size) / 2
            for (y, rowBits) in bm.ink.enumerated() {
                for (x, ink) in rowBits.enumerated() where ink {
                    canvas.set(originX + offset + x, originY + offset + y, !invert)
                }
            }
        }
        return canvas.bitmap
    }

    var body: some View {
        let row = MonochromeMarks.rowDimensions(count: activeIcons.count, size: size, spacing: spacing)
        VStack(alignment: .leading, spacing: 14) {
            Text("Insert Rating Marks").font(.title2.bold())
            Text("Choose a monochrome mark and repeat count, or enter supported emoji such as 🌶️🌶️🌶️ to translate into crisp 1-bit layers.")
                .font(.callout)
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text("Preset mark").font(.headline)
                HStack(spacing: 8) {
                    ForEach(MonochromeMarks.ratingPresets) { item in
                        let selected = trimmedInput.isEmpty && preset.id == item.id
                        Button {
                            preset = item
                            emojiInput = ""
                        } label: {
                            VStack(spacing: 4) {
                                if let bitmap = iconBitmap(item.id, size: 24) {
                                    DotsImage(bitmap: bitmap, pointsPerDot: 1)
                                }
                                Text(item.label).font(.caption2).lineLimit(1)
                            }
                            .frame(width: 64, height: 48)
                            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6)
                                .stroke(selected ? Color.accentColor : Color.clear, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.label)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .help("\(item.label) (\(item.sampleEmoji))")
                    }
                }
            }

            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("Repeat")
                    Stepper("\(count) mark\(count == 1 ? "" : "s")", value: $count, in: MonochromeMarks.allowedCounts)
                        .disabled(!trimmedInput.isEmpty)
                        .accessibilityLabel("Mark count")
                        .accessibilityValue("\(count)")
                }
                GridRow {
                    Text("Translate emoji")
                    TextField("Optional, e.g. Chili oil 🌶️🌶️🌶️", text: $emojiInput)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Translate emoji or text")
                        .accessibilityHint("Enter supported emoji to convert into monochrome marks")
                }
                GridRow {
                    Text("Size")
                    HStack(spacing: 14) {
                        Picker("Mark size", selection: $size) {
                            ForEach(MonochromeMarks.allowedSizes, id: \.self) { value in
                                Text("\(value) dots").tag(value)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("Mark size in dots")

                        Stepper("Gap \(spacing) dots", value: $spacing, in: MonochromeMarks.allowedSpacing)
                            .fixedSize()
                            .accessibilityLabel("Gap between marks in dots")
                            .accessibilityValue("\(spacing) dots")

                        Toggle("White on black", isOn: $invert)
                    }
                }
            }

            let messages = warnings + [fitProblem].compactMap { $0 }
            if !messages.isEmpty {
                Label(messages.joined(separator: " "), systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .underPageBackgroundColor))
                if let previewBitmap {
                    let scale = min(2, 460 / CGFloat(max(1, previewBitmap.width)), 92 / CGFloat(max(1, previewBitmap.height)))
                    VStack(spacing: 6) {
                        DotsImage(bitmap: previewBitmap, pointsPerDot: scale)
                            .border(Color.secondary.opacity(0.35))
                            .accessibilityLabel("Preview of \(activeIcons.count) monochrome mark\(activeIcons.count == 1 ? "" : "s"), \(row.width) by \(row.height) dots")
                        Text("\(activeIcons.count) mark\(activeIcons.count == 1 ? "" : "s") · \(row.width) × \(row.height) dots")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(10)
                } else {
                    Text("No supported marks to insert").foregroundStyle(.secondary)
                }
            }
            .frame(height: 120)

            HStack {
                Text("Undo removes the inserted group in one step.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Insert Marks") {
                    let text = translation.flatMap { $0.cleanedText.isEmpty ? nil : $0.cleanedText }
                    onInsert(activeIcons, text, size, spacing, invert)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(activeIcons.isEmpty || fitProblem != nil)
            }
        }
        .padding(22)
        .frame(width: 540)
    }
}
#endif
