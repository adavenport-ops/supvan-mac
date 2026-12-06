#if os(macOS)
import AppKit
import SwiftUI

/// Handles the designer window's Select All shortcut even when a layer control
/// has focus. Text views keep AppKit's standard Select All behaviour.
struct DesignerSelectAllShortcut: NSViewRepresentable {
    let selectAll: () -> Void

    func makeNSView(context: Context) -> ShortcutView { ShortcutView() }

    func updateNSView(_ view: ShortcutView, context: Context) {
        view.selectAll = selectAll
    }

    static func dismantleNSView(_ view: ShortcutView, coordinator: ()) {
        view.removeMonitor()
    }

    final class ShortcutView: NSView {
        var selectAll: () -> Void = {}
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
                guard let self, let window = self.window,
                      event.window === window, window.isKeyWindow, window.attachedSheet == nil,
                      !(window.firstResponder is NSText),
                      modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "a" else { return event }
                self.selectAll()
                return nil
            }
        }

        func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
#endif
