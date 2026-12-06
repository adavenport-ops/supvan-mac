// Quick Label: text in, a ready-to-print template out. Picks the largest bold
// face whose lines fit the 96-dot head with a 4-dot margin, then a label length
// that holds the text, in whole millimetres. Used by the app's Quick Label
// panel and by `e11print quick`.

import SupvanCore

public enum QuickLabel {
    public static let margin = 4

    /// - Parameters:
    ///   - text: one to three lines ("\n" separated).
    ///   - lengthMM: fixed length; nil sizes the label to the text.
    ///   - minMM, maxMM: clamp for the automatic length.
    ///   - icon: optional icon name drawn at the left, 88 dots.
    public static func template(_ text: String, lengthMM: Int? = nil, minMM: Int = 20, maxMM: Int = 120, icon: String? = nil) -> Template {
        let lines = Array(text.split(separator: "\n", omittingEmptySubsequences: false).prefix(3).map(String.init))
        let iconW = icon == nil ? 0 : 88 + margin
        let usableH = headDots - 2 * margin
        let font = BitmapFont.bold
        let budget = (lengthMM ?? maxMM) * dotsPerMM - 2 * margin - iconW
        // Largest face whose lines fit the height and the length budget; the smallest face otherwise.
        let face = font.faces.reversed().first { f in
            lines.count * f.lineHeight <= usableH && lines.allSatisfy { f.width(of: $0) <= budget }
        } ?? font.faces[0]
        let textW = lines.map { face.width(of: $0) }.max() ?? 0
        let need = textW + 2 * margin + iconW + 2 * margin   // a little air at both ends
        let mm = lengthMM ?? min(maxMM, max(minMM, (need + dotsPerMM - 1) / dotsPerMM))
        let w = mm * dotsPerMM
        var els: [Template.Element] = []
        if let icon { els.append(.icon(.init(x: margin * 2, y: margin, size: 88, name: icon))) }
        let x = margin * 2 + iconW
        els.append(.text(.init(x: x, y: margin, w: w - x - margin * 2, h: usableH, text: text,
                               size: face.pixelSize, align: icon == nil ? .center : .left, fit: true)))
        return Template(name: "Quick label", lengthMM: mm, elements: els, summary: "Quick Label", tape: "continuous")
    }
}
