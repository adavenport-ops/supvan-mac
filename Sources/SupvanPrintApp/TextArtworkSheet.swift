#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

// Add Layer > Text as Artwork…: text in any script CoreText can shape becomes an
// image layer of embedded 1-bit dots. The bitmap fonts cover Latin only, so
// this is the route for accented scripts, Japanese, Arabic and the like. The
// layer keeps no link to the text or the font: what you see is what is saved.

enum TextArtworkLanguage: String, CaseIterable, Identifiable {
    case automatic, japanese = "ja", chineseSimplified = "zh-Hans", chineseTraditional = "zh-Hant", korean = "ko"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .japanese: return "Japanese"
        case .chineseSimplified: return "Chinese (Simplified)"
        case .chineseTraditional: return "Chinese (Traditional)"
        case .korean: return "Korean"
        }
    }
    /// BCP 47 tag for CoreText, or nil to let it decide.
    var code: String? { self == .automatic ? nil : rawValue }
}

struct TextArtworkDraft: Equatable {
    var text = ""
    var pixelSize = 32
    var bold = false
    /// An installed font family, or nil for the system font and its per-script fallback.
    var family: String?
    var language: TextArtworkLanguage = .automatic
    var alignment: ShapedTextOptions.Alignment = .left

    var options: ShapedTextOptions {
        ShapedTextOptions(pixelSize: pixelSize, bold: bold, family: family, language: language.code, alignment: alignment,
                          maximumWidth: Template.Element.Image.maximumWidth, maximumHeight: Template.Element.Image.maximumHeight)
    }

    func render() -> Result<ShapedTextArtwork, ShapedTextError> {
        Result { try ShapedText.render(text, options: options) }.mapError { $0 as? ShapedTextError ?? .renderFailed }
    }
}

struct TextArtworkSheet: View {
    let onAdd: (Bitmap) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TextArtworkDraft

    init(initial: TextArtworkDraft = .init(), onAdd: @escaping (Bitmap) -> Void) {
        _draft = State(initialValue: initial)
        self.onAdd = onAdd
    }

    private static let families: [String] = NSFontManager.shared.availableFontFamilies.sorted()

    var body: some View {
        let result = draft.text.isEmpty ? nil : draft.render()
        VStack(alignment: .leading, spacing: 12) {
            Text("Text as Artwork").font(.title3.weight(.semibold))
            Text("Draws the text with the Mac's fonts, shaped for its script, and adds it as an image layer of printer dots. Use it for scripts the built-in label fonts do not have. The layer is not editable text afterwards.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Text", text: $draft.text, axis: .vertical).lineLimit(1...4)
                .textFieldStyle(.roundedBorder)
            HStack {
                Picker("Font", selection: $draft.family) {
                    Text("Automatic (system fonts)").tag(String?.none)
                    Divider()
                    ForEach(Self.families, id: \.self) { Text($0).tag(String?.some($0)) }
                }.frame(maxWidth: 320)
                Picker("Language", selection: $draft.language) {
                    ForEach(TextArtworkLanguage.allCases) { Text($0.title).tag($0) }
                }.frame(maxWidth: 260)
                .help("Selects regional forms of shared Chinese characters, so Japanese, Chinese and Korean text each use the right shapes")
            }
            HStack {
                Stepper("Size \(draft.pixelSize) dots", value: $draft.pixelSize, in: ShapedTextOptions.sizeRange)
                Toggle("Bold", isOn: $draft.bold)
                Picker("Align", selection: $draft.alignment) {
                    Text("Left").tag(ShapedTextOptions.Alignment.left)
                    Text("Centre").tag(ShapedTextOptions.Alignment.centre)
                    Text("Right").tag(ShapedTextOptions.Alignment.right)
                }.pickerStyle(.segmented).fixedSize().help("Aligns lines within a multi-line block")
            }
            preview(result)
            Divider()
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Layer") {
                    if case .success(let art)? = result { onAdd(art.bitmap); dismiss() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled({ if case .success? = result { return false } else { return true } }())
            }
        }
        .padding(18).frame(width: 620)
    }

    @ViewBuilder private func preview(_ result: Result<ShapedTextArtwork, ShapedTextError>?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            switch result {
            case .none:
                Text("Type some text to see the dots.").foregroundStyle(.secondary)
            case .failure(let error)?:
                Label("\(error)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            case .success(let art)?:
                ScrollView([.horizontal, .vertical]) {
                    DotsImage(bitmap: art.bitmap, pointsPerDot: art.bitmap.width > 300 ? 2 : 3)
                        .padding(8).background(Color.white)
                }
                .frame(height: min(200, CGFloat(art.bitmap.height * 3 + 24)))
                .border(Color.secondary.opacity(0.4))
                Text("\(art.bitmap.width) × \(art.bitmap.height) dots · \(PhysicalScale.format(Double(art.bitmap.width) / Double(dotsPerMM))) × \(PhysicalScale.format(Double(art.bitmap.height) / Double(dotsPerMM))) mm")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Text(details(art)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(art.warnings, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ art: ShapedTextArtwork) -> String {
        var parts = ["Shaped with " + art.fontNames.joined(separator: ", ")]
        let scripts = TextScripts.scripts(in: draft.text).map(\.title)
        if !scripts.isEmpty { parts.append(scripts.joined(separator: ", ")) }
        if art.hasRightToLeftRuns { parts.append("right-to-left runs placed and joined by CoreText") }
        parts.append("rasterised once at this size; check the proof before printing")
        return parts.joined(separator: " · ")
    }
}
#endif
