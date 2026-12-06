#if os(macOS)
import Foundation
import SupvanLabels
import SwiftUI

// `SupvanPrint --self-test`: load every bundled resource and exit, so CI can
// prove the packaged .app finds its fonts, templates and icons.
if CommandLine.arguments.contains("--self-test") {
    let starters = StarterTemplates.all.count
    let icons = Icons.sets.map { "\($0.id) \($0.names.count)" }.joined(separator: ", ")
    do {
        let r = try Renderer.render(Template(name: "self-test", lengthMM: 30, elements: [
            .text(.init(x: 4, y: 4, w: 232, h: 40, text: "Self test", size: 32)),
            .icon(.init(x: 4, y: 48, size: 40, name: "check")),
        ]))
        print("self-test: \(starters) starters; icons \(icons); rendered \(r.bitmap.width) x \(r.bitmap.height)")
        exit(starters > 0 && !Icons.sets.isEmpty && r.warnings.isEmpty ? 0 : 1)
    } catch {
        print("self-test failed: \(error)")
        exit(1)
    }
}

struct SupvanPrintApp: App {
    @StateObject private var model: AppModel

    init() {
        let m = AppModel()
        _model = StateObject(wrappedValue: m)
        QuickLabelController.shared.install(app: m)
    }

    var body: some Scene {
        WindowGroup("Supvan Print") {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(after: .appSettings) { SetupMenuItem() }
            CommandGroup(after: .newItem) {
                Button("Add Images…") { model.openPanel() }.keyboardShortcut("o")
                DesignerMenuItem()
                Button("Quick Label…") { QuickLabelController.shared.show() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
            }
        }
        Window("Label Designer", id: "designer") {
            DesignerView()
                .environmentObject(model)
                .frame(minWidth: 860, minHeight: 520)
        }
        Window("Printer Setup", id: "setup") {
            SetupView().environmentObject(model)
        }
        .windowResizability(.contentSize)
        MenuBarExtra("Supvan Print", systemImage: "printer") {
            StatusMenu().environmentObject(model)
        }
    }
}

struct DesignerMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Label Designer") { openWindow(id: "designer") }.keyboardShortcut("d", modifiers: [.command, .shift])
    }
}

struct SetupMenuItem: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Printer Setup…") { openWindow(id: "setup") }
    }
}

SupvanPrintApp.main()
#else
print("SupvanPrintApp needs macOS.")
#endif
