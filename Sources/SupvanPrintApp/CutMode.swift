#if os(macOS)
import SwiftUI

enum CutMode: String, CaseIterable {
    case continuous, timed, manual

    static let defaultInterval = 5
    static let intervals = 1...60

    var title: String {
        switch self {
        case .continuous: return "Continuous"
        case .timed: return "Timed cut"
        case .manual: return "Manual cut"
        }
    }

    static func validInterval(_ seconds: Int) -> Int {
        min(max(seconds, intervals.lowerBound), intervals.upperBound)
    }
}

struct CutModeControls: View {
    @Binding var mode: CutMode
    @Binding var interval: Int

    var body: some View {
        HStack(spacing: 12) {
            Picker("Between labels", selection: $mode) {
                ForEach(CutMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .fixedSize()
            if mode == .timed {
                Stepper("Cut wait \(interval) s", value: $interval, in: CutMode.intervals)
                    .fixedSize()
            }
        }
    }
}

/// The scoped import starts in Timed cut with the remembered interval.
@MainActor
final class ImageBatchOptions: ObservableObject {
    @Published var mode = CutMode.timed
    @Published var interval: Int

    init(interval: Int) { self.interval = interval }
}

struct ImageBatchAccessory: View {
    @ObservedObject var options: ImageBatchOptions

    var body: some View {
        CutModeControls(mode: $options.mode, interval: $options.interval)
            .padding(12)
    }
}
#endif
