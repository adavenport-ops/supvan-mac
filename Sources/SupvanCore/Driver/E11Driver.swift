// The print flows. `.g15` ports khromov E11BtDriver (families/e11.ts) step for
// step, so the golden fixtures pin it. `.eSeries` ports marco308 printer.py
// print_raster. See docs/adr/0001-two-protocol-profiles.md before changing either.

import Foundation

public struct PrintJob: Sendable {
    /// One bitmap per label, 96 rows tall (or 88), `labelLengthMM * 8` columns long.
    public var pages: [Bitmap]
    public var copies: Int
    public var density: Int
    public var tape: TapeKind
    public var labelLengthMM: Int
    /// Print position -9...9 (G15 only; sent to the printer, doubled).
    public var offsetX: Int
    public var offsetY: Int
    /// Opt-in sensitive mode: redacts raster payload frames at source in protocol logs.
    public var sensitive: Bool

    public init(pages: [Bitmap], copies: Int = 1, density: Int, tape: TapeKind, labelLengthMM: Int,
                offsetX: Int = 0, offsetY: Int = 0, sensitive: Bool = false) {
        self.pages = pages; self.copies = copies; self.density = density; self.tape = tape
        self.labelLengthMM = labelLengthMM; self.offsetX = offsetX; self.offsetY = offsetY
        self.sensitive = sensitive
    }
}

public struct PrintProgress: Sendable, Equatable {
    public enum Phase: String, Sendable { case preparing, checking, sending, printing, done }
    public var phase: Phase
    public var label: Int
    public var labels: Int
}

public struct PrinterInfo: Sendable, Equatable {
    public var deviceName: String?
    public var firmware: Int?
    public var tape: TapeInfo?
    public var status: PrinterStatus?
}

public final class E11Driver: @unchecked Sendable {
    public let channel: FrameChannel
    public var profile: ProtocolProfile
    /// Swappable for tests and the debug panel.
    public var compress: ([UInt8]) -> [UInt8] = LZMA.compress
    private var sleep: @Sendable (Int) async throws -> Void { channel.sleep }

    public static let offsetScale = 2
    public static let offsetMax = 9

    public init(channel: FrameChannel, profile: ProtocolProfile = .eSeries) {
        self.channel = channel
        self.profile = profile
    }

    // MARK: Queries

    public func status() async throws -> PrinterStatus {
        let f = try await channel.command(Cmd.inquiryStatus, retry: true)
        guard let s = PrinterStatus.parse(f) else { throw E11Error.device("Unreadable status reply") }
        return s
    }

    /// Poll status until the link carries replies (the first command after connecting may be lost).
    public func handshake(attempts: Int = 6) async throws -> PrinterStatus {
        var last: Error = E11Error.noResponse("INQUIRY_STA")
        for _ in 0..<attempts {
            do {
                let f = try await channel.command(Cmd.inquiryStatus, timeoutMs: 1500)
                if let s = PrinterStatus.parse(f) { return s }
            } catch { last = error }
            try await sleep(300)
        }
        throw last
    }

    /// RETURN_MAT, then STRD_MAT without looking at its reply (as the app does).
    public func readTape() async throws -> TapeInfo? {
        let f = try await channel.command(Cmd.returnMaterial)
        _ = try? await channel.command(Cmd.rereadMaterial, timeoutMs: 1000)
        return TapeInfo.parse(f)
    }

    public func info() async throws -> PrinterInfo {
        _ = try await channel.command(Cmd.checkDevice)
        let name = try await channel.tryCommand(Cmd.readDeviceName).flatMap(Replies.deviceName)
        let fw = try await channel.tryCommand(Cmd.readFirmware).flatMap(Replies.firmware)
        let tape = try await readTape()
        let st = try? await status()
        return PrinterInfo(deviceName: name, firmware: fw, tape: tape, status: st)
    }

    public func feed() async throws {
        _ = try await channel.command(Cmd.paperSkip)
    }

    // MARK: Encoding (pure, shared with the preview and the tests)

    public func rasters(for job: PrintJob) throws -> [HeadRaster] {
        try job.pages.map { try HeadRaster.place($0, inkRows: profile.inkRows, endTrim: profile.endTrimDots) }
    }

    public func clampDensity(_ d: Int) -> Int {
        let r = profile.densityRange
        return min(r.upperBound, max(r.lowerBound, d))
    }

    // MARK: Print

    public func print(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)? = nil) async throws {
        try await print(job, progress: progress, eSeriesCopyConfirmed: nil)
    }

    /// E-series has one start and a clean final status per copy. The cumulative
    /// checkpoint follows that status even when a later copy fails. G15 collates
    /// its pages into a single job and has no equivalent per-copy checkpoint.
    public func print(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)?,
                      eSeriesCopyConfirmed: ((Int) -> Void)?) async throws {
        guard !job.pages.isEmpty else { throw E11Error.emptyLabel }
        func run() async throws {
            switch profile {
            case .g15: try await printG15(job, progress: progress)
            case .eSeries: try await printESeries(job, progress: progress, copyConfirmed: eSeriesCopyConfirmed)
            }
        }
        if job.sensitive {
            try await channel.withPayloadRedaction(run)
        } else {
            try await run()
        }
    }

    private func printG15(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)?) async throws {
        let copies = max(1, job.copies)
        let total = job.pages.count * copies
        let density = clampDensity(job.density)
        let report = { (p: PrintProgress.Phase, n: Int) in progress?(PrintProgress(phase: p, label: n, labels: total)) }
        let clamp = { (v: Int) in max(-Self.offsetMax, min(Self.offsetMax, v)) }

        report(.preparing, 0)
        let rasters = try rasters(for: job)
        let continuous = job.tape == .continuous

        // 1. Like the editors: read the tape, BLT control, print position; replies unchecked.
        report(.checking, 0)
        _ = try? await readTape()
        _ = try? await channel.command(Cmd.bltControl)
        _ = try? await channel.command(Cmd.setHShift, clamp(job.offsetX) * Self.offsetScale)
        _ = try? await channel.command(Cmd.setVShift, clamp(job.offsetY) * Self.offsetScale)

        // 2. G15Print.doPrint: CHECK_DEVICE, up to 6 s to go idle, error checks, dot pitch.
        var s = try await status()
        if s.printing { throw E11Error.busy }
        _ = try await channel.command(Cmd.checkDevice)
        for _ in 0..<60 {
            try await sleep(100)
            s = try await status()
            if s.printing { _ = try? await channel.command(Cmd.stopPrint) }
            if !s.busy { break }
        }
        if s.busy { throw E11Error.timeout("Timed out waiting for the printer to be ready") }
        if let e = s.printError(sending: false) { throw E11Error.device(e) }
        let dpmm = Replies.dotsPerMM(try? await channel.command(Cmd.readDPI))

        // 3. START_PRINT(0) and up to 6 s to report printing.
        _ = try await channel.command(Cmd.startPrint, 0)
        do {
            for _ in 0..<60 {
                try await sleep(100)
                s = try await status()
                if s.printing { break }
            }
            if !s.printing { throw E11Error.timeout("Printer did not start printing") }

            // 4. Collated copies; status before each label, then each buffer once there is room.
            var encoded: [Int: [[UInt8]]] = [:]
            for n in 0..<total {
                let page = n % job.pages.count
                let last = n == total - 1
                report(.sending, n + 1)
                _ = try await status()
                let key = last ? -1 : page
                let streams: [[UInt8]]
                if let cached = encoded[key] {
                    streams = cached
                } else {
                    let g = rasters[page]
                    let m = G15Encoder.margins(lengthMM: job.labelLengthMM, cols: g.cols, continuous: continuous, dpmm: dpmm)
                    streams = G15Encoder.buffers(g, density: density, last: last, margins: m).map(compress)
                    encoded[key] = streams
                }
                for stream in streams {
                    try await waitForBuffer()
                    try await transfer(stream, pauseMs: 50, waitForAck: true)
                }
            }

            // 5. Up to 8 s for the printer to finish.
            report(.printing, total)
            for _ in 0..<16 {
                try await sleep(500)
                s = try await status()
                if let e = s.printError(sending: false) { throw E11Error.device(e) }
                report(.printing, min(total, s.pagesPrinted + 1))
                if !s.printing { break }
            }
            report(.done, total)
        } catch {
            try? await stop()
            throw error
        }
    }

    private func waitForBuffer() async throws {
        while true {
            try await sleep(20)
            let s = try await status()
            if let e = s.printError(sending: true) {
                throw e == E11Error.stopped.description ? E11Error.stopped : E11Error.device(e)
            }
            if !s.bufferFull { return }
        }
    }

    /// One stream: announce it, frames as 128-byte writes, then BUF_FULL(0).
    private func transfer(_ stream: [UInt8], pauseMs: Int, waitForAck: Bool) async throws {
        let frames = Frames.data(stream)
        _ = try await channel.command(Cmd.nextZippedBulk, 512, frames.count)
        try await channel.sendFrames(frames, pieceSize: 128, pauseMs: pauseMs, waitForAck: waitForAck)
        try await sleep(20)
        _ = try await channel.command(Cmd.bufFull, 0)
    }

    /// G15Print.stopPrint: STOP if printing, then poll until idle.
    public func stop() async throws {
        var s = try await status()
        if !s.printing { return }
        _ = try await channel.command(Cmd.stopPrint)
        var i = 0
        while i < 50 && (s.printing || s.busy) {
            try await sleep(20)
            s = try await status()
            i += 1
        }
    }

    // MARK: E-series flow (marco308 print_raster), one label at a time

    private func poll(_ attempts: Int, _ intervalMs: Int, _ until: (PrinterStatus) -> Bool) async throws -> PrinterStatus? {
        for _ in 0..<attempts {
            if let f = try await channel.tryCommand(Cmd.inquiryStatus), let s = PrinterStatus.parse(f), until(s) { return s }
            try await sleep(intervalMs)
        }
        return nil
    }

    private static func fatal(_ s: PrinterStatus) -> String? {
        // marco308 Status.error(): ribbon_end is asserted during normal E-series prints, not fatal.
        var errs: [String] = []
        if s.coverOpen { errs.append("the cover is open") }
        if s.noTape { errs.append("no tape is loaded") }
        if s.tapeUsedUp { errs.append("the tape has run out") }
        if s.tapeReadError { errs.append("the tape could not be read") }
        // marco308 also treats b0 & 0x08 as fatal ("tape type does not match"); the vendor
        // app only warns on it ("Label not recognized"). Warning only here; see ADR 0001.
        if s.headTooHot { errs.append("the print head is too hot") }
        return errs.isEmpty ? nil : "The printer reports: " + errs.joined(separator: ", ")
    }

    private func printESeries(_ job: PrintJob, progress: (@Sendable (PrintProgress) -> Void)?,
                              copyConfirmed: ((Int) -> Void)?) async throws {
        let copies = max(1, job.copies)
        let total = job.pages.count * copies
        let density = clampDensity(job.density)
        let rasters = try rasters(for: job)
        var n = 0
        for _ in 0..<copies {
            for g in rasters {
                n += 1
                progress?(PrintProgress(phase: .sending, label: n, labels: total))
                try await printOneESeries(g, density: density, sensitive: job.sensitive)
                copyConfirmed?(n)
            }
        }
        progress?(PrintProgress(phase: .done, label: total, labels: total))
    }

    private func printOneESeries(_ g: HeadRaster, density: Int, sensitive: Bool = false) async throws {
        let buffers = ESeriesEncoder.buffers(g, density: density)
        let blocks = buffers.map(compress)
        if sensitive {
            channel.note("print: private label (payload redacted)")
        } else {
            channel.note("print: \(g.cols) columns, \(buffers.count) buffers, blocks \(blocks.map(\.count)), density \(density)")
        }

        guard try await channel.tryCommand(Cmd.checkDevice) != nil else { throw E11Error.noResponse("CHECK_DEVICE") }
        guard let ready = try await poll(60, 100, { !$0.busy && !$0.printing }) else { throw E11Error.busy }
        if let e = Self.fatal(ready) { throw E11Error.device(e) }

        _ = try await channel.tryCommand(Cmd.preStart.0, Int(Cmd.preStart.1))
        _ = try await channel.tryCommand(Cmd.startPrint)
        guard let started = try await poll(60, 100, { $0.printing || Self.fatal($0) != nil }) else {
            throw E11Error.timeout("The printer never started printing")
        }
        if let e = Self.fatal(started) { throw E11Error.device(e) }
        _ = try await channel.tryCommand(Cmd.postStart.0, Int(Cmd.postStart.1))

        for (i, block) in blocks.enumerated() {
            guard let room = try await poll(200, 20, { !$0.bufferFull || Self.fatal($0) != nil }) else {
                throw E11Error.timeout("Timed out waiting for buffer space (block \(i + 1))")
            }
            if let e = Self.fatal(room) {
                _ = try? await channel.tryCommand(Cmd.stopPrint)
                throw E11Error.device(e)
            }
            let frames = Frames.data(block)
            guard try await channel.tryCommand(Cmd.nextZippedBulk, 512, frames.count) != nil else {
                throw E11Error.device("The printer did not accept the image data")
            }
            try await channel.sendFrames(frames, pieceSize: 128, pauseMs: 0, waitForAck: false)
            try await sleep(100)
            _ = try await channel.tryCommand(Cmd.bufFull, 0, 0)
            try await sleep(100)
        }

        guard let done = try await poll(300, 100, { (!$0.printing && !$0.busy && !$0.bufferFull) || Self.fatal($0) != nil }) else {
            throw E11Error.timeout("The printer took the label but did not finish printing it")
        }
        if let e = Self.fatal(done) { throw E11Error.device(e) }
    }
}
