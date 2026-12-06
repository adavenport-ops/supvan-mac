// A stand-in E10/E11 printer on a byte transport: a port of khromov
// scripts/t15-emulator.ts, which mirrors the oracle harness that runs the
// vendor app's own print code. State only changes on commands, never on time:
// never busy, START sets printing, the buffer is never full, and the BUF_FULL
// that commits a buffer with the job-end flag clears printing.
//
// Used by the golden tests, `e11print --simulate` and the app's simulator mode.

import Foundation

public final class SimulatedPrinter: ByteTransport {
    public var onReceive: (([UInt8]) -> Void)?
    public private(set) var writes: [[UInt8]] = []
    public private(set) var events: [String] = []
    public private(set) var buffers: [[UInt8]] = []
    public var busy = false
    public var printing = false
    public var extra: [UInt8] = [0, 0, 0, 0]
    public var batteryMv = 4000
    public var material: [UInt8]?
    public var dpi = 0
    public var ackData = true
    /// When set, a stream may hold several buffers of this length and any of them
    /// with the job-end flag clears printing (the E12 packs up to four per stream).
    public var bufferLength: Int?
    public let deviceName: String

    private var pending: [UInt8] = []
    private var stream: [UInt8] = []
    private var expectFrames = 0
    private var gotFrames = 0

    public init(deviceName: String = "T0138E2507010001") { self.deviceName = deviceName }

    public struct Failure: Error, CustomStringConvertible { public let description: String }

    public func write(_ data: [UInt8]) async throws {
        writes.append(data)
        var buf = pending + data
        var i = 0
        while buf.count - i >= 4 {
            guard buf[i] == 0x7E, buf[i + 1] == 0x5A else { throw Failure(description: "bad frame start at \(i)") }
            let total = (Int(buf[i + 2]) | Int(buf[i + 3]) << 8) + 4
            if buf.count - i < total { break }
            let f = Array(buf[i..<(i + total)])
            i += total
            try frame(f)
        }
        buf.removeFirst(i)
        pending = buf
    }

    private func u16(_ f: [UInt8], _ at: Int) -> Int { Int(f[at]) | Int(f[at + 1]) << 8 }
    private func sum(_ f: [UInt8], _ from: Int, _ to: Int) -> Int { f[from..<to].reduce(0) { $0 + Int($1) } & 0xFFFF }

    private func frame(_ f: [UInt8]) throws {
        if f.count == 512 && f[5] == 2 { return try data(f) }
        guard sum(f, 10, f.count) == u16(f, 8) else { throw Failure(description: "bad command checksum") }
        let cmd = f[7]
        let a = u16(f, 12)
        let b = f.count >= 16 ? u16(f, 14) : 0
        events.append(String(format: "cmd %02x %d %d", cmd, a, b))
        switch cmd {
        case 0x11: return reply(cmd, status())
        case 0x13: printing = true
        case 0x14: printing = false
        case 0x5C:
            guard a == 512 else { throw Failure(description: "0x5c block size \(a)") }
            expectFrames = b; gotFrames = 0; stream = []
        case 0x10: try commit()
        case 0x16:
            var p = [UInt8](repeating: 0, count: 40)
            let n = Array(deviceName.utf8)
            for (k, c) in n.enumerated() { p[12 + k] = c }
            return reply(cmd, p, len: 18 + n.count)
        case 0x30:
            if let m = material { return reply(cmd, m) }
        case 0x22:
            var p = [UInt8](repeating: 0, count: 16)
            p[12] = UInt8(dpi & 0xFF); p[13] = UInt8(dpi >> 8)
            return reply(cmd, p)
        default: break
        }
        reply(cmd, [UInt8](repeating: 0, count: 16))
    }

    private func status() -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 16)
        p[4] = extra[0]
        p[5] = (busy ? 4 : 0) | extra[1]
        p[6] = (printing ? 0x40 : 0) | extra[2]
        p[7] = extra[3]
        p[14] = UInt8(batteryMv & 0xFF)
        p[15] = UInt8((batteryMv >> 8) & 0xFF)
        return p
    }

    /// 7E 5A <len> 10 01 AA <cmd> <sum of [10..end]> then the payload from [10].
    private func reply(_ cmd: UInt8, _ payload: [UInt8], len: Int? = nil) {
        let l = len ?? payload.count + 6
        var r: [UInt8] = [0x7E, 0x5A, UInt8(l & 0xFF), UInt8(l >> 8), 0x10, 0x01, 0xAA, cmd, 0, 0] + payload
        let s = sum(r, 10, r.count)
        r[8] = UInt8(s & 0xFF); r[9] = UInt8(s >> 8)
        onReceive?(r)
    }

    private func data(_ f: [UInt8]) throws {
        guard f[6] == 0xAA, f[7] == 0xBB else { throw Failure(description: "bad data frame header") }
        guard sum(f, 10, 512) == u16(f, 8) else { throw Failure(description: "bad data checksum") }
        guard Int(f[10]) == gotFrames, Int(f[11]) == expectFrames else { throw Failure(description: "frame index \(f[10])/\(f[11])") }
        stream += f[12..<512]
        gotFrames += 1
        if ackData { reply(0xBB, [UInt8](repeating: 0, count: 16)) }
    }

    private func commit() throws {
        guard gotFrames == expectFrames else { throw Failure(description: "got \(gotFrames) of \(expectFrames) frames") }
        var size = 0
        for k in 0..<4 { size += Int(stream[5 + k]) << (8 * k) }
        let raw = try LZMA.decompress(stream)
        guard raw.count == size else { throw Failure(description: "LZMA stream does not decode (\(raw.count) of \(size) bytes)") }
        buffers.append(raw)
        if let len = bufferLength {
            for o in stride(from: 0, to: raw.count, by: len) where raw[o + 2] & 0x08 != 0 { printing = false }
        } else if raw[2] & 0x08 != 0 { printing = false }
    }
}
