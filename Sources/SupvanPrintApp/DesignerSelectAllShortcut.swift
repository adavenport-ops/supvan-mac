#if os(macOS)
import AppKit
import SwiftUI

/// Put the layer action after the designer window in AppKit's responder chain.
/// Field editors and focused text views handle Select All before it reaches here.
struct DesignerSelectAllShortcut: NSViewRepresentable {
    let selectAll: () -> Void

    func makeNSView(context: Context) -> ShortcutView { ShortcutView() }

    func updateNSView(_ view: ShortcutView, context: Context) {
        view.layerCommands.selectLayers = selectAll
    }

    static func dismantleNSView(_ view: ShortcutView, coordinator: ()) {
        view.detach()
    }

    final class LayerCommands: NSResponder {
        var selectLayers: () -> Void = {}

        override func selectAll(_ sender: Any?) { selectLayers() }
    }

    final class ShortcutView: NSView {
        let layerCommands = LayerCommands()
        private weak var commandWindow: NSWindow?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window else { return }
            layerCommands.nextResponder = window.nextResponder
            window.nextResponder = layerCommands
            commandWindow = window
        }

        func detach() {
            if let commandWindow, commandWindow.nextResponder === layerCommands {
                commandWindow.nextResponder = layerCommands.nextResponder
            }
            layerCommands.nextResponder = nil
            commandWindow = nil
        }
    }
}
#endif
