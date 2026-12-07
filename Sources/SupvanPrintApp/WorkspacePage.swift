#if os(macOS)
import Foundation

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
    enum Scene: String { case workspace, setup }

    let scene: Scene
    let id = UUID()
}
#endif
