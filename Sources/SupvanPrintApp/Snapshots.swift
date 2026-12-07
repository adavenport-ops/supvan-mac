#if os(macOS)
import AppKit
import CoreGraphics
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

// `SupvanPrint --snapshots <folder>`: draw every main screen offscreen, light
// and dark, with sample labels and the simulated printer, and write PNGs.
// For docs and review without clicking through. Touches no saved queue,
// history or settings, and opens no Bluetooth.

@MainActor
enum Snapshots {
    static func run(to dir: URL, helpOnly: Bool = false) async {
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
        // Tape drawer: two untagged rolls of the same stock and one chip roll, with a price and a note.
        var drawerIDs = [UUID]()
        for (name, tag, amount, basis, price) in [("Studio white A", nil, 340, BalanceBasis.measured, RollPurchase(priceMinor: 699, currency: "GBP", rollAmount: 8000)),
                                                  ("Studio white B", nil, 800, .estimated, nil),
                                                  ("Clear chip roll", "AABBCCDDEEFF12", 1200, .counted, nil)] as [(String, String?, Int, BalanceBasis, RollPurchase?)] {
            var draft = DrawerRollDraft()
            draft.name = name; draft.widthMM = 15; draft.tag = tag; draft.startingAmount = amount; draft.basis = basis; draft.purchase = price
            if let id = m.addDrawerRoll(draft) { drawerIDs.append(id) }
        }
        if drawerIDs.count == 3 {
            m.loadDrawerRoll(drawerIDs[0], on: UUID())
            m.addDrawerTest(MaterialTest(at: Date(), environment: .freezer, temperatureC: -18, durationHours: 72, surface: "glass jar",
                                         result: .partial, note: "Corners lifted after two days."), to: drawerIDs[2])
            m.drawerNotice = nil
        }
        m.quickText = "Spare cables"
        m.quickIcon = "cable"

        var written: [String] = []
        defer {
            print("snapshots: \(written.count) files in \(dir.path)")
            for file in written { print("  \(file)") }
        }
        func shot<V: View>(_ name: String, _ size: CGSize, _ view: @escaping () -> V) async {
            for dark in [false, true] {
                let file = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                if await render(view().environmentObject(m), size: size, dark: dark, to: file) { written.append(file.lastPathComponent) }
            }
        }
        func projectExample() -> ProjectLabelSetView {
            ProjectLabelSetView.snapshot(project: "I'm organising my pantry", items: [
                .init(name: "Red lentils", detail: "Dry goods", copies: 2),
                .init(name: "Plain flour"),
                .init(name: "plain flour"),
                .init(name: "Brown rice")
            ], app: m)
        }
        await shot("help", CGSize(width: 920, height: 660)) { HelpView(library: .bundled) }
        if helpOnly {
            await shot("help-queue", CGSize(width: 1570, height: 720)) { ContentView() }
            let composer = PrintComposer()
            composer.source = .list
            composer.list = "Red lentils\nPlain flour\nplain flour\nBrown rice"
            composer.preview(on: m)
            await composer.waitForPreview()
            await shot("help-list-review", CGSize(width: 1000, height: 690)) { ContentView(composer: composer) }
            await shot("project-pantry-review", CGSize(width: 820, height: 600), projectExample)
            return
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
        // Job sheet: invented records only. Nothing is read from or written to the saved History, queue or jobs.
        do {
            let start = Date(timeIntervalSince1970: 1_796_600_000)
            func page(_ seed: Int) -> Bitmap { Bitmap(width: 352, height: 96) { x, y in (x / 3 + y / 3 + seed) % 9 == 0 } }
            func printed(_ name: String, copies: Int, seed: Int, path: String = "/designer/sample") -> SavedLabel {
                var label = SavedLabel(path: path, name: name, dots: page(seed), lengthMM: 44, requiredTape: .continuous, copies: copies, done: true)
                label.printedPage = PrintedPage(dots: PackedBitmap(page(seed)), lengthMM: 44, tape: .continuous)
                return label
            }
            var bridge = PrintBatch(date: start.addingTimeInterval(7200), labels: [printed("Red lentils", copies: 1, seed: 4, path: "/bridge/\(UUID().uuidString.lowercased())")])
            bridge.source = "Bridge"
            let history = [
                PrintBatch(date: start, labels: [printed("Pantry jar", copies: 3, seed: 1), printed("Freezer bag", copies: 6, seed: 2)]),
                PrintBatch(date: start.addingTimeInterval(3600), labels: [printed("Pantry jar", copies: 2, seed: 1)]),
                bridge,
            ]
            var job = SpreadsheetJob(name: "Freezer meals", templateID: "food", templateName: "Food date", created: start, sheet: nil,
                                     keyHeader: "Code", quantityHeader: "Qty", defaultCopies: 1, fieldSources: ["Item": .header("Item")])
            func run(_ key: String, _ minutes: Double, copies: Int, confirmed: Int = 0, marked: Int = 0, released: Bool = false) -> JobRun {
                let date = start.addingTimeInterval(minutes * 60)
                return JobRun(origin: .queued, date: date, sheetRow: 1, fields: ["Item": key], targetQuantity: copies, copies: copies,
                              queueName: "Freezer meals · \(key)", proofDigest: BridgeDigest.sha256Hex(Array("\(key)/\(minutes)".utf8)), confirmed: confirmed,
                              markedFulfilled: marked, markedDate: marked > 0 ? date : nil, releasedDate: released ? date.addingTimeInterval(60) : nil)
            }
            job.rows["F-01"] = JobRow(key: "F-01", runs: [run("F-01", 30, copies: 6, confirmed: 3, marked: 3)])
            job.rows["F-02"] = JobRow(key: "F-02", runs: [run("F-02", 31, copies: 4, confirmed: 2, released: true),
                                                          run("F-02", 200, copies: 2, confirmed: 2)])
            job.rows["F-03"] = JobRow(key: "F-03", runs: [run("F-03", 32, copies: 5, confirmed: 1)])
            var open = SavedLabel(path: "/designer/stock", name: "Stock cube", dots: page(7), lengthMM: 44, requiredTape: .continuous, copies: 8)
            open.copyReview = CopyReview(requested: 8, confirmed: 5)
            let stock = DetectedStock(kind: .continuous, tag: nil, widthMM: 15, lengthMM: 0)
            var presets = StockPresetBook()
            try? presets.save(StockPreset(name: "15 mm White", kind: .continuous, density: 5, widthMM: 15))
            let verified = JobSheetModel(defaults: nil, clock: { start.addingTimeInterval(9000) }) {
                JobSheetInput(title: "Saturday packing", history: history, jobs: [job], queue: [open], connected: .supportedE11, stock: stock, presets: presets)
            }
            await shot("job-sheet", CGSize(width: 960, height: 700)) { JobSheetView(model: verified) }
            let unsupported = JobSheetModel(defaults: nil, clock: { start.addingTimeInterval(9000) }) {
                var die = open
                die.requiredTape = .dieCut
                return JobSheetInput(title: "Shelf tags", history: history, jobs: [], queue: [die],
                                     connected: ObservedHardware.unsupported(model: "E12", family: .e12))
            }
            unsupported.options.labels = false
            unsupported.options.identifiers = false
            unsupported.format = .csv
            await shot("job-sheet-plan-only", CGSize(width: 960, height: 700)) { JobSheetView(model: unsupported) }
            let empty = JobSheetModel(defaults: nil) { JobSheetInput() }
            await shot("job-sheet-empty", CGSize(width: 900, height: 560)) { JobSheetView(model: empty) }
        }
        // Household catalogue: empty first, then invented sample items (nothing is saved).
        m.workspacePage = .household
        await shot("household-empty", CGSize(width: 900, height: 560)) { ContentView() }
        await shot("project-pantry-review", CGSize(width: 820, height: 600), projectExample)
        let home = m.household
        let day = home.todayString
        let samples: [CatalogueDraft] = [
            .init(name: "Water filter", room: "Kitchen", location: "Under the sink", notes: "Spare cartridge in the pantry",
                  nextMaintenance: CatalogueDay.adding(-4, to: day), maintenanceEveryDays: 180),
            .init(name: "Baking trays", room: "Kitchen", location: "Left drawer"),
            .init(name: "Christmas decorations", room: "Loft", location: "Blue bin", notes: "Fragile baubles on top"),
            .init(name: "Camping stove", room: "Garage", location: "Shelf 1", nextMaintenance: CatalogueDay.adding(200, to: day)),
            .init(name: "Smoke alarm battery", room: "Hall", location: "Cupboard", nextMaintenance: CatalogueDay.adding(9, to: day), maintenanceEveryDays: 365),
        ]
        for draft in samples {
            home.beginNewItem()
            home.draft?.fields = draft
            home.save()
        }
        home.select(nil)
        if let first = home.book.search("water").first {
            home.select(first.id)
            home.requestLabel()
            home.draft?.fields.location = "Utility cupboard"
            home.save()
            home.select(first.id)
        }
        await shot("household", CGSize(width: 1100, height: 700)) { ContentView() }
        await shot("household-compact", CGSize(width: 900, height: 560)) { ContentView() }
        home.roomFilter = "Loft"
        home.attentionOnly = true
        await shot("household-no-maintenance", CGSize(width: 900, height: 560)) { ContentView() }
        home.clearFilters()
        m.queue.removeAll { $0.displayName == "Water filter" }
        m.selection = m.queue.first?.id
        m.designer.openTemplate("wifi-qr")
        m.workspacePage = .designer
        await shot("designer-compact", CGSize(width: 900, height: 560)) { ContentView() }
        await shot("designer", CGSize(width: 1200, height: 640)) { ContentView() }
        m.designer.values["ssid"] = "Guest-Sample"
        m.designer.values["password"] = "sample-demo-pass"
        m.designer.sensitiveMode = true
        await shot("designer-private", CGSize(width: 1200, height: 640)) { ContentView() }
        m.designer.sensitiveMode = false
        m.designer.values = [:]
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
        if let sampleScanBack = makeSampleScanBackViewModel(profile: m.profile) {
            await shot("scan-back", CGSize(width: 960, height: 660)) {
                ScanBackView(app: m, viewModel: sampleScanBack)
            }
        }
        await shot("contact-sheet", CGSize(width: 860, height: 600)) { BatchContactSheetView() }
        await shot("stock-drawer", CGSize(width: 820, height: 330)) { StockDrawerSection().padding(20) }
        if let id = drawerIDs.last {
            await shot("stock-drawer-detail", CGSize(width: 600, height: 700)) { DrawerRollDetailView(rollID: id) }
        }
        if let id = drawerIDs.first {
            await shot("stock-drawer-detail-cost", CGSize(width: 600, height: 700)) { DrawerRollDetailView(rollID: id) }
        }
        await shot("stock-drawer-add", CGSize(width: 520, height: 640)) { DrawerAddRollView() }
        let microQR = (try? NestedStrip.microLabelBitmap(text: "10kR 1%", heightDots: 36, minWidthDots: 120, qrPayload: "R-10K"))
            ?? Bitmap(width: 120, height: 36, data: [UInt8](repeating: 0, count: 120 * 36))
        let microR2 = (try? NestedStrip.microLabelBitmap(text: "4.7kR 1%", heightDots: 36, minWidthDots: 120))
            ?? Bitmap(width: 120, height: 36, data: [UInt8](repeating: 0, count: 120 * 36))
        let microC1 = (try? NestedStrip.microLabelBitmap(text: "100nF", heightDots: 36, minWidthDots: 120))
            ?? Bitmap(width: 120, height: 36, data: [UInt8](repeating: 0, count: 120 * 36))
        let nestedItems: [NestedStrip.Item] = [
            NestedStrip.Item(
                id: "snap-r1",
                name: "10kR 1% Drawer",
                bitmap: microQR,
                copies: 1,
                separateLengthMM: 22,
                contentKind: .barcode,
                barcodes: MacNestedStripBuilder.detectBarcodeRequirements(in: microQR),
                allowsTrimBlankMargin: false
            ),
            NestedStrip.Item(
                id: "snap-r2",
                name: "4.7kR 1% Drawer",
                bitmap: microR2,
                copies: 2,
                separateLengthMM: 22,
                allowsTrimBlankMargin: false
            ),
            NestedStrip.Item(
                id: "snap-r3",
                name: "100nF Ceramic",
                bitmap: microC1,
                copies: 1,
                separateLengthMM: 22,
                allowsTrimBlankMargin: false
            ),
            NestedStrip.Item(
                id: "snap-photo",
                name: "Studio photo (too tall)",
                bitmap: Bitmap(width: 160, height: 72) { x, y in (x + y) % 3 == 0 },
                copies: 1,
                separateLengthMM: 25,
                contentKind: .photo
            ),
        ]
        await shot("nested-strip", CGSize(width: 900, height: 650)) {
            NestedStripSheetView(source: .custom(title: "Parts Drawer", items: nestedItems) { _ in }, initialMode: .twoUp)
        }
        await shot("household-kits", CGSize(width: 600, height: 590)) {
            HouseholdKitsView(profile: .eSeries, gapMM: 0) { _, _ in }
        }
        let formFolder = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-form-snapshots-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: formFolder) }
        let formLibrary = PersonalTemplateLibrary(directory: formFolder)
        if let jar = StarterTemplates.named("pantry-jar") { _ = try? formLibrary.save(jar, pinned: true) }
        let strip = try? PatchPanelStrip.template(for: .init(ports: 12, pitchHundredthsMM: 1450),
                                                  labels: ["NAS-01", "NAS-02", "Switch 1", "Switch 2", "Mic 1", "Mic 2"])
        if let strip { _ = try? formLibrary.save(strip, overwrite: false) }
        let incomplete = FormStationModel(library: formLibrary, initial: "my:pantry-jar")
        incomplete.values["item"] = "Plain flour"
        await shot("form-station-incomplete", CGSize(width: 900, height: 640)) { FormStationView(model: incomplete) }
        let ready = FormStationModel(library: formLibrary, initial: "radio-unit-tag")
        ready.values = ["unit": "R-07", "channel": "Channel 4", "holder": "Front desk"]
        ready.copiesText = "6"
        await shot("form-station", CGSize(width: 900, height: 640)) { FormStationView(model: ready) }
        let oversized = FormStationModel(library: formLibrary, initial: "radio-unit-tag")
        oversized.values = ["unit": String(repeating: "R", count: 160), "channel": "Channel 4", "holder": ""]
        await shot("form-station-blocked", CGSize(width: 900, height: 640)) { FormStationView(model: oversized) }
        if let id = formLibrary.list().first(where: { $0.template.name.hasPrefix("Patch panel") })?.id {
            let panel = FormStationModel(library: formLibrary, initial: id)
            panel.values["port_03"] = "Switch 1"
            await shot("form-station-patch-panel", CGSize(width: 900, height: 640)) { FormStationView(model: panel) }
        }
        await shot("patch-panel-strip", CGSize(width: 700, height: 640)) { PatchPanelStripView() }
        let stamp = StampEditorModel(store: StampStore(url: dir.appendingPathComponent("snapshot-stamps.json")))
        stamp.editor.beginStroke(.rectangle, at: 6, 6)
        stamp.editor.continueStroke(to: 25, 25)
        stamp.editor.endStroke()
        await shot("stamp-editor", CGSize(width: 760, height: 580)) {
            StampEditorView(model: stamp, insert: { _ in }, close: {})
        }
        // Restore preview: a temporary library with one identical, one differing and some new items.
        if let restore = libraryRestoreSample(in: dir) {
            await shot("library-restore", CGSize(width: 640, height: 560)) { LibraryRestoreSheet(model: restore) }
            restore.restoreSelected()
            await shot("library-restore-done", CGSize(width: 640, height: 560)) { LibraryRestoreSheet(model: restore) }
            await shot("template-library", CGSize(width: 680, height: 500)) {
                TemplateLibrarySheet(store: restore.templates, designer: m.designer, stamps: restore.stamps)
            }
        }
        // The proof with a made-up 14-inch panel and no saved calibration; defaults suite is private and removed after.
        let proofSuite = ThrowawayDefaults.suite("supvan-snapshots")
        let proofDefaults = UserDefaults(suiteName: proofSuite)!
        defer { ThrowawayDefaults.remove(proofSuite) }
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
        await shot("describe-ideas", CGSize(width: 680, height: 720)) {
            DescribeLabelView(
                original: Template(name: "Pantry jar", lengthMM: 50, elements: [], tape: "continuous"),
                profile: m.profile,
                dateContext: LabelDateContext(instant: Date(timeIntervalSince1970: 1_796_600_000), timeZone: TimeZone(secondsFromGMT: 0)!),
                initialIdeasRequest: "smoked paprika, opened today"
            ) { _ in }
        }
        let bilingualDraft = DescriptionDraft(
            title: "Red lentils",
            subtitle: "Lentejas rojas",
            qr: "pantry:07",
            icon: "home:chili-pepper",
            style: DraftStyle(framed: false, centred: false),
            dateField: LabelDateField(format: .isoDate, daysOffset: 30)
        )
        await shot("describe-alternatives", CGSize(width: 680, height: 680)) {
            DescribeLabelView(
                original: Template(name: "Pantry jar", lengthMM: 65, elements: [], tape: "continuous"),
                profile: m.profile,
                dateContext: LabelDateContext(instant: Date(timeIntervalSince1970: 1_796_600_000), timeZone: TimeZone(secondsFromGMT: 0)!),
                initialDraft: bilingualDraft
            ) { _ in }
        }
        let scopedSample = Template(
            name: "Shelf Bin",
            lengthMM: 60,
            elements: [
                .text(.init(x: 12, y: 8, w: 280, h: 46, text: "Oats", size: 24, weight: .bold, fit: true)),
                .text(.init(x: 12, y: 56, w: 280, h: 28, text: "Avena", size: 20, weight: .regular, fit: true)),
                .qr(.init(x: 376, y: 12, size: 72, data: "bin:oats")),
            ],
            tape: "continuous"
        )
        await shot("scoped-edit-alternatives", CGSize(width: 680, height: 600)) {
            ScopedDraftEditView(
                original: scopedSample,
                selectedIndices: IndexSet(integersIn: 0...1),
                previewRecord: [:],
                profile: m.profile,
                dateContext: LabelDateContext(instant: Date(timeIntervalSince1970: 1_796_600_000), timeZone: TimeZone(secondsFromGMT: 0)!),
                initialMode: .alternatives,
                lockUnselectedPositions: false
            ) { _ in }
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
        let captureDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-capture-snapshot-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: captureDirectory) }
        await shot("phone-capture-start", CGSize(width: 664, height: 470)) {
            PhoneCaptureView(model: PhoneCaptureModel(ledger: CaptureManifestLedger(directory: captureDirectory)), profile: .eSeries, gapMM: 0) { _, _ in }
        }
        let captureItems: [(String, Int, String?, String?)] = [("Smoked Paprika", 2, "2027-03-01", "Shelf 3"), ("007 Bond Spice Mix", 3, nil, nil),
                                                              ("Ground Cumin", 1, "2027-06-01", nil), ("Café – 烧", 4, nil, "Pantry")]
        if let walk = try? CaptureManifest(id: "5b7f3a1e-2c4d-4e6f-8a9b-0c1d2e3f4a5b", title: "Pantry walk", createdAt: "2026-12-06T18:30:00Z",
                                        items: captureItems.enumerated().map { CaptureManifest.Item(id: String(format: "00000000-0000-4000-8000-%012d", $0.offset), name: $0.element.0, quantity: $0.element.1, date: $0.element.2, note: $0.element.3) }) {
            await shot("phone-capture-review", CGSize(width: 664, height: 700)) {
                let model = PhoneCaptureModel(ledger: CaptureManifestLedger(directory: captureDirectory))
                model.load(data: walk.encoded(), fileName: "pantry-walk-2026-12-06.supvanmanifest.json")
                return PhoneCaptureView(model: model, profile: .eSeries, gapMM: 0) { _, _ in }
            }
        }
        m.quickText = "Guest Wi-Fi"
        m.quickQR = "WIFI:T:WPA;S:Guest-Sample;P:sample-demo-pass;;"
        m.quickSensitive = true
        await shot("quick-label-private", CGSize(width: 640, height: 420)) { QuickLabelView(close: {}) }
        m.quickSensitive = false
        m.quickQR = nil
        m.quickText = "Spare cables"
        await requestSnapshots(into: dir, written: &written)
        let captureChoices = CaptureImportModel.templateChoices(from: m)
        if let sampleTemplate = StarterTemplates.named("asset-tag-qr"),
           let renderedSample = try? Renderer.render(sampleTemplate, record: sampleTemplate.sample ?? [:]) {
            let sampleNS = nsImage(renderedSample.bitmap, pixelsPerDot: 3)
            if let sampleCG = sampleNS.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let photoCapture = CaptureImportModel(initialTab: .photoScan, templateChoices: captureChoices, profile: .eSeries)
                photoCapture.loadImage(sampleCG, displayName: "asset-tag-scan.png")
                photoCapture.analyzeCurrentCropSynchronously()
                photoCapture.showAllTextCrops = true
                await shot("capture-photo", CGSize(width: 940, height: 640)) {
                    CaptureTrayView(model: photoCapture)
                }
            }
        }
        let tsvCapture = CaptureImportModel(initialTab: .tablePaste, templateChoices: captureChoices,
                                            selectedTemplateID: "food-date", profile: .eSeries)
        tsvCapture.parseTSV("Item\tMade\tUse by\nChilli\t2026-12-06\t2027-03-06\nOat milk\t2026-12-06\t2026-12-13\n")
        await shot("capture-tsv", CGSize(width: 940, height: 640)) {
            CaptureTrayView(model: tsvCapture)
        }
        await shot("menu-bar", CGSize(width: 280, height: 300)) {
            VStack(alignment: .leading, spacing: 6) { StatusMenu() }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        for step in SetupView.Step.allCases {
            await shot("setup-\(step.rawValue + 1)-\(step)", CGSize(width: 820, height: 560)) { SetupView(start: step) }
        }
    }

    /// Label Requests over a throwaway folder of invented requests: empty, with requests waiting (and the Queue
    /// banner), and after the folder has gone away. Nothing here reads or writes the real list or folder.
    private static func requestSnapshots(into dir: URL, written: inout [String]) async {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("supvan-request-snapshots-\(UUID().uuidString)", isDirectory: true)
        let folder = work.appendingPathComponent("Label requests", isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return }
        defer { try? FileManager.default.removeItem(at: work) }
        func shoot(_ name: String, _ model: AppModel, _ size: CGSize, sheet: Bool) async {
            for dark in [false, true] {
                let file = dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png")
                let ok: Bool
                if sheet { ok = await render(LabelRequestsSheet(inbox: model.requestInbox).environmentObject(model), size: size, dark: dark, to: file) }
                else { ok = await render(ContentView().environmentObject(model), size: size, dark: dark, to: file) }
                if ok { written.append(file.lastPathComponent) }
            }
        }
        let empty = AppModel(persist: false)
        await shoot("label-requests-empty", empty, CGSize(width: 680, height: 420), sheet: true)

        let m = AppModel(persist: false)
        m.forceSimulator = true
        let files: [(String, String)] = [
            ("lentils.supvanrequest", #"{"version":1,"id":"pantry-0042","requester":"Sam","text":"Red lentils\nBest before 2027-03","icon":"wheat","copies":2}"#),
            ("wifi.supvanrequest", #"{"version":1,"id":"guest-wifi","requester":"Alex","text":"Guest Wi-Fi","qr":"WIFI:T:WPA;S:Guest;P:welcome home;;","copies":1}"#),
            ("broken.supvanrequest", #"{"version":1,"text":"Spare cables","copies":0}"#),
        ]
        for (name, body) in files {
            let url = folder.appendingPathComponent(name)
            try? Data(body.utf8).write(to: url)
            try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: url.path)
        }
        m.requestInbox.use(folder: folder)
        await m.requestInbox.scanNow()
        _ = try? m.requestInbox.inbox.submit(LabelRequest(requester: "Sam", text: "Camping stove", icon: "flame", copies: 1), source: .shortcut)
        m.requestInbox.reload()
        if let done = m.requestInbox.pending.first(where: { $0.requestID == "guest-wifi" }) { m.requestInbox.decline(done) }
        m.workspacePage = .queue
        await shoot("label-requests", m, CGSize(width: 680, height: 820), sheet: true)
        await shoot("queue-requests", m, CGSize(width: 1100, height: 640), sheet: false)

        try? FileManager.default.removeItem(at: folder)
        await m.requestInbox.scanNow()
        await shoot("label-requests-unavailable", m, CGSize(width: 680, height: 820), sheet: true)
        try? FileManager.default.removeItem(at: m.requestInboxStore.directory)
        try? FileManager.default.removeItem(at: empty.requestInboxStore.directory)
    }

    /// A restore sheet over throwaway template and stamp stores: the backup holds three templates and three
    /// stamps, and the stores already hold one identical template and one template that differs.
    private static func libraryRestoreSample(in dir: URL) -> LibraryBackupModel? {
        let work = dir.appendingPathComponent("snapshot-library-restore", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        func model(_ name: String) -> LibraryBackupModel {
            let base = work.appendingPathComponent(name, isDirectory: true)
            return LibraryBackupModel(
                templates: PersonalTemplateStore(library: PersonalTemplateLibrary(directory: base.appendingPathComponent("Templates", isDirectory: true))),
                stamps: StampEditorModel(store: StampStore(url: base.appendingPathComponent("stamps.json"))))
        }
        func addStamp(_ m: LibraryBackupModel, _ name: String, _ corner: Int) {
            m.stamps.newStamp(side: 24)
            m.stamps.editor.beginStroke(.rectangle, at: 2, 2)
            m.stamps.editor.continueStroke(to: corner, corner)
            m.stamps.editor.endStroke()
            m.stamps.name = name
            m.stamps.save()
        }
        let source = model("source"), target = model("target")
        let file = work.appendingPathComponent("backup.json")
        guard let wifi = StarterTemplates.named("wifi-qr"), let cable = StarterTemplates.named("cable-flag"), let food = StarterTemplates.named("food-date") else { return nil }
        var different = food
        different.lengthMM = 70
        do {
            try source.templates.save(wifi, tags: ["Kitchen"], pinned: true)
            try source.templates.save(cable, tags: ["Cables"])
            try source.templates.save(food, tags: ["Kitchen"])
            addStamp(source, "Greenhouse key", 20)
            addStamp(source, "Star", 14)
            addStamp(source, "Spare room", 8)
            try source.export(to: file, includeSavedValues: true)
            try target.templates.save(wifi)
            try target.templates.save(different)
            addStamp(target, "Star", 14)
        } catch { return nil }
        return target.load(from: file) ? target : nil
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

    private static func makeSampleScanBackViewModel(profile: ProtocolProfile) -> ScanBackViewModel? {
        let target = ScanBackReference.GuidedStrip.target(profile: profile)
        let src = target.bitmap
        // Render a clean synthetic desk photo with top 2 rows clipped (matching ADR 0004) for UI review.
        let scale = 3
        let padX = 120, padY = 120
        let stripW = src.width * scale, stripH = src.height * scale
        let imgW = stripW + 2 * padX, imgH = stripH + 2 * padY
        var pixels = [UInt8](repeating: 48, count: imgW * imgH)
        for sy in 0..<stripH {
            let dotY = sy / scale
            for sx in 0..<stripW {
                let dotX = sx / scale
                let clipped = dotY < 2 || dotX < 2 || dotX >= src.width - 1
                let isInk = !clipped && src[dotX, dotY]
                pixels[(padY + sy) * imgW + (padX + sx)] = isInk ? 36 : 242
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let cg = CGImage(width: imgW, height: imgH, bitsPerComponent: 8, bitsPerPixel: 8,
                               bytesPerRow: imgW, space: CGColorSpaceCreateDeviceGray(),
                               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let result = try? ScanBackAnalyzer.analyze(photo: cg, target: target) else { return nil }
        let vm = ScanBackViewModel(profile: profile, initialSource: .guidedStrip)
        vm.reportDensityNote = 5
        vm.seedForPreview(photo: cg, photoName: "sample-strip-photo.png", result: result)
        return vm
    }
}
#endif
