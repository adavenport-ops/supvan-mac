#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels

// The household catalogue's hooks into the app: where its state lives, how a
// label reaches the print queue, and what a `supvanprint://item/<id>` link does.

extension AppModel {
    /// A catalogue label joins the queue as exact rendered dots, like a Quick Label.
    /// It is not printed: the person reviews and prints it from the queue.
    func stageHouseholdLabel(name: String, bitmap: Bitmap, warnings: [String], tape: TapeKind?) -> UUID? {
        add(designed: [(name: name, bitmap: bitmap, warnings: warnings, copies: nil)], requiredTape: tape)
        return queue.last?.id
    }

    func isPendingInQueue(_ id: UUID) -> Bool {
        queue.contains { $0.id == id && $0.state != .done }
    }

    /// A scanned label's link: show the record, never create or change one.
    func openHouseholdItem(_ code: String) {
        showWorkspace(.household)
        household.open(code)
    }
}
#endif
