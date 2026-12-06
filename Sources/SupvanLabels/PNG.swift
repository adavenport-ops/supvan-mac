// Bitmap to PNG without ImageIO, so previews work on Linux too: 1-bit greyscale,
// stored (uncompressed) deflate blocks. Ink is black, paper white, one pixel per
// dot, optionally scaled up by an integer factor (nearest neighbour, never smoothed).

import Foundation
import SupvanCore

public enum PNG {
    public static func encode(_ b: Bitmap, scale: Int = 1) -> Data {
        let s = max(1, scale), w = b.width * s, h = b.height * s
        // PNG packs the leftmost pixel into the high bit and aligns each scanline to a byte.
        let stride = 1 + (w + 7) / 8
        var raw: [UInt8] = []
        raw.reserveCapacity(stride * h)
        for y in 0..<b.height {
            var row = [UInt8](repeating: 0, count: stride) // filter 0, black ink and padding 0
            for x in 0..<w where !b[x / s, y] {
                row[1 + x / 8] |= 0x80 >> (x % 8) // greyscale 1 is white paper
            }
            for _ in 0..<s { raw.append(contentsOf: row) }
        }
        var out: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        chunk("IHDR", be32(UInt32(w)) + be32(UInt32(h)) + [1, 0, 0, 0, 0], into: &out)
        chunk("IDAT", zlibStored(raw), into: &out)
        chunk("IEND", [], into: &out)
        return Data(out)
    }

    static func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }

    static func chunk(_ type: String, _ data: [UInt8], into out: inout [UInt8]) {
        let t = Array(type.utf8)
        out += be32(UInt32(data.count)) + t + data + be32(crc32(t + data))
    }

    static func zlibStored(_ d: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [0x78, 0x01]
        var i = 0
        repeat {
            let n = min(65535, d.count - i)
            let final: UInt8 = i + n >= d.count ? 1 : 0
            out += [final, UInt8(n & 0xFF), UInt8(n >> 8), UInt8(~n & 0xFF), UInt8((~n >> 8) & 0xFF)]
            out += d[i..<(i + n)]
            i += n
        } while i < d.count
        var a: UInt32 = 1, b: UInt32 = 0
        for x in d { a = (a + UInt32(x)) % 65521; b = (b + a) % 65521 }
        return out + be32(b << 16 | a)
    }

    static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ d: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFFFFFF
        for x in d { c = crcTable[Int((c ^ UInt32(x)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFFFFFF
    }
}
