#if os(macOS)
import SwiftUI
import SupvanCore

struct DesignerDotDifference {
    let added: Bitmap
    let removed: Bitmap
    let addedCount: Int
    let removedCount: Int

    init(original: Bitmap, current: Bitmap) {
        let w = max(original.width, current.width), h = max(original.height, current.height)
        var additions = [UInt8](repeating: 0, count: w * h)
        var removals = additions
        var plus = 0, minus = 0
        for y in 0..<h {
            for x in 0..<w {
                let before = x < original.width && y < original.height && original[x, y]
                let after = x < current.width && y < current.height && current[x, y]
                if after && !before { additions[y * w + x] = 1; plus += 1 }
                if before && !after { removals[y * w + x] = 1; minus += 1 }
            }
        }
        added = Bitmap(width: w, height: h, data: additions)
        removed = Bitmap(width: w, height: h, data: removals)
        addedCount = plus
        removedCount = minus
    }
}

struct DesignerComparisonView: View {
    let original: Bitmap
    let current: Bitmap
    let isSaved: Bool

    var body: some View {
        let diff = DesignerDotDifference(original: original, current: current)
        GeometryReader { viewport in
            let scale = min(2, max(0.1, (viewport.size.width - 36) / CGFloat(diff.added.width)))
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    proof(isSaved ? "Last saved" : "Original design", original, scale)
                    proof("Current design", current, scale)
                    if diff.addedCount == 0 && diff.removedCount == 0 {
                        Label("No ink dots changed", systemImage: "equal.circle")
                    } else {
                        if diff.addedCount > 0 { proof("Added ink · \(diff.addedCount) dots", diff.added, scale) }
                        if diff.removedCount > 0 { proof("Removed ink · \(diff.removedCount) dots", diff.removed, scale) }
                    }
                }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func proof(_ title: String, _ bitmap: Bitmap, _ scale: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.medium))
            Image(nsImage: nsImage(bitmap)).interpolation(.none).resizable()
                .frame(width: CGFloat(bitmap.width) * scale, height: CGFloat(bitmap.height) * scale)
                .border(.secondary.opacity(0.4))
                .accessibilityLabel("\(bitmap.width) by \(bitmap.height) dots")
        }
    }
}
#endif
