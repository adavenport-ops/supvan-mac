#if os(macOS)
import AppKit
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

    @Published var queue: [QueueItem] = []
    @Published var selection: QueueItem.ID?
    @Published var found: [DiscoveredPrinter] = []
    @Published var connected = false
    @Published var connecting = false
    @Published var printerName: String?
    @Published var status: PrinterStatus?
    @Published var tape: TapeInfo?
    @Published var model: String?
    @Published var busy = false
    @Published var progress: (done: Int, total: Int) = (0, 0)
    @Published var message: String?
    @Published var logLines: [String] = []

    let log = FrameLogFile()
    private var ble: BLETransport?
    private var driver: E11Driver?
    private var printTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?

    var tapeKind: TapeKind {
        get { TapeKind(rawValue: tapeRaw) ?? .continuous }
        set { tapeRaw = newValue.rawValue }
    }

    var profile: ProtocolProfile {
        get { ProtocolProfile(rawValue: profileRaw) ?? .eSeries }
        set { profileRaw = newValue.rawValue; driver?.profile = newValue; density = min(density, newValue.densityRange.upperBound) }
    }

    init() {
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
        for f in files {
            do {
                let l = try ImageLoader.load(f, threshold: UInt8(clamping: threshold))
                queue.append(QueueItem(url: f, image: l.bitmap, warnings: l.warnings))
            } catch {
                message = "\(error)"
            }
        }
        if selection == nil { selection = queue.first?.id }
    }

    func reloadThreshold() {
        let urls = queue.filter { !$0.designed }.map(\.url)
        queue.removeAll { !$0.designed }
        selection = nil
        add(urls: urls)
    }

    /// Labels rendered by the designer go straight into the print queue.
    func add(designed bitmaps: [(name: String, bitmap: Bitmap, warnings: [String])]) {
        for b in bitmaps {
            queue.append(QueueItem(url: URL(fileURLWithPath: "/designer/\(b.name)"), image: b.bitmap, warnings: b.warnings,
                                   designed: true, lengthMM: LabelLayout.lengthMM(forWidth: b.bitmap.width)))
        }
        selection = queue.last?.id
    }

    func addTestPattern() {
        let b = TestPattern.borderAndGrid(lengthMM: 50)
        queue.append(QueueItem(url: URL(fileURLWithPath: "/test-pattern-50mm"), image: b, warnings: []))
        selection = queue.last?.id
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
        message = "Scanning… close the phone app if it is connected."
        do {
            found = try await b.scan(seconds: 5)
            message = found.isEmpty ? "No printer found." : nil
        } catch { message = "\(error)" }
    }

    func connect(_ id: UUID? = nil) async {
        connecting = true
        defer { connecting = false }
        let channel: FrameChannel
        if simulate {
            channel = FrameChannel(transport: SimulatedPrinter())
            printerName = "Simulated printer"
        } else {
            let b = ble ?? BLETransport()
            ble = b
            do {
                try await b.connect(to: id ?? UUID(uuidString: lastPrinterID))
            } catch {
                message = "\(error)"
                return
            }
            if let i = b.connectedID { lastPrinterID = i.uuidString }
            printerName = b.connectedName
            b.onDisconnect = { [weak self] _ in Task { @MainActor in self?.didDisconnect() } }
            channel = FrameChannel(transport: b)
        }
        channel.logger = log.logger
        let d = E11Driver(channel: channel, profile: profile)
        driver = d
        do {
            _ = try await d.handshake()
            let info = try await d.info()
            model = info.deviceName
            tape = info.tape
            status = info.status
            if let t = info.tape { tapeKind = t.kind }
            connected = true
            message = nil
            startPolling()
        } catch {
            message = "\(error)"
        }
    }

    func disconnect() {
        pollTask?.cancel()
        ble?.disconnect()
        didDisconnect()
    }

    private func didDisconnect() {
        connected = false
        driver = nil
        status = nil
        pollTask?.cancel()
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !self.busy, let d = self.driver else { continue }
                if let s = try? await d.status() { self.status = s }
            }
        }
    }

    // MARK: Quick Label

    /// The last ten Quick Label texts, newest first.
    @Published var recentQuick: [String] = UserDefaults.standard.stringArray(forKey: "recentQuick") ?? [] {
        didSet { UserDefaults.standard.set(recentQuick, forKey: "recentQuick") }
    }
    /// What "Reprint last" prints.
    @Published var lastPrinted: (bitmap: Bitmap, lengthMM: Int)?

    /// Print one label now, outside the queue: connects first if needed. Returns an error message or nil.
    func printNow(_ bitmap: Bitmap, lengthMM: Int) async -> String? {
        if busy { return "The printer is busy." }
        if driver == nil { await connect() }
        guard let d = driver else { return message ?? "Not connected." }
        busy = true
        defer { busy = false }
        let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
        let job = PrintJob(pages: [layout.page(for: bitmap)], copies: 1, density: density, tape: tapeKind, labelLengthMM: lengthMM)
        do {
            if let e = try await d.handshake().errors.first { return e }
            try await d.print(job)
            lastPrinted = (bitmap, lengthMM)
            if let s = try? await d.status() { status = s }
            return nil
        } catch { return "\(error)" }
    }

    func quickPrint(_ text: String) async -> String? {
        let t = QuickLabel.template(text)
        let r: RenderResult
        do { r = try Renderer.render(t) } catch { return "\(error)" }
        let err = await printNow(r.bitmap, lengthMM: t.lengthMM)
        if err == nil {
            recentQuick.removeAll { $0 == text }
            recentQuick.insert(text, at: 0)
            if recentQuick.count > 10 { recentQuick.removeLast(recentQuick.count - 10) }
        }
        return err
    }

    func reprintLast() {
        guard let l = lastPrinted else { return }
        Task { if let e = await printNow(l.bitmap, lengthMM: l.lengthMM) { message = e } }
    }

    // MARK: Printing

    func printAll() {
        guard let d = driver, !busy else { return }
        let items = queue.filter { $0.state != .done }
        guard !items.isEmpty else { return }
        busy = true
        progress = (0, items.count * max(1, copies))
        let copies = max(1, self.copies), density = self.density, tape = self.tapeKind
        printTask = Task { [weak self] in
            guard let self else { return }
            var done = 0
            for item in items {
                if Task.isCancelled { break }
                self.set(item.id, .printing)
                let layout = self.layout(for: item)
                let job = PrintJob(pages: [layout.page(for: item.image)], copies: copies, density: density,
                                   tape: tape, labelLengthMM: layout.labelLengthMM)
                do {
                    try await d.print(job)
                    done += copies
                    self.progress = (done, self.progress.total)
                    self.set(item.id, .done)
                } catch {
                    self.set(item.id, .failed("\(error)"))
                    self.message = "\(item.url.lastPathComponent): \(error)"
                    break
                }
            }
            if let s = try? await d.status() { self.status = s }
            self.busy = false
        }
    }

    func cancel() {
        printTask?.cancel()
        Task { try? await driver?.stop() }
    }

    func feed() {
        Task { do { try await driver?.feed() } catch { message = "\(error)" } }
    }

    private func set(_ id: QueueItem.ID, _ s: QueueItem.State) {
        if let i = queue.firstIndex(where: { $0.id == id }) { queue[i].state = s }
    }
}
#endif
