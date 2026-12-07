#if os(macOS)
import AppKit
import os
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

struct QueueItem: Identifiable {
    enum State: Equatable { case ready, printing, done, failed(String) }
    let id = UUID()
    let url: URL
    var image: Bitmap
    var warnings: [String]
    var state: State = .ready
    /// Made in the designer, not loaded from a file: kept when the threshold changes.
    var designed = false
    /// Label length the item was designed for; nil uses the app's length setting.
    var lengthMM: Int?
    var requiredTape: TapeKind?
    /// Opt-in edits (ADR 0003) and the thresholded bitmap they apply to.
    var edits = ImageEdits()
    var original: Bitmap?
    /// Copies of this item; nil uses the app's copies setting.
    var copies: Int?
    /// Left in the queue but not printed.
    var skip = false
    var batchName: String?
    var printedPage: PrintedPage?
    /// Opt-in expiry reminder from a Date layer; scheduled once the print is confirmed.
    var reminder: ExpiryReminderRequest?
    var copyReview: CopyReview?
    /// Opt-in private label: stays in memory only, never enters queue.json, history.json, reminders, or frame payload logs.
    var sensitive = false
    var displayName: String { sensitive ? SensitiveLabel.redactedDisplayName : (batchName ?? url.lastPathComponent) }

    /// Queue jobs send one laid-out page per row. Keep that page for later repeats.
    func historyLabel(page: Bitmap, lengthMM: Int, tape: TapeKind) -> SavedLabel {
        SavedLabel(path: url.path, name: displayName, dots: page, lengthMM: lengthMM, requiredTape: tape, reminder: reminder)
    }
}

struct BatchOutcome: Equatable {
    enum Result: Equatable {
        case completed
        case stopped(before: String)
        case blocked(label: String, reason: String)
        case unconfirmed(label: String, reason: String)
    }

    let result: Result
    let finished: Int
    let total: Int
    let checkedEachCopy: Bool
    let simulated: Bool
    var sampleName: String?

    var title: String {
        switch result {
        case .completed:
            if let sampleName { return "\(simulated ? "Simulated" : "Printed") one sample of “\(sampleName)”" }
            let count = "\(finished) \(finished == 1 ? "label" : "labels")"
            if simulated { return "Simulated \(count)" }
            return checkedEachCopy ? "Printed \(count)" : "Sent \(count) to the printer"
        case .stopped(let label), .blocked(let label, _): return "Stopped before “\(label)”"
        case .unconfirmed(let label, _): return "Print unconfirmed for “\(label)”"
        }
    }

    var reason: String? {
        switch result {
        case .blocked(_, let reason), .unconfirmed(_, let reason): return reason
        case .completed, .stopped: return nil
        }
    }

    var detail: String? {
        if result == .completed {
            return sampleName == nil ? nil : "Check the sample. Choose Print in the queue when you’re ready for the remaining labels."
        }
        var parts = ["\(finished) of \(total) \(checkedEachCopy ? "confirmed" : "recorded complete")."]
        if let reason, let last = reason.last {
            parts.append(".!?".contains(last) ? reason : reason + ".")
        }
        if case .unconfirmed = result {
            parts.append("Check the last label and tape before retrying.")
        } else {
            parts.append("Remaining copies are queued.")
        }
        return parts.joined(separator: " ")
    }
}

@MainActor
final class AppModel: ObservableObject {
    // Remembered settings.
    @AppStorage("tape") var tapeRaw = TapeKind.continuous.rawValue
    @AppStorage("labelLengthMM") var labelLengthMM = 50
    @AppStorage("autoLength") var autoLength = true
    @AppStorage("density") var density = 5
    @AppStorage("copies") var copies = 1
    @AppStorage("threshold") var threshold = 144
    @AppStorage("profile") var profileRaw = ProtocolProfile.eSeries.rawValue
    @AppStorage("lastPrinterID") var lastPrinterID = ""
    @AppStorage("lastFolder") var lastFolder = ""
    @AppStorage("zoom") var zoom = 3
    @AppStorage("simulate") var simulate = false
    /// Measured print speed, mm of tape per second; 0 until a print has been timed.
    @AppStorage("mmPerSecond") var mmPerSecond = 0.0
    @Published var pauseRequested = false
    @AppStorage("cutMode") private var cutModeRaw = ""
    @AppStorage("cutIntervalSeconds") private var storedCutInterval = CutMode.defaultInterval
    @AppStorage("cutBetweenLabels") private var legacyManualCuts = false

    var cutMode: CutMode {
        get { CutMode(rawValue: cutModeRaw) ?? (legacyManualCuts ? .manual : .continuous) }
        set {
            objectWillChange.send()
            cutModeRaw = newValue.rawValue
        }
    }

    var cutIntervalSeconds: Int {
        get { CutMode.validInterval(storedCutInterval) }
        set {
            objectWillChange.send()
            storedCutInterval = CutMode.validInterval(newValue)
        }
    }

    struct CutPrompt: Identifiable {
        let id = UUID()
        let nextName: String
        let timedInterval: Int?
        var secondsRemaining: Int?
        var isCountdownPaused: Bool { timedInterval != nil && secondsRemaining == nil }
    }
    @AppStorage("printCueMode") private var cueModeRaw = PrintCueMode.off.rawValue

    /// Opt-in sounds for hands-free printing. Off unless the operator chooses otherwise.
    var cueMode: PrintCueMode {
        get { PrintCueMode(rawValue: cueModeRaw) ?? .off }
        set {
            objectWillChange.send()
            cueModeRaw = newValue.rawValue
            if newValue == .off { stopCues() }
        }
    }

    /// Plays chimes and speech. Silent unless the app supplies a real output.
    let cueOutput: any PrintCueOutput
    /// Cues are valid only for the batch that owns this token. Pause, cancel and
    /// disconnect clear it, so nothing sounds after the operator stops the batch.
    private var cueBatch: UUID?

    private func emitCue(_ event: PrintCueEvent, batch: UUID) {
        guard cueBatch == batch, !Task.isCancelled, let cue = PrintCueMapper.cue(for: event, mode: cueMode) else { return }
        cueOutput.play(cue)
    }

    func stopCues() {
        cueBatch = nil
        cueOutput.stop()
    }

    // Stock presets (#24), expiry reminders (#21). Logic lives in AppModel+StockAndReminders.swift.
    @Published var proofSubstrate: PaperSubstrate = .whiteTape {
        didSet { if persist { printDefaults.set(proofSubstrate.rawValue, forKey: "proofSubstrate") } }
    }
    @Published var stockPresets = StockPresetBook()
    // Tape drawer: named rolls, their balances, cost and notes. Logic lives in AppModel+StockDrawer.swift.
    @Published var stockDrawer = StockDrawer()
    @Published var drawerError: String?
    @Published var drawerNotice: String?
    @Published var drawerWarnings: [String] = []
    @Published var drawerUnknownChip: String?
    @Published var activeStockPresetID: UUID?
    @Published var stockPresetNotice: String?
    @Published var stockPresetError: String?
    var lastPresetRoll: String?
    let reminderClient: any ReminderNotificationClient
    @Published var reminderLedger = ReminderLedger()
    @Published var reminderNotice: String?
    /// Set by a notification click; History consumes it and selects the row.
    @Published var historyFocus: HistoryLabel.ID?
    var reminderWork: Task<Void, Never>?
    /// Simulator prints are never real labels, so they schedule no reminders.
    /// Tests that drive the simulator with a mock client switch this on.
    var remindersIncludeSimulator = false

    @Published private(set) var cutPrompt: CutPrompt?
    @Published private(set) var cutBatchActive = false
    private var cutConfirmation: CheckedContinuation<Bool, Never>?
    private var cutCountdown: Task<Void, Never>?

    @Published var queue: [QueueItem] = [] {
        didSet {
            if let selection, !visibleQueue.contains(where: { $0.id == selection }) {
                self.selection = preferredVisibleID
            }
            if restored { saveQueue() }
        }
    }
    @Published private(set) var showingPrinted = false
    var visibleQueue: [QueueItem] { queue.filter { ($0.state == .done) == showingPrinted } }
    private var preferredVisibleID: QueueItem.ID? {
        let rows = visibleQueue
        return rows.first(where: { !$0.skip })?.id ?? rows.first?.id
    }

    func showPrinted(_ printed: Bool) {
        guard showingPrinted != printed else { return }
        showingPrinted = printed
        selection = preferredVisibleID
    }

    func moveVisibleItems(from offsets: IndexSet, to destination: Int) {
        guard !busy else { return }
        var visible = visibleQueue
        visible.move(fromOffsets: offsets, toOffset: destination)
        var reordered = queue
        let slots = queue.indices.filter { (queue[$0].state == .done) == showingPrinted }
        for (slot, item) in zip(slots, visible) { reordered[slot] = item }
        queue = reordered
    }
    @Published var history: [PrintBatch] = []
    private var restored = false
    let store: QueueStore
    @Published private(set) var printUsage = PrintUsage()
    @Published private(set) var usageError: String?
    private var unsavedUsage: [(inout PrintUsage) -> Void] = []
    private var usageStore: PrintUsageStore { PrintUsageStore(directory: store.directory) }

    /// Bind to the live transport. The remembered printer and Simulator setting may change.
    var usagePrinter: UUID? {
        guard connected else { return nil }
        // Tests stand a physical printer's Bluetooth identity in front of a simulated transport. Never set in the app.
        if let usagePrinterForTesting { return usagePrinterForTesting }
        guard !simulatedConnection else { return nil }
        return bluetoothDetails?.identifier
    }
    var usagePrinterForTesting: UUID?

    private var alignments: PrinterAlignmentStore

    var alignmentTarget: AlignmentTarget? {
        guard connected, profile == .g15 else { return nil }
        return simulatedConnection ? .simulator : usagePrinter.map(AlignmentTarget.printer)
    }

    var alignment: PrinterAlignment {
        get { alignmentTarget.map { alignments[$0] } ?? PrinterAlignment() }
        set {
            guard let target = alignmentTarget, !busy, !servicingPrinter else { return }
            objectWillChange.send()
            alignments[target] = newValue
        }
    }

    private func printJob(for bitmap: Bitmap, layout: LabelLayout, copies: Int, density: Int, tape: TapeKind,
                          sensitive: Bool = false) -> PrintJob {
        let adjustment = alignment
        return PrintJob(pages: [layout.page(for: bitmap)], copies: copies, density: density,
                        tape: tape, labelLengthMM: layout.labelLengthMM,
                        offsetX: adjustment.enabled ? adjustment.horizontal : 0,
                        offsetY: adjustment.enabled ? adjustment.vertical : 0,
                        sensitive: sensitive)
    }

    var usageRoll: UsageRoll? {
        guard usagePrinter != nil, !tapeNeedsRecheck else { return nil }
        return UsageRoll(kind: tape?.kind ?? tapeKind, tag: tape?.uuid)
    }

    func setRollRemaining(_ amount: Int) {
        guard persist, !busy, !servicingPrinter, let printer = usagePrinter, let roll = usageRoll else { return }
        // A named drawer roll records the correction in its own history, in the same locked step.
        if let named = stockDrawer.loadedRoll(on: printer), named.usageRoll == roll {
            if !correctDrawerRoll(named.id, to: amount, basis: .unstated) { usageError = drawerError }
            return
        }
        saveUsage { $0.setRemaining(amount, for: roll, printer: printer) }
    }

    /// Take a ledger value written by a drawer transaction, which has just read the file under its lock.
    func adoptUsage(_ usage: PrintUsage) {
        if usage != printUsage { printUsage = usage }
        if usageError != nil { usageError = nil }
    }

    private enum UsageRefreshError: LocalizedError {
        case missingConfirmations

        var errorDescription: String? {
            "The shared usage file is missing or older than the last known counts."
        }
    }

    private func checkUsage(_ latest: PrintUsage) throws {
        guard latest.containsConfirmations(from: printUsage),
              latest != PrintUsage() || printUsage == PrintUsage() else { throw UsageRefreshError.missingConfirmations }
    }

    /// Activation, navigation and explicit refresh read the shared ledger. Only pending edits need a write.
    func refreshPrintUsage() {
        guard persist else { return }
        do {
            let latest: PrintUsage
            if unsavedUsage.isEmpty {
                latest = try usageStore.load()
                try checkUsage(latest)
            } else {
                latest = try usageStore.update { usage in
                    try checkUsage(usage)
                    for update in unsavedUsage { update(&usage) }
                }
                unsavedUsage.removeAll()
            }
            if latest != printUsage { printUsage = latest }
            if usageError != nil { usageError = nil }
        } catch {
            let action = unsavedUsage.isEmpty ? "refresh" : "save"
            usageError = "Could not \(action) print usage. \(error.localizedDescription)"
        }
    }

    private func saveUsage(_ change: @escaping (inout PrintUsage) -> Void) {
        unsavedUsage.append(change)
        refreshPrintUsage()
    }

    func recordUsage(printer: UUID?, roll: UsageRoll, run: UUID, completed: Int, lengthMM: Int) {
        guard persist, let printer else { return }
        saveUsage { $0.record(printer: printer, roll: roll, run: run, completed: completed, lengthMM: lengthMM) }
    }
    @Published var selection: QueueItem.ID? {
        didSet {
            guard let item = queue.first(where: { $0.id == selection }) else { return }
            let printed = item.state == .done
            if printed != showingPrinted { showingPrinted = printed }
        }
    }
    @Published var artworkRequest: ArtworkRequest?
    @Published var captureTrayRequest: CaptureTrayRequest?
    @Published var found: [DiscoveredPrinter] = []
    @Published var connected = false
    @Published var connecting = false
    @Published var printerName: String?
    @Published var status: PrinterStatus?
    @Published private(set) var tape: TapeInfo?
    @Published private(set) var tapeNeedsRecheck = false
    @Published private(set) var recheckingTape = false
    @Published private(set) var feedingTape = false
    var servicingPrinter: Bool { recheckingTape || feedingTape }
    @Published var model: String?
    @Published private(set) var firmware: Int?
    @Published private(set) var bluetoothDetails: BluetoothDetails?
    @Published private(set) var protocolReplies: [UInt8: [UInt8]] = [:]
    @Published private(set) var statusReadAt: Date?
    @Published private(set) var simulatedConnection = false
    @Published private(set) var inspectedBluetooth = false
    private var sessionReplies: OSAllocatedUnfairLock<[UInt8: [UInt8]]>?
    private var connectionToken = UUID()
    @Published var busy = false
    @Published var progress: (done: Int, total: Int) = (0, 0)
    @Published private(set) var batchOutcome: BatchOutcome?
    // A failed write can still reach the printer. Count attempted starts at the
    // channel boundary so preflight and encoding errors can be identified safely.
    private let printStarts = OSAllocatedUnfairLock(initialState: 0)
    @Published var message: String?
    @Published var logLines: [String] = []

    // Printer Doctor local observation state (AppModel+PrinterDoctor.swift).
    @Published var bluetoothPermission: BluetoothPermissionState = .unknown
    @Published var bluetoothPower: BluetoothPowerState = .unknown
    @Published var hasScannedForPrinters = false
    @Published var recentErrorCategory: PrinterErrorCategory = .none
    @Published var recentErrorHistory: [PrinterErrorCategory] = []
    @Published var rejectedHardware: ObservedHardware?
    var bluetoothPermissionOverride: BluetoothPermissionState?
    var bluetoothPowerOverride: BluetoothPowerState?
    var doctorNowOverride: Date?
    var bluetoothPowerObserver: BluetoothPowerObserver?

    let log: FrameLogFile
    var ble: BLETransport?
    private var driver: E11Driver?
    private var printTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    var statusPollIntervalNanoseconds: UInt64 = 15_000_000_000

    // MARK: Local Bluetooth handover & cached read-only telemetry
    let handover: PrinterHandoverCoordinator
    private let printDefaults: UserDefaults
    private var printerLease: PrinterLease?
    private var lastSimulatorForHandover: SimulatedPrinter?
    private var pendingHandoverYield = false
    private var yieldingForHandover = false
    @Published var autoYieldForLocalMCP = true
    @Published private(set) var yieldedForHandover = false
    @Published private(set) var handoverStatusMessage: String?
    @Published private(set) var cachedTelemetry: PrinterTelemetry?

    // MARK: Paired local Mac bridge (outbound loopback client + explicit approval gate)
    let bridgeCredentialStore: BridgeCredentialStore
    let bridgeJournalStore: BridgeJournalStore
    private let bridgeNow: @Sendable () -> Date
    private var bridgeService: LocalBridgeService?
    private var bridgePollTask: Task<Void, Never>?
    @Published var bridgeURLText = ""
    @Published private(set) var bridgeConfigured = false
    @Published private(set) var bridgePollingEnabled = false
    @Published private(set) var bridgeBusy = false
    @Published private(set) var bridgeTickets: [BridgeTicket] = []
    @Published private(set) var bridgeRejected: [BridgeRejectedTicket] = []
    @Published private(set) var bridgeUnsettledReceipts: [BridgeJournalEntry] = []
    @Published private(set) var bridgeUncertainClaims: [BridgeJournalEntry] = []
    @Published private(set) var bridgeLastPolledAt: Date?
    @Published private(set) var linkedProofID: UUID?
    @Published private(set) var bridgeStatusMessage: String?
    @Published private(set) var bridgeError: String?

    var tapeKind: TapeKind {
        get { TapeKind(rawValue: tapeRaw) ?? .continuous }
        set {
            guard tapeRaw != newValue.rawValue else { return }
            objectWillChange.send()
            tapeRaw = newValue.rawValue
        }
    }

    var stock: TapePreflight {
        TapePreflight(selected: tapeKind, detected: tape?.kind, needsRecheck: tapeNeedsRecheck)
    }

    var queueStockProblem: String? { stockProblem(for: pending) }

    private func stockProblem(for items: [QueueItem]) -> String? {
        let stock = self.stock
        for item in items {
            if let problem = stock.problem(for: item.requiredTape) {
                let title = item.sensitive ? item.displayName : item.url.lastPathComponent
                return "\(title) — \(problem)"
            }
        }
        return nil
    }

    var profile: ProtocolProfile {
        get { ProtocolProfile(rawValue: profileRaw) ?? .eSeries }
        set {
            guard !busy, !servicingPrinter, profile != newValue else { return }
            objectWillChange.send()
            profileRaw = newValue.rawValue
            driver?.profile = newValue
            density = min(density, newValue.densityRange.upperBound)
        }
    }

    /// `persist: false` (snapshots) neither reads nor writes the saved queue and history.
    let persist: Bool
    /// Where a `persist: false` model keeps handover and bridge journal files. Deleted with the model,
    /// so tests and snapshot runs leave nothing in the temporary directory.
    private let ephemeralDirectory: URL?

    deinit {
        if let ephemeralDirectory { try? FileManager.default.removeItem(at: ephemeralDirectory) }
    }
    /// Use the simulated printer without touching the remembered Simulator setting.
    var forceSimulator = false
    /// Whether this app's shared frame logging path can redact sensitive payloads at source.
    /// Default true because `FrameChannel` redacts data frames before invoking `FrameLogFile`.
    var canRedactFramePayloads = true

    init(persist: Bool = true, log: FrameLogFile = FrameLogFile(),
         store: QueueStore = QueueStore(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SupvanMac", isDirectory: true)),
         printDefaults: UserDefaults = .standard,
         cueOutput: (any PrintCueOutput)? = nil,
         reminderClient: (any ReminderNotificationClient)? = nil,
         handover: PrinterHandoverCoordinator? = nil,
         bridgeCredentialStore: BridgeCredentialStore? = nil,
         bridgeJournalStore: BridgeJournalStore? = nil,
         bridgeNow: @escaping @Sendable () -> Date = { Date() }) {
        _profileRaw = AppStorage(wrappedValue: ProtocolProfile.eSeries.rawValue, "profile", store: printDefaults)
        _density = AppStorage(wrappedValue: 5, "density", store: printDefaults)
        _cutModeRaw = AppStorage(wrappedValue: "", "cutMode", store: printDefaults)
        _storedCutInterval = AppStorage(wrappedValue: CutMode.defaultInterval, "cutIntervalSeconds", store: printDefaults)
        _legacyManualCuts = AppStorage(wrappedValue: false, "cutBetweenLabels", store: printDefaults)
        _cueModeRaw = AppStorage(wrappedValue: PrintCueMode.off.rawValue, "printCueMode", store: printDefaults)
        let realServices = persist && !RuntimeEnvironment.isTesting
        self.cueOutput = cueOutput ?? (realServices ? SystemCueOutput() : SilentCueOutput())
        self.reminderClient = reminderClient ?? (realServices ? SystemReminderClient() : DisabledReminderClient())
        self.alignments = PrinterAlignmentStore(defaults: persist ? printDefaults : nil)
        self.store = store
        self.log = log
        self.persist = persist
        self.printDefaults = printDefaults
        self.bridgeNow = bridgeNow
        let ephemeralDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-ephemeral-\(UUID().uuidString)", isDirectory: true)
        self.ephemeralDirectory = persist ? nil : ephemeralDir
        self.handover = handover ?? PrinterHandoverCoordinator(directory: persist ? store.directory : ephemeralDir)
        self.bridgeCredentialStore = bridgeCredentialStore ?? (persist ? KeychainBridgeCredentialStore() : InMemoryBridgeCredentialStore())
        self.bridgeJournalStore = bridgeJournalStore ?? BridgeJournalStore(directory: persist ? store.directory : ephemeralDir)
        defer { restored = persist }
        refreshBluetoothState()
        if persist {
            refreshPrintUsage()
            refreshStockDrawer()
            history = store.loadHistory()
            restore(store.loadQueue(), asDone: true)
            cachedTelemetry = self.handover.telemetryStore.load()
            restoreSavedBridgePairingIfPresent()
            proofSubstrate = printDefaults.string(forKey: "proofSubstrate").flatMap(PaperSubstrate.init(rawValue:)) ?? .whiteTape
            loadStockPresets()
            refreshReminders()
            reminderScheduler.prune()
        }
        self.handover.registerHolder(
            onYieldRequest: { [weak self] _ in
                await self?.handleHandoverRequested()
            },
            onHandoverReleased: { [weak self] in
                await self?.handleHandoverReleased()
            }
        )
        log.onLine = { [weak self] line in
            Task { @MainActor in
                guard let self else { return }
                self.logLines.append(line)
                if self.logLines.count > 500 { self.logLines.removeFirst(self.logLines.count - 500) }
            }
        }
    }

    func length(for image: Bitmap) -> Int {
        autoLength ? LabelLayout.lengthMM(forWidth: image.width) : labelLengthMM
    }

    func layout(for item: QueueItem) -> LabelLayout {
        LabelLayout(labelLengthMM: item.lengthMM ?? length(for: item.image), profile: profile)
    }

    func cropsImportedImage(_ item: QueueItem) -> Bool {
        !item.designed && (item.image.height > profile.inkRows || item.image.width > layout(for: item).canvasWidth)
    }

    // MARK: Files

    func add(urls: [URL]) {
        var files: [URL] = []
        for u in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                lastFolder = u.path
                files += (try? ImageLoader.files(in: u)) ?? []
            } else if ImageLoader.imageExtensions.contains(u.pathExtension.lowercased()) {
                lastFolder = u.deletingLastPathComponent().path
                files.append(u)
            }
        }
        var imported: [QueueItem] = []
        for f in files {
            do {
                let l = try ImageLoader.load(f, threshold: UInt8(clamping: threshold))
                imported.append(QueueItem(url: f, image: l.bitmap, warnings: l.warnings))
            } catch {
                message = "\(error)"
            }
        }
        if let first = imported.first {
            queue.append(contentsOf: imported)
            selection = first.id
        }
    }

    func reloadThreshold() {
        guard !busy else { return }
        // Recompute only the image. A threshold edit must preserve each copy's
        // print state, position, edits and remaining count, even for repeated paths.
        var updated = queue
        for i in updated.indices where !updated[i].designed {
            do {
                let loaded = try ImageLoader.load(updated[i].url, threshold: UInt8(clamping: threshold))
                let edits = updated[i].edits
                updated[i].original = edits.isIdentity ? nil : loaded.bitmap
                updated[i].image = edits.isIdentity ? loaded.bitmap : edits.apply(loaded.bitmap)
                updated[i].warnings = ImageLoader.warnings(for: updated[i].image)
            } catch {
                message = "Could not update \(updated[i].displayName). \(error)"
                return
            }
        }
        queue = updated
    }

    /// Apply opt-in edits to an imported item; ImageEdits() puts it back as loaded.
    func setEdits(_ e: ImageEdits, for id: QueueItem.ID) {
        if let i = queue.firstIndex(where: { $0.id == id }) { setEdits(e, at: i) }
    }

    private func setEdits(_ e: ImageEdits, at i: Int) {
        let base = queue[i].original ?? queue[i].image
        queue[i].original = base
        queue[i].edits = e
        queue[i].image = e.apply(base)
        queue[i].warnings = ImageLoader.warnings(for: queue[i].image)
    }

    /// Paste: image data becomes a queue item, text becomes a Quick Label.
    func paste() {
        let pb = NSPasteboard.general
        for (type, ext) in [(NSPasteboard.PasteboardType.png, "png"), (.tiff, "tiff")] {
            guard let data = pb.data(forType: type) else { continue }
            // Written as the clipboard holds it, then loaded like any file: same threshold, no resampling.
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SupvanMac/Pasted", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd'T'HHmmss"
            let url = dir.appendingPathComponent("pasted-\(f.string(from: Date()))-\(queue.count + 1).\(ext)")
            do { try data.write(to: url) } catch { message = "\(error)"; return }
            add(urls: [url])
            selection = queue.last?.id
            return
        }
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            let normalized = QuickLabel.normalizedText(String(text.prefix(QuickLabel.maxCharacters)))
            let t = QuickLabel.template(normalized)
            do {
                let r = try Renderer.render(t)
                let labelName = normalized.replacingOccurrences(of: "\n", with: " / ")
                queue.append(QueueItem(url: URL(fileURLWithPath: "/pasted/\(labelName.prefix(40))"), image: r.bitmap, warnings: r.warnings,
                                       designed: true, lengthMM: t.lengthMM, batchName: String(labelName.prefix(60))))
                selection = queue.last?.id
            } catch { message = "\(error)" }
            return
        }
        message = "Nothing to paste: copy an image or some text."
    }

    /// Explicit URL-to-QR paste: stages a QR + title label in the queue without printing,
    /// leaving existing queue rows and regular text paste untouched when input is not a URL.
    @discardableResult
    func pasteURLAsQR(_ rawText: String? = nil) -> Bool {
        let raw = rawText ?? NSPasteboard.general.string(forType: .string)
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              let template = QuickLabel.urlQRTemplate(for: trimmed) else {
            message = "Clipboard does not contain an http or https URL."
            return false
        }
        do {
            let r = try Renderer.render(template)
            queue.append(QueueItem(url: URL(fileURLWithPath: "/pasted-qr/\(template.name.prefix(40))"),
                                   image: r.bitmap, warnings: r.warnings, designed: true,
                                   lengthMM: template.lengthMM, requiredTape: template.tapeHint,
                                   batchName: template.name))
            selection = queue.last?.id
            message = nil
            return true
        } catch {
            message = "\(error)"
            return false
        }
    }

    /// Labels rendered by the designer go straight into the print queue.
    /// `reminders` lines up with `bitmaps` by position; a shorter or empty list means no reminders.
    func add(designed bitmaps: [(name: String, bitmap: Bitmap, warnings: [String], copies: Int?)], requiredTape: TapeKind? = nil,
             reminders: [ExpiryReminderRequest?] = [], sensitive: Bool = false, skipping sourceIDs: Set<UUID> = []) {
        let additions = bitmaps.enumerated().map { index, b in
            let url = sensitive
                ? URL(fileURLWithPath: "/private/\(UUID().uuidString.lowercased())")
                : URL(fileURLWithPath: "/designer/\(b.name)")
            return QueueItem(url: url, image: b.bitmap, warnings: b.warnings,
                             designed: true, lengthMM: LabelLayout.lengthMM(forWidth: b.bitmap.width),
                             requiredTape: requiredTape, copies: b.copies,
                             batchName: sensitive ? SensitiveLabel.redactedDisplayName : b.name,
                             reminder: sensitive ? nil : (reminders.indices.contains(index) ? reminders[index] : nil),
                             sensitive: sensitive)
        }
        if sourceIDs.isEmpty {
            queue.append(contentsOf: additions)
        } else {
            var updated = queue
            for index in updated.indices where sourceIDs.contains(updated[index].id) {
                updated[index].skip = true
            }
            updated.append(contentsOf: additions)
            queue = updated
        }
        selection = queue.last?.id
    }

    func add(rendered labels: [LabelBatch.Label], requiredTape: TapeKind?, sensitive: Bool = false, skipping sourceIDs: Set<UUID> = []) {
        add(designed: labels.map { ($0.name, $0.bitmap, $0.warnings, $0.copies) }, requiredTape: requiredTape,
            reminders: labels.map(\.reminder), sensitive: sensitive, skipping: sourceIDs)
    }

    func addTestPattern() {
        let b = TestPattern.borderAndGrid(lengthMM: 50)
        queue.append(QueueItem(url: URL(fileURLWithPath: "/test-pattern-50mm"), image: b, warnings: []))
        selection = queue.last?.id
    }

    func openArtworkPanel() {
        let panel = NSOpenPanel()
        panel.title = "Prepare Artwork"
        panel.prompt = "Prepare"
        panel.message = "Choose photos, illustrations or a folder of images."
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .tiff, .bmp, .gif]
        if !lastFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: lastFolder) }
        if panel.runModal() == .OK { artworkRequest = ArtworkRequest(urls: panel.urls) }
    }

    /// Keep the approved dots with the queue/history, even if the source later moves.
    func applyArtwork(_ proofs: [(file: ArtworkFile, dots: Bitmap)], replacing id: UUID?) {
        guard !busy, !proofs.isEmpty else { return }
        if let id {
            guard let i = queue.firstIndex(where: { $0.id == id }), proofs.count == 1 else {
                message = "The original image is no longer queued."
                return
            }
            let b = proofs[0].dots
            var item = queue[i]
            item.image = b
            item.original = nil
            item.edits = ImageEdits()
            item.designed = true
            item.lengthMM = LabelLayout.lengthMM(forWidth: b.width)
            item.state = .ready
            item.warnings = []
            queue[i] = item
            selection = id
        } else {
            let items = proofs.map { proof in
                QueueItem(url: proof.file.url, image: proof.dots, warnings: [], designed: true,
                          lengthMM: LabelLayout.lengthMM(forWidth: proof.dots.width), batchName: proof.file.relativePNG)
            }
            queue.append(contentsOf: items)
            selection = items.first?.id
        }
    }

    func openPanel() {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = true
        p.allowedContentTypes = [.png, .bmp, .gif, .tiff]
        if !lastFolder.isEmpty { p.directoryURL = URL(fileURLWithPath: lastFolder) }
        if p.runModal() == .OK { add(urls: p.urls) }
    }

    // MARK: Printer

    func scan() async {
        let b = ble ?? BLETransport()
        ble = b
        attachBluetoothStateObserver(to: b)
        hasScannedForPrinters = true
        rejectedHardware = nil
        message = "Scanning… close the phone app if it is connected."
        do {
            found = try await b.scan(seconds: 5)
            refreshBluetoothState()
            if found.isEmpty {
                recordDiagnosticErrorCategory(.deviceNotFound)
                message = "No printer found."
            } else {
                let observed = observedDiscoveredHardware
                if !observed.isEmpty && !observed.contains(where: { $0.qualification == .supported }) {
                    recordDiagnosticErrorCategory(.unsupportedHardware)
                } else {
                    recentErrorCategory = .none
                }
                message = nil
            }
        } catch {
            refreshBluetoothState()
            recordDiagnosticError(error)
            message = "\(error)"
        }
    }

    func connect(_ id: UUID? = nil, simulator: SimulatedPrinter? = nil) async {
        guard !connected, !connecting else { return }
        let token = UUID()
        connectionToken = token
        connecting = true
        rejectedHardware = nil
        defer { if connectionToken == token { connecting = false } }
        let lease: PrinterLease
        do {
            lease = try await handover.acquire(owner: "Supvan Print", reason: "interactive", timeout: 5)
        } catch {
            guard connectionToken == token else { return }
            message = "\(error)"
            return
        }
        guard connectionToken == token else { lease.release(); return }
        printerLease = lease
        yieldedForHandover = false
        handoverStatusMessage = nil
        let channel: FrameChannel
        if simulate || forceSimulator {
            let sim = simulator ?? SimulatedPrinter()
            lastSimulatorForHandover = sim
            channel = FrameChannel(transport: sim)
            printerName = "Simulated printer"
            simulatedConnection = true
        } else {
            lastSimulatorForHandover = nil
            let b = ble ?? BLETransport()
            ble = b
            attachBluetoothStateObserver(to: b)
            do {
                try await b.connect(to: id ?? UUID(uuidString: lastPrinterID), requiringFamily: .e11)
            } catch {
                guard connectionToken == token else { return }
                disconnect()
                refreshBluetoothState()
                recordDiagnosticError(error)
                message = "\(error)"
                return
            }
            guard connectionToken == token else { b.disconnect(); return }
            if let i = b.connectedID { lastPrinterID = i.uuidString }
            printerName = b.connectedName
            bluetoothDetails = b.connectionDetails
            b.onDisconnect = { [weak self] _ in Task { @MainActor in
                guard let self, self.connectionToken == token else { return }
                self.didDisconnect()
                self.recordDiagnosticErrorCategory(.disconnected)
            } }
            channel = FrameChannel(transport: b)
        }
        let startFrame = Frames.command(Cmd.startPrint)
        let replies = OSAllocatedUnfairLock(initialState: [UInt8: [UInt8]]())
        sessionReplies = replies
        channel.canRedactPayloadsAtSource = canRedactFramePayloads
        channel.logger = { [writeLog = log.logger, printStarts] direction, bytes, label in
            if direction == .rx, bytes.count > 7 {
                replies.withLock { $0[bytes[7]] = bytes }
            }
            if direction == .tx, bytes == startFrame {
                printStarts.withLock { $0 += 1 }
            }
            writeLog(direction, bytes, label)
        }
        let d = E11Driver(channel: channel, profile: profile)
        driver = d
        do {
            _ = try await d.handshake()
            let info = try await d.info()
            guard driver === d else { return }
            model = info.deviceName
            firmware = info.firmware
            updateStock(tape: info.tape, status: info.status)
            if let tape { tapeKind = tape.kind }
            connected = true
            autoApplyStockPreset()
            observeDrawerStock()
            clearDiagnosticErrorIfHealthy()
            message = nil
            refreshPrintUsage()
            publishTelemetry(connected: true, owner: "Supvan Print")
            startPolling()
        } catch {
            guard driver === d else { return }
            disconnect()
            recordDiagnosticError(error)
            message = "\(error)"
        }
    }

    func disconnect() {
        yieldedForHandover = false
        pendingHandoverYield = false
        pollTask?.cancel()
        ble?.disconnect()
        didDisconnect()
        recentErrorCategory = .none
        rejectedHardware = nil
    }

    private func didDisconnect(preservingYieldState: Bool = false) {
        // Not `pause()`: a dropped printer is a fault, and the batch still announces it.
        if cutBatchActive { pauseRequested = true; finishCutConfirmation(false) }
        lastPresetRoll = nil
        let lastPrinterName = printerName
        let lastModel = model
        let lastFirmware = firmware
        let lastTape = tape
        let lastStatus = status
        let wasSimulated = simulatedConnection
        connectionToken = UUID()
        connecting = false
        connected = false
        ble = nil
        recheckingTape = false
        feedingTape = false
        printerName = nil
        model = nil
        firmware = nil
        bluetoothDetails = nil
        drawerWarnings = []
        drawerUnknownChip = nil
        protocolReplies = [:]
        statusReadAt = nil
        sessionReplies = nil
        simulatedConnection = false
        inspectedBluetooth = false
        driver = nil
        status = nil
        tape = nil
        tapeNeedsRecheck = false
        pollTask?.cancel()
        if !preservingYieldState {
            yieldedForHandover = false
            pendingHandoverYield = false
        }
        if lastPrinterName != nil || lastStatus != nil || lastTape != nil {
            let snapshot = PrinterTelemetry(
                printerName: lastPrinterName,
                model: lastModel,
                firmware: lastFirmware,
                tape: lastTape.map(CachedTapeTelemetry.init),
                batteryLevel: lastStatus?.batteryLevel,
                batteryVolts: lastStatus?.batteryVolts,
                charging: lastStatus?.charging ?? false,
                errors: lastStatus?.errors ?? [],
                warnings: lastStatus?.displayWarnings ?? [],
                connected: false,
                owner: nil,
                source: wasSimulated ? "Supvan Print (simulator)" : "Supvan Print"
            )
            cachedTelemetry = snapshot
            try? handover.telemetryStore.save(snapshot)
        }
        printerLease?.release()
        printerLease = nil
    }

    private func publishTelemetry(connected: Bool, owner: String?) {
        let snapshot = PrinterTelemetry(
            printerName: printerName,
            model: model,
            firmware: firmware,
            tape: tape.map(CachedTapeTelemetry.init),
            batteryLevel: status?.batteryLevel,
            batteryVolts: status?.batteryVolts,
            charging: status?.charging ?? false,
            errors: status?.errors ?? [],
            warnings: status?.displayWarnings ?? [],
            connected: connected,
            owner: owner,
            source: simulatedConnection ? "Supvan Print (simulator)" : "Supvan Print"
        )
        cachedTelemetry = snapshot
        try? handover.telemetryStore.save(snapshot)
    }

    func refreshCachedTelemetry() {
        cachedTelemetry = handover.telemetryStore.load()
    }

    func handleHandoverRequested() async {
        guard autoYieldForLocalMCP, connected else { return }
        if busy || servicingPrinter || cutBatchActive || bridgeBusy {
            pendingHandoverYield = true
            handoverStatusMessage = "Local MCP requested the printer; Supvan Print will yield once the current job finishes."
            return
        }
        await yieldForHandoverNow()
    }

    private func yieldForHandoverNow(fromPollTask: Bool = false) async {
        guard connected, !busy, !servicingPrinter, !cutBatchActive, !bridgeBusy, !yieldingForHandover else { return }
        yieldingForHandover = true
        defer { yieldingForHandover = false }
        let activePoll = pollTask
        pollTask = nil
        activePoll?.cancel()
        if !fromPollTask {
            await activePoll?.value
        }
        guard connected, !busy, !servicingPrinter, !cutBatchActive, !bridgeBusy else { return }
        yieldedForHandover = true
        pendingHandoverYield = false
        handoverStatusMessage = "Yielded Bluetooth connection to local MCP client."
        ble?.disconnect()
        didDisconnect(preservingYieldState: true)
    }

    func handleHandoverReleased() async {
        refreshHistory()
        refreshPrintUsage()
        refreshCachedTelemetry()
        guard yieldedForHandover, !connected, !connecting, handover.pendingYieldRequest() == nil else { return }
        handoverStatusMessage = "Restoring printer connection after local MCP completed."
        await connect(simulator: simulatedConnection || forceSimulator || simulate ? lastSimulatorForHandover : nil)
        if connected {
            handoverStatusMessage = "Printer connection restored after local MCP handover."
        }
    }

    private func finishDeferredHandoverIfNeeded() {
        guard pendingHandoverYield else { return }
        Task { @MainActor [weak self] in
            guard let self, self.pendingHandoverYield else { return }
            if self.handover.pendingYieldRequest() != nil {
                await self.yieldForHandoverNow()
            } else {
                self.pendingHandoverYield = false
            }
        }
    }

    private func updateStatus(_ status: PrinterStatus?) {
        self.status = status
        statusReadAt = status == nil ? nil : Date()
        protocolReplies = sessionReplies?.withLock { $0 } ?? [:]
        if let status, status.coverOpen || status.noTape || status.tapeReadError {
            tape = nil
            tapeNeedsRecheck = true
            lastPresetRoll = nil
        }
        if let status, let category = PrinterErrorCategory.classify(status: status) {
            recordDiagnosticErrorCategory(category)
        } else if status != nil {
            clearDiagnosticErrorIfHealthy()
        }
        if connected {
            publishTelemetry(connected: true, owner: "Supvan Print")
        }
    }

    private func updateStock(tape: TapeInfo?, status: PrinterStatus?) {
        self.tape = tape
        tapeNeedsRecheck = false
        updateStatus(status)
        autoApplyStockPreset()
        observeDrawerStock()
    }

    func recheckTape(bluetooth scope: BluetoothReadScope? = nil) async {
        refreshPrintUsage()
        guard connected, let d = driver, !busy, !servicingPrinter else { return }
        recheckingTape = true
        let previousPoll = pollTask
        previousPoll?.cancel()
        defer {
            if driver === d {
                recheckingTape = false
                startPolling()
                finishDeferredHandoverIfNeeded()
            }
        }
        // The request/reply channel serves one command at a time.
        await previousPoll?.value
        guard driver === d else { return }
        do {
            let info = try await TapePreflight.read(using: d)
            guard driver === d else { return }
            updateStock(tape: info.tape, status: info.status)
            clearDiagnosticErrorIfHealthy()
            message = nil
        } catch {
            guard driver === d else { return }
            tape = nil
            tapeNeedsRecheck = true
            recordDiagnosticError(error)
            message = "Could not recheck tape. Check the roll and connection, then try again."
        }
        guard let scope, driver === d else { return }
        // G15Print.doPrint, khromov@fd7b53e: READ_DPI before printing. Only query on explicit refresh.
        _ = try? await d.channel.tryCommand(Cmd.readDPI, timeoutMs: 1000)
        guard driver === d else { return }
        protocolReplies = sessionReplies?.withLock { $0 } ?? [:]
        if !simulatedConnection, let ble {
            let inventory = await ble.inspectBluetooth(scope)
            guard driver === d else { return }
            bluetoothDetails = inventory
            inspectedBluetooth = true
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let interval = self?.statusPollIntervalNanoseconds ?? 15_000_000_000
                try? await Task.sleep(nanoseconds: interval)
                guard !Task.isCancelled, let self, !self.busy, let d = self.driver else { continue }
                if self.autoYieldForLocalMCP, self.handover.pendingYieldRequest() != nil {
                    await self.yieldForHandoverNow(fromPollTask: true)
                    return
                }
                if let s = try? await d.status(), !Task.isCancelled, self.driver === d { self.updateStatus(s) }
            }
        }
    }

    // MARK: Links, Services, opened files (#25)

    /// What the Quick Label panel shows; set by the panel, a link or the Services menu.
    @Published var quickText = ""
    @Published var quickIcon: String?
    @Published var quickQR: String?
    /// Opt-in private label mode for Quick Label; off by default and reset after printing.
    @Published var quickSensitive = false
    var templateLibrary: PersonalTemplateLibrary {
        PersonalTemplateLibrary(directory: store.directory.appendingPathComponent("Templates", isDirectory: true))
    }
    lazy var personalTemplates = PersonalTemplateStore(library: templateLibrary)

    // The document belongs to the application so switching pages or reopening
    // the main window retains typed fields, selection and undo history.
    lazy var designer = DesignerModel(
        templateLibrary: templateLibrary,
        onLibraryChanged: { [weak self] in self?.personalTemplates.refresh() }
    )
    /// Household catalogue (docs/HOUSEHOLD.md). Behaviour is in HouseholdModel.swift.
    lazy var household = HouseholdModel(
        store: HouseholdCatalogueStore(directory: store.directory), persist: persist,
        stage: { [weak self] name, bitmap, warnings, tape in
            self?.stageHouseholdLabel(name: name, bitmap: bitmap, warnings: warnings, tape: tape)
        },
        isQueued: { [weak self] id in self?.isPendingInQueue(id) ?? false })
    /// Label requests from a chosen folder, Shortcuts and opened files (docs/LABEL-REQUESTS.md). Behaviour is in RequestInboxModel.swift.
    lazy var requestInboxStore = RequestInboxStore(directory: persist ? store.directory
        : FileManager.default.temporaryDirectory.appendingPathComponent("supvan-requests-\(UUID().uuidString)", isDirectory: true))
    lazy var requestInbox = RequestInboxModel(
        inbox: RequestInbox(store: requestInboxStore), defaults: persist ? printDefaults : nil,
        stage: { [weak self] request, proof in self?.stageRequestedLabel(request, proof: proof) })
    @Published var showingRequestReview = false
    @Published var workspacePage: WorkspacePage = .queue
    /// The job sheet (export of staged and printed batches) is open as a sheet over the History page.
    @Published var jobSheetPresented = false
    @Published var pendingTemplate: String?
    /// The phone-capture sheet (docs/MOBILE-CAPTURE.md): open at its start page, or at a request file.
    @Published var phoneCapture: PhoneCaptureSheet?
    /// The Fill and Print Form or patch-strip sheet the workspace window is showing.
    @Published var formStationRoute: FormStationRoute?
    @Published private(set) var windowRequest: WindowRequest?
    @Published private(set) var helpRequest: HelpRequest?

    func showPrinterHelp(family: Family? = nil) {
        let identified = family ?? Lineup.identify(bluetoothName: printerName)?.family
        helpRequest = HelpRequest.printer(identified)
        windowRequest = WindowRequest(scene: .help)
    }

    func showWorkspace(_ page: WorkspacePage) {
        workspacePage = page
        windowRequest = WindowRequest(scene: .workspace)
    }

    func describeLabel() {
        showWorkspace(.designer)
        designer.beginDescription()
    }

    /// Describe a Label with ideas already drawn for `text`: Siri, Shortcuts, Services and supvanprint://describe.
    /// Ideas are proposals only; nothing is queued or printed from the sheet.
    func describeLabel(ideasFor text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        showWorkspace(.designer)
        designer.beginDescription(ideasFor: trimmed.isEmpty ? nil : String(trimmed.prefix(500)))
    }

    /// The Label Requests sheet, over the Queue.
    func showRequestReview() {
        showWorkspace(.queue)
        requestInbox.reload()
        showingRequestReview = true
    }

    func openHouseholdKits() {
        showWorkspace(.designer)
        designer.showHouseholdKits = true
    }

    /// Phone capture: the start page, or a request file chosen or dropped on the app. Never prints.
    func openPhoneCapture(file: URL? = nil) {
        showWorkspace(.queue)
        phoneCapture = PhoneCaptureSheet(file: file)
    }

    /// A dropped `.json` is a label request, not a template, when it says so. Reads only the start of the file.
    static func isCaptureManifestFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: CaptureManifest.Limits.maxFileBytes + 1) else { return false }
        return CaptureManifest.looksLikeCaptureManifest(data)
    }

    var captureManifestLedger: CaptureManifestLedger { CaptureManifestLedger(directory: store.directory) }

    func openCaptureTray(tab: CaptureTrayTab = .photoScan, fileURL: URL? = nil, initialTSV: String? = nil) {
        windowRequest = WindowRequest(scene: .workspace)
        captureTrayRequest = CaptureTrayRequest(tab: tab, initialFileURL: fileURL, initialTSV: initialTSV)
    }

    func openTablePasteFromClipboard(_ rawOverride: String? = nil) {
        let clip = rawOverride ?? NSPasteboard.general.string(forType: .string)
        openCaptureTray(tab: .tablePaste, initialTSV: clip)
    }

    func openPersonalTemplate(_ slug: String) {
        pendingTemplate = PersonalTemplate.namespacePrefix + slug
        showWorkspace(.designer)
    }

    func refreshPersonalTemplates() {
        personalTemplates.refresh()
    }

    func openPendingTemplate() {
        guard let reference = pendingTemplate else { return }
        pendingTemplate = nil
        designer.openTemplate(reference)
    }

    func handle(_ link: AppLink) {
        switch link {
        case .quick(let text, let icon):
            quickText = text
            quickIcon = icon.flatMap { Icons.find($0) == nil ? nil : $0 }
            quickQR = nil
            QuickLabelController.shared.show()
        case .designer(let t):
            pendingTemplate = t
            showWorkspace(.designer)
        case .describe(let text):
            describeLabel(ideasFor: text)
        case .importProof(let reference, let digest):
            showWorkspace(.printer)
            Task { await openBridgeProof(reference, digest: digest) }
        case .setup:
            windowRequest = WindowRequest(scene: .setup)
        case .item(let code):
            openHouseholdItem(code)
        }
    }

    /// Files from the Dock, Finder's Open With, or `open -a`: images join the queue; templates open in the designer.
    func open(_ urls: [URL]) {
        let inboxFiles = urls.filter { $0.pathExtension.lowercased() == LabelRequest.fileExtension }
        for file in inboxFiles { requestInbox.open(requestFile: file) }
        let otherFiles = urls.filter { $0.pathExtension.lowercased() != LabelRequest.fileExtension }
        let json = otherFiles.filter { $0.pathExtension.lowercased() == "json" }
        let manifests = json.filter(Self.isCaptureManifestFile)
        let templates = json.filter { !manifests.contains($0) }
        add(urls: otherFiles.filter { $0.pathExtension.lowercased() != "json" })
        if let manifest = manifests.first {
            openPhoneCapture(file: manifest)
        } else if !inboxFiles.isEmpty {
            showRequestReview()
        } else if let t = templates.first {
            pendingTemplate = t.path
            showWorkspace(.designer)
        } else if !urls.isEmpty {
            showWorkspace(.queue)
        }
    }

    // MARK: Quick Label

    /// The last ten Quick Label texts, newest first.
    @Published var recentQuick: [String] = UserDefaults.standard.stringArray(forKey: "recentQuick") ?? [] {
        didSet { UserDefaults.standard.set(recentQuick, forKey: "recentQuick") }
    }
    /// Session prints include simulator jobs. Only physical jobs enter durable history.
    @Published private var sessionLastPrint: SavedLabel?
    @Published private var connectingToReprint = false
    @Published var croppedReprint: QueueItem?
    var lastPrinted: SavedLabel? { sessionLastPrint ?? history.first?.lastPrintedLabel }

    /// Print one label now, outside the queue: connects first if needed. Returns an error message or nil.
    func printNow(_ bitmap: Bitmap, lengthMM: Int, requiredTape: TapeKind? = nil,
                  name: String = "Quick Label", sensitive: Bool = false) async -> String? {
        guard !busy, !connecting, !servicingPrinter else { return "The printer is busy." }
        busy = true
        defer { busy = false }
        resetBatchFeedback()
        if !connected { await connect() }
        guard connected, let d = driver else { return message ?? "Not connected." }
        if sensitive && !d.channel.supportsSensitivePayloadRedaction {
            return SensitiveLabel.sourceRedactionUnavailableMessage
        }
        let previousPoll = pollTask
        previousPoll?.cancel()
        defer {
            if driver === d {
                startPolling()
                finishDeferredHandoverIfNeeded()
            }
        }
        await previousPoll?.value
        guard driver === d else { return "Printer disconnected." }
        let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
        let job = printJob(for: bitmap, layout: layout, copies: 1, density: density,
                           tape: requiredTape ?? tapeKind, sensitive: sensitive)
        do {
            if let e = try await d.handshake().errors.first { return e }
            try await checkBatchStock(using: d, required: job.tape)
            let printer = usagePrinter
            let roll = UsageRoll(kind: job.tape, tag: tape?.uuid)
            let needsStatus = d.profile == .g15
            try await d.print(job)
            if needsStatus { try await confirmIdle(using: d) }
            recordUsage(printer: printer, roll: roll, run: UUID(), completed: 1, lengthMM: lengthMM)
            if !sensitive {
                let label = SavedLabel(path: "/quick-label", name: name, dots: job.pages[0], lengthMM: lengthMM,
                                       requiredTape: job.tape, copies: 1, done: true)
                sessionLastPrint = label
                record(PrintBatch(labels: [label]), printer: printer)
            }
            if !needsStatus, let s = try? await d.status(), driver === d { updateStatus(s) }
            return nil
        } catch {
            recordDiagnosticError(error)
            return "\(error)"
        }
    }

    func quickPrint(_ text: String, sensitive: Bool? = nil) async -> String? {
        let isSensitive = sensitive ?? quickSensitive
        let t = QuickLabel.template(text, icon: quickIcon, qr: quickQR)
        let r: RenderResult
        do { r = try Renderer.render(t, redactWarnings: isSensitive) } catch { return "\(error)" }
        let name = isSensitive
            ? SensitiveLabel.redactedDisplayName
            : (text.isEmpty ? (quickQR ?? "Quick QR") : text.replacingOccurrences(of: "\n", with: " / "))
        let err = await printNow(r.bitmap, lengthMM: t.lengthMM, name: name, sensitive: isSensitive)
        if err == nil {
            if isSensitive {
                quickSensitive = false
            } else if !text.isEmpty {
                recentQuick.removeAll { $0 == text }
                recentQuick.insert(text, at: 0)
                if recentQuick.count > 10 { recentQuick.removeLast(recentQuick.count - 10) }
            }
        }
        return err
    }

    /// Stage a Quick Label into the normal print queue without printing.
    func stageQuickLabel(_ text: String, icon: String? = nil, qr: String? = nil, sensitive: Bool? = nil) -> String? {
        let isSensitive = sensitive ?? quickSensitive
        let normalized = QuickLabel.normalizedText(text, maxLines: QuickLabel.maxLines)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let activeQR = qr?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty || !(activeQR ?? "").isEmpty else { return "Enter text or a QR payload." }
        let t = QuickLabel.template(normalized, icon: icon, qr: activeQR)
        do {
            let r = try Renderer.render(t, redactWarnings: isSensitive)
            let display = isSensitive
                ? SensitiveLabel.redactedDisplayName
                : (normalized.isEmpty ? (activeQR ?? "Quick QR") : normalized.replacingOccurrences(of: "\n", with: " / "))
            add(designed: [(name: String(display.prefix(60)), bitmap: r.bitmap, warnings: r.warnings, copies: nil)],
                requiredTape: t.tapeHint, sensitive: isSensitive)
            showWorkspace(.queue)
            if isSensitive {
                quickSensitive = false
            } else if !normalized.isEmpty {
                recentQuick.removeAll { $0 == normalized }
                recentQuick.insert(normalized, at: 0)
                if recentQuick.count > 10 { recentQuick.removeLast(recentQuick.count - 10) }
            }
            return nil
        } catch {
            return "\(error)"
        }
    }

    /// The menu bar action can connect first. History and printed-row actions use the connected printer.
    var reprintLastProblem: String? {
        if connectingToReprint { return "Connecting to the printer." }
        guard let lastPrinted else { return "Print a label first." }
        return reprintProblem(for: lastPrinted.requiredTape, canConnect: true)
    }

    func refreshHistory() {
        guard persist, let latest = try? store.readHistory(), latest != history else { return }
        if latest.first?.id != history.first?.id || latest.first?.lastPrintedLabel != history.first?.lastPrintedLabel {
            sessionLastPrint = nil
        }
        history = latest
    }

    func reprintLast() {
        refreshHistory()
        guard let label = lastPrinted, reprintLastProblem == nil else { return }
        if connected {
            reprintLabel(label)
        } else {
            connectingToReprint = true
            Task {
                defer { connectingToReprint = false }
                await connect()
                if connected { reprintLabel(label) }
            }
        }
    }

    func reprintProblem(for tape: TapeKind?, canConnect: Bool = false) -> String? {
        if busy { return "Wait for the current print to finish." }
        if connecting { return "Connecting to the printer." }
        if feedingTape { return "Feeding tape." }
        if recheckingTape { return "Checking the loaded tape." }
        if !connected { return canConnect ? nil : "Connect a printer to reprint." }
        return stock.problem(for: tape)
    }

    /// Legacy queue rows predate the saved print page. Reconstruct those with their original source and edits.
    func reprintPrintedItem(_ item: QueueItem) {
        guard item.state == .done else { return }
        if let page = item.printedPage {
            var label = SavedLabel(path: item.url.path, name: item.displayName, lengthMM: page.lengthMM, requiredTape: page.tape)
            label.dots = page.dots
            label.reminder = item.reminder
            reprintLabel(label)
        } else {
            reprintLabel(saved(item))
        }
    }

    /// Add an isolated row and send only that row through normal tape checks and cut handling.
    @discardableResult
    func reprintLabel(_ label: SavedLabel, copies: Int = 1) -> Bool {
        if let problem = reprintProblem(for: label.requiredTape) {
            message = problem
            return false
        }
        guard let item = stageHistoryLabel(label, copies: copies, select: false) else { return false }
        if cropsImportedImage(item) {
            selection = item.id
            croppedReprint = item
            showWorkspace(.queue)
            return true
        }
        startBatch([item], cutMode: cutMode, cutIntervalSeconds: cutIntervalSeconds)
        return true
    }

    func confirmCroppedReprint(_ id: QueueItem.ID) {
        guard let item = queue.first(where: { $0.id == id && $0.state == .ready && !$0.skip }) else { return }
        if let reason = reprintProblem(for: item.requiredTape) { message = reason; return }
        startBatch([item], cutMode: cutMode, cutIntervalSeconds: cutIntervalSeconds)
    }

    // MARK: Printing

    // MARK: Saved queue and history

    func saved(_ i: QueueItem) -> SavedLabel {
        var label = SavedLabel(path: i.url.path, name: i.displayName, dots: i.designed || i.copyReview != nil ? i.image : nil, lengthMM: i.lengthMM,
                               requiredTape: i.requiredTape, edits: i.edits, copies: i.copies, skip: i.skip, done: i.state == .done,
                               reminder: i.reminder)
        label.copyReview = i.copyReview
        if label.done { label.printedPage = i.printedPage }
        return label
    }

    private func saveQueue() {
        let persistable = queue.filter { !$0.sensitive }.map(saved)
        do { try store.saveQueue(persistable) } catch { message = "Could not save the queue: \(error)" }
    }

    /// Saved artwork keeps its approved dots. Older file-backed labels reload the
    /// original at the current threshold, then apply the saved edits.
    @discardableResult
    func restore(_ labels: [SavedLabel], asDone: Bool, selectIfEmpty: Bool = true) -> [QueueItem] {
        let items: [QueueItem] = labels.compactMap { label in
            let url = URL(fileURLWithPath: label.path)
            let review = asDone && label.copyReview?.valid == true ? label.copyReview : nil
            let state: QueueItem.State = review == nil ? (asDone && label.done ? .done : .ready)
                : .failed("Check how many complete labels came out.")
            if let bitmap = label.dots?.bitmap {
                return QueueItem(url: url, image: bitmap, warnings: [], state: state, designed: true,
                                 lengthMM: label.lengthMM, requiredTape: label.requiredTape, copies: label.copies,
                                 skip: label.skip, batchName: label.name, printedPage: label.printedPage, reminder: label.reminder, copyReview: review)
            }
            guard let loaded = try? ImageLoader.load(url, threshold: UInt8(clamping: threshold)) else {
                guard state == .done, let page = label.printedPage, let bitmap = page.dots.bitmap else { return nil }
                return QueueItem(url: url, image: bitmap, warnings: [], state: state, designed: true,
                                 lengthMM: page.lengthMM, requiredTape: page.tape, copies: label.copies,
                                 skip: label.skip, batchName: label.name, printedPage: page, reminder: label.reminder, copyReview: review)
            }
            var item = QueueItem(url: url, image: loaded.bitmap, warnings: loaded.warnings, state: state,
                                 lengthMM: label.lengthMM, requiredTape: label.requiredTape, copies: label.copies,
                                 skip: label.skip, batchName: label.name, printedPage: label.printedPage, reminder: label.reminder, copyReview: review)
            if !label.edits.isIdentity {
                item.original = loaded.bitmap
                item.edits = label.edits
                item.image = label.edits.apply(loaded.bitmap)
                item.warnings = ImageLoader.warnings(for: item.image)
            }
            return item
        }
        let missing = labels.count - items.count
        if missing > 0 {
            message = missing == 1 ? "One source image could not be opened." : "\(missing) source images could not be opened."
        }
        guard !items.isEmpty else { return [] }
        queue.append(contentsOf: items)
        if selectIfEmpty && selection == nil {
            selection = queue.first { $0.state != .done && !$0.skip }?.id ?? queue.first { $0.state != .done }?.id
        }
        return items
    }

    /// Stage a past batch. The operator reviews its new queue rows before printing.
    func reprint(_ batch: PrintBatch) {
        guard !busy else { return }
        let labels = batch.labels.map { saved in
            var label = saved
            label.skip = false
            return label
        }
        if let first = restore(labels, asDone: false).first { selection = first.id }
    }

    /// Stage one individual label with an explicit copy count, independent of
    /// the default quantity and how many were printed in the original batch.
    func queueHistoryLabel(_ saved: SavedLabel, copies: Int) -> Bool {
        stageHistoryLabel(saved, copies: copies, select: true) != nil
    }

    private func stageHistoryLabel(_ saved: SavedLabel, copies: Int, select: Bool) -> QueueItem? {
        guard !busy, (1...99).contains(copies) else { return nil }
        var label = saved
        label.copies = copies
        label.skip = false
        guard let item = restore([label], asDone: false, selectIfEmpty: select).first else { return nil }
        if select { selection = item.id }
        return item
    }

    func clearHistory() {
        do {
            try store.clearHistory()
            history = []
        } catch {
            message = "Could not clear print history. \(error)"
        }
    }

    func copies(for item: QueueItem) -> Int { max(1, item.copies ?? copies) }

    /// What is left to print: not done, not skipped.
    var pending: [QueueItem] { queue.filter { $0.state != .done && !$0.skip } }

    var estimatedGapMM: Int { tapeKind == .dieCut ? (tape?.gapMM ?? 0) : 0 }

    var estimate: QueuePlan.Estimate {
        var estimate = QueuePlan.estimate(
            pending.map { .init(lengthMM: layout(for: $0).labelLengthMM, copies: copies(for: $0)) },
            gapMM: estimatedGapMM,
            mmPerSecond: mmPerSecond > 0 ? mmPerSecond : nil)
        if cutMode == .timed, let printSeconds = estimate.seconds {
            estimate.seconds = printSeconds + max(0, estimate.labels - 1) * cutIntervalSeconds
        }
        return estimate
    }

    func printAll() {
        startBatch(pending, cutMode: cutMode, cutIntervalSeconds: cutIntervalSeconds)
    }

    /// Print exactly one of the first pending row's requested copies, then release the printer.
    func printSample(_ id: QueueItem.ID) {
        guard let item = pending.first, item.id == id else { return }
        startBatch([item], cutMode: .continuous, cutIntervalSeconds: 0, singleSample: true)
    }

    /// Start with just these native-size images, leaving other pending rows out.
    func openImageBatch() {
        let options = ImageBatchOptions(interval: cutIntervalSeconds)
        let accessory = NSHostingView(rootView: ImageBatchAccessory(options: options))
        accessory.frame.size = accessory.fittingSize

        let panel = NSOpenPanel()
        panel.title = "Print Image Batch"
        panel.accessoryView = accessory
        panel.isAccessoryViewDisclosed = true
        panel.message = "Choose printer-ready images. Each file prints once at its native size."
        panel.prompt = "Start Batch"
        panel.allowedContentTypes = [.png, .bmp, .gif, .tiff]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if !lastFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: lastFolder) }
        if panel.runModal() == .OK {
            if options.mode == .timed { cutIntervalSeconds = options.interval }
            printImageBatch(panel.urls, cutMode: options.mode, cutIntervalSeconds: options.interval)
        }
    }

    func printImageBatch(_ urls: [URL], cutMode: CutMode = .timed, cutIntervalSeconds: Int? = nil) {
        guard connected, !busy, !servicingPrinter else { return }
        resetBatchFeedback()
        do {
            var files: [URL] = []
            for url in urls {
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    files += try ImageLoader.files(in: url)
                } else { files.append(url) }
            }
            var seen = Set<URL>()
            let items = try files.filter { seen.insert($0.standardizedFileURL).inserted }.map { file in
                let loaded = try ImageLoader.load(file, threshold: UInt8(clamping: threshold),
                                                  maximumSize: (Template.maximumLengthMM * dotsPerMM, headDots))
                let length = LabelLayout.lengthMM(forWidth: loaded.bitmap.width)
                let layout = LabelLayout(labelLengthMM: length, profile: profile)
                if let warning = layout.warnings(for: loaded.bitmap).first {
                    throw LabelError.template("\(file.lastPathComponent): \(warning). Adjust the artwork in Prepare Artwork.")
                }
                return QueueItem(url: file, image: loaded.bitmap, warnings: loaded.warnings, designed: true,
                                 lengthMM: length, copies: 1)
            }
            guard !items.isEmpty else { message = "No label images in the selected folder."; return }
            queue.append(contentsOf: items)
            selection = items.first?.id
            startBatch(items, cutMode: cutMode, cutIntervalSeconds: cutIntervalSeconds ?? self.cutIntervalSeconds)
        } catch {
            message = "Could not start the image batch. \(error)"
        }
    }

    private func startBatch(_ items: [QueueItem], cutMode: CutMode, cutIntervalSeconds: Int, singleSample: Bool = false) {
        guard let d = driver, connected, !busy, !servicingPrinter, !items.isEmpty else { return }
        if let review = items.first(where: { $0.copyReview != nil }) {
            selection = review.id
            message = "Count the usable copies of “\(review.displayName)” before continuing."
            return
        }
        resetBatchFeedback()
        let cueToken = UUID()
        cueBatch = cueToken
        let rows = items.map { (id: $0.id, estimatedCopies: singleSample ? 1 : copies(for: $0)) }
        progress = (0, rows.reduce(0) { $0 + $1.estimatedCopies })
        let waitsForCut = cutMode != .continuous
        let printer = usagePrinter
        let checksEachCopy = waitsForCut || d.profile == .eSeries
        func finish(_ result: BatchOutcome.Result) {
            let outcome = BatchOutcome(result: result, finished: progress.done, total: progress.total,
                                       checkedEachCopy: checksEachCopy, simulated: d.channel.transport is SimulatedPrinter,
                                       sampleName: singleSample ? items.first?.displayName : nil)
            batchOutcome = outcome
            if let reason = outcome.reason { message = reason }
            switch result {
            case .completed: emitCue(.batchComplete(finished: progress.done, cutLast: waitsForCut), batch: cueToken)
            case .blocked(_, let reason), .unconfirmed(_, let reason): emitCue(.fault(reason), batch: cueToken)
            case .stopped: break
            }
        }
        if let blocked = items.first(where: { stock.problem(for: $0.requiredTape) != nil }),
           let problem = stock.problem(for: blocked.requiredTape) {
            finish(.blocked(label: blocked.displayName, reason: problem))
            return
        }
        if items.contains(where: \.sensitive), !d.channel.supportsSensitivePayloadRedaction {
            finish(.blocked(label: SensitiveLabel.redactedDisplayName, reason: SensitiveLabel.sourceRedactionUnavailableMessage))
            return
        }
        busy = true
        pauseRequested = false
        cutBatchActive = waitsForCut
        let cutInterval = CutMode.validInterval(cutIntervalSeconds)
        let density = self.density, tape = self.tapeKind
        let previousPoll = pollTask
        previousPoll?.cancel()
        printTask = Task {
            await previousPoll?.value
            defer {
                cutBatchActive = false
                pauseRequested = false
                busy = false
                printTask = nil
                if driver === d {
                    startPolling()
                    finishDeferredHandoverIfNeeded()
                }
            }
            var batch = PrintBatch(labels: [])
            var nextLabel = items[0].displayName
            batchLoop: for row in rows {
                guard let item = queue.first(where: { $0.id == row.id && !$0.skip }) else {
                    progress.total -= row.estimatedCopies
                    continue
                }
                nextLabel = item.displayName
                let queuedCopies = copies(for: item)
                let totalCopies = singleSample ? 1 : queuedCopies
                progress.total += totalCopies - row.estimatedCopies
                let layout = layout(for: item)
                // E-series already starts and finishes a separate job per copy. Checkpoint
                // each one so an interruption cannot erase the earlier completions.
                let perJob = checksEachCopy ? 1 : totalCopies
                let run = UUID()
                var printed = 0
                while printed < totalCopies {
                    guard !Task.isCancelled, !pauseRequested, driver === d else { break batchLoop }
                    if waitsForCut, progress.done > 0 {
                        emitCue(.cutDue(done: progress.done, total: progress.total,
                                        seconds: cutMode == .timed ? cutInterval : nil), batch: cueToken)
                        let confirmed = await awaitCut(nextName: item.displayName,
                                                       seconds: cutMode == .timed ? cutInterval : nil)
                        guard confirmed, !Task.isCancelled, !pauseRequested, driver === d else { break batchLoop }
                    }
                    let previousStarts = printStarts.withLock { $0 }
                    do {
                        if waitsForCut || printed == 0 {
                            try await checkBatchStock(using: d, required: item.requiredTape ?? tape)
                        }
                        guard driver === d, !Task.isCancelled, !pauseRequested else { break batchLoop }
                        update(item.id) {
                            $0.state = .printing
                            $0.copyReview = CopyReview(requested: queuedCopies, confirmed: printed)
                        }
                        let length = layout.labelLengthMM
                        let job = printJob(for: item.image, layout: layout, copies: perJob, density: density,
                                           tape: item.requiredTape ?? tape, sensitive: item.sensitive)
                        let start = Date()
                        let roll = UsageRoll(kind: job.tape, tag: self.tape?.uuid)
                        let needsStatus = waitsForCut || d.profile == .g15
                        try await d.print(job)
                        if needsStatus { try await confirmIdle(using: d) }
                        recordUsage(printer: printer, roll: roll, run: run, completed: printed + perJob, lengthMM: length)
                        if printer != nil, let speed = QueuePlan.updatedSpeed(
                            old: mmPerSecond > 0 ? mmPerSecond : nil, mm: length * perJob, seconds: Date().timeIntervalSince(start)) {
                            mmPerSecond = speed
                        }
                        printed += perJob
                        progress = (progress.done + perJob, progress.total)
                        if item.sensitive {
                            let remaining = queuedCopies - printed
                            if remaining == 0 {
                                queue.removeAll { $0.id == item.id }
                            } else {
                                update(item.id) {
                                    $0.copyReview = nil
                                    $0.state = .ready
                                    $0.copies = remaining
                                }
                            }
                        } else {
                            if printed == perJob {
                                batch.labels.append(item.historyLabel(page: job.pages[0], lengthMM: length, tape: job.tape))
                            }
                            if printed == perJob, let request = item.reminder, printer != nil || remindersIncludeSimulator {
                                // The same label printed again finds the same reminder; see ReminderScheduler.
                                scheduleReminder(request, history: printer == nil ? nil
                                    : ReminderHistoryTarget(batch: batch.id, position: batch.labels.count - 1))
                            }
                            let printedLabel = batch.labels[batch.labels.count - 1]
                            sessionLastPrint = printedLabel
                            update(item.id) {
                                $0.copyReview = nil
                                let remaining = queuedCopies - printed
                                $0.state = remaining == 0 ? .done : .ready
                                $0.copies = remaining == 0 ? item.copies : remaining
                                if remaining == 0, let dots = printedLabel.dots {
                                    $0.printedPage = PrintedPage(dots: dots, lengthMM: length, tape: job.tape)
                                }
                            }
                            let i = batch.labels.count - 1
                            batch.labels[i].copies = printed
                            batch.labels[i].done = true
                            if checksEachCopy { record(batch, printer: printer) }
                        }
                    } catch {
                        let reason = driver === d ? String(describing: error) : "Printer disconnected."
                        if driver === d { recordDiagnosticError(error) } else { recordDiagnosticErrorCategory(.disconnected) }
                        let uncertain = printStarts.withLock({ $0 }) != previousStarts
                        update(item.id) {
                            $0.state = .failed(reason)
                            if !uncertain { $0.copyReview = nil }
                        }
                        if uncertain {
                            finish(.unconfirmed(label: item.displayName, reason: reason))
                        } else {
                            finish(.blocked(label: item.displayName, reason: reason))
                        }
                        break batchLoop
                    }
                }
            }
            if !checksEachCopy { record(batch, printer: printer) }
            if batchOutcome == nil {
                if progress.done == progress.total {
                    finish(.completed)
                } else if driver !== d {
                    finish(.blocked(label: nextLabel, reason: "Printer disconnected."))
                } else {
                    finish(.stopped(before: nextLabel))
                }
            }
            if driver === d, let s = try? await d.status(), driver === d { updateStatus(s) }
        }
    }

    func dismissBatchOutcome() {
        if let reason = batchOutcome?.reason, reason == message { message = nil }
        batchOutcome = nil
        reminderNotice = nil
    }

    private func resetBatchFeedback() {
        dismissBatchOutcome()
        progress = (0, 0)
        message = nil
    }

    private func checkBatchStock(using d: E11Driver, required: TapeKind) async throws {
        let info = try await TapePreflight.read(using: d)
        guard driver === d else { throw E11Error.cancelled }
        updateStock(tape: info.tape, status: info.status)
        if let error = info.status.errors.first { throw E11Error.device(error) }
        if info.status.busy || info.status.printing || info.status.bufferFull { throw E11Error.busy }
        if let problem = stock.problem(for: required) { throw E11Error.device(problem) }
    }

    private func confirmIdle(using d: E11Driver) async throws {
        let status = try await d.status()
        guard driver === d else { throw E11Error.cancelled }
        updateStatus(status)
        if let error = status.errors.first { throw E11Error.device(error) }
        guard !status.printing, !status.busy, !status.bufferFull else {
            throw E11Error.device("The printer still reports a job in progress.")
        }
    }

    private func record(_ batch: PrintBatch, printer: UUID?) {
        guard persist, printer != nil, !batch.labels.isEmpty else { return }
        do { history = try store.record(batch) }
        catch { message = "Could not save print history. \(error)" }
    }

    private func awaitCut(nextName: String, seconds: Int?) async -> Bool {
        await withCheckedContinuation { continuation in
            cutConfirmation = continuation
            let prompt = CutPrompt(nextName: nextName, timedInterval: seconds, secondsRemaining: seconds)
            cutPrompt = prompt
            if let seconds { startCutCountdown(for: prompt.id, seconds: seconds) }
        }
    }

    private func startCutCountdown(for promptID: UUID, seconds: Int) {
        // Preserve the remaining cutting time while the Mac is asleep.
        let clock = SuspendingClock()
        let start = clock.now
        cutCountdown = Task { [weak self] in
            for elapsed in 1...seconds {
                do {
                    try await clock.sleep(until: start.advanced(by: .seconds(elapsed)), tolerance: .zero)
                } catch { return }
                guard let self, !Task.isCancelled, self.cutPrompt?.id == promptID else { return }
                if elapsed == seconds {
                    self.finishCutConfirmation(true)
                } else {
                    self.cutPrompt?.secondsRemaining = seconds - elapsed
                }
            }
        }
    }

    func pauseCutCountdown(after promptID: UUID) {
        guard cutPrompt?.id == promptID, cutPrompt?.secondsRemaining != nil else { return }
        cancelCutCountdown()
        cutPrompt?.secondsRemaining = nil
    }

    func resumeCutCountdown(after promptID: UUID) {
        guard let prompt = cutPrompt, prompt.id == promptID, prompt.isCountdownPaused,
              let seconds = prompt.timedInterval else { return }
        cutPrompt?.secondsRemaining = seconds
        startCutCountdown(for: promptID, seconds: seconds)
    }

    func printNextLabel(after promptID: UUID) {
        guard cutPrompt?.id == promptID, cutPrompt?.timedInterval == nil else { return }
        finishCutConfirmation(true)
    }

    private func cancelCutCountdown() {
        cutCountdown?.cancel()
        cutCountdown = nil
    }

    private func finishCutConfirmation(_ confirmed: Bool) {
        cancelCutCountdown()
        let continuation = cutConfirmation
        cutConfirmation = nil
        cutPrompt = nil
        continuation?.resume(returning: confirmed)
    }

    func pause() {
        pauseRequested = true
        stopCues()
        finishCutConfirmation(false)
    }

    /// A person counts usable output. Hardware receipts and roll usage keep their original evidence.
    func reconcileCopies(_ id: QueueItem.ID, usable: Int) {
        guard !busy, let item = queue.first(where: { $0.id == id }),
              let review = item.copyReview, review.valid, (0...review.requested).contains(usable) else { return }
        let remaining = review.requested - usable
        update(id) {
            $0.copyReview = nil
            $0.copies = remaining > 0 ? remaining : review.requested
            $0.state = remaining > 0 ? .ready : .done
        }
        message = remaining == 0 ? "All copies accounted for." : "\(remaining) remaining for “\(item.displayName)”."
    }

    func retry(_ id: QueueItem.ID) {
        guard !busy, queue.contains(where: { $0.id == id && $0.copyReview == nil }) else { return }
        update(id) {
            $0.skip = false
            $0.state = .ready
        }
        selection = id
    }

    func update(_ id: QueueItem.ID, _ change: (inout QueueItem) -> Void) {
        if let i = queue.firstIndex(where: { $0.id == id }) { change(&queue[i]) }
    }

    func cancel() {
        stopCues()
        if cutBatchActive { pause(); return }
        printTask?.cancel()
        Task { try? await driver?.stop() }
    }

    func feed() {
        guard let d = driver, connected, !busy, !servicingPrinter else { return }
        feedingTape = true
        let previousPoll = pollTask
        previousPoll?.cancel()
        Task {
            defer {
                if driver === d {
                    feedingTape = false
                    startPolling()
                    finishDeferredHandoverIfNeeded()
                }
            }
            await previousPoll?.value
            guard driver === d else { return }
            do { try await d.feed() }
            catch { if driver === d { message = "\(error)" } }
        }
    }

    private func set(_ id: QueueItem.ID, _ s: QueueItem.State) {
        if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].state = s }
    }

    // MARK: Local Mac Bridge (paired loopback outbound client + explicit approval gate)

    private static let bridgeURLDefaultsKey = "bridgeEndpointURL"

    private func restoreSavedBridgePairingIfPresent() {
        guard let savedURL = printDefaults.string(forKey: Self.bridgeURLDefaultsKey),
              !savedURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        bridgeURLText = savedURL
        guard let endpoint = try? BridgeEndpoint(urlString: savedURL),
              let credential = try? bridgeCredentialStore.loadCredential() else {
            return
        }
        let client = LoopbackBridgeHTTPClient(endpoint: endpoint, credential: credential)
        bridgeService = LocalBridgeService(transport: client, journalStore: bridgeJournalStore, now: bridgeNow)
        bridgeConfigured = true
        refreshBridgeJournalState()
    }

    /// Explicitly pair/configure the local loopback bridge. Persists URL and credential
    /// only when `save` is true and `persist` is enabled (explicit owner action).
    func configureBridge(urlString: String, credential rawCredential: String, save: Bool = true) throws {
        let endpoint = try BridgeEndpoint(urlString: urlString)
        let credential = try BridgeCredential(validating: rawCredential)
        if save && persist {
            try bridgeCredentialStore.saveCredential(credential)
            printDefaults.set(endpoint.baseURL.absoluteString, forKey: Self.bridgeURLDefaultsKey)
        }
        bridgeURLText = endpoint.baseURL.absoluteString
        let client = LoopbackBridgeHTTPClient(endpoint: endpoint, credential: credential)
        bridgeService = LocalBridgeService(transport: client, journalStore: bridgeJournalStore, now: bridgeNow)
        bridgeConfigured = true
        bridgeError = nil
        bridgeStatusMessage = "Paired with \(endpoint.description). Poll to check for pending proofs."
        refreshBridgeJournalState()
    }

    /// Ephemeral injection point for tests using a simulated transport or local relay.
    func configureBridge(transport: BridgeTransport, endpointDescription: String = "http://127.0.0.1") {
        bridgePollTask?.cancel()
        bridgePollingEnabled = false
        bridgeURLText = endpointDescription
        bridgeService = LocalBridgeService(transport: transport, journalStore: bridgeJournalStore, now: bridgeNow)
        bridgeConfigured = true
        bridgeError = nil
        bridgeStatusMessage = "Bridge configured for \(endpointDescription)."
        refreshBridgeJournalState()
    }

    func forgetBridgeConfiguration() {
        setBridgePolling(false)
        bridgeService = nil
        bridgeConfigured = false
        bridgeTickets = []
        bridgeRejected = []
        bridgeError = nil
        bridgeStatusMessage = "Local bridge pairing removed."
        if persist {
            printDefaults.removeObject(forKey: Self.bridgeURLDefaultsKey)
            try? bridgeCredentialStore.deleteCredential()
        }
        bridgeURLText = ""
    }

    func setBridgePolling(_ enabled: Bool, intervalSeconds: Double = 5) {
        bridgePollTask?.cancel()
        bridgePollTask = nil
        guard enabled, bridgeConfigured else {
            bridgePollingEnabled = false
            return
        }
        bridgePollingEnabled = true
        let sleepNs = UInt64(max(0.2, intervalSeconds) * 1_000_000_000)
        bridgePollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollBridgeNow()
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    /// Pull pending proof tickets from the local loopback relay. Never auto-prints.
    func openBridgeProof(_ reference: AppLink.ProofReference, digest: String) async {
        linkedProofID = nil
        guard let service = bridgeService else {
            bridgeError = "Pair a preview service in Printer, then open the proof link again."
            return
        }
        do {
            let id: UUID
            switch reference {
            case .id(let value): id = value
            case .share(let token): id = try await service.redeemHandoff(token: token, digest: digest)
            }
            await pollBridgeNow()
            guard bridgeError == nil else { return }
            guard let ticket = bridgeTickets.first(where: { $0.id == id }), ticket.digest == digest else {
                bridgeError = "This proof is unavailable or differs from the link. Open a current proof."
                return
            }
            linkedProofID = ticket.id
            bridgeStatusMessage = "Review the linked proof below."
        } catch {
            bridgeError = "Could not open this proof. Check the pairing and use a current link."
        }
    }

    func pollBridgeNow() async {
        guard let service = bridgeService else {
            bridgeError = "Configure a local loopback bridge first."
            return
        }
        do {
            let snapshot = try await service.poll()
            bridgeTickets = snapshot.pending
            bridgeRejected = snapshot.rejected
            bridgeUnsettledReceipts = snapshot.unsettledReceipts
            bridgeUncertainClaims = snapshot.uncertainClaims
            bridgeLastPolledAt = snapshot.polledAt
            bridgeError = nil
            if !snapshot.recoveredOnLaunch.isEmpty {
                bridgeStatusMessage = "Recovered \(snapshot.recoveredOnLaunch.count) interrupted bridge ticket(s) without reprinting."
            } else if snapshot.pending.isEmpty {
                bridgeStatusMessage = "No remote proofs awaiting approval."
            } else {
                bridgeStatusMessage = "\(snapshot.pending.count) remote \(snapshot.pending.count == 1 ? "proof" : "proofs") awaiting local approval."
            }
        } catch {
            bridgeError = String(describing: error)
        }
    }

    func retryBridgeReceipts() async {
        guard let service = bridgeService else { return }
        await service.flushPendingReceipts()
        refreshBridgeJournalState()
    }

    func declineBridgeTicket(_ ticketID: UUID) async {
        guard let service = bridgeService, !bridgeBusy else { return }
        bridgeBusy = true
        defer { bridgeBusy = false }
        do {
            let result = try await service.decline(ticketID: ticketID)
            bridgeTickets = await service.pendingTickets
            refreshBridgeJournalState()
            bridgeError = nil
            bridgeStatusMessage = result.receiptDelivered
                ? "Declined “\(result.entry.name)” without printing."
                : "Declined “\(result.entry.name)”. Receipt will retry on the next poll."
        } catch {
            bridgeError = String(describing: error)
        }
    }

    func bridgeApprovalProblem(for ticket: BridgeTicket) -> String? {
        if bridgeBusy || busy { return "Wait for the current print to finish." }
        if connecting { return "Connecting to the printer." }
        if servicingPrinter { return "Printer is busy." }
        if !connected { return "Connect a printer before approving." }
        if ticket.isExpired(at: bridgeNow()) { return "This ticket has expired." }
        return stock.problem(for: ticket.tape)
    }

    /// Explicit local human approval gate: claims the exact ticket digest atomically
    /// and prints the exact approved bitmap at most once without re-rendering.
    @discardableResult
    func approveAndPrintBridgeTicket(_ ticket: BridgeTicket) async -> BridgeApprovalOutcome? {
        guard let service = bridgeService else {
            bridgeError = "Local bridge is not configured."
            return nil
        }
        if let problem = bridgeApprovalProblem(for: ticket) {
            bridgeError = problem
            return nil
        }
        guard connected, let d = driver else {
            bridgeError = "Connect a printer before approving."
            return nil
        }
        bridgeBusy = true
        busy = true
        let previousPoll = pollTask
        previousPoll?.cancel()
        defer {
            bridgeBusy = false
            busy = false
            if driver === d {
                startPolling()
                finishDeferredHandoverIfNeeded()
            }
        }
        await previousPoll?.value
        guard driver === d else {
            bridgeError = "Printer disconnected before claim."
            return nil
        }

        do {
            let outcome = try await service.approveAndPrint(
                ticketID: ticket.id,
                expectedDigest: ticket.digest,
                simulated: simulatedConnection,
                preflight: { [self] in
                    guard self.connected, self.driver === d else {
                        throw E11Error.cancelled
                    }
                    if ticket.sensitive && !d.channel.supportsSensitivePayloadRedaction {
                        throw E11Error.device(SensitiveLabel.sourceRedactionUnavailableMessage)
                    }
                    try await self.checkBatchStock(using: d, required: ticket.tape)
                },
                execute: { [self] approved in
                    await self.executeApprovedBridgeTicket(approved, using: d)
                }
            )
            bridgeTickets = await service.pendingTickets
            refreshBridgeJournalState()
            bridgeError = nil
            switch outcome {
            case .printed(let approved, let count, let delivered):
                let verb = simulatedConnection ? "Simulated" : "Printed"
                bridgeStatusMessage = delivered
                    ? "\(verb) \(count)/\(approved.copies) of “\(approved.name)”."
                    : "\(verb) \(count)/\(approved.copies) of “\(approved.name)”. Receipt queued for retry."
            case .uncertain(let approved, let count, let reason, let delivered):
                bridgeError = "Uncertain outcome for “\(approved.name)” (\(count)/\(approved.copies) confirmed): \(reason). Inspect tape; ticket will not be replayed."
                bridgeStatusMessage = delivered ? "Reported uncertain outcome to bridge." : "Uncertain receipt queued for retry."
            case .conflict(_, let reason):
                bridgeError = reason
            case .claimUncertain(_, let reason):
                bridgeError = reason
            }
            return outcome
        } catch {
            bridgeError = String(describing: error)
            bridgeTickets = await service.pendingTickets
            refreshBridgeJournalState()
            return nil
        }
    }

    private func executeApprovedBridgeTicket(_ ticket: BridgeTicket, using d: E11Driver) async -> BridgePrintExecutionResult {
        let job = PrintJob(
            pages: [ticket.bitmap],
            copies: ticket.copies,
            density: density,
            tape: ticket.tape,
            labelLengthMM: ticket.lengthMM,
            sensitive: ticket.sensitive
        )
        let printer = usagePrinter
        let roll = UsageRoll(kind: ticket.tape, tag: tape?.uuid)
        let run = UUID()
        let previousStarts = printStarts.withLock { $0 }
        var confirmed = 0

        do {
            let collated = d.profile == .g15
            try await d.print(job, progress: nil, eSeriesCopyConfirmed: { count in
                confirmed = count
            })
            if collated {
                try await confirmIdle(using: d)
                confirmed = ticket.copies
            }
            if confirmed > 0 {
                recordUsage(printer: printer, roll: roll, run: run, completed: confirmed, lengthMM: ticket.lengthMM)
                if !ticket.sensitive {
                    let saved = SavedLabel(
                        path: "/bridge/\(ticket.id.uuidString.lowercased())",
                        name: ticket.name,
                        dots: ticket.bitmap,
                        lengthMM: ticket.lengthMM,
                        requiredTape: ticket.tape,
                        copies: confirmed,
                        done: true
                    )
                    sessionLastPrint = saved
                    var batch = PrintBatch(date: bridgeNow(), labels: [saved])
                    batch.source = "Bridge"
                    record(batch, printer: printer)
                }
            }
            if driver === d, let s = try? await d.status(), driver === d { updateStatus(s) }
            if confirmed == ticket.copies {
                return .printed(completedCopies: confirmed)
            }
            return .uncertain(completedCopies: confirmed, reason: "Confirmed \(confirmed) of \(ticket.copies) copies.")
        } catch {
            if confirmed > 0 {
                recordUsage(printer: printer, roll: roll, run: run, completed: confirmed, lengthMM: ticket.lengthMM)
                if !ticket.sensitive {
                    let saved = SavedLabel(
                        path: "/bridge/\(ticket.id.uuidString.lowercased())",
                        name: ticket.name,
                        dots: ticket.bitmap,
                        lengthMM: ticket.lengthMM,
                        requiredTape: ticket.tape,
                        copies: confirmed,
                        done: true
                    )
                    sessionLastPrint = saved
                    var batch = PrintBatch(date: bridgeNow(), labels: [saved])
                    batch.source = "Bridge"
                    record(batch, printer: printer)
                }
            }
            let started = printStarts.withLock { $0 } != previousStarts
            let detail = started
                ? "Printer communication stopped after starting output: \(error)"
                : "Print failed before completion: \(error)"
            return .uncertain(completedCopies: confirmed, reason: detail)
        }
    }

    private func refreshBridgeJournalState() {
        guard let journal = try? bridgeJournalStore.load() else { return }
        bridgeUnsettledReceipts = journal.pendingReceipts
        bridgeUncertainClaims = journal.uncertainClaims
    }
}
#endif
