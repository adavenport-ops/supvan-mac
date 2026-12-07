#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SupvanCore
import SupvanLabels
import SwiftUI

// Quick Label (#23): a Spotlight-style panel on a global hotkey (Option-Command-L)
// and in the menu bar. Type, see the true dots, press Return to print. Up and
// Down walk the last ten labels; Escape closes.

/// System-wide hotkey through Carbon's RegisterEventHotKey: no Accessibility
/// permission needed, unlike an NSEvent global monitor.
@MainActor
final class GlobalHotKey {
    static var action: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    init(keyCode: Int = kVK_ANSI_L, modifiers: Int = cmdKey | optionKey) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.action?() } }
            return noErr
        }, 1, &spec, nil, &handler)
        let id = EventHotKeyID(signature: OSType(0x5355_5056), id: 1)   // "SUPV"
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref)
    }
}

/// A floating panel that can take keyboard focus without a title bar.
final class QuickPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor
final class QuickLabelController {
    static let shared = QuickLabelController()
    private var panel: QuickPanel?
    private var hotKey: GlobalHotKey?
    weak var app: AppModel?

    func install(app: AppModel) {
        self.app = app
        guard hotKey == nil else { return }
        GlobalHotKey.action = { [weak self] in self?.toggle() }
        hotKey = GlobalHotKey()
    }

    func toggle() {
        if let p = panel, p.isVisible { p.orderOut(nil) } else { show() }
    }

    func show() {
        guard let app else { return }
        if panel == nil {
            let p = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 620, height: 360),
                               styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
            p.titleVisibility = .hidden
            p.titlebarAppearsTransparent = true
            p.isFloatingPanel = true
            p.level = .floating
            p.isMovableByWindowBackground = true
            p.hidesOnDeactivate = false
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            p.contentView = NSHostingView(rootView: QuickLabelView(close: { [weak p] in p?.orderOut(nil) }).environmentObject(app))
            panel = p
        }
        guard let p = panel else { return }
        if let screen = NSScreen.main {
            let f = screen.visibleFrame
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + f.height * 0.62))
        }
        NSApp.activate(ignoringOtherApps: true)
        p.makeKeyAndOrderFront(nil)
    }
}

struct QuickLabelView: View {
    @EnvironmentObject var app: AppModel
    let close: () -> Void
    private var text: String {
        get { app.quickText }
        nonmutating set { app.quickText = newValue }
    }
    @State private var recentIndex: Int?
    @State private var state: PrintState = .idle
    @FocusState private var focused: Bool

    enum PrintState: Equatable { case idle, printing, done, failed(String) }

    var body: some View {
        let t = QuickLabel.template(text.isEmpty ? " " : text, icon: app.quickIcon)
        let bitmap = (try? Renderer.render(t))?.bitmap
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "tag").font(.title2).foregroundStyle(.secondary)
                TextField("Type a label, press Return to print", text: $app.quickText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 24, weight: .medium))
                    .focused($focused)
                    .onSubmit(print)
                    .onKeyPress(.upArrow) { step(1) }
                    .onKeyPress(.downArrow) { step(-1) }
                    .onChange(of: app.quickText) { if state != .printing { state = .idle } }
            }
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .underPageBackgroundColor))
                if let bitmap, !text.isEmpty {
                    let scale = min(3, 560 / CGFloat(max(1, bitmap.width)))
                    DotsImage(bitmap: bitmap, pointsPerDot: scale)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                        .accessibilityLabel("Preview of the label: \(text)")
                } else {
                    Text("Preview").foregroundStyle(.tertiary)
                }
            }
            .frame(height: 150)
            HStack {
                statusLine
                Spacer()
                if let icon = app.quickIcon {
                    Button { app.quickIcon = nil } label: { Label(icon, systemImage: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Remove the icon")
                }
                if !text.isEmpty { Text("\(t.lengthMM) mm").monospacedDigit().foregroundStyle(.secondary) }
            }
            .font(.callout)
            if !app.recentQuick.isEmpty {
                Divider()
                Text("Recent (Up and Down)").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(app.recentQuick.enumerated()), id: \.offset) { i, r in
                            Button(r) { text = r; recentIndex = i; focused = true }
                                .buttonStyle(.bordered)
                                .tint(recentIndex == i ? .accentColor : nil)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 620)
        .background(.regularMaterial)
        .onAppear { focused = true; state = .idle }
        .onExitCommand(perform: close)
    }

    @ViewBuilder var statusLine: some View {
        switch state {
        case .idle:
            if app.busy { Label("Printer busy", systemImage: "hourglass") }
            else if app.printerName != nil { Label("\(app.printerName ?? "Printer") ready", systemImage: "printer").foregroundStyle(.secondary) }
            else { Label("Return connects and prints", systemImage: "antenna.radiowaves.left.and.right").foregroundStyle(.secondary) }
        case .printing: Label("Printing…", systemImage: "printer.dotmatrix")
        case .done: Label("Printed", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .failed(let e): Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2)
        }
    }

    func step(_ d: Int) -> KeyPress.Result {
        guard !app.recentQuick.isEmpty else { return .ignored }
        let n = min(app.recentQuick.count - 1, max(0, (recentIndex ?? -1) + d))
        recentIndex = n
        text = app.recentQuick[n]
        return .handled
    }

    func print() {
        let s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, state != .printing else { return }
        state = .printing
        Task {
            if let e = await app.quickPrint(s) { state = .failed(e) }
            else {
                state = .done
                text = ""
                app.quickIcon = nil
                recentIndex = nil
            }
        }
    }
}

/// Menu bar extra (#24): status at a glance and the quick actions.
struct StatusMenu: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        if let name = app.printerName {
            Text(name)
            if let s = app.status {
                Text("Battery \(s.batteryLevel.map { "\($0)/4" } ?? "unknown")\(s.charging ? ", charging" : "")")
                ForEach(s.errors, id: \.self) { Text("Error: \($0)") }
            }
            if let t = app.tape { Text("Tape \(t.widthMM) x \(t.lengthMM) mm, \(t.kind == .dieCut ? "die-cut" : "continuous")") }
        } else {
            Text("Not connected")
            Button("Connect") { Task { await app.connect() } }
        }
        Divider()
        Button("Quick Label…") { QuickLabelController.shared.show() }.keyboardShortcut("l", modifiers: [.command, .option])
        Button(app.lastPrinted.map { "Reprint Last: \($0.name)" } ?? "Reprint Last") { app.reprintLast() }
            .disabled(app.reprintLastProblem != nil)
        Button("Feed") { app.feed() }.disabled(app.printerName == nil || app.busy || app.servicingPrinter)
        if !app.bridgeTickets.isEmpty {
            Divider()
            Button("\(app.bridgeTickets.count) Remote \(app.bridgeTickets.count == 1 ? "Proof" : "Proofs") Awaiting Approval…") {
                app.showWorkspace(.printer)
            }
        }
        Divider()
        Button("Describe a Label…") { app.describeLabel() }
        Button("Label Designer") { app.showWorkspace(.designer) }
        Button("Open Supvan Print") { app.showWorkspace(app.workspacePage) }
    }
}
#endif
