#if os(macOS)
import Foundation
import SupvanCore

enum WorkspacePage: String, CaseIterable, Identifiable {
    case queue = "Queue"
    case designer = "Designer"
    case history = "History"
    case household = "Household"
    case printer = "Printer"

    var id: Self { self }
}

/// Unique requests let repeated File, Finder and menu bar actions raise the
/// same window, even when the user last closed it on the requested page.
struct WindowRequest: Equatable {
    enum Scene: String { case workspace, setup, help }

    let scene: Scene
    let id = UUID()
}
struct HelpRequest: Equatable {
    let article: String
    let anchor: String?
    let id = UUID()

    static func printer(_ family: Family?) -> Self {
        let anchor: String? = switch family {
        case .e11: "e11"
        case .e12: "e12"
        case .t15: "e10-and-t10"
        case .t5080: "t50-and-t80"
        case .g: "g-series"
        case .sp: "sp-series"
        case .tp: "tp-series"
        case .tp86a: "tp80a-and-tp86a"
        case .e16: "e16-t16-and-a16"
        case nil: nil
        }
        return Self(article: "PRINTER-SUPPORT.md", anchor: anchor)
    }
}
#endif
