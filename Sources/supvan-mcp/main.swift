// supvan-mcp: MCP server for Supvan / Katasymbol label printers, over stdio.
//
//   supvan-mcp [--simulate] [--printer <uuid>] [--log <path>]
//
// Claude Code:    claude mcp add supvan -- /path/to/supvan-mcp
// Claude Desktop: add {"command": "/path/to/supvan-mcp"} under mcpServers.
//
// stdout carries only JSON-RPC; diagnostics go to stderr. Printing always takes
// two tool calls (stage, then confirm_print); see docs/adr/0002-mcp-server.md.

import Foundation
import SupvanCore
import SupvanLabels
import SupvanMCP
#if os(macOS)
import SupvanMac
#endif

func log(_ s: String) { FileHandle.standardError.write(Data("supvan-mcp: \(s)\n".utf8)) }

var simulate = false
var printerID: UUID?
var logPath: String?
var handoverDir: String?
var clientID = "supvan-mcp"
var maxJobCopies: Int?
var maxJobTapeMM: Int?
var maxClientCopies: Int?
var maxClientTapeMM: Int?
var limitWindowSeconds: Int?
var args = Array(CommandLine.arguments.dropFirst())
while !args.isEmpty {
    let a = args.removeFirst()
    switch a {
    case "--simulate": simulate = true
    case "--printer": printerID = args.isEmpty ? nil : UUID(uuidString: args.removeFirst())
    case "--log": logPath = args.isEmpty ? nil : args.removeFirst()
    case "--handover-dir": handoverDir = args.isEmpty ? nil : args.removeFirst()
    case "--client-id":
        guard !args.isEmpty else { log("--client-id requires a value"); exit(2) }
        clientID = args.removeFirst()
    case "--max-job-copies":
        guard !args.isEmpty, let v = Int(args.removeFirst()), v >= 1 else { log("--max-job-copies must be >= 1"); exit(2) }
        maxJobCopies = v
    case "--max-job-tape-mm":
        guard !args.isEmpty, let v = Int(args.removeFirst()), v >= 1 else { log("--max-job-tape-mm must be >= 1"); exit(2) }
        maxJobTapeMM = v
    case "--max-client-copies":
        guard !args.isEmpty, let v = Int(args.removeFirst()), v >= 1 else { log("--max-client-copies must be >= 1"); exit(2) }
        maxClientCopies = v
    case "--max-client-tape-mm":
        guard !args.isEmpty, let v = Int(args.removeFirst()), v >= 1 else { log("--max-client-tape-mm must be >= 1"); exit(2) }
        maxClientTapeMM = v
    case "--limit-window-seconds":
        guard !args.isEmpty, let v = Int(args.removeFirst()), (1...AgentLimits.maxWindowSeconds).contains(v) else {
            log("--limit-window-seconds must be 1..\(AgentLimits.maxWindowSeconds)"); exit(2)
        }
        limitWindowSeconds = v
    case "-h", "--help":
        log("usage: supvan-mcp [--simulate] [--printer <uuid>] [--log <path>] [--handover-dir <dir>] [--client-id <id>] [--max-job-copies <n>] [--max-job-tape-mm <mm>] [--max-client-copies <n>] [--max-client-tape-mm <mm>] [--limit-window-seconds <s>]"); exit(0)
    default: log("unknown option \(a)"); exit(2)
    }
}

final class Backend: PrinterBackend, @unchecked Sendable {
    let simulated: Bool
    let printer: UUID?
    let supportsSourcePayloadRedaction = true
    private var channel: FrameChannel?
    private var drivers: [ProtocolProfile: E11Driver] = [:]
    let frameLogPath: String
    private let logger: FrameLogger
    #if os(macOS)
    private let logFile: FrameLogFile
    private var ble: BLETransport?
    private var selectedPeripheral: UUID?
    #endif

    init(simulated: Bool, printer: UUID?, logPath: String?) {
        self.simulated = simulated
        self.printer = printer
        #if os(macOS)
        logFile = FrameLogFile(url: logPath.map { URL(fileURLWithPath: $0) })
        frameLogPath = logFile.url.path
        logger = logFile.logger
        #else
        frameLogPath = "stderr"
        logger = { dir, bytes, label in log("\(dir.rawValue) \(label) \(hex(Array(bytes.prefix(24))))") }
        #endif
    }

    func driver(profile: ProtocolProfile) async throws -> E11Driver {
        #if os(macOS)
        // Stdio handles one request at a time. Clear expired drivers here, off the Bluetooth delegate queue.
        if let transport = ble, transport.connectedID == nil {
            channel = nil
            drivers.removeAll()
            ble = nil
        }
        #endif
        if channel == nil {
            if simulated {
                channel = FrameChannel(transport: SimulatedPrinter(), sleep: { _ in })
            } else {
                #if os(macOS)
                let t = BLETransport()
                log("connecting\(printer.map { " to \($0)" } ?? "") (close the Katasymbol phone app first)")
                try await t.connect(to: printer ?? selectedPeripheral, requiringFamily: .e11)
                selectedPeripheral = t.connectedID
                t.onDisconnect = { _ in log("disconnected") }
                ble = t
                channel = FrameChannel(transport: t)
                #else
                throw ToolError("Bluetooth needs macOS; run with --simulate")
                #endif
            }
            channel?.logger = logger
        }
        if let d = drivers[profile] { return d }
        let d = E11Driver(channel: channel!, profile: profile)
        _ = try await d.handshake()
        drivers[profile] = d
        return d
    }

    func releaseConnection() {
        #if os(macOS)
        guard let transport = ble else { return }
        transport.disconnect()
        drivers.removeAll()
        channel = nil
        ble = nil
        #endif
    }

    func physicalPrinterID(for driver: E11Driver) throws -> UUID? {
        #if os(macOS)
        guard let transport = driver.channel.transport as? BLETransport, let id = transport.connectedID else {
            throw BLEError.disconnected
        }
        return id
        #else
        return nil
        #endif
    }

    func loadImage(path: String, threshold: UInt8) throws -> (Bitmap, [String]) {
        #if os(macOS)
        let l = try ImageLoader.load(URL(fileURLWithPath: (path as NSString).expandingTildeInPath), threshold: threshold)
        return (l.bitmap, l.warnings)
        #else
        throw ToolError("loading images needs macOS (ImageIO); test_pattern works everywhere")
        #endif
    }

    func images(inFolder path: String) throws -> [String] {
        #if os(macOS)
        return try ImageLoader.files(in: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)).map(\.path)
        #else
        throw ToolError("folders need macOS (ImageIO)")
        #endif
    }

    func barcodeDecoder() -> BarcodeDecoder? {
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
}

let handoverCoordinator = handoverDir.map { PrinterHandoverCoordinator(directory: URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true)) }
let configuredLimits: AgentLimits? = {
    let limits = AgentLimits(
        maxCopiesPerJob: maxJobCopies,
        maxTapeMMPerJob: maxJobTapeMM,
        maxCopiesPerClient: maxClientCopies,
        maxTapeMMPerClient: maxClientTapeMM,
        windowSeconds: limitWindowSeconds
    )
    return limits.isUnbounded ? nil : limits
}()
let quotaDir: URL? = configuredLimits == nil ? nil : (handoverCoordinator?.directory ?? PrintUsageStore.applicationDefault.directory)
let tools = PrinterTools(backend: Backend(simulated: simulate, printer: printerID, logPath: logPath),
                         handover: handoverCoordinator,
                         clientID: clientID,
                         agentLimits: configuredLimits,
                         quotaStoreDirectory: quotaDir)
let server = MCPServer(
    name: "supvan-mcp", version: "0.1.0",
    instructions: "Prints 1:1 labels on a Supvan/Katasymbol E11. Printing uses tape: stage with print_labels or test_pattern(print: true), show the user the preview, and call confirm_print only after they agree.",
    tools: tools.tools)
log("ready\(simulate ? " (simulated printer)" : "")")
await server.runStdio()
