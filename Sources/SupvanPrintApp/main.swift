#if os(macOS)
import AppKit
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

if let i = CommandLine.arguments.firstIndex(of: "--snapshots") {
    let dir = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : "snapshots"
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        await Snapshots.run(to: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath))
        exit(0)
    }
    app.run()
}

struct SupvanPrintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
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
            CommandMenu("History") {
                if model.history.isEmpty { Text("Nothing printed yet") }
                ForEach(model.history.prefix(15)) { b in
                    Button(historyTitle(b)) { model.reprint(b) }
                }
                if !model.history.isEmpty {
                    Divider()
                    Button("Clear History") { model.clearHistory() }
                }
            }
            CommandGroup(after: .newItem) {
                Button("Add Images…") { model.openPanel() }.keyboardShortcut("o")
                Button("Print Images with Manual Cuts…") { model.openManualCutBatch() }
                    .disabled(!model.connected || model.busy || model.recheckingTape)
                Button("Prepare Artwork…") { model.openArtworkPanel() }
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

/// "2026-12-06 14:30, 12 labels: shelf-1.png, shelf-2.png…"
func historyTitle(_ b: PrintBatch) -> String {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd HH:mm"
    let names = b.labels.prefix(2).map(\.name).joined(separator: ", ") + (b.labels.count > 2 ? "…" : "")
    return "\(f.string(from: b.date)), \(b.count) label\(b.count == 1 ? "" : "s"): \(names)"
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
