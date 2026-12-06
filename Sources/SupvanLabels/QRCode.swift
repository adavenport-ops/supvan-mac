// QR Code encoder (Model 2, versions 1-40, all four error-correction levels).
// Port of Project Nayuki's QR Code generator, TypeScript edition,
// typescript-javascript/qrcodegen.ts @ 9a217d4 (MIT, see NOTICE.md), kept
// structurally close so the two read side by side. Segment modes: numeric,
// alphanumeric, byte (UTF-8), chosen per whole text as makeSegments does.
// Verified against the Python edition's output (Tests/SupvanLabelsTests/QRTests).

public struct QRCode: Sendable {
    public enum Ecc: Int, Sendable, CaseIterable {
        case low = 0, medium, quartile, high
        var formatBits: Int { [1, 0, 3, 2][rawValue] }
        public init?(letter: String) {
            switch letter.uppercased() { case "L": self = .low; case "M": self = .medium; case "Q": self = .quartile; case "H": self = .high; default: return nil }
        }
    }

    public let version: Int
    public let size: Int
    public let ecc: Ecc
    public private(set) var mask: Int
    private var modules: [[Bool]]
    private var isFunction: [[Bool]]

    public func module(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < size && y >= 0 && y < size && modules[y][x] }

    // MARK: Encoding entry points

    public static func encode(text: String, ecc: Ecc = .medium) throws -> QRCode {
        try encode(segments: Segment.make(text), ecc: ecc)
    }

    public static func encode(segments segs: [Segment], ecc eclIn: Ecc, minVersion: Int = 1, maxVersion: Int = 40, mask: Int = -1, boostEcl: Bool = true) throws -> QRCode {
        var ecl = eclIn
        var version = minVersion
        var dataUsedBits = 0
        while true {
            let capacity = numDataCodewords(version, ecl) * 8
            if let used = Segment.totalBits(segs, version), used <= capacity { dataUsedBits = used; break }
            if version >= maxVersion { throw LabelError.barcode("QR data too long") }
            version += 1
        }
        for newEcl in [Ecc.medium, .quartile, .high] where boostEcl && dataUsedBits <= numDataCodewords(version, newEcl) * 8 { ecl = newEcl }

        var bb: [UInt8] = []
        for s in segs {
            appendBits(s.mode.modeBits, 4, &bb)
            appendBits(s.numChars, s.mode.numCharCountBits(version), &bb)
            bb += s.data
        }
        let capacity = numDataCodewords(version, ecl) * 8
        appendBits(0, min(4, capacity - bb.count), &bb)
        appendBits(0, (8 - bb.count % 8) % 8, &bb)
        var pad = 0xEC
        while bb.count < capacity { appendBits(pad, 8, &bb); pad ^= 0xEC ^ 0x11 }
        var codewords = [Int](repeating: 0, count: bb.count / 8)
        for (i, b) in bb.enumerated() { codewords[i >> 3] |= Int(b) << (7 - (i & 7)) }
        return QRCode(version: version, ecc: ecl, dataCodewords: codewords, mask: mask)
    }

    init(version: Int, ecc: Ecc, dataCodewords: [Int], mask msk: Int) {
        self.version = version
        self.ecc = ecc
        size = version * 4 + 17
        modules = Array(repeating: Array(repeating: false, count: size), count: size)
        isFunction = modules
        mask = 0
        drawFunctionPatterns()
        drawCodewords(addEccAndInterleave(dataCodewords))
        var chosen = msk
        if chosen == -1 {
            var minPenalty = Int.max
            for i in 0..<8 {
                applyMask(i)
                drawFormatBits(i)
                let p = penaltyScore()
                if p < minPenalty { chosen = i; minPenalty = p }
                applyMask(i) // undo (XOR)
            }
        }
        mask = chosen
        applyMask(chosen)
        drawFormatBits(chosen)
        isFunction = []
    }

    // MARK: Function patterns

    private mutating func drawFunctionPatterns() {
        for i in 0..<size {
            setFunction(6, i, i % 2 == 0)
            setFunction(i, 6, i % 2 == 0)
        }
        drawFinder(3, 3)
        drawFinder(size - 4, 3)
        drawFinder(3, size - 4)
        let pos = alignmentPositions()
        for (i, x) in pos.enumerated() {
            for (j, y) in pos.enumerated() where !(i == 0 && j == 0 || i == 0 && j == pos.count - 1 || i == pos.count - 1 && j == 0) {
                drawAlignment(x, y)
            }
        }
        drawFormatBits(0)
        drawVersion()
    }

    private mutating func drawFormatBits(_ mask: Int) {
        let data = ecc.formatBits << 3 | mask
        var rem = data
        for _ in 0..<10 { rem = (rem << 1) ^ ((rem >> 9) * 0x537) }
        let bits = (data << 10 | rem) ^ 0x5412
        for i in 0...5 { setFunction(8, i, bit(bits, i)) }
        setFunction(8, 7, bit(bits, 6))
        setFunction(8, 8, bit(bits, 7))
        setFunction(7, 8, bit(bits, 8))
        for i in 9..<15 { setFunction(14 - i, 8, bit(bits, i)) }
        for i in 0..<8 { setFunction(size - 1 - i, 8, bit(bits, i)) }
        for i in 8..<15 { setFunction(8, size - 15 + i, bit(bits, i)) }
        setFunction(8, size - 8, true)
    }

    private mutating func drawVersion() {
        guard version >= 7 else { return }
        var rem = version
        for _ in 0..<12 { rem = (rem << 1) ^ ((rem >> 11) * 0x1F25) }
        let bits = version << 12 | rem
        for i in 0..<18 {
            let c = bit(bits, i), a = size - 11 + i % 3, b = i / 3
            setFunction(a, b, c)
            setFunction(b, a, c)
        }
    }

    private mutating func drawFinder(_ x: Int, _ y: Int) {
        for dy in -4...4 {
            for dx in -4...4 {
                let dist = max(abs(dx), abs(dy)), xx = x + dx, yy = y + dy
                if xx >= 0 && xx < size && yy >= 0 && yy < size { setFunction(xx, yy, dist != 2 && dist != 4) }
            }
        }
    }

    private mutating func drawAlignment(_ x: Int, _ y: Int) {
        for dy in -2...2 { for dx in -2...2 { setFunction(x + dx, y + dy, max(abs(dx), abs(dy)) != 1) } }
    }

    private mutating func setFunction(_ x: Int, _ y: Int, _ dark: Bool) {
        modules[y][x] = dark
        isFunction[y][x] = true
    }

    // MARK: Codewords

    private func addEccAndInterleave(_ data: [Int]) -> [Int] {
        let numBlocks = Self.numErrorCorrectionBlocks[ecc.rawValue][version]
        let blockEccLen = Self.eccCodewordsPerBlock[ecc.rawValue][version]
        let rawCodewords = Self.numRawDataModules(version) / 8
        let numShortBlocks = numBlocks - rawCodewords % numBlocks
        let shortBlockLen = rawCodewords / numBlocks
        var blocks: [[Int]] = []
        let rsDiv = Self.reedSolomonDivisor(blockEccLen)
        var k = 0
        for i in 0..<numBlocks {
            let n = shortBlockLen - blockEccLen + (i < numShortBlocks ? 0 : 1)
            var dat = Array(data[k..<(k + n)])
            k += n
            let e = Self.reedSolomonRemainder(dat, rsDiv)
            if i < numShortBlocks { dat.append(0) }
            blocks.append(dat + e)
        }
        var result: [Int] = []
        for i in 0..<blocks[0].count {
            for (j, b) in blocks.enumerated() where i != shortBlockLen - blockEccLen || j >= numShortBlocks { result.append(b[i]) }
        }
        return result
    }

    private mutating func drawCodewords(_ data: [Int]) {
        var i = 0
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            for vert in 0..<size {
                for j in 0..<2 {
                    let x = right - j
                    let upward = ((right + 1) & 2) == 0
                    let y = upward ? size - 1 - vert : vert
                    if !isFunction[y][x] && i < data.count * 8 {
                        modules[y][x] = bit(data[i >> 3], 7 - (i & 7))
                        i += 1
                    }
                }
            }
            right -= 2
        }
    }

    private mutating func applyMask(_ m: Int) {
        for y in 0..<size {
            for x in 0..<size {
                let invert: Bool
                switch m {
                case 0: invert = (x + y) % 2 == 0
                case 1: invert = y % 2 == 0
                case 2: invert = x % 3 == 0
                case 3: invert = (x + y) % 3 == 0
                case 4: invert = (x / 3 + y / 2) % 2 == 0
                case 5: invert = x * y % 2 + x * y % 3 == 0
                case 6: invert = (x * y % 2 + x * y % 3) % 2 == 0
                default: invert = ((x + y) % 2 + x * y % 3) % 2 == 0
                }
                if !isFunction[y][x] && invert { modules[y][x].toggle() }
            }
        }
    }

    // MARK: Penalty

    private static let penaltyN1 = 3, penaltyN2 = 3, penaltyN3 = 40, penaltyN4 = 10

    private func penaltyScore() -> Int {
        var result = 0
        for horizontal in [true, false] {
            for a in 0..<size {
                var runColor = false
                var run = 0
                var history = [Int](repeating: 0, count: 7)
                for b in 0..<size {
                    let c = horizontal ? modules[a][b] : modules[b][a]
                    if c == runColor {
                        run += 1
                        if run == 5 { result += Self.penaltyN1 } else if run > 5 { result += 1 }
                    } else {
                        addHistory(run, &history)
                        if !runColor { result += countPatterns(history) * Self.penaltyN3 }
                        runColor = c
                        run = 1
                    }
                }
                result += terminateAndCount(runColor, run, &history) * Self.penaltyN3
            }
        }
        for y in 0..<(size - 1) {
            for x in 0..<(size - 1) {
                let c = modules[y][x]
                if c == modules[y][x + 1] && c == modules[y + 1][x] && c == modules[y + 1][x + 1] { result += Self.penaltyN2 }
            }
        }
        let dark = modules.reduce(0) { $0 + $1.filter { $0 }.count }
        let total = size * size
        // Math.ceil(Math.abs(dark * 20 - total * 10) / total) - 1, in integers.
        let num = abs(dark * 20 - total * 10)
        let k = (num + total - 1) / total - 1
        result += k * Self.penaltyN4
        return result
    }

    private func countPatterns(_ h: [Int]) -> Int {
        let n = h[1]
        let core = n > 0 && h[2] == n && h[3] == n * 3 && h[4] == n && h[5] == n
        return (core && h[0] >= n * 4 && h[6] >= n ? 1 : 0) + (core && h[6] >= n * 4 && h[0] >= n ? 1 : 0)
    }

    private func terminateAndCount(_ color: Bool, _ runIn: Int, _ h: inout [Int]) -> Int {
        var run = runIn
        if color { addHistory(run, &h); run = 0 }
        run += size
        addHistory(run, &h)
        return countPatterns(h)
    }

    private func addHistory(_ runIn: Int, _ h: inout [Int]) {
        var run = runIn
        if h[0] == 0 { run += size }
        h.removeLast()
        h.insert(run, at: 0)
    }

    // MARK: Tables and helpers

    private func alignmentPositions() -> [Int] {
        if version == 1 { return [] }
        let numAlign = version / 7 + 2
        let step = (version * 8 + numAlign * 3 + 5) / (numAlign * 4 - 4) * 2
        var result = [6]
        var pos = size - 7
        while result.count < numAlign { result.insert(pos, at: 1); pos -= step }
        return result
    }

    static func numRawDataModules(_ ver: Int) -> Int {
        var r = (16 * ver + 128) * ver + 64
        if ver >= 2 {
            let numAlign = ver / 7 + 2
            r -= (25 * numAlign - 10) * numAlign - 55
            if ver >= 7 { r -= 36 }
        }
        return r
    }

    static func numDataCodewords(_ ver: Int, _ ecl: Ecc) -> Int {
        numRawDataModules(ver) / 8 - eccCodewordsPerBlock[ecl.rawValue][ver] * numErrorCorrectionBlocks[ecl.rawValue][ver]
    }

    static func reedSolomonDivisor(_ degree: Int) -> [Int] {
        var result = [Int](repeating: 0, count: degree - 1) + [1]
        var root = 1
        for _ in 0..<degree {
            for j in 0..<result.count {
                result[j] = reedSolomonMultiply(result[j], root)
                if j + 1 < result.count { result[j] ^= result[j + 1] }
            }
            root = reedSolomonMultiply(root, 0x02)
        }
        return result
    }

    static func reedSolomonRemainder(_ data: [Int], _ divisor: [Int]) -> [Int] {
        var result = [Int](repeating: 0, count: divisor.count)
        for b in data {
            let factor = b ^ result.removeFirst()
            result.append(0)
            for (i, coef) in divisor.enumerated() { result[i] ^= reedSolomonMultiply(coef, factor) }
        }
        return result
    }

    static func reedSolomonMultiply(_ x: Int, _ y: Int) -> Int {
        var z = 0
        for i in stride(from: 7, through: 0, by: -1) {
            z = (z << 1) ^ ((z >> 7) * 0x11D)
            z ^= ((y >> i) & 1) * x
        }
        return z
    }

    static let eccCodewordsPerBlock: [[Int]] = [
        [-1, 7, 10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28, 28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26, 26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28],
        [-1, 13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30, 28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
        [-1, 17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28, 30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30],
    ]

    static let numErrorCorrectionBlocks: [[Int]] = [
        [-1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 4, 4, 4, 4, 4, 6, 6, 6, 6, 7, 8, 8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25],
        [-1, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16, 17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49],
        [-1, 1, 1, 2, 2, 4, 4, 6, 6, 8, 8, 8, 10, 12, 16, 12, 17, 16, 18, 21, 20, 23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68],
        [-1, 1, 1, 2, 4, 4, 4, 5, 6, 8, 8, 11, 11, 16, 16, 18, 16, 19, 21, 25, 25, 25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81],
    ]

    // MARK: Segments

    public struct Segment: Sendable {
        public struct Mode: Sendable {
            let modeBits: Int
            let charCountBits: [Int]
            func numCharCountBits(_ ver: Int) -> Int { charCountBits[(ver + 7) / 17] }
            static let numeric = Mode(modeBits: 0x1, charCountBits: [10, 12, 14])
            static let alphanumeric = Mode(modeBits: 0x2, charCountBits: [9, 11, 13])
            static let byte = Mode(modeBits: 0x4, charCountBits: [8, 16, 16])
        }
        let mode: Mode
        let numChars: Int
        let data: [UInt8]

        static let alphanumericCharset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:")

        public static func make(_ text: String) -> [Segment] {
            if text.isEmpty { return [] }
            if text.allSatisfy({ $0.isASCII && $0.isWholeNumber }) { return [numeric(text)] }
            if text.allSatisfy({ alphanumericCharset.contains($0) }) { return [alphanumeric(text)] }
            return [bytes(Array(text.utf8))]
        }

        static func bytes(_ d: [UInt8]) -> Segment {
            var bb: [UInt8] = []
            for b in d { appendBits(Int(b), 8, &bb) }
            return Segment(mode: .byte, numChars: d.count, data: bb)
        }

        static func numeric(_ s: String) -> Segment {
            let digits = Array(s)
            var bb: [UInt8] = []
            var i = 0
            while i < digits.count {
                let n = min(digits.count - i, 3)
                appendBits(Int(String(digits[i..<(i + n)]))!, n * 3 + 1, &bb)
                i += n
            }
            return Segment(mode: .numeric, numChars: digits.count, data: bb)
        }

        static func alphanumeric(_ s: String) -> Segment {
            let chars = Array(s)
            let idx = { (c: Character) in alphanumericCharset.firstIndex(of: c)! }
            var bb: [UInt8] = []
            var i = 0
            while i + 2 <= chars.count { appendBits(idx(chars[i]) * 45 + idx(chars[i + 1]), 11, &bb); i += 2 }
            if i < chars.count { appendBits(idx(chars[i]), 6, &bb) }
            return Segment(mode: .alphanumeric, numChars: chars.count, data: bb)
        }

        /// nil where a segment's length does not fit its count field (JS returns Infinity).
        static func totalBits(_ segs: [Segment], _ version: Int) -> Int? {
            var r = 0
            for s in segs {
                let cc = s.mode.numCharCountBits(version)
                if s.numChars >= 1 << cc { return nil }
                r += 4 + cc + s.data.count
            }
            return r
        }
    }
}

private func appendBits(_ val: Int, _ len: Int, _ bb: inout [UInt8]) {
    for i in stride(from: len - 1, through: 0, by: -1) { bb.append(UInt8((val >> i) & 1)) }
}

@inline(__always) private func bit(_ x: Int, _ i: Int) -> Bool { (x >> i) & 1 != 0 }
