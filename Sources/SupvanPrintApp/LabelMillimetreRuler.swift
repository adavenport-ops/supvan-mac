#if os(macOS)
import SupvanCore
import SwiftUI

/// The ruler follows the artwork zoom; units always refer to the printed design.
struct LabelMillimetreRuler: View {
    let widthDots: Int
    let zoom: CGFloat

    var body: some View {
        Canvas { context, size in
            let mm = zoom * CGFloat(dotsPerMM)
            guard mm > 0 else { return }
            let labelStep = [5, 10, 25, 50, 100, 200].first { CGFloat($0) * mm >= 34 } ?? 300
            let tickStep = mm >= 3 ? 1 : 5
            var ticks = Path()
            for value in stride(from: 0, through: widthDots / dotsPerMM, by: tickStep) {
                let x = min(CGFloat(value) * mm, size.width - 0.5)
                let major = value.isMultiple(of: labelStep)
                let length: CGFloat = major ? 6 : value.isMultiple(of: 5) ? 4 : 2
                ticks.move(to: CGPoint(x: x, y: size.height - length))
                ticks.addLine(to: CGPoint(x: x, y: size.height))
                if major && x < size.width - 24 {
                    let number = value == 0 ? "0 mm" : String(value)
                    context.draw(Text(number).font(.system(size: 9).monospacedDigit()).foregroundStyle(.secondary),
                                 at: CGPoint(x: x, y: size.height - 7), anchor: .bottomLeading)
                }
            }
            context.stroke(ticks, with: .color(.secondary.opacity(0.7)), lineWidth: 1)
        }
    }
}
#endif
