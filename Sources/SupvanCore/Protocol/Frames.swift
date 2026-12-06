// Supvan `7E 5A` framing for the E11 over BLE.
// Sources: marco308/supvan-e11-mcp@cb2c112 protocol.py (make_cmd, build_data_frames,
// FrameReader) and khromov/supvan-katasymbol-printer-web-ui@fd7b53e
// families/t5080-bt.ts (btCommandFrame) and families/t15.ts (t15DataFrames).
// The two agree byte for byte on command frames and data-frame headers.

import Foundation

public enum Cmd {
    public static let bufFull: UInt8 = 0x10
    public static let inquiryStatus: UInt8 = 0x11
    public static let checkDevice: UInt8 = 0x12
    public static let startPrint: UInt8 = 0x13
    public static let stopPrint: UInt8 = 0x14
    public static let readDeviceName: UInt8 = 0x16
    public static let rereadMaterial: UInt8 = 0x18   // STRD_MAT (khromov)
    public static let readDPI: UInt8 = 0x22           // khromov
    public static let paperSkip: UInt8 = 0x2E
    public static let returnMaterial: UInt8 = 0x30
    public static let bltControl: UInt8 = 0x37        // khromov, meaning unknown
    public static let setHShift: UInt8 = 0x38         // khromov
    public static let setVShift: UInt8 = 0x39         // khromov
    public static let nextZippedBulk: UInt8 = 0x5C
    public static let dataAck: UInt8 = 0xBB
    public static let readFirmware: UInt8 = 0xC5
    /// marco308 / supvan-cups E-series profile: sent before START_PRINT, meaning unknown.
    public static let preStart: (UInt8, UInt16) = (0xC9, 110)
    /// marco308 / supvan-cups E-series profile: sent after START_PRINT, meaning unknown.
    public static let postStart: (UInt8, UInt16) = (0xBA, 29)

    public static func name(_ c: UInt8) -> String {
        switch c {
        case 0x10: return "BUF_FULL"
        case 0x11: return "INQUIRY_STA"
        case 0x12: return "CHECK_DEVICE"
        case 0x13: return "START_PRINT"
        case 0x14: return "STOP_PRINT"
        case 0x16: return "RD_DEV_NAME"
        case 0x18: return "STRD_MAT"
        case 0x22: return "READ_DPI"
        case 0x2E: return "PAPER_SKIP"
        case 0x30: return "RETURN_MAT"
        case 0x37: return "BLT_CONTROL"
        case 0x38: return "SET_H_SHIFT"
        case 0x39: return "SET_V_SHIFT"
        case 0x5C: return "NEXT_ZIPPEDBULK"
        case 0xBA: return "POST_START"
        case 0xBB: return "DATA"
        case 0xC5: return "READ_FWVER"
        case 0xC9: return "PRE_START"
        default: return String(format: "0x%02X", c)
        }
    }
}

@inline(__always) func sum16(_ b: [UInt8], _ from: Int, _ to: Int) -> UInt16 {
    var s = 0
    for i in from..<to { s += Int(b[i]) }
    return UInt16(truncatingIfNeeded: s)
}

public enum Frames {
    /// 16-byte command frame: 7E 5A 0C 00 10 01 AA <cmd> <sum LE> 00 01 <a LE16> <b LE16>.
    public static func command(_ cmd: UInt8, _ a: Int = 0, _ b: Int = 0) -> [UInt8] {
        var f: [UInt8] = [0x7E, 0x5A, 0x0C, 0x00, 0x10, 0x01, 0xAA, cmd, 0, 0, 0x00, 0x01,
                          UInt8(truncatingIfNeeded: a), UInt8(truncatingIfNeeded: a >> 8),
                          UInt8(truncatingIfNeeded: b), UInt8(truncatingIfNeeded: b >> 8)]
        let s = sum16(f, 10, 16)
        f[8] = UInt8(s & 0xFF)
        f[9] = UInt8(s >> 8)
        return f
    }

    /// Split an LZMA stream into 512-byte data frames:
    /// 7E 5A FC 01 10 02 | AA BB <sum LE> <index> <count> <500 data bytes>.
    /// Like G15Print / t15DataFrames, one 506-byte inner buffer is reused, so the
    /// last frame's unused tail keeps bytes from the frame before (the printer
    /// takes the real length from the stream header). The golden fixtures depend on it.
    /// `staleTail: false` zero-fills instead, as t5080-bt btDataFrames (T50, E12) does.
    public static func data(_ stream: [UInt8], staleTail: Bool = true) -> [[UInt8]] {
        let count = (stream.count + 499) / 500
        var inner = [UInt8](repeating: 0, count: 506)
        inner[0] = 0xAA
        inner[1] = 0xBB
        var frames: [[UInt8]] = []
        for i in 0..<count {
            inner[4] = UInt8(truncatingIfNeeded: i)
            inner[5] = UInt8(truncatingIfNeeded: count)
            if !staleTail { for k in 6..<506 { inner[k] = 0 } }
            let lo = i * 500, hi = min(stream.count, lo + 500)
            for k in lo..<hi { inner[6 + k - lo] = stream[k] }
            let s = sum16(inner, 4, 506)
            inner[2] = UInt8(s & 0xFF)
            inner[3] = UInt8(s >> 8)
            frames.append([0x7E, 0x5A, 0xFC, 0x01, 0x10, 0x02] + inner)
        }
        return frames
    }
}

/// Cuts a byte stream of notifications into `7E 5A` frames (length at [2..3] + 4).
public struct FrameReader {
    private var buf: [UInt8] = []
    public init() {}

    public mutating func push(_ chunk: [UInt8]) -> [[UInt8]] {
        buf += chunk
        var frames: [[UInt8]] = []
        var i = 0
        while true {
            while i + 1 < buf.count && !(buf[i] == 0x7E && buf[i + 1] == 0x5A) { i += 1 }
            if i + 4 > buf.count { break }
            let total = (Int(buf[i + 2]) | Int(buf[i + 3]) << 8) + 4
            if total < 8 || total > 2048 { i += 1; continue }
            if i + total > buf.count { break }
            frames.append(Array(buf[i..<(i + total)]))
            i += total
        }
        buf.removeFirst(i)
        return frames
    }

    public mutating func clear() { buf.removeAll() }
}

public func hex(_ b: [UInt8], separator: String = "") -> String {
    b.map { String(format: "%02x", $0) }.joined(separator: separator)
}
