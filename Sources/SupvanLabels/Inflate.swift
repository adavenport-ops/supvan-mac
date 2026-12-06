// Raw DEFLATE decoder (RFC 1951), after Mark Adler's puff.c: stored, fixed and
// dynamic Huffman blocks. Enough to read .xlsx (ZIP) without zlib, so the
// package stays Foundation-only on macOS and Linux.

enum Inflate {
    struct Failure: Error, CustomStringConvertible { let description: String }

    private struct Bits {
        let src: [UInt8]
        var pos = 0
        var buf = 0
        var cnt = 0
        mutating func bits(_ need: Int) throws -> Int {
            var v = buf
            while cnt < need {
                guard pos < src.count else { throw Failure(description: "deflate stream ends early") }
                v |= Int(src[pos]) << cnt
                pos += 1; cnt += 8
            }
            buf = v >> need; cnt -= need
            return v & ((1 << need) - 1)
        }
    }

    /// Canonical Huffman table: count of codes per length, symbols in code order.
    private struct Huffman {
        var count = [Int](repeating: 0, count: 16)
        var symbol: [Int]
        init(lengths: [Int]) throws {
            symbol = [Int](repeating: 0, count: lengths.count)
            for l in lengths { count[l] += 1 }
            var left = 1
            for len in 1...15 {
                left <<= 1; left -= count[len]
                if left < 0 { throw Failure(description: "over-subscribed Huffman code") }
            }
            var offs = [Int](repeating: 0, count: 16)
            for len in 1..<15 { offs[len + 1] = offs[len] + count[len] }
            for (s, l) in lengths.enumerated() where l != 0 { symbol[offs[l]] = s; offs[l] += 1 }
        }
        func decode(_ b: inout Bits) throws -> Int {
            var code = 0, first = 0, index = 0
            for len in 1...15 {
                code |= try b.bits(1)
                let n = count[len]
                if code - n < first { return symbol[index + (code - first)] }
                index += n; first += n
                first <<= 1; code <<= 1
            }
            throw Failure(description: "bad Huffman code")
        }
    }

    private static let lbase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lext = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let dbase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]
    private static let dext = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    private static let fixed: (Huffman, Huffman) = {
        var l = [Int](repeating: 8, count: 288)
        for i in 144..<256 { l[i] = 9 }
        for i in 256..<280 { l[i] = 7 }
        // Fixed tables are valid by construction.
        return (try! Huffman(lengths: l), try! Huffman(lengths: [Int](repeating: 5, count: 30)))
    }()

    static func inflate(_ src: [UInt8], expectedSize: Int? = nil) throws -> [UInt8] {
        var b = Bits(src: src)
        var out: [UInt8] = []
        if let n = expectedSize { out.reserveCapacity(n) }
        var last = 0
        repeat {
            last = try b.bits(1)
            switch try b.bits(2) {
            case 0:
                b.buf = 0; b.cnt = 0   // stored: skip to byte boundary
                guard b.pos + 4 <= src.count else { throw Failure(description: "stored block header cut short") }
                let len = Int(src[b.pos]) | Int(src[b.pos + 1]) << 8
                let nlen = Int(src[b.pos + 2]) | Int(src[b.pos + 3]) << 8
                guard len == ~nlen & 0xFFFF else { throw Failure(description: "stored block length check failed") }
                b.pos += 4
                guard b.pos + len <= src.count else { throw Failure(description: "stored block cut short") }
                out += src[b.pos..<(b.pos + len)]
                b.pos += len
            case 1:
                try codes(&b, &out, fixed.0, fixed.1)
            case 2:
                let nlen = try b.bits(5) + 257, ndist = try b.bits(5) + 1, ncode = try b.bits(4) + 4
                guard nlen <= 286, ndist <= 30 else { throw Failure(description: "bad dynamic block counts") }
                var lengths = [Int](repeating: 0, count: 19)
                for i in 0..<ncode { lengths[order[i]] = try b.bits(3) }
                let lencode = try Huffman(lengths: lengths)
                var ls: [Int] = []
                while ls.count < nlen + ndist {
                    let sym = try lencode.decode(&b)
                    if sym < 16 { ls.append(sym); continue }
                    var v = 0, rep: Int
                    switch sym {
                    case 16:
                        guard let p = ls.last else { throw Failure(description: "repeat with no previous length") }
                        v = p; rep = 3 + (try b.bits(2))
                    case 17: rep = 3 + (try b.bits(3))
                    default: rep = 11 + (try b.bits(7))
                    }
                    guard ls.count + rep <= nlen + ndist else { throw Failure(description: "too many code lengths") }
                    ls += [Int](repeating: v, count: rep)
                }
                guard ls[256] != 0 else { throw Failure(description: "no end-of-block code") }
                try codes(&b, &out, try Huffman(lengths: Array(ls[0..<nlen])), try Huffman(lengths: Array(ls[nlen...])))
            default:
                throw Failure(description: "invalid block type")
            }
        } while last == 0
        return out
    }

    private static func codes(_ b: inout Bits, _ out: inout [UInt8], _ lencode: Huffman, _ distcode: Huffman) throws {
        while true {
            var sym = try lencode.decode(&b)
            if sym < 256 { out.append(UInt8(sym)); continue }
            if sym == 256 { return }
            sym -= 257
            guard sym < 29 else { throw Failure(description: "bad length symbol") }
            let len = lbase[sym] + (try b.bits(lext[sym]))
            let ds = try distcode.decode(&b)
            guard ds < 30 else { throw Failure(description: "bad distance symbol") }
            let dist = dbase[ds] + (try b.bits(dext[ds]))
            guard dist <= out.count else { throw Failure(description: "distance too far back") }
            let start = out.count - dist
            for i in 0..<len { out.append(out[start + i]) }
        }
    }
}
