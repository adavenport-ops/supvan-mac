#if os(macOS)
import AppKit
import CoreBluetooth
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

// First-run setup (#28): Bluetooth, find the printer, check it, print the
// 50 mm test pattern, read it, and file a bring-up report. Opens by itself on
// the first launch; Printer Setup in the app menu opens it again.

struct SetupView: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage("setupDone") private var setupDone = false
    @State private var step: Step

    init(start: Step = .welcome) { _step = State(initialValue: start) }
    @State private var passed: Set<String> = []
    @State private var printError: String?
    @State private var printing = false
    @State private var printedOnce = false
    @State private var notes = ""

    enum Step: Int, CaseIterable {
        case welcome, find, check, print, read, report
        var title: String {
            ["Before you start", "Find the printer", "Check the printer", "Print the test pattern", "Read the strip", "Share the result"][rawValue]
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 16) {
                Text(step.title).font(.title2.bold())
                ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
                Divider()
                footer
            }
            .padding(24)
        }
        .frame(width: 820, height: 560)
    }

    var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Step.allCases, id: \.self) { s in
                HStack(spacing: 8) {
                    Image(systemName: s.rawValue < step.rawValue ? "checkmark.circle.fill" : s == step ? "circle.inset.filled" : "circle")
                        .foregroundStyle(s.rawValue <= step.rawValue ? Color.accentColor : .secondary)
                    Text(s.title).foregroundStyle(s == step ? .primary : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(s == step ? .isSelected : [])
            }
            Spacer()
        }
        .padding(20)
        .frame(width: 210, alignment: .leading)
        .background(.quaternary.opacity(0.5))
    }

    @ViewBuilder var content: some View {
        switch step {
        case .welcome: WelcomeStep()
        case .find: FindStep()
        case .check: CheckStep()
        case .print: PrintStep(printing: printing, error: printError, printed: printedOnce, print: printPattern)
        case .read: ReadStep(passed: $passed)
        case .report: ReportStep(passed: passed, notes: $notes)
        }
    }

    var footer: some View {
        HStack {
            if step != .welcome { Button("Back") { go(-1) } }
            Spacer()
            if step != .report { Button("Skip setup") { finish() }.buttonStyle(.link) }
            if step == .report {
                Button("Done") { finish() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Continue") { go(1) }.keyboardShortcut(.defaultAction).disabled(!canContinue)
            }
        }
    }

    var canContinue: Bool {
        switch step {
        case .find: return m.connected
        case .check: return m.connected && (m.status?.errors.isEmpty ?? true)
        case .print: return printedOnce && !printing
        default: return true
        }
    }

    func go(_ d: Int) { step = Step(rawValue: step.rawValue + d) ?? step }

    func finish() {
        setupDone = true
        dismissWindow(id: "setup")
    }

    func printPattern() {
        printing = true
        printError = nil
        Task {
            printError = await m.printNow(TestPattern.borderAndGrid(lengthMM: 50), lengthMM: 50)
            printing = false
            if printError == nil { printedOnce = true }
        }
    }
}

// MARK: Steps

private struct WelcomeStep: View {
    @EnvironmentObject var m: AppModel
    @State private var auth = CBCentralManager.authorization

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("A few minutes and about 10 cm of tape. At the end you will know the printer and this Mac agree on every dot.")
            Row(ok: nil, "Load 15 mm continuous tape", detail: "Any length works; the test pattern is 50 mm.")
            Row(ok: nil, "Close the Katasymbol phone app", detail: "The printer takes one Bluetooth connection at a time. Turning off the phone's Bluetooth works too.")
            switch auth {
            case .allowedAlways:
                Row(ok: true, "Bluetooth is allowed", detail: nil)
            case .notDetermined:
                Row(ok: nil, "Bluetooth permission", detail: "macOS asks the first time Supvan Print scans. Choose Allow.")
            default:
                Row(ok: false, "Bluetooth is not allowed", detail: "Turn on Supvan Print in Privacy & Security > Bluetooth, then come back.")
                Button("Open Bluetooth privacy settings") {
                    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")!)
                }
            }
            Divider()
            Toggle("Use the simulated printer instead (nothing prints)", isOn: $m.simulate)
                .toggleStyle(.checkbox)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            auth = CBCentralManager.authorization
        }
    }
}

private struct FindStep: View {
    @EnvironmentObject var m: AppModel
    @State private var scanning = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if m.connected {
                Row(ok: true, "Connected to \(m.printerName ?? "the printer")", detail: m.model.map { "Reports itself as \($0)." })
            } else if m.simulate {
                Text("The simulated printer answers like an E11 and prints nothing.")
                Button(m.connecting ? "Connecting…" : "Connect to the simulator") { Task { await m.connect() } }.disabled(m.connecting)
            } else {
                Text("Turn the printer on. Its light should be steady, not blinking from a phone connection.")
                HStack {
                    Button(scanning ? "Scanning…" : "Scan") {
                        scanning = true
                        Task { await m.scan(); scanning = false }
                    }.disabled(scanning || m.connecting)
                    if scanning { ProgressView().controlSize(.small) }
                }
                if !m.found.isEmpty {
                    Table(m.found) {
                        TableColumn("Printer", value: \.name)
                        TableColumn("Signal") { p in Text(signal(p.rssi)) }.width(90)
                        TableColumn("") { p in
                            Button(m.connecting ? "Connecting…" : "Connect") { Task { await m.connect(p.id) } }.disabled(m.connecting)
                        }.width(110)
                    }
                    .frame(height: 140)
                }
            }
            if let msg = m.message { Text(msg).foregroundStyle(.secondary).font(.callout) }
        }
    }

    func signal(_ rssi: Int) -> String { rssi > -60 ? "Strong" : rssi > -75 ? "Good" : "Weak" }
}

private struct CheckStep: View {
    @EnvironmentObject var m: AppModel

    func batteryOK(_ s: PrinterStatus) -> Bool? { s.batteryLevel.map { $0 >= 2 } }

    func batteryText(_ s: PrinterStatus) -> String {
        guard let lvl = s.batteryLevel else { return "Unknown" }
        var t = "\(lvl)/4"
        if s.charging { t += ", charging" }
        if lvl < 2 { t += ". Charge before printing: a weak battery prints pale." }
        return t
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Row(ok: m.connected, "Printer", detail: [m.printerName, m.model.map { "reports \($0)" }].compactMap { $0 }.joined(separator: ", "))
            if let t = m.tape {
                Row(ok: true, "Tape", detail: "\(t.kind == .dieCut ? "Die-cut" : "Continuous") \(t.widthMM) x \(t.lengthMM) mm")
            } else {
                Row(ok: nil, "Tape", detail: "Not reported. Tapes without a chip read this way; the pattern still prints on 15 mm continuous.")
            }
            if let s = m.status {
                Row(ok: batteryOK(s), "Battery", detail: batteryText(s))
                ForEach(s.errors, id: \.self) { Row(ok: false, $0, detail: "Fix this before printing.") }
                ForEach(s.displayWarnings, id: \.self) { Row(ok: nil, $0, detail: nil) }
                if s.errors.isEmpty { Row(ok: true, "No errors", detail: nil) }
            } else {
                Row(ok: nil, "Status", detail: "Not read yet.")
            }
            Picker("Wire profile", selection: Binding(get: { m.profile }, set: { m.profile = $0 })) {
                Text("e-series (default)").tag(ProtocolProfile.eSeries)
                Text("g15").tag(ProtocolProfile.g15)
            }
            .pickerStyle(.segmented)
            .frame(width: 320)
            Text("Two open-source drivers disagree on a few bytes. e-series is verified on E11 hardware; try g15 if the pattern comes out wrong. docs/adr/0001.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct PrintStep: View {
    @EnvironmentObject var m: AppModel
    let printing: Bool
    let error: String?
    let printed: Bool
    let print: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("This is exactly what goes to the printer, one dot per pixel: a border, a 5 mm grid, a wedge at the leading end and a diamond in the middle.")
            PatternImage(bitmap: TestPattern.borderAndGrid(lengthMM: 50), scale: 1.2)
            HStack {
                Button(printing ? "Printing…" : printed ? "Print again" : "Print test pattern") { print() }
                    .disabled(printing || m.busy || !m.connected)
                Text("50 mm, density \(m.density), \(m.profile.formName)\(m.simulate || m.forceSimulator ? ", simulator" : "")").foregroundStyle(.secondary)
            }
            if let error { Row(ok: false, "Did not print", detail: error) }
            if printed { Row(ok: true, m.simulate ? "Sent to the simulator" : "Sent. Tear off the strip and write the profile on it.", detail: nil) }
        }
    }
}

private struct ReadStep: View {
    @Binding var passed: Set<String>
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hold the strip with the end that came out first on the left. Tick what matches.")
            ForEach(BringUp.checks) { c in
                Toggle(isOn: Binding(get: { passed.contains(c.id) }, set: { on in if on { passed.insert(c.id) } else { passed.remove(c.id) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.title).bold()
                        Text(c.pass).foregroundStyle(.secondary)
                        if !passed.contains(c.id) { Label(c.failMeans, systemImage: "arrow.turn.down.right").font(.callout).foregroundStyle(.orange) }
                    }
                }
                .toggleStyle(.checkbox)
            }
            Divider()
            Text("What faults look like (illustrations)").font(.headline)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 16)], alignment: .leading, spacing: 16) {
                ForEach(BringUp.examples()) { e in
                    VStack(alignment: .leading, spacing: 4) {
                        PatternImage(bitmap: e.bitmap, scale: 0.6)
                        Label(e.title, systemImage: e.good ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(e.good ? .green : .orange).bold()
                        Text(e.caption).font(.callout).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct ReportStep: View {
    @EnvironmentObject var m: AppModel
    let passed: Set<String>
    @Binding var notes: String
    @State private var copied = false

    var allPass: Bool { passed.count == BringUp.checks.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if m.simulate {
                Text("You used the simulator, so there is nothing to report. Run setup again with a real printer from Printer Setup in the app menu.")
            } else {
                Text(allPass ? "Every check passed. A short report helps others with the same printer, and decides which profile is the default."
                             : "Some checks failed. A report with the frame log is how this gets fixed.")
                TextField("Density used, firmware, anything odd", text: $notes, axis: .vertical)
                    .lineLimit(2...4)
                HStack {
                    Button("Copy frame log") {
                        let text = (try? String(contentsOf: m.log.url, encoding: .utf8)) ?? ""
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        copied = true
                    }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([m.log.url]) }
                    if copied { Label("Copied", systemImage: "checkmark").foregroundStyle(.green) }
                }
                Button("Open bring-up report on GitHub") {
                    let tape = m.tape.map { "\($0.widthMM) mm \($0.kind == .dieCut ? "die-cut" : "continuous")" } ?? "15 mm continuous"
                    NSWorkspace.shared.open(BringUp.reportURL(model: [m.printerName, m.model].compactMap { $0 }.joined(separator: ", "),
                                                              profile: m.profile.formName, tape: tape, passed: passed, notes: notes))
                }
                Text("Opens a prefilled issue in your browser; nothing is sent until you submit it there. Paste the frame log into its Frame log box and drag in a photo of the strip.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: Pieces

extension ProtocolProfile {
    /// The name the CLI, docs and the bring-up issue form use.
    var formName: String { self == .eSeries ? "e-series" : "g15" }
}

private struct Row: View {
    let ok: Bool?
    let title: String
    let detail: String?
    init(ok: Bool?, _ title: String, detail: String?) { self.ok = ok; self.title = title; self.detail = detail }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: ok == true ? "checkmark.circle.fill" : ok == false ? "exclamationmark.triangle.fill" : "info.circle")
                .foregroundStyle(ok == true ? .green : ok == false ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).bold()
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PatternImage: View {
    let bitmap: Bitmap
    let scale: CGFloat
    var body: some View {
        Image(nsImage: nsImage(bitmap)).interpolation(.none).resizable()
            .frame(width: CGFloat(bitmap.width) * scale, height: CGFloat(bitmap.height) * scale)
            .padding(3)
            .background(Color.white)
            .border(.separator)
            .accessibilityLabel("Test pattern")
    }
}
#endif
