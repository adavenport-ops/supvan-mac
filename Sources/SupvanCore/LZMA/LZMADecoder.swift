// Minimal LZMA "alone" decoder. Used by the emulated printer in tests and by
// the debug panel to prove a stream decodes to the buffer it was made from.

import Foundation

public enum LZMADecodeError: Error, Equatable {
    case truncated
    case badProperties
    case corrupt
}

extension LZMA {
    public static func decompress(_ z: [UInt8]) throws -> [UInt8] {
        guard z.count >= 13 else { throw LZMADecodeError.truncated }
        var props = Int(z[0])
        guard props < 9 * 5 * 5 else { throw LZMADecodeError.badProperties }
        let lc = props % 9; props /= 9
        let lp = props % 5
        let pb = props / 5
        var size: UInt64 = 0
        for i in 0..<8 { size |= UInt64(z[5 + i]) << (8 * UInt64(i)) }
        let known = size != UInt64.max
        let d = Decoder(input: z, start: 13, lc: lc, lp: lp, pb: pb)
        return try d.run(outSize: known ? Int(size) : nil)
    }
}

private final class Decoder {
    let input: [UInt8]
    var inPos: Int
    var range: UInt32 = 0xFFFF_FFFF
    var code: UInt32 = 0
    let lc: Int, lp: Int, pb: Int
    var out: [UInt8] = []

    var isMatch = [UInt16](repeating: 1024, count: 192)
    var isRep = [UInt16](repeating: 1024, count: 12)
    var isRepG0 = [UInt16](repeating: 1024, count: 12)
    var isRepG1 = [UInt16](repeating: 1024, count: 12)
    var isRepG2 = [UInt16](repeating: 1024, count: 12)
    var isRep0Long = [UInt16](repeating: 1024, count: 192)
    var posSlot = [[UInt16]](repeating: [UInt16](repeating: 1024, count: 64), count: 4)
    var posDecoders = [UInt16](repeating: 1024, count: 114)
    var align = [UInt16](repeating: 1024, count: 16)
    var lenChoice = [[UInt16]](repeating: [UInt16](repeating: 1024, count: 2), count: 2)
    var lenLow = [[[UInt16]]](repeating: [[UInt16]](repeating: [UInt16](repeating: 1024, count: 8), count: 16), count: 2)
    var lenMid = [[[UInt16]]](repeating: [[UInt16]](repeating: [UInt16](repeating: 1024, count: 8), count: 16), count: 2)
    var lenHigh = [[UInt16]](repeating: [UInt16](repeating: 1024, count: 256), count: 2)
    var literal: [[UInt16]]

    init(input: [UInt8], start: Int, lc: Int, lp: Int, pb: Int) {
        self.input = input
        inPos = start
        self.lc = lc; self.lp = lp; self.pb = pb
        literal = Array(repeating: [UInt16](repeating: 1024, count: 768), count: 1 << (lc + lp))
    }

    func byte() throws -> UInt8 {
        guard inPos < input.count else { throw LZMADecodeError.truncated }
        defer { inPos += 1 }
        return input[inPos]
    }

    func bit(_ probs: inout [UInt16], _ i: Int) throws -> Int {
        let p = probs[i]
        let bound = (range >> 11) &* UInt32(p)
        var b: Int
        if code < bound {
            range = bound
            probs[i] = p &+ ((2048 &- p) >> 5)
            b = 0
        } else {
            range &-= bound
            code &-= bound
            probs[i] = p &- (p >> 5)
            b = 1
        }
        if range < 0x0100_0000 {
            range <<= 8
            code = (code << 8) | UInt32(try byte())
        }
        return b
    }

    func direct(_ n: Int) throws -> Int {
        var r = 0
        for _ in 0..<n {
            range >>= 1
            var b = 0
            if code >= range { code &-= range; b = 1 }
            r = (r << 1) | b
            if range < 0x0100_0000 {
                range <<= 8
                code = (code << 8) | UInt32(try byte())
            }
        }
        return r
    }

    func tree(_ probs: inout [UInt16], _ bits: Int) throws -> Int {
        var m = 1
        for _ in 0..<bits { m = (m << 1) | (try bit(&probs, m)) }
        return m - (1 << bits)
    }

    func reverseTree(_ probs: inout [UInt16], _ start: Int, _ bits: Int) throws -> Int {
        var m = 1, sym = 0
        for i in 0..<bits {
            let b = try bit(&probs, start + m)
            m = (m << 1) | b
            sym |= b << i
        }
        return sym
    }

    func length(_ which: Int, _ posState: Int) throws -> Int {
        if try bit(&lenChoice[which], 0) == 0 { return try tree(&lenLow[which][posState], 3) }
        if try bit(&lenChoice[which], 1) == 0 { return 8 + (try tree(&lenMid[which][posState], 3)) }
        return 16 + (try tree(&lenHigh[which], 8))
    }

    func run(outSize: Int?) throws -> [UInt8] {
        _ = try byte()
        for _ in 0..<4 { code = (code << 8) | UInt32(try byte()) }
        var state = 0
        var rep0 = 0, rep1 = 0, rep2 = 0, rep3 = 0
        let pbMask = (1 << pb) - 1
        let lpMask = (1 << lp) - 1
        while outSize.map({ out.count < $0 }) ?? true {
            let pos = out.count
            let posState = pos & pbMask
            if try bit(&isMatch, (state << 4) + posState) == 0 {
                let prev = pos > 0 ? Int(out[pos - 1]) : 0
                let li = ((pos & lpMask) << lc) + (prev >> (8 - lc))
                var sym = 1
                if state >= 7 {
                    guard pos - rep0 - 1 >= 0 else { throw LZMADecodeError.corrupt }
                    var matchByte = Int(out[pos - rep0 - 1])
                    repeat {
                        let mb = (matchByte >> 7) & 1
                        matchByte <<= 1
                        let b = try bit(&literal[li], ((1 + mb) << 8) + sym)
                        sym = (sym << 1) | b
                        if mb != b {
                            while sym < 0x100 { sym = (sym << 1) | (try bit(&literal[li], sym)) }
                            break
                        }
                    } while sym < 0x100
                } else {
                    while sym < 0x100 { sym = (sym << 1) | (try bit(&literal[li], sym)) }
                }
                out.append(UInt8(truncatingIfNeeded: sym))
                state = state < 4 ? 0 : (state < 10 ? state - 3 : state - 6)
                continue
            }
            var len: Int
            if try bit(&isRep, state) == 1 {
                guard pos > 0 else { throw LZMADecodeError.corrupt }
                if try bit(&isRepG0, state) == 0 {
                    if try bit(&isRep0Long, (state << 4) + posState) == 0 {
                        state = state < 7 ? 9 : 11
                        out.append(out[pos - rep0 - 1])
                        continue
                    }
                } else {
                    let dist: Int
                    if try bit(&isRepG1, state) == 0 {
                        dist = rep1
                    } else {
                        if try bit(&isRepG2, state) == 0 {
                            dist = rep2
                        } else {
                            dist = rep3; rep3 = rep2
                        }
                        rep2 = rep1
                    }
                    rep1 = rep0; rep0 = dist
                }
                len = try length(1, posState)
                state = state < 7 ? 8 : 11
            } else {
                rep3 = rep2; rep2 = rep1; rep1 = rep0
                len = try length(0, posState)
                state = state < 7 ? 7 : 10
                let lps = min(len, 3)
                let slot = try tree(&posSlot[lps], 6)
                if slot < 4 {
                    rep0 = slot
                } else {
                    let footer = (slot >> 1) - 1
                    var dist = (2 | (slot & 1)) << footer
                    if slot < 14 {
                        dist += try reverseTree(&posDecoders, dist - slot - 1, footer)
                    } else {
                        dist += (try direct(footer - 4)) << 4
                        dist += try reverseTree(&align, 0, 4)
                    }
                    if dist == 0xFFFF_FFFF { break } // end marker
                    rep0 = dist
                }
            }
            len += 2
            guard rep0 < out.count else { throw LZMADecodeError.corrupt }
            for _ in 0..<len {
                if let n = outSize, out.count >= n { break }
                out.append(out[out.count - rep0 - 1])
            }
        }
        return out
    }
}
