#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI
import UniformTypeIdentifiers

/// Renders a Bitmap as pixels: black ink, white tape, red for ink that will
/// not print. With `pixelsPerDot` above 1 the dots are drawn smoothed
/// (`InkPreview`); the print path never comes through here.
@MainActor
func nsImage(_ b: Bitmap, printed: Bitmap? = nil, pixelsPerDot: Int = 1) -> NSImage {
    if let hit = ImageCache.shared.find(b, printed, pixelsPerDot) { return hit }
    let s = max(1, pixelsPerDot)
    let ink = s > 1 ? InkPreview.smooth(b, scale: s) : b
    let prints = printed.map { s > 1 ? InkPreview.smooth($0, scale: s) : $0 }
    var px = [UInt8](repeating: 255, count: ink.width * ink.height * 4)
    for i in 0..<(ink.width * ink.height) where ink.data[i] != 0 {
        // Explicit types: Swift 6.1 (Xcode 16.4) mis-infers a nested ternary as Bool?.
        let p: Bool = prints.map { $0.data[i] != 0 } ?? true
        let rgb: (UInt8, UInt8, UInt8) = p ? (0, 0, 0) : (210, 60, 60)
        px[i * 4] = rgb.0; px[i * 4 + 1] = rgb.1; px[i * 4 + 2] = rgb.2
    }
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: ink.width, pixelsHigh: ink.height, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: ink.width * 4, bitsPerPixel: 32)!
    px.withUnsafeBytes { src in rep.bitmapData!.update(from: src.bindMemory(to: UInt8.self).baseAddress!, count: px.count) }
    let img = NSImage(size: NSSize(width: ink.width, height: ink.height))
    img.addRepresentation(rep)
    ImageCache.shared.store(img, b, printed, pixelsPerDot)
    return img
}

/// The last few rendered previews: hovering redraws the view on every mouse
/// move, and smoothing a long label at 8x is not free.
@MainActor
final class ImageCache {
    static let shared = ImageCache()
    private var entries: [(b: Bitmap, printed: Bitmap?, s: Int, image: NSImage)] = []
    func find(_ b: Bitmap, _ printed: Bitmap?, _ s: Int) -> NSImage? {
        entries.first { $0.s == s && $0.b == b && $0.printed == printed }?.image
    }
    func store(_ image: NSImage, _ b: Bitmap, _ printed: Bitmap?, _ s: Int) {
        entries.insert((b, printed, s, image), at: 0)
        if entries.count > 24 { entries.removeLast() }
    }
}

/// How labels look on screen: "ink" (smoothed, like the tape) or "dots" (hard squares).
enum PreviewLook: String, CaseIterable, Identifiable {
    case ink, dots
    var id: String { rawValue }
    var title: String { self == .ink ? "Ink" : "Dots" }
}

/// A label bitmap at `pointsPerDot`, in the chosen look, sharp at the
/// display's real pixel density.
struct DotsImage: View {
    let bitmap: Bitmap
    var printed: Bitmap? = nil
    let pointsPerDot: CGFloat
    @AppStorage("previewLook") private var look: PreviewLook = .ink
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let device = pointsPerDot * displayScale
        let s = look == .dots ? 1 : InkPreview.scale(for: bitmap, wanted: Int(device.rounded(.up)))
        let drawn = CGFloat(s)
        // Whole pixels per drawn pixel: hard edges. Otherwise filter, which reads
        // cleaner than nearest-neighbour's uneven dots.
        let exact = (device / drawn).rounded() == device / drawn
        Image(nsImage: nsImage(bitmap, printed: printed, pixelsPerDot: s))
            .interpolation(exact ? .none : .high)
            .resizable()
            .frame(width: CGFloat(bitmap.width) * pointsPerDot, height: CGFloat(bitmap.height) * pointsPerDot)
    }
}

/// Builds the job sheet model when the sheet opens, so each opening reads the records afresh.
private struct JobSheetPresenter: View {
    @EnvironmentObject private var app: AppModel
    @State private var model: JobSheetModel?

    var body: some View {
        Group {
            if let model { JobSheetView(model: model) } else { ProgressView() }
        }
        .onAppear { if model == nil { model = app.makeJobSheetModel() } }
    }
}

struct ContentView: View {
    @EnvironmentObject var m: AppModel
    @AppStorage("setupDone") private var setupDone = false
    @State private var historyBrowser = HistoryBrowserState()
    @StateObject private var composer: PrintComposer
    @Environment(\.openWindow) private var openWindow

    init(composer: PrintComposer? = nil) {
        _composer = StateObject(wrappedValue: composer ?? PrintComposer())
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Picker("Workspace", selection: $m.workspacePage) {
                    ForEach(WorkspacePage.allCases) { page in
                        Text(page.rawValue).tag(page)
                    }
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .accessibilityLabel("Workspace")
                Spacer()
                Button { m.openCaptureTray() } label: {
                    Label("Capture & Import…", systemImage: "viewfinder")
                }
                .help("Scan a photo, PDF or copied table on-device before staging")
                if m.workspacePage != .queue {
                    Button { m.describeLabel() } label: {
                        Label("Describe a Label…", systemImage: "text.bubble")
                    }
                    .help("Draft a label in Designer")
                }
                Button { openWindow(id: "help") } label: {
                    Label("Supvan Print Help", systemImage: "questionmark.circle")
                        .labelStyle(.iconOnly)
                }
                .help("Search Supvan Print Help")
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            Divider()
            switch m.workspacePage {
            case .queue: QueueWorkspace(composer: composer)
            case .designer: DesignerView(m: m.designer)
            case .history: PrintHistoryView(browser: $historyBrowser)
            case .household: HouseholdView()
            case .printer: PrinterWorkspace()
            }
            if m.workspacePage != .queue {
                if m.busy {
                    Divider()
                    SettingsBar()
                } else if m.batchOutcome != nil {
                    Divider()
                    BatchResultBanner().padding(10)
                }
            }
        }
        .background { WorkspaceEditedIndicator(designer: m.designer) }
        .onAppear { if !setupDone { openWindow(id: "setup") } }
        .onChange(of: m.historyFocus, initial: true) { _, focus in
            guard let focus else { return }
            historyBrowser.focus(focus)
            m.historyFocus = nil
        }
        .sheet(item: $m.artworkRequest) { ArtworkSheet(request: $0).environmentObject(m) }
        .sheet(item: $m.phoneCapture) { sheet in
            PhoneCaptureView(model: PhoneCaptureModel(ledger: m.captureManifestLedger), initialFile: sheet.file,
                             profile: m.profile, gapMM: m.estimatedGapMM) { labels, tape in
                m.add(rendered: labels, requiredTape: tape)
                m.workspacePage = .queue
            }
        }
        .sheet(isPresented: $m.showingRequestReview) { LabelRequestsSheet(inbox: m.requestInbox).environmentObject(m) }
        .sheet(item: $m.formStationRoute) { route in
            switch route.kind {
            case .fill(let reference): FormStationView(reference: reference, library: m.templateLibrary).environmentObject(m)
            case .patchStrip: PatchPanelStripView().environmentObject(m)
            }
        }
        .sheet(item: $m.captureTrayRequest) { request in
            let choices = CaptureImportModel.templateChoices(from: m)
            let captureModel = CaptureImportModel(
                initialTab: request.tab,
                templateChoices: choices,
                selectedTemplateID: choices.first?.id,
                profile: m.profile,
                defaultCopies: m.copies,
                gapMM: m.estimatedGapMM,
                dateContext: m.designer.renderedContext
            )
            CaptureTrayView(model: captureModel, initialFileURL: request.initialFileURL, initialTSV: request.initialTSV)
                .environmentObject(m)
        }
        .sheet(isPresented: $m.jobSheetPresented) { JobSheetPresenter().environmentObject(m) }
        .alert(item: $m.croppedReprint) { item in
            let copies = m.copies(for: item)
            return Alert(title: Text("Reprint cropped artwork?"),
                         message: Text("“\(item.displayName)” extends beyond the printable area at \(m.layout(for: item).labelLengthMM) mm."),
                         primaryButton: .default(Text(copies == 1 ? "Reprint 1 Copy" : "Reprint \(copies) Copies")) {
                             m.confirmCroppedReprint(item.id)
                         },
                         secondaryButton: .cancel(Text("Review in Queue")))
        }
    }
}

private struct WorkspaceEditedIndicator: View {
    @ObservedObject var designer: DesignerModel

    var body: some View {
        DesignerEditedIndicator(edited: designer.hasUnsavedChanges)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

private struct QueueWorkspace: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var composer: PrintComposer
    @State private var showDebug = false
    @State private var dropping = false

    var body: some View {
        NavigationSplitView {
            QueueList()
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            VStack(spacing: 0) {
                PrinterBar()
                BridgeQueueNoticeBanner()
                RequestQueueNoticeBanner(inbox: m.requestInbox)
                Divider()
                if !m.busy && !m.showingPrinted { PrintComposerBar(composer: composer) }
                if !m.busy && !m.showingPrinted, let review = composer.review(for: m) {
                    PrintComposerProof(composer: composer, review: review)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
                } else {
                    PreviewPane()
                    Divider()
                    SettingsBar()
                    if showDebug { Divider(); DebugPanel().frame(height: 240).disabled(m.busy) }
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: composer.review(for: m) != nil)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url { Task { @MainActor in m.add(urls: [url]) } }
                }
            }
            return true
        }
        .overlay { if dropping { RoundedRectangle(cornerRadius: 8).stroke(.tint, lineWidth: 3).padding(4) } }
        .onPasteCommand(of: [.png, .tiff, .plainText]) { _ in m.paste() }
        .toolbar {
            ToolbarItemGroup {
                Button { m.openPanel() } label: { Label("Add Images", systemImage: "photo.badge.plus") }
                    .help("Add images to the queue")
                Menu {
                    Button("Capture & Import…") { m.openCaptureTray() }
                    Button("Paste Table (TSV)…") { m.openTablePasteFromClipboard() }
                    Divider()
                    Button("Prepare Artwork…") { m.openArtworkPanel() }
                    Button("Label Requests…") { m.showRequestReview() }
                    Button("Paste") { m.paste() }
                    Button("Paste URL as QR") { m.pasteURLAsQR() }
                    Divider()
                    Button("Add Test Pattern") { m.addTestPattern() }
                    Toggle("Show Debug Panel", isOn: $showDebug)
                } label: {
                    Label("More Actions", systemImage: "ellipsis.circle")
                }
                .help("More actions")
            }
        }
    }
}

struct QueueList: View {
    @EnvironmentObject var m: AppModel
    @State private var confirmClear = false
    @State private var croppedSample: QueueItem?
    @State private var showContactSheet = false
    @State private var showNestedStrip = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Print Queue").font(.headline)
                    Spacer()
                    Menu {
                        Button("Remove Printed Labels") { m.queue.removeAll { $0.state == .done } }
                            .disabled(m.busy || !m.queue.contains { $0.state == .done })
                        Button("Clear Queue…", role: .destructive) { confirmClear = true }
                            .disabled(m.busy || m.queue.isEmpty)
                    } label: { Label("Queue Actions", systemImage: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().menuIndicator(.hidden)
                    .labelStyle(.iconOnly).help("Queue actions")
                }
                Picker("Show labels", selection: Binding(get: { m.showingPrinted }, set: m.showPrinted)) {
                    Text("Pending").tag(false)
                    Text("Printed").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
            }
            .padding(12)

            let rows = m.visibleQueue
            List(selection: $m.selection) {
                ForEach(rows) { item in
                    QueueRow(item: item)
                        .tag(item.id)
                        .contextMenu {
                            if case .failed = item.state, item.copyReview == nil { Button("Retry") { m.retry(item.id) }.disabled(m.busy) }
                            if item.state == .done {
                                Button("Return to Queue") { m.retry(item.id) }
                                    .disabled(m.busy)
                            } else {
                                Button(item.skip ? "Include in Batch" : "Skip in Batch") { m.update(item.id) { $0.skip.toggle() } }
                                    .disabled(m.busy)
                                Menu("Copies") {
                                    Button("Use Default (\(m.copies))") { m.update(item.id) { $0.copies = nil } }
                                    ForEach([1, 2, 3, 5, 10, 20], id: \.self) { n in
                                        Button("\(n)") { m.update(item.id) { $0.copies = n } }
                                    }
                                }.disabled(m.busy)
                            }
                            Divider()
                            Button("Remove", role: .destructive) { m.queue.removeAll { $0.id == item.id } }
                                .disabled(m.busy)
                        }
                }
                .onMove(perform: m.moveVisibleItems)
                .onDelete { offsets in
                    guard !m.busy else { return }
                    let ids = Set(offsets.map { rows[$0].id })
                    m.queue.removeAll { ids.contains($0.id) }
                }
            }
            .overlay {
                if rows.isEmpty {
                    VStack(spacing: 10) {
                        Text(m.showingPrinted ? "No printed labels in this queue" : "No labels waiting")
                            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if !m.showingPrinted {
                            Button("Import a List from Your Phone…") { m.openPhoneCapture() }
                                .help("Save the offline capture page for your phone, or open a request it made")
                        }
                    }
                    .padding()
                }
            }
            Divider()
            HStack {
                Button { m.reprintLast() } label: {
                    Label("Reprint Last", systemImage: "printer")
                }
                .disabled(m.reprintLastProblem != nil)
                .help(m.reprintLastProblem ?? "Print one more copy of the last label")
                if let last = m.lastPrinted {
                    Text(last.name)
                        .lineLimit(1).truncationMode(.middle)
                        .font(.caption).foregroundStyle(.secondary)
                        .help(last.name)
                }
            }
            .padding(12)
            if !m.showingPrinted && !m.pending.isEmpty {
                Divider()
                let e = m.estimate
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(e.labels) label\(e.labels == 1 ? "" : "s") · \(e.tapeMM) mm\(e.seconds.map { " · about \(QueuePlan.duration($0))" } ?? "")")
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Button("Contact Sheet…") { showContactSheet = true }
                            .font(.body)
                            .help("Preview a numbered contact sheet for all pending labels in the batch.")
                            .sheet(isPresented: $showContactSheet) {
                                BatchContactSheetView()
                            }
                        Button("Nested Strip…") { showNestedStrip = true }
                            .font(.body)
                            .help("Opt-in physical strip layout with cut marks, two-up rows where native dots fit, and exact tape comparison.")
                            .sheet(isPresented: $showNestedStrip) {
                                NestedStripSheetView(source: .queue)
                            }
                    }
                    if e.labels > 1, let first = m.pending.first {
                        Button("Print One Sample") {
                            if m.cropsImportedImage(first) { croppedSample = first }
                            else { m.printSample(first.id) }
                        }
                        .font(.body)
                        .disabled(m.busy || !m.connected || m.servicingPrinter || m.stock.problem(for: first.requiredTape) != nil)
                        .help("Print one copy of “\(first.displayName)” and leave the remaining labels queued.")
                        .alert(item: $croppedSample) { item in
                            Alert(title: Text("Print cropped sample?"),
                                  message: Text("“\(item.displayName)” extends beyond the printable area. The sample will use the current size."),
                                  primaryButton: .default(Text("Print One Sample")) { m.printSample(item.id) },
                                  secondaryButton: .cancel(Text("Review Label")) { m.selection = item.id })
                        }
                    }
                    if !m.busy, m.queueStockProblem == nil, m.usageError == nil,
                       let printer = m.usagePrinter, let roll = m.usageRoll,
                       let remaining = m.printUsage.remaining(for: roll, printer: printer) {
                        let needed = roll.kind == .continuous ? e.tapeMM : e.labels
                        if needed > remaining {
                            Button { m.workspacePage = .printer } label: {
                                Label("Estimated roll shortage · \(needed - remaining) \(roll.kind == .continuous ? "mm" : "labels")", systemImage: "exclamationmark.triangle")
                            }
                            .buttonStyle(.link)
                            .help(m.loadedDrawerRoll.flatMap { $0.usageRoll == roll ? "“\($0.name)” has \(remaining) \(roll.kind == .continuous ? "mm" : "labels") recorded. Open Printer to check it." : nil }
                                  ?? "Open Printer to check the remaining stock")
                        }
                    }
                    if let cost = m.queueTapeCost {
                        Text("Tape cost about \(DrawerFormat.money(minorUnits: cost.minorUnits, currency: cost.currency)) · \(cost.rollName)")
                            .foregroundStyle(.secondary)
                            .help("From the price and roll length you entered for “\(cost.rollName)”")
                    }
                }
                .font(.caption).monospacedDigit()
                .padding(12)
            }
        }
        .alert("Clear the print queue?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear Queue", role: .destructive) {
                guard !m.busy else { return }
                m.queue.removeAll()
            }
        } message: {
            Text("This removes all queued and printed rows from this window. Saved print history is kept.")
        }
    }
}

private struct UsableCopyControls: View {
    @EnvironmentObject var model: AppModel
    let itemID: UUID
    let review: CopyReview
    @State private var usable: Int

    init(itemID: UUID, review: CopyReview) {
        self.itemID = itemID
        self.review = review
        _usable = State(initialValue: review.confirmed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Check the printed strip", systemImage: "scissors").font(.callout.weight(.medium))
            Text("Printer confirmed \(review.confirmed) of \(review.requested). Count the usable copies in this run.")
                .font(.caption).foregroundStyle(.secondary)
            Stepper("Usable copies: \(usable)", value: $usable, in: 0...review.requested)
                .fixedSize().monospacedDigit()
            Button(usable == review.requested ? "Mark complete" : "Keep \(review.requested - usable) in queue") {
                model.reconcileCopies(itemID, usable: usable)
            }
            .buttonStyle(.bordered).controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

struct QueueRow: View {
    @EnvironmentObject var m: AppModel
    let item: QueueItem

    var body: some View {
        let receipt = item.state == .done ? item.printedPage : nil
        let length = receipt?.lengthMM ?? m.layout(for: item).labelLengthMM
        let tape = receipt?.tape ?? item.requiredTape
        HStack {
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    if item.sensitive {
                        Image(systemName: "lock.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Private")
                    }
                    Text(item.displayName).lineLimit(1).strikethrough(item.skip)
                }
                if item.sensitive {
                    Text("Session only · not saved to queue, history or logs")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if let review = item.copyReview, !m.busy {
                    UsableCopyControls(itemID: item.id, review: review)
                }
                Text("\(length) mm · \(receipt?.dots.width ?? item.image.width) × \(receipt?.dots.height ?? item.image.height) dots")
                    .font(.caption).foregroundStyle(.secondary)
                if let required = tape {
                    let blocked = m.connected && !item.skip && item.state != .done && m.stock.problem(for: required) != nil
                    Text("Requires \(TapePreflight.name(of: required)) tape")
                        .font(.caption)
                        .foregroundStyle(blocked ? .orange : .secondary)
                }
            }
            .opacity(item.skip ? 0.5 : 1)
            Spacer()
            if item.state != .done && item.copyReview == nil {
                Stepper(value: Binding(get: { m.copies(for: item) }, set: { v in m.update(item.id) { $0.copies = v } }), in: 1...99) {
                    Text("x\(m.copies(for: item))").monospacedDigit()
                        .foregroundStyle(item.copies == nil ? .secondary : .primary)
                }
                .fixedSize()
                .help("Copies of this label")
                .accessibilityLabel("Copies of \(item.displayName)")
                .disabled(m.busy)
            }
            switch item.state {
            case .ready: if !(item.warnings + m.layout(for: item).warnings(for: item.image)).isEmpty { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
            case .printing: ProgressView().controlSize(.small)
            case .done:
                let reason = m.reprintProblem(for: tape)
                Button { m.reprintPrintedItem(item) } label: {
                    Label("Reprint", systemImage: "printer")
                }
                .controlSize(.small).buttonStyle(.borderless)
                .accessibilityLabel("Reprint one copy of \(item.displayName)")
                .help(reason ?? "Reprint one copy of \(item.displayName)")
                .disabled(reason != nil)
            case .failed(let e): Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).help(e)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(item.displayName), \(length) millimetres, \(m.copies(for: item)) \(m.copies(for: item) == 1 ? "copy" : "copies")\(item.skip ? ", skipped" : "")")
        .accessibilityValue([stateText, tape.map { "Requires \(TapePreflight.name(of: $0)) tape" }]
            .compactMap { $0 }.joined(separator: ", "))
    }

    var stateText: String {
        switch item.state {
        case .ready: return "Ready"
        case .printing: return "Printing"
        case .done: return "Printed"
        case .failed(let e): return "Failed: \(e)"
        }
    }
}

struct PrinterBar: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                Circle().fill(m.connected ? .green : .secondary).frame(width: 10, height: 10)
                if m.connected {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(printerTitle).fontWeight(.semibold).lineLimit(1)
                            .help(m.printerName ?? printerTitle)
                        tapeDescription.font(.caption)
                    }
                    Spacer(minLength: 4)
                    if let s = m.status, let lvl = s.batteryLevel {
                        Label("\(lvl)/4\(s.charging ? " charging" : "")", systemImage: ["battery.0", "battery.25", "battery.50", "battery.75", "battery.100"][min(4, max(0, lvl))])
                            .fixedSize()
                            .accessibilityLabel("Battery \(lvl) of 4\(s.charging ? ", charging" : "")")
                    }
                    Menu("Printer Actions") {
                        Button("Recheck Tape") { Task { await m.recheckTape() } }
                            .disabled(m.busy || m.servicingPrinter)
                        Button("Feed Tape") { m.feed() }.disabled(m.busy || m.servicingPrinter)
                        Divider()
                        Button("Disconnect") { m.disconnect() }.disabled(m.servicingPrinter)
                    }.fixedSize()
                } else {
                    Text("Printer disconnected").fontWeight(.semibold)
                    Toggle("Simulator", isOn: $m.simulate).toggleStyle(.checkbox)
                    Spacer()
                    if !m.found.isEmpty {
                        Menu("Printers") {
                            ForEach(m.found) { p in Button("\(p.name) (\(p.rssi) dBm)") { Task { await m.connect(p.id) } } }
                        }.fixedSize()
                    }
                    Button("Scan") { Task { await m.scan() } }.disabled(m.simulate)
                    Button(m.connecting ? "Connecting…" : "Connect") { Task { await m.connect() } }.disabled(m.connecting)
                        .keyboardShortcut("k")
                }
                Button("Printer Help", systemImage: "book") { m.showPrinterHelp() }
                    .fixedSize()
                    .help("Open printer guides and manufacturer support")
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(m.status?.errors ?? [], id: \.self) { Text($0).foregroundStyle(.red) }
                ForEach(m.status?.displayWarnings ?? [], id: \.self) { Text($0).foregroundStyle(.orange) }
                if let msg = m.message, msg != m.batchOutcome?.reason { Text(msg).foregroundStyle(.secondary) }
            }
            .font(.caption)
            if m.connected, !m.busy, !m.servicingPrinter, let problem = m.queueStockProblem {
                Label {
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                .font(.callout)
            }
        }
        .padding(10)
    }

    private var printerTitle: String {
        if m.simulatedConnection { return "Simulated printer" }
        if let identified = Lineup.identify(bluetoothName: m.printerName) { return "Supvan \(identified.model)" }
        return m.printerName ?? m.model ?? "Printer"
    }

    @ViewBuilder private var tapeDescription: some View {
        if m.feedingTape {
            Text("Feeding tape…").foregroundStyle(.secondary)
        } else if m.recheckingTape {
            Text("Rechecking tape…").foregroundStyle(.secondary)
        } else if m.tapeNeedsRecheck {
            Label("Tape recheck needed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else if let t = m.tape {
            if t.kind == .continuous {
                Text("\(t.widthMM) mm continuous tape").foregroundStyle(.secondary)
            } else {
                Text("\(t.widthMM) × \(t.lengthMM) mm die-cut labels").foregroundStyle(.secondary)
            }
        } else {
            Text("Selected \(TapePreflight.name(of: m.tapeKind)) (unverified)").foregroundStyle(.secondary)
                .help("The printer did not identify the roll.")
        }
    }
}

struct PreviewPane: View {
    @EnvironmentObject var m: AppModel
    @AppStorage("previewLook") private var look: PreviewLook = .ink
    @State private var hover: (x: Int, y: Int)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let item = m.queue.first(where: { $0.id == m.selection }) {
                let receipt = item.state == .done ? item.printedPage : nil
                let image = receipt?.dots.bitmap ?? item.image
                let layout = LabelLayout(labelLengthMM: receipt?.lengthMM ?? m.layout(for: item).labelLengthMM, profile: m.profile)
                let page = layout.page(for: image)
                let printed = try? layout.printedDots(for: image)
                HStack(spacing: 12) {
                    if item.sensitive {
                        Image(systemName: "lock.fill")
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Private label")
                    }
                    Text(item.displayName)
                        .font(.title3.weight(.semibold))
                        .lineLimit(1).truncationMode(.middle).help(item.displayName)
                    Spacer(minLength: 4)
                    Picker("Preview appearance", selection: $look) {
                        ForEach(PreviewLook.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented).frame(width: 100).labelsHidden()
                    .help("Show smooth ink or inspect individual printer dots")
                    Picker("Zoom", selection: $m.zoom) {
                        ForEach([1, 2, 3, 4, 6, 8], id: \.self) { Text("\($0)×").tag($0) }
                    }
                    .fixedSize()
                }
                GeometryReader { viewport in
                    ScrollView([.horizontal, .vertical]) {
                        LabelPaper(page: page, printed: printed, zoom: m.zoom,
                                   dieCut: (receipt?.tape ?? item.requiredTape ?? m.tapeKind) == .dieCut, hover: $hover)
                            .accessibilityElement()
                            .accessibilityLabel("Label preview, \(layout.labelLengthMM) millimetres")
                            .accessibilityValue(item.displayName)
                            .padding(24)
                            .frame(minWidth: viewport.size.width, minHeight: viewport.size.height)
                    }
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                HStack(spacing: 12) {
                    if let h = hover {
                        Text("Dot \(h.x), \(h.y) · \(String(format: "%.1f", Double(h.x) / Double(dotsPerMM))) mm from the leading end")
                    } else {
                        Text("\(layout.labelLengthMM) mm · \(page.width) × \(page.height) dots")
                    }
                    Spacer()
                    if let printed, printed != page {
                        Label("Unprintable ink in red", systemImage: "exclamationmark.triangle")
                    }
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                if item.sensitive {
                    Label(SensitiveLabel.scopeSummary, systemImage: "lock.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.designed && item.state != .done {
                    EditsBar(item: item)
                        .disabled(m.cutBatchActive)
                    if m.cropsImportedImage(item) {
                        Button("Fit Artwork to Tape…") {
                            m.artworkRequest = ArtworkRequest(urls: [item.url], replacing: item.id)
                        }.disabled(m.busy)
                    }
                }
                ForEach((receipt == nil ? item.warnings : []) + layout.warnings(for: image), id: \.self) { warning in
                    Label {
                        Text(warning)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    .font(.caption)
                }
            } else {
                let hasRows = !m.visibleQueue.isEmpty
                ContentUnavailableView {
                    if hasRows {
                        Label("Select a label", systemImage: "tag")
                    } else if m.showingPrinted {
                        Label("No printed labels", systemImage: "printer")
                    } else {
                        Label("Create a label", systemImage: "tag")
                    }
                } description: {
                    if hasRows {
                        Text("Choose a label in the sidebar to preview its printed dots.")
                    } else if !m.showingPrinted {
                        Text("Describe a label or paste a list above. You can also drop an image here.")
                    }
                } actions: {
                    if m.showingPrinted {
                        Button("Browse Print History") { m.workspacePage = .history }
                    } else {
                        HStack(spacing: 8) {
                            Button("Add Images…") { m.openPanel() }
                            Button("Capture & Import…") { m.openCaptureTray() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(14)
        .onChange(of: m.selection) { _, _ in hover = nil }
    }
}

/// Apply hover to the dot image before adding the decorative tape margin.
/// Its local coordinates then match the bitmap at every zoom.
struct LabelPaper: View {
    let page: Bitmap
    let printed: Bitmap?
    let zoom: Int
    let dieCut: Bool
    @Binding var hover: (x: Int, y: Int)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: dieCut ? CGFloat(dotsPerMM * zoom) : 0)
        DotsImage(bitmap: page, printed: printed, pointsPerDot: CGFloat(zoom))
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    guard p.x >= 0, p.y >= 0 else { hover = nil; return }
                    let x = Int(p.x) / max(1, zoom), y = Int(p.y) / max(1, zoom)
                    hover = x < page.width && y < page.height ? (x, y) : nil
                case .ended: hover = nil
                }
            }
            .padding(CGFloat(2 * zoom))
            .background(Color.white)
            .clipShape(shape)
            .overlay(shape.strokeBorder(Color.black.opacity(0.15), lineWidth: 1))
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
    }
}

/// Opt-in edits for an imported image (#26, ADR 0003). Off by default: an
/// import prints 1:1 unless one of these is switched on.
struct EditsBar: View {
    @EnvironmentObject var m: AppModel
    let item: QueueItem
    @State private var showEdits = false

    var body: some View {
        let base = item.original ?? item.image
        let cropH = item.edits.crop ? (ImageTools.inkBounds(base)?.h ?? base.height) : base.height
        let fit = ImageTools.fitScale(height: cropH)
        HStack(spacing: 10) {
            Button { showEdits.toggle() } label: { Label("Adjust Image", systemImage: "slider.horizontal.3") }
                .popover(isPresented: $showEdits) {
                    Form {
                        Toggle("Crop to ink", isOn: bind(\.crop)).help("Trim blank edges")
                        Toggle("Thicken", isOn: bind(\.dilate)).help("Grow ink by one dot")
                        Toggle("Invert", isOn: bind(\.invert)).help("White on black")
                        Picker("Scale", selection: bind(\.scale)) {
                            ForEach(1...4, id: \.self) { n in Text("\(n)×").tag(n) }
                        }.pickerStyle(.segmented)
                        if fit > 1 && item.edits.scale != fit {
                            Button("Fit height (\(fit)×)") {
                                var edits = item.edits
                                edits.scale = fit
                                m.setEdits(edits, for: item.id)
                            }
                        }
                    }
                    .padding(16).frame(width: 280)
                }
            if !item.edits.isIdentity {
                Text("\(base.width) × \(base.height) → \(item.image.width) × \(item.image.height) dots")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button("Reset") { m.setEdits(ImageEdits(), for: item.id) }
                    .help("Reset image adjustments")
            }
        }
    }

    func bind<T>(_ k: WritableKeyPath<ImageEdits, T>) -> Binding<T> {
        Binding(get: { item.edits[keyPath: k] }, set: { v in var e = item.edits; e[keyPath: k] = v; m.setEdits(e, for: item.id) })
    }
}

struct BatchResultBanner: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if let outcome = m.batchOutcome {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: outcome.result == .completed ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(outcome.result == .completed ? Color.secondary : Color.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(outcome.title).font(.callout.weight(.semibold))
                    if let detail = outcome.detail {
                        Text(detail).font(.callout).foregroundStyle(.secondary)
                    }
                    if let reminder = m.reminderNotice {
                        Text(reminder).font(.callout).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                Button { m.dismissBatchOutcome() } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss batch result")
                .help("Dismiss batch result")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SettingsBar: View {
    @EnvironmentObject var m: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var confirmCropping = false
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !m.busy { BatchResultBanner() }
            if let prompt = m.cutPrompt {
                VStack(alignment: .leading, spacing: 2) {
                    if let seconds = prompt.secondsRemaining {
                        Text("Cut now · \(seconds) s remaining").font(.headline.monospacedDigit())
                    } else if prompt.isCountdownPaused {
                        Text("Countdown paused · Cut the label").font(.headline)
                    } else {
                        Text("Cut the printed label").font(.headline)
                    }
                    Text("Next label: \(prompt.nextName)").lineLimit(1).help(prompt.nextName)
                }
            }
            HStack(spacing: 10) {
                if !m.busy && !m.showingPrinted {
                    Button { showSettings.toggle() } label: {
                        Label("Print Settings", systemImage: "slider.horizontal.3")
                    }
                    .popover(isPresented: $showSettings) {
                        PrintSettingsForm().padding(16).frame(width: 310)
                    }
                    Divider().frame(height: 16)
                    CutModeControls(mode: Binding(get: { m.cutMode }, set: { m.cutMode = $0 }),
                                    interval: Binding(get: { m.cutIntervalSeconds }, set: { m.cutIntervalSeconds = $0 }))
                }
                Spacer()
                if m.busy {
                    if m.progress.total > 0 {
                        ProgressView(value: Double(m.progress.done), total: Double(m.progress.total))
                            .frame(width: 120)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: m.progress.done)
                        Text("\(m.progress.done)/\(m.progress.total)")
                    } else {
                        ProgressView().controlSize(.small)
                        Text("Printing…")
                    }
                    if m.cutBatchActive {
                        if let prompt = m.cutPrompt {
                            if prompt.timedInterval == nil {
                                Button("Print Next Label") { m.printNextLabel(after: prompt.id) }
                                    .buttonStyle(.borderedProminent)
                            } else if prompt.isCountdownPaused {
                                Button("Resume Countdown") { m.resumeCutCountdown(after: prompt.id) }
                                    .buttonStyle(.borderedProminent)
                            } else {
                                Button("Pause Countdown") { m.pauseCutCountdown(after: prompt.id) }
                            }
                        }
                        Button(m.pauseRequested ? "Stopping…" : "End Batch") { m.pause() }
                            .disabled(m.pauseRequested)
                            .help("Keep the remaining copies in the queue and finish the current label, if printing.")
                    } else if m.progress.total > 0 {
                        Button(m.pauseRequested ? "Pausing…" : "Pause") { m.pause() }.disabled(m.pauseRequested)
                        Button("Cancel") { m.cancel() }
                    }
                } else if m.showingPrinted {
                    Button("Review Queue") { m.showPrinted(false) }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Print \(m.estimate.labels)") {
                        if m.pending.contains(where: m.cropsImportedImage) {
                            confirmCropping = true
                        } else {
                            m.printAll()
                        }
                    }
                        .keyboardShortcut("p")
                        .buttonStyle(.borderedProminent)
                        .disabled(!m.connected || m.servicingPrinter || m.pending.isEmpty || m.queueStockProblem != nil)
                }
            }
        }
        .padding(10)
        .alert("Print cropped artwork?", isPresented: $confirmCropping) {
            Button("Review Queue", role: .cancel) {
                m.selection = m.pending.first(where: m.cropsImportedImage)?.id
            }
            Button("Print at Native Size") { m.printAll() }
        } message: {
            Text("At least one image extends beyond the selected length or printable height. Review its preview to adjust the length or fit the artwork before printing.")
        }
    }

}

struct PrintSettingsForm: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Form {
            Picker("Selected tape", selection: Binding(get: { m.tapeKind }, set: { m.tapeKind = $0 })) {
                Text("15 mm continuous").tag(TapeKind.continuous)
                Text("Die-cut").tag(TapeKind.dieCut)
            }
            Toggle("Length from image", isOn: $m.autoLength)
            Stepper("Length \(m.labelLengthMM) mm", value: $m.labelLengthMM, in: 10...200)
                .disabled(m.autoLength)
            StockPresetPicker()
            Stepper("Density \(m.density)", value: $m.density, in: m.profile.densityRange)
            Stepper("Default copies \(m.copies)", value: $m.copies, in: 1...99)
            Stepper("Threshold \(m.threshold)", value: $m.threshold, in: 1...254, step: 8) { _ in m.reloadThreshold() }
            PrintCuePicker()
        }
        .monospacedDigit()
        .disabled(m.busy || m.servicingPrinter)
    }
}

struct DebugPanel: View {
    @EnvironmentObject var m: AppModel
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Unverified protocol settings").font(.headline)
                Picker("Profile", selection: Binding(get: { m.profile }, set: { m.profile = $0 })) {
                    Text("E-series (marco308 / supvan-cups)").tag(ProtocolProfile.eSeries)
                    Text("G15 (vendor app via khromov)").tag(ProtocolProfile.g15)
                }
                Text(m.profile == .eSeries
                     ? "Density in byte 12 of the first buffer, page register NODU 4, all 96 rows, 1-dot margins."
                     : "Density in page register bits 2-5, material 1, middle 88 rows, 2 mm trimmed at each end.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let t = m.tape { Text("Tape raw type \(t.rawType), id \(t.labelId), uuid \(t.uuid)").font(.caption.monospaced()) }
                if let s = m.status { Text("Status \(hex(Array(s.raw.prefix(26)), separator: " "))").font(.caption2.monospaced()).textSelection(.enabled) }
                Button("Open log folder") { NSWorkspace.shared.open(FrameLogFile.defaultDirectory) }
                Text(m.log.url.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
            }.frame(width: 320)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(m.logLines.enumerated()), id: \.offset) { i, l in
                            Text(l).font(.caption2.monospaced()).lineLimit(1).id(i)
                        }
                    }
                }
                .onChange(of: m.logLines.count) { _, n in proxy.scrollTo(n - 1) }
            }
            .textSelection(.enabled)
        }
        .padding(10)
    }
}
#endif
