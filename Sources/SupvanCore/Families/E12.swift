// E12 label maker (Katasymbol/Supvan E12; the firmware answers RD_DEV_NAME with
// "G15"). 96-dot head at 8 dots/mm (12 mm tape), Bluetooth LE only (service FEE7,
// characteristic FEC1).
//
// Port of khromov/supvan-katasymbol-printer-web-ui src/lib/printer/families/e12.ts
// @ fd7b53e, which ports supvan-e12 (a Python driver tested on a real E12). The
// frames are the T50/T80 `7E 5A` ones; the job differs from the E11:
//   - every label is its own job: CHECK_DEVICE, wait idle, START_PRINT(0), wait
//     printing, data, wait until done;
//   - 4096-byte buffers (up to 339 columns of 12 bytes) whose first and last 8
//     columns (1 mm) are not sent; the header's margins feed them blank;
//   - up to 4 buffers per LZMA stream (fewer if the stream would exceed 4096
//     bytes), each announced by 0x5C(512, frames) and committed by
//     BUF_FULL(length, speed);
//   - the printer answers every 512-byte data frame;
//   - the head's dot 0 and the feed start are opposite the E10/T10 series, so
//     the design is turned 180 degrees before packing;
//   - the E12 has no ribbon yet raises "ribbon end" after every label: ignored.
//
// Verification: buffer digests match supvan-e12 (Tests/SupvanCoreTests/Fixtures/
// e12-python.json). No E12 hardware has been driven by this code.

import Foundation

public enum E12 {
    public static let headDots = 96
    public static let densityRange = 1...15
    public static let defaultDensity = 4
    /// Position offsets in dots.
    public static let offsetMax = 9
    /// Columns left blank at each end of a label and not sent.
    public static let marginDots = 8
    static let bufLength = 4096
    static let bytesPerColumn = headDots / 8
    /// Image bytes the firmware takes per buffer (339 columns).
    static let maxBufData = 4074
    static let buffersPerStream = 4

    /// e12Raster: the design's rows centred on the 96 dots (cropped or padded),
    /// shifted `dx` along the tape and `dy` across it, then turned 180 degrees.
    public static func raster(_ page: Bitmap, dx: Int = 0, dy: Int = 0) -> HeadRaster {
        let w = page.width, h = page.height, rows = headDots
        var out = [UInt8](repeating: 0, count: rows * w)
        // JS: h > rows ? -Math.floor((h - rows) / 2) : (rows - h) >> 1
        let top = h > rows ? -((h - rows) / 2) : (rows - h) >> 1
        let oy = top + dy
        for r in 0..<h {
            let y = r + oy
            if y < 0 || y >= rows { continue }
            for c in 0..<w {
                let x = c + dx
                if x >= 0 && x < w && page.data[r * w + c] != 0 { out[(rows - 1 - y) * w + (w - 1 - x)] = 1 }
            }
        }
        return HeadRaster(cols: w, dots: out)
    }

    /// buildE12Buffers (supvan-e12 split_into_buffers): [0..1] checksum,
    /// [2] PageSt 0x02 / PageEnd|PrtEnd 0x0C, [3] density << 2 | mat << 6,
    /// [4..5] columns, [6] bytes per column, [8..9]/[10..11] margins,
    /// [12] density, [14..] columns. `mat`: 1 die-cut (supvan-e12's constant), 0 continuous.
    public static func buffers(_ g: HeadRaster, density: Int, mat: Int = 1, marginDots margin: Int = marginDots) throws -> [[UInt8]] {
        let d = max(0, min(15, density))
        let bytes = g.columnBytes
        let printable = g.cols - 2 * margin
        guard printable > 0 else { throw E11Error.emptyLabel }
        let maxCols = maxBufData / bytesPerColumn
        let marginField = max(1, min(margin, 900))
        var out: [[UInt8]] = []
        var col = 0
        while col < printable {
            let n = min(maxCols, printable - col)
            var buf = [UInt8](repeating: 0, count: bufLength)
            buf[2] = (col == 0 ? 0x02 : 0) | (col + n >= printable ? 0x0C : 0)
            buf[3] = UInt8(truncatingIfNeeded: (d << 2) | (mat << 6))
            buf[4] = UInt8(n & 0xFF)
            buf[5] = UInt8((n >> 8) & 0xFF)
            buf[6] = UInt8(bytesPerColumn)
            buf[8] = UInt8(marginField & 0xFF)
            buf[9] = UInt8(marginField >> 8)
            buf[10] = UInt8(marginField & 0xFF)
            buf[11] = UInt8(marginField >> 8)
            buf[12] = UInt8(d)
            let start = (margin + col) * bytesPerColumn
            for k in 0..<(n * bytesPerColumn) { buf[14 + k] = bytes[start + k] }
            // Header bytes 2..13 plus the last byte of every full 256-byte block.
            let len = n * bytesPerColumn + 14
            var sum = 0
            for j in 2..<14 { sum += Int(buf[j]) }
            if len >= 256 { for k in 1...(len / 256) { sum += Int(buf[k * 256 - 1]) } }
            buf[0] = UInt8(sum & 0xFF)
            buf[1] = UInt8((sum >> 8) & 0xFF)
            out.append(buf)
            col += n
        }
        return out
    }

    /// chunkE12Buffers (supvan-e12 compress_buffers / calc_speed): up to four
    /// buffers per stream, dropping one at a time until it fits 4096 bytes. Speed
    /// from the average stream bytes per buffer; a label split over several
    /// streams prints at 20.
    public static func chunk(_ buffers: [[UInt8]], compress: ([UInt8]) -> [UInt8] = LZMA.compress) -> (streams: [[UInt8]], speed: Int) {
        var streams: [[UInt8]] = []
        var i = 0
        while i < buffers.count {
            var n = min(buffersPerStream, buffers.count - i)
            var stream = compress(Array(buffers[i..<(i + n)].joined()))
            while stream.count > bufLength && n > 1 {
                n -= 1
                stream = compress(Array(buffers[i..<(i + n)].joined()))
            }
            streams.append(stream)
            i += n
        }
        var speed = 20
        if streams.count <= 1 {
            let avg = streams.reduce(0) { $0 + $1.count } / max(1, buffers.count)
            let steps = [(3000, 10), (2800, 15), (2500, 20), (2000, 25), (1500, 40), (1000, 45), (500, 55)]
            speed = steps.first { avg > $0.0 }?.1 ?? 60
        }
        return (streams, speed)
    }

    /// parseE12Status: status bytes [14..19], battery mV at [24..25]. Every error
    /// stops the job; "ribbon end" (b0 & 0x20) is ignored.
    public static func status(_ f: [UInt8]) -> PrinterStatus? {
        guard var s = PrinterStatus.parse(f) else { return nil }
        let b = Array(f[14..<20])
        let chain: [(Bool, String)] = [
            (b[2] & 0x08 != 0, "Cover is open"),
            (b[3] & 0x01 != 0, "Label tape is not installed"),
            (b[0] & 0x10 != 0, "Label tape is not installed correctly"),
            (b[0] & 0x02 != 0, "No label detected"),
            (b[0] & 0x04 != 0, "Labels used up"),
            (b[0] & 0x08 != 0, "Label not recognized"),
            (b[1] & 0x08 != 0, "Print head is too hot"),
        ]
        s.errors = chain.filter(\.0).map(\.1)
        s.warnings = b[0] & 0x40 != 0 ? ["Low battery, please charge"] : []
        s.batteryVolts = nil
        s.batteryLevel = nil
        if f.count >= 26 {
            let volts = Double(Int(f[24]) | Int(f[25]) << 8) / 1000
            if volts > 0 {
                s.batteryVolts = volts
                s.batteryLevel = [3.7, 3.8, 3.9, 3.95].filter { volts > $0 }.count
            }
        }
        return s
    }

    /// RETURN_MAT, laid out like the T10 series': UUID [22..28], serial (catalog
    /// ID) [37..38], type [39], width [40], length [41], gap [42] in mm.
    public static func tape(_ f: [UInt8]) -> TapeInfo? {
        guard f.count >= 43 else { return nil }
        let type = Int(f[39]), gap = Int(f[42])
        return TapeInfo(labelId: Int(f[37]) | Int(f[38]) << 8,
                        kind: (type == 1 || type == 129) ? .dieCut : .continuous, rawType: type,
                        widthMM: Int(f[40]), lengthMM: Int(f[41]), gapMM: gap > 8 ? 3 : gap,
                        uuid: f[22..<29].map { String(format: "%02X", $0) }.joined(), remaining: nil)
    }
}

/// E12BtDriver.
public final class E12Driver: @unchecked Sendable {
    public let channel: FrameChannel
    public var compress: ([UInt8]) -> [UInt8] = LZMA.compress
    private var media: TapeKind?
    private var sleep: @Sendable (Int) async throws -> Void { channel.sleep }

    public init(channel: FrameChannel) {
        self.channel = channel
        // supvan-e12 waits up to 4 s for every reply and each data frame's acknowledgement.
        channel.commandTimeoutMs = 4000
        channel.ackTimeoutMs = 4000
    }

    public func status() async throws -> PrinterStatus {
        let f = try await channel.command(Cmd.inquiryStatus, retry: true)
        guard let s = E12.status(f) else { throw E11Error.device("Unreadable status reply") }
        return s
    }

    public func handshake(attempts: Int = 6) async throws -> PrinterStatus {
        var last: Error = E11Error.noResponse("INQUIRY_STA")
        for _ in 0..<attempts {
            do {
                let f = try await channel.command(Cmd.inquiryStatus, timeoutMs: 1500)
                if let s = E12.status(f) { return s }
            } catch { last = error }
            try await sleep(300)
        }
        throw last
    }

    public func readTape() async throws -> TapeInfo? {
        let f = try await channel.command(Cmd.returnMaterial)
        let t = E12.tape(f)
        if let t { media = t.kind }
        return t
    }

    public func info() async throws -> PrinterInfo {
        let name = try await channel.tryCommand(Cmd.readDeviceName).flatMap(Replies.deviceName)
        let tape = try? await readTape()
        let st = try? await status()
        return PrinterInfo(deviceName: name, firmware: nil, tape: tape ?? nil, status: st)
    }

    public func clampDensity(_ d: Int) -> Int { min(E12.densityRange.upperBound, max(E12.densityRange.lowerBound, d)) }

    /// Pure: the streams and speed for each page, as `print` sends them.
    public func encode(_ job: PrintJob) throws -> [(streams: [[UInt8]], speed: Int)] {
        let clamp = { (v: Int) in max(-E12.offsetMax, min(E12.offsetMax, v)) }
        let dieCut = (media ?? job.tape) == .dieCut
        return try job.pages.map {
            E12.chunk(try E12.buffers(E12.raster($0, dx: clamp(job.offsetX), dy: clamp(job.offsetY)),
                                      density: clampDensity(job.density), mat: dieCut ? 1 : 0), compress: compress)
        }
    }

    private func waitFor(_ what: String, polls: Int, ms: Int, _ done: (PrinterStatus) -> Bool) async throws {
        for _ in 0..<polls {
            let s = try await status()
            if !s.errors.isEmpty { throw E11Error.device(s.errors.joined(separator: ", ")) }
            if done(s) { return }
            try await sleep(ms)
        }
        throw E11Error.timeout("Timed out waiting for \(what)")
    }

    public func print(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)? = nil) async throws {
        guard !job.pages.isEmpty else { throw E11Error.emptyLabel }
        if job.sensitive {
            try await channel.withPayloadRedaction {
                try await printEncoded(job, progress: progress)
            }
        } else {
            try await printEncoded(job, progress: progress)
        }
    }

    private func printEncoded(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)?) async throws {
        let total = job.pages.count * max(1, job.copies)
        let report = { (p: PrintProgress.Phase, n: Int) in progress?(PrintProgress(phase: p, label: n, labels: total)) }
        report(.preparing, 0)
        let jobs = try encode(job)

        // Collated copies; every label is a job of its own.
        for n in 0..<total {
            let (streams, speed) = jobs[n % job.pages.count]
            report(.checking, n + 1)
            _ = try await channel.command(Cmd.checkDevice, retry: true)
            try await waitFor("the printer to be ready", polls: 60, ms: 100) { !$0.busy && !$0.printing }
            _ = try await channel.command(Cmd.startPrint, 0, retry: true)
            do {
                try await waitFor("the printer to start", polls: 60, ms: 100) { $0.printing }
                report(.sending, n + 1)
                for stream in streams {
                    try await waitFor("buffer space", polls: 500, ms: 20) { !$0.bufferFull }
                    let frames = Frames.data(stream, staleTail: false)
                    _ = try await channel.tryCommand(Cmd.nextZippedBulk, 512, frames.count)
                    try await channel.sendFrames(frames, pieceSize: 128, pauseMs: 0, waitForAck: true, strictAck: false)
                    try await sleep(20)
                    _ = try await channel.command(Cmd.bufFull, stream.count, speed, retry: true)
                }
                report(.printing, n + 1)
                try await waitFor("the label to print", polls: 1200, ms: 100) { !$0.printing && !$0.busy && !$0.bufferFull }
            } catch {
                try? await stop()
                throw error
            }
        }
        report(.done, total)
    }

    public func stop() async throws {
        var s = try await status()
        if !s.printing { return }
        _ = try await channel.command(Cmd.stopPrint, retry: true)
        var i = 0
        while i < 50 && s.printing {
            try await sleep(20)
            s = try await status()
            i += 1
        }
    }
}
