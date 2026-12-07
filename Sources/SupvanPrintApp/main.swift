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
    let help = HelpLibrary.bundled
    let hasHelp = help.article("HELP.md") != nil && help.article("PRINTER-SUPPORT.md") != nil &&
        help.article("PRINTER-RESEARCH.md") != nil && !help.search("reprint").isEmpty &&
        help.imageURL("help-images/help-list-review-light.png", from: "HELP.md") != nil &&
        help.imageURL("help-images/help-queue-light.png", from: "HELP.md") != nil &&
        help.imageURL("help-images/project-pantry-review-light.png", from: "HOUSEHOLD.md") != nil
    do {
        let r = try Renderer.render(Template(name: "self-test", lengthMM: 30, elements: [
            .text(.init(x: 4, y: 4, w: 232, h: 40, text: "Self test", size: 32)),
            .icon(.init(x: 4, y: 48, size: 40, name: "check")),
        ]))
        print("help: \(help.articles.count) articles, content verified: \(hasHelp)")
        print("self-test: \(starters) starters; icons \(icons); rendered \(r.bitmap.width) x \(r.bitmap.height)")
        exit(starters > 0 && !Icons.sets.isEmpty && r.warnings.isEmpty && hasHelp ? 0 : 1)
    } catch {
        print("self-test failed: \(error)")
        exit(1)
    }
}

if let i = CommandLine.arguments.firstIndex(where: { $0 == "--snapshots" || $0 == "--help-snapshots" }) {
    let args = CommandLine.arguments
    let dir = args.indices.contains(i + 1) ? args[i + 1] : "snapshots"
    let helpOnly = args[i] == "--help-snapshots"
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        await Snapshots.run(to: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath), helpOnly: helpOnly)
        exit(0)
    }
    app.run()
}

struct SupvanPrintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model: AppModel
    @Environment(\.openWindow) private var openWindow

    init() {
        let m = AppModel()
        _model = StateObject(wrappedValue: m)
        QuickLabelController.shared.install(app: m)
    }

    var body: some Scene {
        Window("Supvan Print", id: WindowRequest.Scene.workspace.rawValue) {
            ContentView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 560)
        }
        .defaultSize(width: 1100, height: 700)
        .onChange(of: model.windowRequest, initial: true) { _, request in
            guard let request else { return }
            NSApp.activate()
            openWindow(id: request.scene.rawValue)
        }
        .commands {
            CommandGroup(replacing: .help) {
                Button("Supvan Print Help") { openWindow(id: "help") }
                    .keyboardShortcut("?", modifiers: .command)
            }
            CommandGroup(after: .appSettings) { SetupMenuItem() }
            CommandMenu("History") {
                PrintHistoryMenu(model: model)
            }
            CommandGroup(after: .newItem) {
                Button("Add Images…") {
                    model.showWorkspace(.queue)
                    model.openPanel()
                }.keyboardShortcut("o")
                Button("Print Image Batch…") {
                    model.showWorkspace(.queue)
                    model.openImageBatch()
                }
                    .disabled(!model.connected || model.busy || model.servicingPrinter)
                Button("Prepare Artwork…") {
                    model.showWorkspace(.queue)
                    model.openArtworkPanel()
                }
                Button("Capture & Import…") {
                    model.openCaptureTray()
                }.keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Label Designer") { model.showWorkspace(.designer) }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Label Requests…") { model.showRequestReview() }
                    .keyboardShortcut("r", modifiers: [.command, .option])
                Button("Household Kits…") { model.openHouseholdKits() }
                Button("Household Catalogue") { model.showWorkspace(.household) }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Phone Capture…") { model.openPhoneCapture() }
                Button("Fill and Print Form…") { model.openFormStation() }
                    .keyboardShortcut("f", modifiers: [.command, .option])
                Button("Describe a Label…") { model.describeLabel() }
                Button("Quick Label…") { QuickLabelController.shared.show() }
                    .keyboardShortcut("l", modifiers: [.command, .option])
            }
            CommandGroup(after: .pasteboard) {
                Button("Paste URL as QR") {
                    model.showWorkspace(.queue)
                    model.pasteURLAsQR()
                }
                .keyboardShortcut("v", modifiers: [.command, .option, .shift])
                Button("Paste Table (TSV)…") {
                    model.openTablePasteFromClipboard()
                }
            }
        }
        Window("Printer Setup", id: WindowRequest.Scene.setup.rawValue) {
            SetupView().environmentObject(model)
        }
        .windowResizability(.contentSize)
        Window("Supvan Print Help", id: "help") {
            HelpView(library: .bundled, request: model.helpRequest)
        }
        .defaultSize(width: 920, height: 660)
        MenuBarExtra("Supvan Print", systemImage: "printer") {
            StatusMenu().environmentObject(model)
        }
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
