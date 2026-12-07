// e11print: print PNGs 1:1 on a Katasymbol E11 over Bluetooth LE.
//
//   e11print scan
//   e11print status
//   e11print test-pattern [--length 50] [--tape continuous]
//   e11print reference-strip      the 55 mm Scan Back reference strip: edge staircases, scale bar, QR codes
//   e11print [print] <file.png | folder/> [options]
//   e11print [print] --template <t.json> [--data rows.csv|.xlsx | --field name=value ...] [options]
//   e11print quick "Line one" ["Line two"] [--icon name] [--length mm] [options]
//   e11print prepare <image|folder> --out <new-folder> [--mode illustration|photo|silhouette] [--height-mm 11]
//   e11print templates
//   e11print icons <search words>
//   e11print render --template <t.json> [--data rows.csv|.xlsx | --field ...] --out <folder> [--scale 1]
//
// Options:
//   --tape continuous|die-cut   (default continuous)
//   --length <mm>               label length; default: image width rounded up to whole mm
//   --density <n>               1-7 (g15) or 1-19 (e-series); default 5
//   --copies <n>                default 1
//   --threshold <0-255>         default 144
//   --profile e-series|g15      wire profile, see docs/adr/0001; default e-series
//   --printer <uuid>            skip the scan and connect to this printer
//   --simulate                  print to the built-in simulated printer, no Bluetooth
//   --log <path>                frame log (default ~/Library/Logs/SupvanMac/frames-<date>.log)
//   --yes                       do not ask before printing
//   --template <file.json|id>   render labels from a template file or a starter (`e11print templates`)
//   --data <file.csv|.xlsx>     one label per row; columns fill {{fields}}
//   --sheet <name|n>            .xlsx sheet (default the first)
//   --field name=value          fill one field (repeatable); one label
//   --icon <name>               `quick`: icon at the left (`e11print icons <words>`)
//   --out <folder>              `render`: where to write the PNG previews
//   --scale <n>                 `render`: whole-number zoom for the PNGs (default 1)

import SupvanCore
import SupvanLabels
import Foundation
#if os(macOS)
import SupvanMac
#endif

struct Options {
    var command = "print"
    var paths: [String] = []
    var tape: TapeKind = .continuous
    var tapeSet = false
    var lengthMM: Int?
    var density = 5
    var copies = 1
    var threshold: UInt8 = 144
    var profile: ProtocolProfile = .eSeries
    var printer: UUID?
    var simulate = false
    var logPath: String?
    var yes = false
    var template: String?
    var data: String?
    var sheet: String?
    var fields: [String: String] = [:]
    var out: String?
    var scale = 1
    var artworkMode: String?
    var artworkHeight: Int?
    var icon: String?
}

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(Data("e11print: \(msg)\n".utf8))
    exit(1)
}

func need<T>(_ v: T?, _ msg: String) -> T {
    guard let v else { fail(msg) }
    return v
}

func parse(_ args: [String]) -> Options {
    var o = Options()
    var i = 0
    func value() -> String {
        i += 1
        guard i < args.count else { fail("\(args[i - 1]) needs a value") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "scan", "status", "test-pattern", "reference-strip", "print", "render", "templates", "icons", "quick", "prepare":
            if o.paths.isEmpty && o.command == "print" { o.command = a } else { o.paths.append(a) }
        case "--tape":
            o.tapeSet = true
            switch value() {
            case "continuous": o.tape = .continuous
            case "die-cut", "diecut": o.tape = .dieCut
            default: fail("--tape is continuous or die-cut")
            }
        case "--mode": o.artworkMode = value()
        case "--height-mm": o.artworkHeight = need(Int(value()), "--height-mm needs whole millimetres")
        case "--length": o.lengthMM = need(Int(value()), "--length needs whole millimetres")
        case "--density": o.density = need(Int(value()), "--density needs a number")
        case "--copies": o.copies = max(1, need(Int(value()), "--copies needs a number"))
        case "--threshold": o.threshold = need(UInt8(value()), "--threshold is 0-255")
        case "--profile":
            switch value() {
            case "e-series", "eseries": o.profile = .eSeries
            case "g15": o.profile = .g15
            default: fail("--profile is e-series or g15")
            }
        case "--printer": o.printer = need(UUID(uuidString: value()), "--printer needs a UUID from `e11print scan`")
        case "--simulate": o.simulate = true
        case "--log": o.logPath = value()
        case "--yes", "-y": o.yes = true
        case "--template": o.template = value()
        case "--icon": o.icon = value()
        case "--data": o.data = value()
        case "--sheet": o.sheet = value()
        case "--field":
            let kv = value()
            guard let eq = kv.firstIndex(of: "=") else { fail("--field needs name=value") }
            o.fields[String(kv[..<eq])] = String(kv[kv.index(after: eq)...])
        case "--out": o.out = value()
        case "--scale": o.scale = max(1, min(16, need(Int(value()), "--scale needs a whole number")))
        case "-h", "--help":
            print(usage); exit(0)
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)") }
            o.paths.append(a)
        }
        i += 1
    }
    if o.command != "prepare" && (o.artworkMode != nil || o.artworkHeight != nil) {
        fail("--mode and --height-mm apply to prepare only")
    }
    return o
}

let usage = """
usage: e11print scan | status | test-pattern [options] | reference-strip [options] | [print] <file.png|folder> [options]
       e11print prepare <image|folder> --out <new-folder> [--height-mm 1-12] [--mode illustration|photo|silhouette]
       e11print quick "line one" ["line two"] [--icon name] [options]
       e11print templates | icons <search words>
       e11print [print|render] --template t.json [--data rows.csv|.xlsx | --field k=v ...] [options]
see the top of Sources/e11print/main.swift or README.md for options
"""

func render(_ b: Bitmap, maxWidth: Int = 110) -> String {
    // Two rows per character, one column per dot, cut to the terminal.
    var s = ""
    for y in stride(from: 0, to: b.height, by: 2) {
        for x in 0..<min(b.width, maxWidth) {
            let t = b[x, y], u = y + 1 < b.height && b[x, y + 1]
            s += t && u ? "█" : t ? "▀" : u ? "▄" : " "
        }
        s += "\n"
    }
    return s
}

struct Label { let name: String; let page: Bitmap; let lengthMM: Int; let warnings: [String] }

func cliBarcodeDecoder() -> BarcodeDecoder? {
    #if os(macOS)
    return ClosureBarcodeDecoder(engineName: "Apple Vision") { bitmap in
        try VisionBarcodeScanner.decode(bitmap).map {
            ScanPreflight.DecodedCode(
                kind: $0.symbology == .qr ? .qr : .code128,
                payload: $0.payload,
                boundingBox: DotRect(x: $0.x, y: $0.y, w: $0.width, h: $0.height)
            )
        }
    }
    #else
    return nil
    #endif
}

func labels(_ o: Options) throws -> [Label] {
    if o.command == "test-pattern" {
        let len = o.lengthMM ?? 50
        let b = TestPattern.borderAndGrid(lengthMM: len)
        let layout = LabelLayout(labelLengthMM: len, profile: o.profile)
        return [Label(name: "test pattern \(len) mm", page: b, lengthMM: len, warnings: layout.warnings(for: b))]
    }
    if o.command == "reference-strip" {
        // The Scan Back Guided Reference Strip (ScanBack.swift): one-dot staircases on all four edges
        // show exactly how many rows and columns this printer drops. docs/HARDWARE-TEST.md explains the reading.
        let b = ScanBackReference.GuidedStrip.bitmap()
        let len = ScanBackReference.GuidedStrip.lengthMM
        let layout = LabelLayout(labelLengthMM: len, profile: o.profile)
        return [Label(name: "reference strip \(len) mm", page: b, lengthMM: len, warnings: layout.warnings(for: b))]
    }
    if o.command == "quick" {
        guard !o.paths.isEmpty else { fail("quick needs text, e.g. `e11print quick \"Spare cables\"`") }
        if let i = o.icon, Icons.find(i) == nil { fail("no icon named \(i); try `e11print icons \(i)`") }
        let t = QuickLabel.template(o.paths.prefix(3).joined(separator: "\n"), lengthMM: o.lengthMM, icon: o.icon)
        let r = try Renderer.render(t)
        let layout = LabelLayout(labelLengthMM: t.lengthMM, profile: o.profile)
        return [Label(name: "quick label", page: layout.page(for: r.bitmap), lengthMM: t.lengthMM, warnings: r.warnings + layout.warnings(for: r.bitmap))]
    }
    if let path = o.template {
        let t = try Template.load(path)
        // `render` with no input previews the template's sample values. Printing never
        // falls back to samples: a missing field is an error, not a stranger's data on tape.
        let useSample = o.command == "render" && o.data == nil && o.fields.isEmpty
        var records: [[String: String]] = [useSample ? t.sample ?? [:] : o.fields]
        if let d = o.data {
            let csv = try CSVTable.load(path: d, sheet: o.sheet)
            records = csv.records.map { $0.merging(o.fields) { _, cli in cli } }
            guard !records.isEmpty else { fail("\(d) has a header but no rows") }
        }
        let layout = LabelLayout(labelLengthMM: t.lengthMM, profile: o.profile)
        let dateContext = LabelDateContext()
        let decoder = cliBarcodeDecoder()
        return try records.enumerated().map { n, rec in
            let filled = try t.filled(with: rec, dateContext: dateContext)
            let r = try Renderer.renderResolved(filled)
            let printed = try layout.printedDots(for: r.bitmap)
            let scan = try ScanPreflight.evaluate(filledTemplate: filled, printedDots: printed, layout: layout, decoder: decoder)
            let name = records.count == 1 ? t.name : "\(t.name) row \(n + 1)"
            return Label(name: name, page: layout.page(for: r.bitmap), lengthMM: t.lengthMM,
                         warnings: r.warnings + layout.warnings(for: r.bitmap) + scan.warnings)
        }
    }
    #if os(macOS)
    var urls: [URL] = []
    for p in o.paths {
        let u = URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { fail("no such file: \(p)") }
        urls += isDir.boolValue ? try ImageLoader.files(in: u) : [u]
    }
    guard !urls.isEmpty else { fail("nothing to print") }
    return try urls.map { u in
        let l = try ImageLoader.load(u, threshold: o.threshold)
        let len = o.lengthMM ?? LabelLayout.lengthMM(forWidth: l.bitmap.width)
        let layout = LabelLayout(labelLengthMM: len, profile: o.profile)
        return Label(name: u.lastPathComponent, page: layout.page(for: l.bitmap), lengthMM: len,
                     warnings: l.warnings + layout.warnings(for: l.bitmap))
    }
    #else
    fail("printing images needs macOS (ImageIO); try `e11print test-pattern --simulate`")
    #endif
}

func makeChannel(_ o: Options) async throws -> (FrameChannel, String, UUID?) {
    let logger: FrameLogger
    let where_: String
    #if os(macOS)
    let file = FrameLogFile(url: o.logPath.map { URL(fileURLWithPath: $0) })
    logger = file.logger
    where_ = file.url.path
    #else
    logger = { dir, bytes, label in print("\(dir.rawValue) \(label) \(hex(Array(bytes.prefix(24))))\(bytes.count > 24 ? "…" : "")") }
    where_ = "stdout"
    #endif
    if o.simulate {
        let ch = FrameChannel(transport: SimulatedPrinter(), sleep: { _ in })
        ch.logger = logger
        return (ch, where_, nil)
    }
    #if os(macOS)
    let ble = BLETransport()
    print("Connecting\(o.printer.map { " to \($0)" } ?? "")… (close the Katasymbol phone app first)")
    try await ble.connect(to: o.printer, requiringFamily: .e11)
    guard let connectedID = ble.connectedID else { throw BLEError.disconnected }
    print("Connected to \(ble.connectedName ?? "printer") \(connectedID.uuidString)")
    let ch = FrameChannel(transport: ble)
    ch.logger = logger
    return (ch, where_, connectedID)
    #else
    fail("Bluetooth needs macOS; use --simulate")
    #endif
}

func confirm(_ q: String) -> Bool {
    print("\(q) [y/N] ", terminator: "")
    return (readLine() ?? "").lowercased().hasPrefix("y")
}

func run() async throws {
    var o = parse(Array(CommandLine.arguments.dropFirst()))
    if let p = o.template, !o.tapeSet, (try? Template.load(p))?.tape == "die-cut" { o.tape = .dieCut }
    switch o.command {
    case "prepare":
        #if os(macOS)
        try exportArtwork(o)
        #else
        fail("preparing images needs macOS (ImageIO)")
        #endif
    case "scan":
        #if os(macOS)
        let found = try await BLETransport().scan(seconds: 6)
        if found.isEmpty { print("No printers found. Is the E11 on and the phone app closed?") }
        for p in found { print("\(p.id.uuidString)  \(p.name)  RSSI \(p.rssi)") }
        #else
        fail("scan needs macOS")
        #endif
    case "status":
        let (ch, log, _) = try await makeChannel(o)
        let d = E11Driver(channel: ch, profile: o.profile)
        _ = try await d.handshake()
        let info = try await d.info()
        print("Model: \(info.deviceName ?? "?")  firmware: \(info.firmware.map(String.init) ?? "?")")
        if let t = info.tape {
            print("Tape: \(t.kind.rawValue) \(t.widthMM) x \(t.lengthMM) mm, gap \(t.gapMM) mm, id \(t.labelId), raw type \(t.rawType)")
        } else { print("Tape: not reported") }
        if let s = info.status {
            print("Battery: \(s.batteryLevel.map { "\($0)/4" } ?? "?") \(s.batteryVolts.map { String(format: "(%.2f V)", $0) } ?? "")\(s.charging ? " charging" : "")")
            for e in s.errors { print("Error: \(e)") }
            for w in s.displayWarnings { print("Warning: \(w)") }
        }
        print("Frame log: \(log)")
    case "icons":
        let q = o.paths.joined(separator: " ")
        guard !q.isEmpty else { fail("icons needs search words, e.g. `e11print icons battery`") }
        let hits = Icons.search(q, limit: 40)
        if hits.isEmpty { print("No icons match \"\(q)\"."); return }
        for h in hits { print("\(h.identifier.padding(toLength: 30, withPad: " ", startingAt: 0)) \(h.tags.prefix(6).joined(separator: ", "))") }
        print("Use in a template: { \"type\": \"icon\", \"x\": 4, \"y\": 4, \"size\": 88, \"name\": \"\(hits[0].identifier)\" }")
        if hits.contains(where: { $0.set == "brands" }) { print(Icons.trademarkNote) }
    case "templates":
        for s in StarterTemplates.all {
            let t = s.template
            print("\(s.id.padding(toLength: 20, withPad: " ", startingAt: 0)) \(t.lengthMM) mm\(t.tape == "die-cut" ? " die-cut" : "")  \(t.summary ?? t.name)")
            print("\(String(repeating: " ", count: 21))fields: \(t.fields.joined(separator: ", "))")
        }
    case "render":
        guard o.template != nil else { fail("render needs --template") }
        let dir = URL(fileURLWithPath: ((o.out ?? ".") as NSString).expandingTildeInPath)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (n, l) in try labels(o).enumerated() {
            let url = dir.appendingPathComponent(String(format: "label-%03d.png", n + 1))
            try PNG.encode(l.page, scale: o.scale).write(to: url)
            print("\(url.path): \(l.name), \(l.page.width) x \(l.page.height) dots")
            for w in l.warnings { print("  warning: \(w)") }
        }
    default:
        let ls = try labels(o)
        for l in ls {
            print("\(l.name): \(l.page.width) x \(l.page.height) dots, \(l.lengthMM) mm")
            for w in l.warnings { print("  warning: \(w)") }
        }
        if ls.count == 1 { print(render(ls[0].page)) }
        let total = ls.count * o.copies
        if !o.simulate && !o.yes && !confirm("Print \(total) label\(total == 1 ? "" : "s") on \(o.tape.rawValue) tape, density \(o.density), \(o.profile.rawValue) profile?") {
            print("Not printed."); return
        }
        let (ch, log, printerID) = try await makeChannel(o)
        let d = E11Driver(channel: ch, profile: o.profile)
        let st = try await d.handshake()
        for w in st.displayWarnings { print("Warning: \(w)") }
        if let e = st.errors.first { fail(e) }
        // One job per distinct length so mixed folders still print 1:1.
        let jobs = Dictionary(grouping: ls, by: \.lengthMM).sorted(by: { $0.key < $1.key }).map { length, labels in
            PrintJob(pages: labels.map(\.page), copies: o.copies, density: o.density, tape: o.tape, labelLengthMM: length)
        }
        try await AccountedPrint.sendGroups(jobs, using: d, printer: printerID, warning: { warning in
            FileHandle.standardError.write(Data("e11print: \(warning)\n".utf8))
        }) { label, total in
            print("  label \(label)/\(total)")
        }
        print("Done. Frame log: \(log)")
    }
}

do {
    try await run()
} catch {
    FileHandle.standardError.write(Data("e11print: \(error)\n".utf8))
    exit(1)
}
