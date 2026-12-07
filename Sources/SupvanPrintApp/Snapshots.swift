#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

// `SupvanPrint --snapshots <folder>`: draw every main screen offscreen, light
// and dark, with sample labels and the simulated printer, and write PNGs.
// For docs and review without clicking through. Touches no saved queue,
// history or settings, and opens no Bluetooth.

@MainActor
enum Snapshots {
    static func run(to dir: URL) async {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let m = AppModel(persist: false)
        m.forceSimulator = true
        await m.connect()
        m.addTestPattern()
        for id in ["asset-tag-qr", "cable-flag", "wifi-qr", "food-date"] {
            guard let t = StarterTemplates.named(id), let r = try? Renderer.render(t, record: t.sample ?? [:]) else { continue }
            m.add(designed: [(name: "\(id).json", bitmap: r.bitmap, warnings: r.warnings, copies: nil)])
        }
        if m.queue.count > 2 {
            m.queue[1].copies = 3
            let item = m.queue[2]
            let layout = m.layout(for: item)
            let printed = item.historyLabel(page: layout.page(for: item.image), lengthMM: layout.labelLengthMM, tape: m.tapeKind)
            m.queue[2].state = .done
            if let dots = printed.dots {
                m.queue[2].printedPage = PrintedPage(dots: dots, lengthMM: layout.labelLengthMM, tape: m.tapeKind)
            }
            m.history = [PrintBatch(labels: [printed])]
            m.selection = m.queue[1].id
        }
        try? m.stockPresets.save(StockPreset(name: "15 mm White", kind: .continuous, density: 5, widthMM: 15))
        try? m.stockPresets.save(StockPreset(name: "40 × 12 mm Die-cut", kind: .dieCut, density: 6, widthMM: 12, lengthMM: 40))
        m.quickText = "Spare cables"
        m.quickIcon = "cable"

        var written: [String] = []
        func shot<V: View>(_ name: String, _ size: CGSize, _ view: @escaping () -> V) async {
            for dark in [false, true] {
                let file = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                if await render(view().environmentObject(m), size: size, dark: dark, to: file) { written.append(file.lastPathComponent) }
            }
        }
        await shot("main", CGSize(width: 1200, height: 720)) { ContentView() }
        await shot("main-compact", CGSize(width: 900, height: 560)) { ContentView() }
        m.workspacePage = .printer
        await shot("printer", CGSize(width: 900, height: 650)) { ContentView() }
        let doctorModel = AppModel(persist: false)
        doctorModel.bluetoothPermissionOverride = .allowed
        doctorModel.bluetoothPowerOverride = .poweredOn
        doctorModel.hasScannedForPrinters = true
        doctorModel.rejectedHardware = ObservedHardware.unsupported(model: "E12", family: .e12)
        doctorModel.recordDiagnosticErrorCategory(.unsupportedHardware)
        for dark in [false, true] {
            let file = dir.appendingPathComponent("printer-doctor-\(dark ? "dark" : "light").png")
            let view = PrinterDoctorView(showSupportedPrinters: .constant(false), initiallyExpandSupportBundle: true)
                .padding(20)
                .environmentObject(doctorModel)
            if await render(view, size: CGSize(width: 720, height: 590), dark: dark, to: file) {
                written.append(file.lastPathComponent)
            }
        }
        m.workspacePage = .history
        await shot("history", CGSize(width: 900, height: 560)) { ContentView() }
        m.designer.openTemplate("wifi-qr")
        m.workspacePage = .designer
        await shot("designer-compact", CGSize(width: 900, height: 560)) { ContentView() }
        await shot("designer", CGSize(width: 1200, height: 640)) { ContentView() }
        if let original = m.designer.originalProof {
            let draft = m.designer
            draft.values["ssid"] = "Guest network"
            await shot("designer-compare", CGSize(width: 620, height: 580)) {
                DesignerComparisonView(original: original, current: draft.bitmap, originalTitle: "Original design")
            }
        }
        m.designer.canvasPage = .proof
        await shot("designer-inline-proof", CGSize(width: 960, height: 560)) { ContentView() }
        m.designer.canvasPage = .edit
        await shot("scan-proof", CGSize(width: 440, height: 420)) {
            ScanProofView(template: m.designer.template, record: m.designer.previewRecord, profile: m.profile)
        }
        await shot("contact-sheet", CGSize(width: 860, height: 600)) { BatchContactSheetView() }
        await shot("household-kits", CGSize(width: 600, height: 590)) {
            HouseholdKitsView(profile: .eSeries, gapMM: 0) { _, _ in }
        }
        let stamp = StampEditorModel(store: StampStore(url: dir.appendingPathComponent("snapshot-stamps.json")))
        stamp.editor.beginStroke(.rectangle, at: 6, 6)
        stamp.editor.continueStroke(to: 25, 25)
        stamp.editor.endStroke()
        await shot("stamp-editor", CGSize(width: 760, height: 580)) {
            StampEditorView(model: stamp, insert: { _ in }, close: {})
        }
        // The proof with a made-up 14-inch panel and no saved calibration; defaults suite is private and removed after.
        let proofDefaults = UserDefaults(suiteName: "supvan-snapshots-\(UUID().uuidString)")!
        let panel = DisplayProbe(identity: DisplayIdentity(hardwareKey: "snapshot", pointsWide: 1512, pointsHigh: 982, name: "Example display"),
                                 reportedWidthMM: 302)
        await shot("designer-proof", CGSize(width: 900, height: 560)) {
            DesignerProofView(m: m.designer, display: DisplayScaleModel(store: DisplayCalibrationStore(defaults: proofDefaults), probe: panel))
        }
        await shot("text-artwork", CGSize(width: 660, height: 560)) {
            TextArtworkSheet(initial: TextArtworkDraft(text: "お茶 Tea · واي فاي", pixelSize: 40)) { _ in }
        }
        await shot("describe", CGSize(width: 600, height: 360)) {
            DescribeLabelView(original: m.designer.template, profile: m.profile) { _ in }
        }
        if let template = StarterTemplates.named("numbered-storage") {
            await shot("numbered-series", CGSize(width: 500, height: 460)) {
                NumberedLabelsView(template: template, values: template.sample ?? [:], profile: .eSeries, gapMM: 0) { _ in }
            }
        }
        if let template = StarterTemplates.named("food-date") {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-review-\(UUID().uuidString)", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)) != nil {
                defer { try? FileManager.default.removeItem(at: file) }
                let csv = file.appendingPathComponent("Kitchen inventory.csv")
                if (try? "Item,Made,Use by\nChilli,2026-12-06,2027-03-06\nSoup,2026-12-07,2027-02-07\n".write(to: csv, atomically: true, encoding: .utf8)) != nil {
                    await shot("spreadsheet", CGSize(width: 740, height: 470)) {
                        BatchImportView(url: csv, templateID: "snapshot-food-date", template: template, values: [:], profile: .eSeries, dateContext: .init(),
                                        reuseAsJob: { _ in }) { _ in }
                    }
                }
            }
        }
        if let template = StarterTemplates.named("food-date") {
            // Re-usable spreadsheet job: a saved job, a repeat import with every kind of difference, the renamed-column
            // repair and the record. Synthetic sheets in a temporary folder; the real job store is not touched.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-jobs-\(UUID().uuidString)", isDirectory: true)
            if (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil {
                defer { try? FileManager.default.removeItem(at: folder) }
                let store = SpreadsheetJobStore(directory: folder.appendingPathComponent("jobs"))
                var clock = Date(timeIntervalSince1970: 1_796_600_000)
                var printed: [PrintBatch] = []
                func jobModel() -> SpreadsheetJobModel {
                    SpreadsheetJobModel(context: .init(templateID: "snapshot-jobs", template: template, values: [:], dateContext: .init(),
                                                       defaultCopies: 1, gapMM: 0),
                                        store: store, history: { printed }, now: { clock })
                }
                func sheet(_ name: String, _ text: String) -> URL {
                    let url = folder.appendingPathComponent(name)
                    try? text.write(to: url, atomically: true, encoding: .utf8)
                    return url
                }
                let first = sheet("Freezer meals.csv", "Code,Item,Made,Use by,Qty\nF-01,Chilli,2026-12-01,2027-03-01,6\nF-02,Soup,2026-12-02,2027-02-02,2\nF-03,Lasagne,2026-12-03,2027-03-03,4\nF-04,Stock,2026-12-04,2027-06-04,3\n")
                let setup = jobModel()
                await setup.startNewJob(file: first)
                await shot("spreadsheet-job-setup", CGSize(width: 860, height: 560)) { SpreadsheetJobView(model: setup, profile: .eSeries) }
                setup.name = "Freezer meals"
                setup.createJob()
                _ = try? setup.commit { _ in }
                clock.addTimeInterval(3600)
                printed = [PrintBatch(date: clock, labels: ["F-01": 6, "F-02": 2].map { key, copies in
                    var label = SavedLabel(path: "/designer/\(key)", name: "Freezer meals · \(key)", copies: copies)
                    label.done = true
                    return label
                })]
                clock.addTimeInterval(3600)
                let second = sheet("Freezer meals v2.csv", "Qty,Code,Item,Made,Use by\n8,F-01,Chilli,2026-12-01,2027-03-01\n2,F-02,Soup (spicy),2026-12-02,2027-02-02\n4,F-03,Lasagne,2026-12-03,2027-03-03\n5,F-05,Dal,2026-12-06,2027-03-06\n3,F-05,Rice,2026-12-06,2027-03-06\n2,F-06,Curry,2026-12-06,2027-03-06\n")
                let review = jobModel()
                if let job = review.jobs.first { await review.openJob(job, file: second) }
                await shot("spreadsheet-job-review", CGSize(width: 860, height: 560)) { SpreadsheetJobView(model: review, profile: .eSeries) }
                let renamed = sheet("Freezer meals v3.csv", "code,Meal,Made on,Use by date,Copies\nF-01,Chilli,2026-12-01,2027-03-01,8\nF-02,Soup,2026-12-02,2027-02-02,2\n")
                let repair = jobModel()
                if let job = repair.jobs.first { await repair.openJob(job, file: renamed) }
                await shot("spreadsheet-job-reconnect", CGSize(width: 860, height: 560)) { SpreadsheetJobView(model: repair, profile: .eSeries) }
                let record = jobModel()
                if let job = record.jobs.first { record.showLedger(for: job) }
                await shot("spreadsheet-job-record", CGSize(width: 860, height: 560)) { SpreadsheetJobView(model: record, profile: .eSeries) }
                let list = jobModel()
                await shot("spreadsheet-job-list", CGSize(width: 860, height: 560)) { SpreadsheetJobView(model: list, profile: .eSeries) }
            }
        }
        await shot("quick-label", CGSize(width: 620, height: 340)) { QuickLabelView(close: {}) }
        await shot("menu-bar", CGSize(width: 280, height: 300)) {
            VStack(alignment: .leading, spacing: 6) { StatusMenu() }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        for step in SetupView.Step.allCases {
            await shot("setup-\(step.rawValue + 1)-\(step)", CGSize(width: 820, height: 560)) { SetupView(start: step) }
        }
        print("snapshots: \(written.count) files in \(dir.path)")
        for w in written { print("  \(w)") }
    }

    /// Hosts the view in an offscreen window so AppKit controls draw, then caches its display.
    static func render<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) async -> Bool {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        host.frame = CGRect(origin: .zero, size: size)
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = host
        win.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        win.orderBack(nil)
        try? await Task.sleep(nanoseconds: 700_000_000)   // let onAppear, async state and layout settle
        host.layoutSubtreeIfNeeded()
        defer { win.orderOut(nil) }
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return false }
        host.cacheDisplay(in: host.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? png.write(to: url)) != nil
    }
}
#endif
