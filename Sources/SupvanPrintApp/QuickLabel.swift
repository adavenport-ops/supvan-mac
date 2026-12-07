#if os(macOS)
import AppKit
import Carbon.HIToolbox
import SupvanCore
import SupvanLabels
import SwiftUI

// Quick Label (#23): a Spotlight-style panel on a global hotkey (Option-Command-L)
// and in the menu bar. Type up to 3 lines (Shift-Return for newline), type :word
// for inline icons, toggle QR or paste a URL as QR, see the true dots, press
// Return to print or Command-Return to stage in Queue. Escape closes.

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
            let p = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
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
            p.setFrameOrigin(NSPoint(x: f.midX - p.frame.width / 2, y: f.minY + f.height * 0.58))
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

    enum PrintState: Equatable { case idle, printing, done, staged, failed(String) }

    private var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(app.quickQR ?? "").isEmpty
    }

    private var currentTemplate: Template {
        let renderedText = text.isEmpty && app.quickQR == nil ? " " : text
        return QuickLabel.template(renderedText, icon: app.quickIcon, qr: app.quickQR)
    }

    private var iconSuggestion: (token: QuickLabel.IconToken, matches: [IconMatch])? {
        QuickLabel.iconSuggestions(for: text, limit: 5)
    }

    private var pasteSuggestion: QuickLabel.PasteSuggestion? {
        guard app.quickQR == nil else { return nil }
        let suggestion = QuickLabel.classifyPaste(text)
        switch suggestion.kind {
        case .url, .wifi: return suggestion
        case .multiline, .plainText: return nil
        }
    }

    private var sensitiveDetection: SensitiveLabel.Detection? {
        guard !app.quickSensitive else { return nil }
        return SensitiveLabel.detectSensitivePattern(text: text, qr: app.quickQR)
    }

    var body: some View {
        let t = currentTemplate
        let rendered = hasContent ? (try? Renderer.render(t, redactWarnings: app.quickSensitive)) : nil
        let bitmap = rendered?.bitmap
        let linesCount = QuickLabel.normalizedLines(text, maxLines: 10).count

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: app.quickQR == nil ? "tag" : "qrcode")
                    .font(.title2).foregroundStyle(.secondary)
                    .padding(.top, 4)
                TextField("Type 1–3 lines (Shift-Return for new line, :icon, Return to print)", text: $app.quickText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...QuickLabel.maxLines)
                    .font(.system(size: linesCount > 1 ? 18 : 22, weight: .medium))
                    .focused($focused)
                    .onKeyPress(.return, phases: .down) { press in
                        if press.modifiers.contains(.shift) {
                            return insertNewline()
                        }
                        if press.modifiers.contains(.command) {
                            stageToQueue()
                            return .handled
                        }
                        print()
                        return .handled
                    }
                    .onKeyPress(.tab, phases: .down) { _ in
                        guard let suggestion = iconSuggestion, let first = suggestion.matches.first else { return .ignored }
                        applyIcon(first.identifier, removing: suggestion.token)
                        return .handled
                    }
                    .onKeyPress(.upArrow, phases: .down) { press in
                        if text.contains("\n") && !press.modifiers.contains(.option) { return .ignored }
                        return step(1)
                    }
                    .onKeyPress(.downArrow, phases: .down) { press in
                        if text.contains("\n") && !press.modifiers.contains(.option) { return .ignored }
                        return step(-1)
                    }
                    .onChange(of: app.quickText) { _, newValue in
                        if newValue.contains("\r") {
                            app.quickText = QuickLabel.normalizedText(newValue, maxLines: QuickLabel.maxLines)
                        }
                        if state != .printing { state = .idle }
                    }
            }

            if let suggestion = iconSuggestion {
                HStack(spacing: 6) {
                    Text("Icons (Tab):").font(.caption).foregroundStyle(.secondary)
                    ForEach(suggestion.matches, id: \.identifier) { match in
                        Button {
                            applyIcon(match.identifier, removing: suggestion.token)
                        } label: {
                            HStack(spacing: 4) {
                                if let b = iconBitmap(match.identifier, size: 16) {
                                    DotsImage(bitmap: b, pointsPerDot: 1)
                                }
                                Text(match.name).font(.caption)
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            } else if app.quickIcon == nil, app.quickQR == nil, pasteSuggestion == nil,
                      let choice = ProjectSuggestion.matching(text).first {
                Button { app.quickIcon = choice.iconID } label: {
                    HStack(spacing: 6) {
                        if let bitmap = iconBitmap(choice.iconID, size: 16) {
                            DotsImage(bitmap: bitmap, pointsPerDot: 1).accessibilityHidden(true)
                        }
                        Text("Add " + choice.iconTitle + " icon")
                    }
                }.controlSize(.small)
            }

            if let suggestion = pasteSuggestion {
                HStack(spacing: 8) {
                    switch suggestion.kind {
                    case .url(let url):
                        Button {
                            app.quickQR = suggestion.qrPayload
                            app.quickText = suggestion.suggestedTitle
                            focused = true
                        } label: {
                            Label("Make QR for \(url.host ?? "URL")", systemImage: "qrcode")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Text("or keep as regular text").font(.caption).foregroundStyle(.secondary)
                    case .wifi(let ssid, _):
                        Button {
                            app.quickQR = suggestion.qrPayload
                            app.quickText = suggestion.suggestedTitle
                            focused = true
                        } label: {
                            Label("Make Wi-Fi QR (\(ssid))", systemImage: "wifi")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Text("or keep as regular text").font(.caption).foregroundStyle(.secondary)
                    default:
                        EmptyView()
                    }
                }
            }

            if let detection = sensitiveDetection {
                HStack(spacing: 8) {
                    Label(detection.reason, systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Enable Private Mode") {
                        app.quickSensitive = true
                        focused = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .underPageBackgroundColor))
                if let bitmap, hasContent {
                    let scale = min(3, 580 / CGFloat(max(1, bitmap.width)))
                    DotsImage(bitmap: bitmap, pointsPerDot: scale)
                        .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
                        .accessibilityLabel(app.quickSensitive ? "Private label preview" : "Preview of the label: \(text)")
                } else {
                    Text("Preview").foregroundStyle(.tertiary)
                }
            }
            .frame(height: 150)

            if app.quickSensitive {
                Label(SensitiveLabel.shortScopeSummary, systemImage: "lock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let warnings = rendered?.warnings, !warnings.isEmpty {
                Label(warnings.joined(separator: " "), systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            } else if linesCount > QuickLabel.maxLines {
                Label("Only the first \(QuickLabel.maxLines) lines are printed.", systemImage: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                statusLine
                Spacer()
                if let icon = app.quickIcon {
                    Button { app.quickIcon = nil } label: { Label(icon, systemImage: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Remove the icon")
                }
                if app.quickQR != nil {
                    Button { app.quickQR = nil } label: { Label("QR", systemImage: "xmark.circle.fill") }
                        .buttonStyle(.borderless)
                        .help("Remove companion QR")
                }
                if hasContent {
                    Text("\(t.lengthMM) mm").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .font(.callout)

            HStack(spacing: 8) {
                Button {
                    toggleQR()
                } label: {
                    Label(app.quickQR == nil ? "Add QR" : "Remove QR", systemImage: "qrcode")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .keyboardShortcut("q", modifiers: [.command, .option])
                .disabled(!hasContent && app.quickQR == nil)
                .help("Toggle companion QR code (Option-Command-Q)")

                Button {
                    pasteURLAsQR()
                } label: {
                    Label("Paste URL as QR", systemImage: "link.badge.plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Paste an http or https URL from the clipboard as a QR code without printing")

                Toggle(isOn: $app.quickSensitive) {
                    Label("Private", systemImage: app.quickSensitive ? "lock.fill" : "lock.open")
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .help(SensitiveLabel.scopeSummary)

                Spacer()

                Button(app.quickSensitive ? "Queue (Session Only)" : "Add to Queue") {
                    stageToQueue()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(!hasContent || state == .printing)
                .help(app.quickSensitive ? "Stage in memory for this session only (never saved to queue.json)" : "Stage this label in the print queue (Command-Return)")

                Button(app.quickSensitive ? "Print Privately" : "Print") {
                    print()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!hasContent || state == .printing)
            }

            if !app.recentQuick.isEmpty {
                Divider()
                Text("Recent (Up and Down; Option-Up/Down on multiline)").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(Array(app.recentQuick.enumerated()), id: \.offset) { i, r in
                            Button(r.replacingOccurrences(of: "\n", with: " / ")) {
                                text = r
                                app.quickQR = nil
                                recentIndex = i
                                focused = true
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .tint(recentIndex == i ? .accentColor : nil)
                        }
                    }
                }
            }
        }
        .padding(18)
        .frame(width: 640)
        .background(.regularMaterial)
        .onAppear { focused = true; state = .idle }
        .onExitCommand(perform: close)
    }

    @ViewBuilder var statusLine: some View {
        switch state {
        case .idle:
            if app.busy { Label("Printer busy", systemImage: "hourglass") }
            else if app.printerName != nil { Label("\(app.printerName ?? "Printer") ready", systemImage: "printer").foregroundStyle(.secondary) }
            else { Label("Return prints · Cmd-Return queues", systemImage: "antenna.radiowaves.left.and.right").foregroundStyle(.secondary) }
        case .printing: Label("Printing…", systemImage: "printer.dotmatrix")
        case .done: Label("Printed", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .staged: Label("Added to Queue", systemImage: "tray.and.arrow.down").foregroundStyle(.green)
        case .failed(let e): Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).lineLimit(2)
        }
    }

    private func insertNewline() -> KeyPress.Result {
        let lines = QuickLabel.normalizedLines(text, maxLines: 10)
        guard lines.count < QuickLabel.maxLines else { return .handled }
        text += "\n"
        return .handled
    }

    private func applyIcon(_ identifier: String, removing token: QuickLabel.IconToken) {
        app.quickIcon = identifier
        text = QuickLabel.removingIconToken(token, from: text)
        focused = true
    }

    private func toggleQR() {
        if app.quickQR != nil {
            app.quickQR = nil
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let suggestion = QuickLabel.classifyPaste(trimmed)
            if let payload = suggestion.qrPayload {
                app.quickQR = payload
                app.quickText = suggestion.suggestedTitle
            } else {
                app.quickQR = trimmed
            }
        }
        focused = true
    }

    private func pasteURLAsQR() {
        guard let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              QuickLabel.urlQRTemplate(for: clip) != nil else {
            state = .failed("Clipboard does not contain an http or https URL.")
            return
        }
        app.quickQR = clip
        app.quickText = QuickLabel.classifyPaste(clip).suggestedTitle
        state = .idle
        focused = true
    }

    private func stageToQueue() {
        let normalized = QuickLabel.normalizedText(text, maxLines: QuickLabel.maxLines)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty || !(app.quickQR ?? "").isEmpty, state != .printing else { return }
        if let err = app.stageQuickLabel(normalized, icon: app.quickIcon, qr: app.quickQR) {
            state = .failed(err)
        } else {
            state = .staged
            text = ""
            app.quickIcon = nil
            app.quickQR = nil
            recentIndex = nil
            close()
        }
    }

    func step(_ d: Int) -> KeyPress.Result {
        guard !app.recentQuick.isEmpty else { return .ignored }
        let n = min(app.recentQuick.count - 1, max(0, (recentIndex ?? -1) + d))
        recentIndex = n
        text = app.recentQuick[n]
        app.quickQR = nil
        return .handled
    }

    func print() {
        let s = QuickLabel.normalizedText(text, maxLines: QuickLabel.maxLines)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!s.isEmpty || !(app.quickQR ?? "").isEmpty), state != .printing else { return }
        state = .printing
        Task {
            if let e = await app.quickPrint(s) { state = .failed(e) }
            else {
                state = .done
                text = ""
                app.quickIcon = nil
                app.quickQR = nil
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
        RequestStatusMenuItem(inbox: app.requestInbox)
        StockPresetMenu()
        PinnedTemplatesMenuSection(store: app.personalTemplates) { slug in
            app.openPersonalTemplate(slug)
        }
        Divider()
        Button("Fill and Print Form…") { app.openFormStation() }
        Button("Capture & Import…") { app.openCaptureTray() }
        Button("Household Kits…") { app.openHouseholdKits() }
        Button("Describe a Label…") { app.describeLabel() }
        Button("Label Designer") { app.showWorkspace(.designer) }
        Button("Open Supvan Print") { app.showWorkspace(app.workspacePage) }
    }
}
#endif
