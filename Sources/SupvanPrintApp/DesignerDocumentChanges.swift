#if os(macOS)
import AppKit
import SwiftUI

enum DesignerSwitchChoice {
    case save, discard, cancel

    @MainActor
    static func ask(for name: String) -> Self {
        let alert = NSAlert()
        alert.messageText = "Save changes to “\(name)”?"
        alert.informativeText = "Save your edits before opening another label."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1B}"
        alert.addButton(withTitle: "Discard Changes").hasDestructiveAction = true
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertThirdButtonReturn: return .discard
        default: return .cancel
        }
    }
}

/// Show the native document-edited dot in this Designer window's close button.
struct DesignerEditedIndicator: NSViewRepresentable {
    let edited: Bool

    final class IndicatorView: NSView {
        var edited = false {
            didSet { window?.isDocumentEdited = edited }
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isDocumentEdited = edited
        }
    }

    func makeNSView(context: Context) -> IndicatorView { IndicatorView() }
    func updateNSView(_ view: IndicatorView, context: Context) { view.edited = edited }
}
#endif
