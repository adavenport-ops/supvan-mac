// 4000-byte E11 print buffers. Two incompatible layouts exist in the references;
// see docs/adr/0001-two-protocol-profiles.md.

import Foundation

public let printBufferSize = 4000
public let printBufferHeader = 14

public enum E11Error: Error, Equatable, CustomStringConvertible {
    case emptyLabel
    case noResponse(String)
    case device(String)
    case busy
    case timeout(String)
    case notAcknowledged
    case stopped
    case cancelled
    case transport(String)

    public var description: String {
        switch self {
        case .emptyLabel: return "The label is shorter than its blank ends"
        case .noResponse(let c): return "Printer did not respond to \(c)"
        case .device(let m): return m
        case .busy: return "The printer is busy"
        case .timeout(let m): return m
        case .notAcknowledged: return "Printer did not acknowledge the print data"
        case .stopped: return "Printing was stopped on the device"
        case .cancelled: return "Cancelled"
        case .transport(let m): return m
        }
    }
}

/// Wire profile. `.g15` is khromov's port of the vendor apps' G15Print, checked
/// against the golden fixtures. `.eSeries` is marco308/supvan-cups, recovered from
/// an HCI snoop of an E10pro and print-verified on an E11 by two people.
public enum ProtocolProfile: String, CaseIterable, Codable, Sendable {
    case eSeries
    case g15

    public var inkRows: Int { self == .g15 ? 88 : 96 }
    public var endTrimDots: Int { self == .g15 ? 16 : 0 }
    public var densityRange: ClosedRange<Int> { self == .g15 ? 1...7 : 1...19 }
}

@inline(__always) private func bufferChecksum(_ buf: [UInt8], cols: Int) -> UInt16 {
    // Header bytes 2..13 plus the last byte of every full 256-byte block of the used length.
    let len = cols * bytesPerColumn + printBufferHeader
    var sum = 0
    for j in 2..<14 { sum += Int(buf[j]) }
    var k = 1
    while k <= len / 256 {
        let idx = k * 256 - 1
        if idx < buf.count { sum += Int(buf[idx]) }
        k += 1
    }
    return UInt16(truncatingIfNeeded: sum)
}

public enum G15Encoder {
    public static let maxColumns = 332
    /// Page register byte 3 bits 0..1: the editors pass "first paragraph white space" - 1 = -1.
    static let firstCut: UInt8 = 3

    /// G15Print.initLZMADataB margins, in Java float arithmetic.
    public static func margins(lengthMM: Int, cols: Int, continuous: Bool, dpmm: Float = 8) -> (Int, Int) {
        if continuous {
            let m = Int((Float(2) * dpmm).rounded(.towardZero))
            return (m, m)
        }
        let span = Float(lengthMM) * dpmm - Float(cols)
        let left = Int((span / 2).rounded(.towardZero))
        let right = Int((span - Float(left)).rounded(.towardZero))
        return (max(4, left), max(4, right))
    }

    /// One label's buffers (khromov encodeE11Label). The buffer is cleared per
    /// label but not between its buffers, so a short last buffer keeps stale
    /// columns past its length; every buffer is sent whole.
    public static func buffers(_ raster: HeadRaster, density: Int, last: Bool, margins: (Int, Int)) -> [[UInt8]] {
        let bytes = raster.columnBytes
        var buf = [UInt8](repeating: 0, count: printBufferSize)
        var out: [[UInt8]] = []
        var current = 0
        let d = UInt8(truncatingIfNeeded: density)
        while current < raster.cols {
            let pageStart = current == 0
            let cols = min(maxColumns, raster.cols - current)
            let pageEnd = current + cols == raster.cols
            for i in 0..<(cols * bytesPerColumn) { buf[14 + i] = bytes[current * bytesPerColumn + i] }
            current += cols
            buf[2] = (pageStart ? 0x02 : 0) | (pageEnd ? 0x04 : 0) | (pageEnd && last ? 0x08 : 0)
            buf[3] = firstCut | (d << 2) | (1 << 6)
            buf[4] = UInt8(cols & 0xFF)
            buf[5] = UInt8((cols >> 8) & 0xFF)
            buf[6] = UInt8(bytesPerColumn)
            buf[8] = UInt8(margins.0 & 0xFF); buf[9] = UInt8((margins.0 >> 8) & 0xFF)
            buf[10] = UInt8(margins.1 & 0xFF); buf[11] = UInt8((margins.1 >> 8) & 0xFF)
            let s = bufferChecksum(buf, cols: cols)
            buf[0] = UInt8(s & 0xFF); buf[1] = UInt8(s >> 8)
            out.append(buf)
        }
        return out
    }
}

public enum ESeriesEncoder {
    public static let marginDots = 1
    public static let nodu: UInt8 = 4
    public static let maxColumns = (printBufferSize - printBufferHeader) / bytesPerColumn

    /// marco308 build_print_buffer: fresh zeroed buffer, NODU pinned at 4 and
    /// material 0 in byte 3, density in byte 12 of the first buffer only.
    static func buffer(_ image: ArraySlice<UInt8>, cols: Int, first: Bool, last: Bool, density: Int) -> [UInt8] {
        var buf = [UInt8](repeating: 0, count: printBufferSize)
        buf[2] = (first ? 0x02 : 0) | (last ? 0x0C : 0)
        buf[3] = (nodu & 0x0F) << 2
        buf[4] = UInt8(cols & 0xFF); buf[5] = UInt8(cols >> 8)
        buf[6] = UInt8(bytesPerColumn)
        buf[8] = UInt8(marginDots); buf[10] = UInt8(marginDots)
        buf[12] = first ? UInt8(min(density, 19)) : 0
        var i = 14
        for b in image.prefix(printBufferSize - printBufferHeader) { buf[i] = b; i += 1 }
        let s = bufferChecksum(buf, cols: cols)
        buf[0] = UInt8(s & 0xFF); buf[1] = UInt8(s >> 8)
        return buf
    }

    /// marco308 split_into_buffers: tile the raster, skipping `marginDots`
    /// columns at each end (the margin fields make the printer feed them blank).
    public static func buffers(_ raster: HeadRaster, density: Int) -> [[UInt8]] {
        let bytes = raster.columnBytes
        var remaining = raster.cols - 2 * marginDots
        var col = 0
        var out: [[UInt8]] = []
        while remaining > 0 {
            let n = min(remaining, maxColumns)
            let start = (marginDots + col) * bytesPerColumn
            out.append(buffer(bytes[start..<(start + n * bytesPerColumn)], cols: n, first: col == 0, last: remaining <= maxColumns, density: density))
            col += n
            remaining -= n
        }
        return out
    }

    /// marco308 calc_speed. Only used to log; the E-series flow never sends it.
    public static func speed(avgCompressed: Double) -> Int {
        for (limit, s) in [(3000.0, 10), (2800, 15), (2500, 20), (2000, 25), (1500, 40), (1000, 45), (500, 55)] where avgCompressed > limit { return s }
        return 60
    }
}
