// The printer tools. Printing uses tape, so it takes two calls: `print_labels`
// (or `test_pattern` with print: true) returns a preview and a job ID, and only
// `confirm_print` with that ID and confirm: true sends anything to the printer.
// Jobs expire after 10 minutes. Nothing here can print in a single call.

import Foundation
import SupvanCore
import SupvanLabels

/// What the tools need from the host: a connected driver and an image loader.
/// The executable supplies CoreBluetooth and ImageIO on macOS, or the simulator.
public protocol PrinterBackend: AnyObject, Sendable {
    var simulated: Bool { get }
    /// Connect (or reuse the connection) and return a ready driver.
    func driver(profile: ProtocolProfile) async throws -> E11Driver
    func releaseConnection()
    /// The printer behind this driver, for stock accounting. Hosts without a physical peripheral can return nil.
    func physicalPrinterID(for driver: E11Driver) throws -> UUID?
    /// Load one image as a thresholded 1-bit bitmap, plus loader warnings.
    func loadImage(path: String, threshold: UInt8) throws -> (Bitmap, [String])
    /// Image files in a folder, sorted.
    func images(inFolder path: String) throws -> [String]
    /// Where the frame log goes, for the reply text.
    var frameLogPath: String { get }
    /// Optional on-device barcode decoder (Apple Vision on macOS) for scanability preflight.
    func barcodeDecoder() -> BarcodeDecoder?
    /// Whether this host's shared frame/transport logging path redacts sensitive payloads at source.
    /// Defaults to false (fail-closed) so unredacted logging paths withhold sensitive printing.
    var supportsSourcePayloadRedaction: Bool { get }
}

public extension PrinterBackend {
    func releaseConnection() {}
    func physicalPrinterID(for driver: E11Driver) throws -> UUID? { nil }
    func barcodeDecoder() -> BarcodeDecoder? { nil }
    var supportsSourcePayloadRedaction: Bool { false }
}

public struct PendingJob: Sendable {
    public let id: String
    public let created: Date
    public let job: PrintJob
    public let profile: ProtocolProfile
    public let names: [String]
    public let summary: String
    public let sensitive: Bool

    public init(id: String, created: Date, job: PrintJob, profile: ProtocolProfile,
                names: [String], summary: String, sensitive: Bool = false) {
        self.id = id
        self.created = created
        self.job = job
        self.profile = profile
        self.names = names
        self.summary = summary
        self.sensitive = sensitive
    }

    func historyBatch(confirmed: Int, date: Date) -> PrintBatch? {
        guard !sensitive else { return nil }
        let pages = job.pages
        guard confirmed > 0, !pages.isEmpty else { return nil }
        let cycles = confirmed / pages.count
        let extra = confirmed % pages.count
        let labels = pages.indices.compactMap { index -> SavedLabel? in
            let copies = cycles + (index < extra ? 1 : 0)
            guard copies > 0 else { return nil }
            return SavedLabel(path: "/mcp/\(id)/\(index + 1)", name: names[index], dots: pages[index],
                              lengthMM: job.labelLengthMM, requiredTape: job.tape, copies: copies, done: true)
        }
        var batch = PrintBatch(date: date, labels: labels)
        batch.source = "MCP"
        batch.lastLabelIndex = (confirmed - 1) % pages.count
        return batch
    }
}

public final class PrinterTools: @unchecked Sendable {
    public let backend: PrinterBackend
    public var now: @Sendable () -> Date = { Date() }
    public static let jobLifetime: TimeInterval = 600
    private var pending: [String: PendingJob] = [:]
    private let lock = NSLock()
    private let usageStore: PrintUsageStore
    public let templateLibrary: PersonalTemplateLibrary
    /// Read-only: the catalogue tools never write to it.
    public let catalogueStore: HouseholdCatalogueStore
    public let clientID: String
    public let agentLimits: AgentLimits?
    public let quotaTracker: AgentQuotaTracker
    private let explicitHandover: PrinterHandoverCoordinator?

    public init(backend: PrinterBackend,
                usageStore: PrintUsageStore = .applicationDefault,
                templateLibrary: PersonalTemplateLibrary? = nil,
                handover: PrinterHandoverCoordinator? = nil,
                clientID: String = "supvan-mcp",
                agentLimits: AgentLimits? = nil,
                quotaStoreDirectory: URL? = nil) {
        self.backend = backend
        self.usageStore = usageStore
        self.templateLibrary = templateLibrary ?? PersonalTemplateLibrary(directory: usageStore.directory.appendingPathComponent("Templates", isDirectory: true))
        self.explicitHandover = handover
        self.catalogueStore = HouseholdCatalogueStore(directory: usageStore.directory)
        self.clientID = clientID
        self.agentLimits = agentLimits
        self.quotaTracker = AgentQuotaTracker(directory: quotaStoreDirectory)
    }

    private var activeHandover: PrinterHandoverCoordinator? {
        if let explicitHandover { return explicitHandover }
        return backend.simulated ? nil : PrinterHandoverCoordinator(directory: usageStore.directory)
    }

    private var telemetryStore: PrinterTelemetryStore {
        activeHandover?.telemetryStore ?? PrinterTelemetryStore(directory: usageStore.directory)
    }

    // MARK: Arguments

    struct Settings {
        var tape: TapeKind = .continuous
        var density = 5
        var copies = 1
        var threshold: UInt8 = 144
        var profile: ProtocolProfile = .eSeries
        var lengthMM: Int?
        var sensitive = false
    }

    func settings(_ a: JSON) throws -> Settings {
        var s = Settings()
        if let t = a["tape"]?.string {
            switch t {
            case "continuous": s.tape = .continuous
            case "die-cut", "dieCut": s.tape = .dieCut
            default: throw ToolError("tape is continuous or die-cut")
            }
        } else if let id = a["template"]?.string, (try? Template.load(id, library: templateLibrary))?.tape == "die-cut" {
            s.tape = .dieCut   // the template's hint, when the caller didn't choose
        } else if a["template_json"]?["tape"]?.string == "die-cut" {
            s.tape = .dieCut
        }
        if let p = a["profile"]?.string {
            switch p {
            case "e-series": s.profile = .eSeries
            case "g15": s.profile = .g15
            default: throw ToolError("profile is e-series or g15")
            }
        }
        if let d = a["density"]?.int {
            guard s.profile.densityRange.contains(d) else { throw ToolError("density for \(s.profile.rawValue) is \(s.profile.densityRange)") }
            s.density = d
        }
        if let c = a["copies"]?.int {
            guard (1...200).contains(c) else { throw ToolError("copies is 1 to 200") }
            s.copies = c
        }
        if let t = a["threshold"]?.int {
            guard (1...254).contains(t) else { throw ToolError("threshold is 1 to 254") }
            s.threshold = UInt8(t)
        }
        if let l = a["length_mm"]?.int {
            guard (5...300).contains(l) else { throw ToolError("length_mm is 5 to 300") }
            s.lengthMM = l
        }
        if let sens = a["sensitive"] {
            guard let flag = sens.bool else { throw ToolError("sensitive must be true or false") }
            s.sensitive = flag
        }
        return s
    }

    struct Prepared {
        let name: String
        let page: Bitmap
        let printed: Bitmap
        let lengthMM: Int
        let warnings: [String]
        let scanReport: ScanPreflight.Report?
    }

    func prepare(_ bitmap: Bitmap, name: String, extraWarnings: [String], s: Settings, filledTemplate: Template? = nil) throws -> Prepared {
        let len = s.lengthMM ?? LabelLayout.lengthMM(forWidth: bitmap.width)
        let layout = LabelLayout(labelLengthMM: len, profile: s.profile)
        let page = layout.page(for: bitmap)
        let printed = try layout.printedDots(for: bitmap)
        let scanReport: ScanPreflight.Report?
        if let filledTemplate {
            scanReport = try ScanPreflight.evaluate(filledTemplate: filledTemplate, printedDots: printed,
                                                    layout: layout, decoder: backend.barcodeDecoder(),
                                                    redacted: s.sensitive)
        } else if let decoder = backend.barcodeDecoder() {
            scanReport = ScanPreflight.evaluate(printedDots: printed, lengthMM: len, profile: s.profile,
                                                decoder: decoder, redacted: s.sensitive)
        } else {
            scanReport = nil
        }
        let scanWarnings = scanReport?.warnings ?? []
        let resolvedName = s.sensitive ? name : name
        return Prepared(name: resolvedName, page: page, printed: printed, lengthMM: len,
                        warnings: extraWarnings + layout.warnings(for: bitmap) + scanWarnings,
                        scanReport: scanReport)
    }

    func redactedError(_ error: Error, sensitive: Bool) -> Error {
        guard sensitive else { return error }
        if error is ToolError || error is AgentQuotaError { return error }
        if case LabelError.missingFields(let fields) = error {
            return LabelError.missingFields(fields)
        }
        return ToolError("Could not prepare sensitive label (details redacted to avoid exposing private content).")
    }

    func labels(from a: JSON, s: Settings, preview: Bool) throws -> [Prepared] {
        do {
            return try buildLabels(from: a, s: s, preview: preview)
        } catch {
            throw redactedError(error, sensitive: s.sensitive)
        }
    }

    private func buildLabels(from a: JSON, s: Settings, preview: Bool) throws -> [Prepared] {
        if a["series"] != nil {
            let templates = ["template", "template_json"].filter { a[$0] != nil }
            let incompatible = ["description", "path", "paths", "folder", "data", "records", "sheet"]
            guard templates.count == 1, !incompatible.contains(where: { a[$0] != nil }) else {
                throw ToolError("Use series with one template and optional fixed fields.")
            }
        }
        if let input = a["description"] {
            let otherInputs = ["path", "paths", "folder", "template", "template_json", "data", "fields", "records", "sheet"]
            guard !otherInputs.contains(where: { a[$0] != nil }), let prompt = input.string else {
                throw ToolError("Pass a text description on its own, or choose an image or template input.")
            }
            let draft = try DescriptionDraft.interpreting(prompt)
            let base = Template(name: "Described label", lengthMM: s.lengthMM ?? 50, elements: [])
            let label = try draft.template(on: base, profile: s.profile)
            let result = try Renderer.render(label, redactWarnings: s.sensitive)
            let displayName = s.sensitive
                ? SensitiveLabel.redactedDisplayName
                : (draft.title.isEmpty ? base.name : draft.title)
            return [try prepare(result.bitmap, name: displayName,
                                extraWarnings: result.warnings, s: s, filledTemplate: label)]
        }
        if a["template"] != nil || a["template_json"] != nil { return try templateLabels(a, s: s, preview: preview) }
        var paths: [String] = []
        if let p = a["path"]?.string { paths.append(p) }
        if let ps = a["paths"]?.array { paths += ps.compactMap(\.string) }
        if let f = a["folder"]?.string { paths += try backend.images(inFolder: f) }
        guard !paths.isEmpty else { throw ToolError("give a description, template, path, paths or folder") }
        guard paths.count <= 200 else { throw ToolError("at most 200 images per job") }
        return try paths.enumerated().map { idx, p in
            let (b, w) = try backend.loadImage(path: p, threshold: s.threshold)
            let name = s.sensitive ? SensitiveLabel.redactedName(index: idx + 1, total: paths.count) : (p as NSString).lastPathComponent
            return try prepare(b, name: name, extraWarnings: w, s: s)
        }
    }

    /// Template from a file (`template`) or inline (`template_json`), filled from
    /// `data` (CSV path), `records` (array of objects) or `fields` (one object).
    func templateLabels(_ a: JSON, s: Settings, preview: Bool) throws -> [Prepared] {
        let t: Template
        if let path = a["template"]?.string {
            t = try Template.load(path, library: templateLibrary)
        } else if let inline = a["template_json"] {
            t = try Template.decode(inline.serialized())
        } else { throw ToolError("template must be a path; use template_json for an inline template") }
        func strings(_ j: JSON) -> [String: String] {
            guard case .object(let o) = j else { return [:] }
            return o.compactMapValues { v in
                switch v {
                case .string(let s): return s
                case .number(let n): return Int(exactly: n).map { String($0) } ?? String(n)
                case .bool(let b): return String(b)
                default: return nil
                }
            }
        }
        let fields = a["fields"].map(strings) ?? [:]
        var s2 = s
        s2.lengthMM = t.lengthMM
        let dateContext = LabelDateContext()
        if let request = a["series"] {
            guard let field = request["field"]?.string, let first = request["first"]?.string,
                  let count = request["count"]?.int else {
                throw ToolError("A series needs field, first and an integer count.")
            }
            let series = try NumberedLabelSeries(template: t, field: field, first: first, count: count, values: fields, dateContext: dateContext)
            return try series.identifiers.indices.map { index in
                let filled = try series.filledTemplate(at: index)
                let rendered = try Renderer.renderResolved(filled, redactWarnings: s.sensitive)
                let name = s.sensitive
                    ? SensitiveLabel.redactedName(index: index + 1, total: series.identifiers.count)
                    : series.identifiers[index]
                return try prepare(rendered.bitmap, name: name, extraWarnings: rendered.warnings, s: s2, filledTemplate: filled)
            }
        }
        // A preview with no values uses the template's samples; staging a print never does.
        let noInput = fields.isEmpty && a["data"] == nil && a["records"] == nil
        var records: [[String: String]] = [preview && noInput ? t.sample ?? [:] : fields]
        if let d = a["data"]?.string {
            let csv = try CSVTable.load(path: d, sheet: a["sheet"]?.string)
            records = csv.records.map { $0.merging(fields) { _, f in f } }
        } else if let rs = a["records"]?.array {
            records = rs.map { strings($0).merging(fields) { _, f in f } }
        }
        guard !records.isEmpty else { throw ToolError("no rows to print") }
        guard records.count <= 200 else { throw ToolError("at most 200 labels per job") }
        return try records.enumerated().map { n, rec in
            let filled = try t.filled(with: rec, dateContext: dateContext)
            let r = try Renderer.renderResolved(filled, redactWarnings: s.sensitive)
            let name = s.sensitive
                ? SensitiveLabel.redactedName(index: n + 1, total: records.count)
                : (records.count == 1 ? t.name : "\(t.name) row \(n + 1)")
            return try prepare(r.bitmap, name: name,
                               extraWarnings: r.warnings, s: s2, filledTemplate: filled)
        }
    }

    /// Icons at 48 dots in rows of 8, 8 dots apart, for a quick look.
    static func iconSheet(_ names: [String]) -> Bitmap {
        let cell = 56, cols = min(8, max(1, names.count)), rows = (names.count + 7) / 8
        var c = Canvas(width: cols * cell + 8, height: rows * cell + 8)
        for (i, n) in names.enumerated() {
            guard let (set, name) = Icons.find(n), let bm = set.bitmap(name, atMost: 48) else { continue }
            let x0 = 8 + (i % 8) * cell, y0 = 8 + (i / 8) * cell
            for (y, row) in bm.ink.enumerated() { for (x, ink) in row.enumerated() where ink { c.set(x0 + x, y0 + y) } }
        }
        return c.bitmap
    }

    func describe(_ ls: [Prepared], s: Settings) -> String {
        var lines = ls.map { l in
            var entry = "\(l.name): \(l.page.width) x \(l.page.height) dots, \(l.lengthMM) mm"
            if let scan = l.scanReport, scan.hasCodes {
                entry += "\n  scan preflight: \(scan.summary)"
            }
            if !l.warnings.isEmpty {
                entry += "\n  warning: " + l.warnings.joined(separator: "\n  warning: ")
            }
            return entry
        }
        lines.append("\(ls.count * s.copies) label(s): \(s.tape == .dieCut ? "die-cut" : "continuous") tape, density \(s.density), \(s.profile.rawValue) profile.")
        let length = ls.reduce(0) { $0 + $1.lengthMM } * s.copies
        lines.append("Estimated tape: \(length) mm" + (s.tape == .dieCut ? " plus stock gaps." : "."))
        if s.sensitive {
            lines.append("Sensitive mode: \(SensitiveLabel.scopeSummary) Preview raster is omitted from assistant output.")
        } else if ls.count > 3 {
            lines.append("Showing individual previews for labels 1-3 of \(ls.count); call batch_contact_sheet to view numbered contact-sheet pages for all \(ls.count) labels.")
        }
        return lines.joined(separator: "\n")
    }

    func previews(_ ls: [Prepared], sensitive: Bool = false, limit: Int = 3) -> [ToolResult.Content] {
        guard !sensitive else { return [] }
        return ls.prefix(limit).map { .image(data: PNG.encode($0.printed, scale: 2), mimeType: "image/png") }
    }

    func stage(_ ls: [Prepared], s: Settings) throws -> ToolResult {
        if s.sensitive {
            guard backend.supportsSourcePayloadRedaction else {
                throw ToolError(SensitiveLabel.sourceRedactionUnavailableMessage)
            }
        }
        // One job per distinct length; the driver prints 1:1 per length.
        let lengths = Set(ls.map(\.lengthMM))
        guard lengths.count == 1, let len = lengths.first else {
            throw ToolError("all labels in one job must share a length (got \(lengths.sorted()) mm); split the job or pass length_mm")
        }
        let job = PrintJob(pages: ls.map(\.page), copies: s.copies, density: s.density, tape: s.tape,
                           labelLengthMM: len, sensitive: s.sensitive)
        let id = String(UUID().uuidString.prefix(8)).lowercased()
        let summary = describe(ls, s: s)
        let requestedCopies = ls.count * max(1, s.copies)
        let requestedTapeMM = requestedCopies * len
        lock.lock()
        let t = now()
        pending = pending.filter { t.timeIntervalSince($0.value.created) < Self.jobLifetime }
        if let limits = agentLimits {
            let activeCopies = pending.values.reduce(0) { $0 + $1.job.pages.count * max(1, $1.job.copies) }
            let activeTapeMM = pending.values.reduce(0) { $0 + $1.job.pages.count * max(1, $1.job.copies) * $1.job.labelLengthMM }
            do {
                try quotaTracker.check(
                    clientID: clientID,
                    copies: requestedCopies,
                    tapeMM: requestedTapeMM,
                    pendingCopies: activeCopies,
                    pendingTapeMM: activeTapeMM,
                    limits: limits,
                    now: t
                )
            } catch {
                lock.unlock()
                throw error
            }
        }
        pending[id] = PendingJob(id: id, created: t, job: job, profile: s.profile,
                                 names: ls.map(\.name), summary: summary, sensitive: s.sensitive)
        lock.unlock()
        let confirmNote = s.sensitive
            ? "Not printed yet. Confirm dimensions, tape and sensitive scope with the user; to print, call confirm_print with job_id \"\(id)\" and confirm: true within 10 minutes."
            : "Not printed yet. Show the preview to the user; to print, call confirm_print with job_id \"\(id)\" and confirm: true within 10 minutes."
        let text = summary + "\n\n" + confirmNote
            + (backend.simulated ? "\n(Simulated printer: nothing will reach real hardware.)" : "")
        return ToolResult([.text(text)] + previews(ls, sensitive: s.sensitive))
    }

    // MARK: Tools

    public var tools: [Tool] {
        let common: [String: JSON] = [
            "tape": ["type": "string", "enum": ["continuous", "die-cut"], "description": "Tape type. Default continuous."],
            "density": ["type": "integer", "description": "Burn density. e-series 1-19, g15 1-7. Default 5."],
            "copies": ["type": "integer", "minimum": 1, "maximum": 200, "description": "Copies of each label. Default 1."],
            "profile": ["type": "string", "enum": ["e-series", "g15"], "description": "Wire profile (ADR 0001). Default e-series."],
            "length_mm": ["type": "integer", "description": "Label length in mm. Default: image width / 8, rounded up."],
        ]
        var imageProps = common
        imageProps["description"] = ["type": "string", "maxLength": 2000, "description": "Describe one label in words. Quote exact title, subtitle and QR contents. Supports a border and named icons. Defaults to 50 mm. Use instead of image or template inputs."]
        imageProps["path"] = ["type": "string", "description": "Absolute path to one PNG."]
        imageProps["paths"] = ["type": "array", "items": ["type": "string"], "description": "Absolute paths to PNGs."]
        imageProps["folder"] = ["type": "string", "description": "Folder of PNGs, printed in name order."]
        imageProps["template"] = ["type": "string", "description": "A starter or personal (`my:<slug>`) template id from list_templates, or an absolute path to a template JSON (docs/TEMPLATES.md). Use instead of path/paths/folder. preview_label with no values renders the template's sample."]
        imageProps["template_json"] = ["type": "object", "description": "An inline template object, same schema as the file."]
        imageProps["data"] = ["type": "string", "description": "With a template: absolute path to a .csv, .tsv or .xlsx; one label per row, header columns fill {{fields}}."]
        imageProps["sheet"] = ["type": "string", "description": "With an .xlsx data file: sheet name or 1-based number. Default the first sheet."]
        imageProps["series"] = ["type": "object", "description": "Number one template field per label. Other fields stay fixed. Example: BIN-001 through BIN-006.",
                                "required": ["field", "first", "count"],
                                "properties": ["field": ["type": "string"], "first": ["type": "string"],
                                               "count": ["type": "integer", "minimum": 1, "maximum": 200]]]
        imageProps["records"] = ["type": "array", "items": ["type": "object"], "description": "With a template: one label per object of field values."]
        imageProps["fields"] = ["type": "object", "description": "With a template: field values for a single label (also overrides data columns)."]
        imageProps["threshold"] = ["type": "integer", "minimum": 1, "maximum": 254, "description": "Luma below this is ink. Default 144. No dithering."]
        imageProps["sensitive"] = ["type": "boolean", "description": "Opt-in private label mode (default false). Keeps label text, field values, QR content and raster out of history, frame payload logs and assistant diagnostics while keeping aggregate tape usage."]
        var patternProps = common
        patternProps["print"] = ["type": "boolean", "description": "Stage a print job (still needs confirm_print). Default false: preview only."]
        var sheetProps = imageProps
        sheetProps["page"] = ["type": "integer", "minimum": 1, "description": "1-based contact-sheet page number for large batches. Default 1."]
        sheetProps["page_size"] = ["type": "integer", "minimum": 1, "maximum": .number(Double(BatchContactSheet.maxPageSize)),
                                   "description": "Labels per contact-sheet page (1-24). Default 24."]
        sheetProps["gap_mm"] = ["type": "integer", "minimum": 0, "maximum": 50,
                                "description": "Die-cut gap in mm between labels for total tape estimate. Default 0."]
        sheetProps["remaining_roll"] = ["type": "integer", "minimum": 0,
                                        "description": "Optional remaining roll amount (mm for continuous tape, labels for die-cut) to compute roll usage percentage."]
        sheetProps["printer_id"] = ["type": "string", "description": "Optional printer UUID to read remaining roll balance from PrintUsageStore when remaining_roll is omitted."]
        sheetProps["roll_tag"] = ["type": "string", "description": "Optional 14-hex-digit roll tag used with printer_id to read remaining roll balance from PrintUsageStore."]

        return templateLibraryTools + catalogueTools + formStationTools + [.suggestLabelProject, .suggestLabelIdeas, projectLabelSetTool, householdKitTool,
            Tool(name: "search_icons",
                 description: "Search the bundled 1-bit icons and brand logos by name or tag (e.g. \"battery\", \"instrument\", \"raspberry pi\"). Brand results are prefixed brands: and are trademarks of their owners. Returns names and tags, plus a preview sheet of the top matches at 48 dots. Use a name in a template icon element: {\"type\":\"icon\",\"x\":4,\"y\":4,\"size\":88,\"name\":\"wifi\"}. Does not print.",
                 inputSchema: ["type": "object", "properties": [
                    "query": ["type": "string", "description": "Name or tag. Omit to browse a specific set."],
                    "set": ["type": "string", "enum": ["home", "lucide", "brands"], "description": "Limit results to one icon collection."],
                    "preview": ["type": "boolean", "description": "Include a PNG contact sheet. Set false for a smaller text-only response."],
                    "limit": ["type": "integer", "minimum": 1, "maximum": 100, "description": "Default 24."],
                 ]]) { a in
                let q = a["query"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let set = a["set"]?.string
                if a["set"] != nil, !Icons.sets.contains(where: { $0.id == set }) { return .error("Choose home, lucide or brands.") }
                guard !q.isEmpty || set != nil else { return .error("Give a query or an icon set to browse.") }
                let hits = Icons.search(q, limit: min(100, max(1, a["limit"]?.int ?? 24)), setID: set)
                guard !hits.isEmpty else { return .text("No icons match \"\(q)\".") }
                var list = hits.map { "\($0.identifier)  (\($0.tags.prefix(6).joined(separator: ", ")))" }.joined(separator: "\n")
                if hits.contains(where: { $0.set == "brands" }) { list += "\n\n" + Icons.trademarkNote }
                if a["preview"]?.bool == false { return .text(list) }
                let sheet = Self.iconSheet(hits.prefix(24).map(\.identifier))
                return ToolResult([.text(list), .image(data: PNG.encode(sheet, scale: 2), mimeType: "image/png")])
            },
            Tool(name: "printer_status",
                 description: "Connect to the label printer and report model, battery, loaded tape and any errors. Pass cached: true to read the latest cached read-only telemetry without waking Bluetooth. Does not print.",
                 inputSchema: ["type": "object", "properties": [
                    "profile": common["profile"]!,
                    "cached": ["type": "boolean", "description": "Read cached read-only telemetry without opening Bluetooth. Default false."],
                 ]]) { [self] a in
                if a["cached"]?.bool == true {
                    guard let cached = telemetryStore.load() else {
                        return .text("No cached printer telemetry is available yet. Connect the printer in Supvan Print or call printer_status without cached: true.")
                    }
                    return .text(cached.formattedSummary(now: now()))
                }
                let s = try settings(a)
                let lease: PrinterLease?
                if let handover = activeHandover {
                    do {
                        lease = try await handover.acquire(owner: "supvan-mcp", reason: "printer_status")
                    } catch let error as PrinterHandoverError {
                        if let cached = telemetryStore.load() {
                            return .error("\(error.description)\n\n\(cached.formattedSummary(now: now()))")
                        }
                        return .error(error.description)
                    }
                } else {
                    lease = nil
                }
                defer {
                    backend.releaseConnection()
                    lease?.release()
                }
                let d = try await backend.driver(profile: s.profile)
                let info = try await d.info()
                if activeHandover != nil {
                    let telemetry = PrinterTelemetry.from(
                        printerName: info.deviceName,
                        info: info,
                        status: info.status,
                        tape: info.tape,
                        connected: false,
                        owner: nil,
                        source: backend.simulated ? "supvan-mcp (simulator)" : "supvan-mcp",
                        observedAt: now()
                    )
                    try? telemetryStore.save(telemetry)
                }
                var lines = ["Model: \(info.deviceName ?? "unknown"), firmware \(info.firmware.map(String.init) ?? "unknown")"]
                if let t = info.tape { lines.append("Tape: \(t.kind.rawValue) \(t.widthMM) x \(t.lengthMM) mm, gap \(t.gapMM) mm, id \(t.labelId)") }
                else { lines.append("Tape: not reported") }
                if let st = info.status {
                    lines.append("Battery: \(st.batteryLevel.map { "\($0)/4" } ?? "unknown")\(st.batteryVolts.map { String(format: " (%.2f V)", $0) } ?? "")\(st.charging ? ", charging" : "")")
                    lines += st.errors.map { "Error: \($0)" } + st.displayWarnings.map { "Warning: \($0)" }
                }
                lines.append("Frame log: \(backend.frameLogPath)")
                return .text(lines.joined(separator: "\n"))
            },
            Tool(name: "preview_label",
                 description: "Render a described label, PNG label(s), or a template filled from CSV rows or field values, exactly as they would print (1-bit, true dots, unprintable ends removed) and return the preview images, scan preflight and warnings. Never prints.",
                 inputSchema: ["type": "object", "properties": .object(imageProps)]) { [self] a in
                let s = try settings(a)
                let ls = try labels(from: a, s: s, preview: true)
                return ToolResult([.text(describe(ls, s: s))] + previews(ls, sensitive: s.sensitive))
            },
            Tool(name: "batch_contact_sheet",
                 description: "Render a numbered whole-batch contact-sheet PNG proof (up to 24 labels per page, paginated for larger batches) including every label's identifier, quantity, tape total and optional tracked roll percentage. Never prints and never silently omits labels.",
                 inputSchema: ["type": "object", "properties": .object(sheetProps)]) { [self] a in
                let s = try settings(a)
                let ls = try labels(from: a, s: s, preview: true)
                let page = a["page"]?.int ?? 1
                if a["page"] != nil && a["page"]?.int == nil { throw ToolError("page must be an integer >= 1") }
                let pageSize = a["page_size"]?.int ?? BatchContactSheet.defaultPageSize
                if a["page_size"] != nil && a["page_size"]?.int == nil { throw ToolError("page_size must be an integer from 1 to \(BatchContactSheet.maxPageSize)") }
                let gapMM = a["gap_mm"]?.int ?? 0
                guard (0...50).contains(gapMM) else { throw ToolError("gap_mm must be 0 to 50") }
                var remainingRoll = a["remaining_roll"]?.int
                if a["remaining_roll"] != nil && remainingRoll == nil { throw ToolError("remaining_roll must be a non-negative integer") }
                if let rem = remainingRoll, rem < 0 { throw ToolError("remaining_roll must be >= 0") }
                if remainingRoll == nil, let printerRaw = a["printer_id"]?.string {
                    guard let printerUUID = UUID(uuidString: printerRaw) else {
                        throw ToolError("printer_id must be a valid UUID")
                    }
                    let roll = UsageRoll(kind: s.tape, tag: a["roll_tag"]?.string)
                    remainingRoll = try? usageStore.load().remaining(for: roll, printer: printerUUID)
                }
                let entries = ls.enumerated().map { idx, item in
                    BatchContactSheet.Entry(
                        index: idx + 1,
                        identifier: item.name,
                        page: item.page,
                        printed: item.printed,
                        lengthMM: item.lengthMM,
                        copies: s.copies,
                        warnings: item.warnings,
                        tape: s.tape
                    )
                }
                let sheet = try BatchContactSheet.render(
                    entries,
                    options: .init(page: page, pageSize: pageSize, scale: 2, gapMM: gapMM, remainingRollAmount: remainingRoll)
                )
                if s.sensitive {
                    let note = sheet.textSummary() + "\nSensitive mode: contact-sheet raster is withheld from assistant output."
                    return ToolResult([.text(note)])
                }
                return ToolResult([.text(sheet.textSummary()), .image(data: sheet.pngData(), mimeType: "image/png")])
            },
            Tool(name: "print_labels",
                 description: "Stage a described label, PNG label(s), or a template with data, for printing. Returns a preview and a job_id; nothing prints until confirm_print is called with that job_id and confirm: true. Show the preview to the user first.",
                 inputSchema: ["type": "object", "properties": .object(imageProps)]) { [self] a in
                let s = try settings(a)
                return try stage(try labels(from: a, s: s, preview: false), s: s)
            },
            Tool(name: "test_pattern",
                 description: "The hardware bring-up pattern: border, 10 mm grid and ruler ticks. Preview by default; with print: true it stages a job that still needs confirm_print.",
                 inputSchema: ["type": "object", "properties": .object(patternProps)]) { [self] a in
                var s = try settings(a)
                let len = s.lengthMM ?? 50
                s.lengthMM = len
                let p = try prepare(TestPattern.borderAndGrid(lengthMM: len), name: "test pattern \(len) mm", extraWarnings: [], s: s)
                if a["print"]?.bool == true { return try stage([p], s: s) }
                return ToolResult([.text(describe([p], s: s))] + previews([p]))
            },
            Tool(name: "confirm_print",
                 description: "Print a job staged by print_labels or test_pattern. Requires the job_id and confirm: true. Uses tape; only call after the user has seen the preview and agreed.",
                 inputSchema: ["type": "object", "required": ["job_id", "confirm"], "properties": [
                    "job_id": ["type": "string"],
                    "confirm": ["type": "boolean", "description": "Must be true."],
                 ]]) { [self] a in
                guard a["confirm"]?.bool == true else { return .error("Not printed: confirm must be true.") }
                guard let id = a["job_id"]?.string else { return .error("job_id is required") }
                guard let job = take(id) else { return .error("No staged job \(id). It may have expired or already printed; stage it again.") }
                guard now().timeIntervalSince(job.created) < Self.jobLifetime else { return .error("Job \(id) expired; stage it again.") }
                if job.sensitive && !backend.supportsSourcePayloadRedaction {
                    return .error("Not printed: \(SensitiveLabel.sourceRedactionUnavailableMessage)")
                }
                if let limits = agentLimits {
                    let requestedCopies = job.job.pages.count * max(1, job.job.copies)
                    let requestedTapeMM = requestedCopies * job.job.labelLengthMM
                    do {
                        try quotaTracker.check(
                            clientID: clientID,
                            copies: requestedCopies,
                            tapeMM: requestedTapeMM,
                            limits: limits,
                            now: now()
                        )
                    } catch {
                        return .error("Not printed: \(error)")
                    }
                }
                let lease: PrinterLease?
                if let handover = activeHandover {
                    do {
                        lease = try await handover.acquire(owner: "supvan-mcp", reason: "confirm_print")
                    } catch let error as PrinterHandoverError {
                        return .error("Not printed: \(error.description)")
                    }
                } else {
                    lease = nil
                }
                defer {
                    backend.releaseConnection()
                    lease?.release()
                }
                let d = try await backend.driver(profile: job.profile)
                if job.sensitive && !d.channel.supportsSensitivePayloadRedaction {
                    return .error("Not printed: \(SensitiveLabel.sourceRedactionUnavailableMessage)")
                }
                let st = try await d.handshake()
                if let e = st.errors.first { return .error("Not printed: \(e)") }
                let printer = backend.simulated ? nil : try backend.physicalPrinterID(for: d)
                var warnings: [String] = []
                func recordConfirmed(_ count: Int) {
                    if count > 0, let limits = agentLimits {
                        try? quotaTracker.record(
                            clientID: clientID,
                            copies: count,
                            tapeMM: count * job.job.labelLengthMM,
                            windowSeconds: limits.effectiveWindowSeconds,
                            now: now()
                        )
                    }
                    guard !job.sensitive, !backend.simulated, !(d.channel.transport is SimulatedPrinter),
                          let batch = job.historyBatch(confirmed: count, date: now()) else { return }
                    do {
                        try QueueStore(directory: usageStore.directory).record(batch)
                        #if os(macOS)
                        DistributedNotificationCenter.default().postNotificationName(QueueStore.historyChanged, object: nil, userInfo: nil, deliverImmediately: true)
                        #endif
                    } catch {
                        warnings.append("Printed output could not be saved to History. \(error.localizedDescription)")
                    }
                }
                do {
                    let count = try await AccountedPrint.send(job.job, using: d, printer: printer, store: usageStore, warning: { warnings.append($0) })
                    recordConfirmed(count)
                    if activeHandover != nil, let postInfo = try? await d.info() {
                        let telemetry = PrinterTelemetry.from(
                            printerName: postInfo.deviceName,
                            info: postInfo,
                            status: postInfo.status,
                            tape: postInfo.tape,
                            connected: false,
                            owner: nil,
                            source: backend.simulated ? "supvan-mcp (simulator)" : "supvan-mcp",
                            observedAt: now()
                        )
                        try? telemetryStore.save(telemetry)
                    }
                } catch {
                    if let failure = error as? AccountedPrintFailure { recordConfirmed(failure.confirmed) }
                    return .error(([String(describing: error)] + warnings).joined(separator: "\n"))
                }
                let headline = job.sensitive ? "Printed private job \(id)." : "Printed job \(id)."
                let logLine = job.sensitive ? "Frame log: \(backend.frameLogPath) (payloads redacted)" : "Frame log: \(backend.frameLogPath)"
                return .text(([headline, job.summary, logLine] + warnings).joined(separator: "\n"))
            },
        ]
    }

    private func take(_ id: String) -> PendingJob? {
        lock.lock(); defer { lock.unlock() }
        return pending.removeValue(forKey: id)
    }

    public var pendingCount: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
}

public struct ToolError: Error, CustomStringConvertible {
    public let description: String
    public init(_ d: String) { description = d }
}
