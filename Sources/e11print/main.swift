// e11print: print PNGs 1:1 on a Katasymbol E11 over Bluetooth LE.
//
//   e11print scan
//   e11print status
//   e11print test-pattern [--length 50] [--tape continuous]
//   e11print [print] <file.png | folder/> [options]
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

import SupvanCore
import Foundation
#if os(macOS)
import SupvanMac
#endif

struct Options {
    var command = "print"
    var paths: [String] = []
    var tape: TapeKind = .continuous
    var lengthMM: Int?
    var density = 5
    var copies = 1
    var threshold: UInt8 = 144
    var profile: ProtocolProfile = .eSeries
    var printer: UUID?
    var simulate = false
    var logPath: String?
    var yes = false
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
        case "scan", "status", "test-pattern", "print":
            if o.paths.isEmpty && o.command == "print" { o.command = a } else { o.paths.append(a) }
        case "--tape":
            switch value() {
            case "continuous": o.tape = .continuous
            case "die-cut", "diecut": o.tape = .dieCut
            default: fail("--tape is continuous or die-cut")
            }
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
        case "-h", "--help":
            print(usage); exit(0)
        default:
            if a.hasPrefix("-") { fail("unknown option \(a)") }
            o.paths.append(a)
        }
        i += 1
    }
    return o
}

let usage = """
usage: e11print scan | status | test-pattern [options] | [print] <file.png|folder> [options]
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

func labels(_ o: Options) throws -> [Label] {
    if o.command == "test-pattern" {
        let len = o.lengthMM ?? 50
        let b = TestPattern.borderAndGrid(lengthMM: len)
        let layout = LabelLayout(labelLengthMM: len, profile: o.profile)
        return [Label(name: "test pattern \(len) mm", page: b, lengthMM: len, warnings: layout.warnings(for: b))]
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

func makeChannel(_ o: Options) async throws -> (FrameChannel, String) {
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
        return (ch, where_)
    }
    #if os(macOS)
    let ble = BLETransport()
    print("Connecting\(o.printer.map { " to \($0)" } ?? "")… (close the Katasymbol phone app first)")
    try await ble.connect(to: o.printer)
    print("Connected to \(ble.connectedName ?? "printer") \(ble.connectedID?.uuidString ?? "")")
    let ch = FrameChannel(transport: ble)
    ch.logger = logger
    return (ch, where_)
    #else
    fail("Bluetooth needs macOS; use --simulate")
    #endif
}

func confirm(_ q: String) -> Bool {
    print("\(q) [y/N] ", terminator: "")
    return (readLine() ?? "").lowercased().hasPrefix("y")
}

func run() async throws {
    let o = parse(Array(CommandLine.arguments.dropFirst()))
    switch o.command {
    case "scan":
        #if os(macOS)
        let found = try await BLETransport().scan(seconds: 6)
        if found.isEmpty { print("No printers found. Is the E11 on and the phone app closed?") }
        for p in found { print("\(p.id.uuidString)  \(p.name)  RSSI \(p.rssi)") }
        #else
        fail("scan needs macOS")
        #endif
    case "status":
        let (ch, log) = try await makeChannel(o)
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
        let (ch, log) = try await makeChannel(o)
        let d = E11Driver(channel: ch, profile: o.profile)
        let st = try await d.handshake()
        for w in st.displayWarnings { print("Warning: \(w)") }
        if let e = st.errors.first { fail(e) }
        // One job per distinct length so mixed folders still print 1:1.
        var n = 0
        for (len, group) in Dictionary(grouping: ls, by: \.lengthMM).sorted(by: { $0.key < $1.key }) {
            let job = PrintJob(pages: group.map(\.page), copies: o.copies, density: o.density, tape: o.tape, labelLengthMM: len)
            let base = n
            try await d.print(job) { p in
                if p.phase == .sending { print("  label \(base + p.label)/\(total)") }
            }
            n += group.count * o.copies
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
