#if os(macOS)
import Foundation
import SupvanCore

enum AlignmentTarget: Hashable {
    case printer(UUID)
    case simulator

    fileprivate var defaultsKey: String {
        switch self {
        case .printer(let id): return "g15Alignment.\(id.uuidString)"
        case .simulator: return "g15Alignment.simulator"
        }
    }
}

/// Store driver steps. The G15 driver multiplies by offsetScale on the wire.
struct PrinterAlignment: Equatable {
    static let steps = -E11Driver.offsetMax...E11Driver.offsetMax
    let enabled: Bool
    let horizontal: Int
    let vertical: Int

    init(enabled: Bool = false, horizontal: Int = 0, vertical: Int = 0) {
        self.enabled = enabled
        self.horizontal = min(max(Self.steps.lowerBound, horizontal), Self.steps.upperBound)
        self.vertical = min(max(Self.steps.lowerBound, vertical), Self.steps.upperBound)
    }
}

struct PrinterAlignmentStore {
    let defaults: UserDefaults?
    private var temporary: [AlignmentTarget: PrinterAlignment] = [:]

    init(defaults: UserDefaults?) { self.defaults = defaults }

    subscript(target: AlignmentTarget) -> PrinterAlignment {
        get {
            guard let defaults else { return temporary[target] ?? PrinterAlignment() }
            let stored = defaults.dictionary(forKey: target.defaultsKey)
            return PrinterAlignment(enabled: stored?["enabled"] as? Bool ?? false,
                                    horizontal: stored?["horizontal"] as? Int ?? 0,
                                    vertical: stored?["vertical"] as? Int ?? 0)
        }
        set {
            if let defaults {
                if newValue == PrinterAlignment() { defaults.removeObject(forKey: target.defaultsKey) }
                else {
                    defaults.set(["enabled": newValue.enabled, "horizontal": newValue.horizontal,
                                  "vertical": newValue.vertical], forKey: target.defaultsKey)
                }
            } else { temporary[target] = newValue }
        }
    }
}
#endif
