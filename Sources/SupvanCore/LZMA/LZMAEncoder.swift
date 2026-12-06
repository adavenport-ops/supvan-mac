// LZMA "alone" encoder, a line-for-line port of the LZMA-JS build that the
// Katasymbol editor vendors (khromov/supvan-katasymbol-printer-web-ui
// src/lib/printer/lzma.js, itself the GWT compile of the LZMA SDK Java
// encoder). Supvan patched it to: 8 KiB dictionary, 128 fast bytes, match
// finder BT4, lc=3 lp=0 pb=2, known size in the header, no end marker.
//
// Byte-for-byte equality with that encoder is what lets the golden fixtures in
// Tests/SupvanCoreTests/Fixtures/e11-golden.json pass. Do not "improve" this code.

import Foundation

public enum LZMA {
    /// Compress with the firmware's settings. Output: 5 property bytes, 8-byte
    /// little-endian uncompressed size, range-coded payload.
    public static func compress(_ data: [UInt8]) -> [UInt8] {
        let enc = LZMAEncoder()
        return enc.encode(data)
    }
}

// MARK: - Shared tables

private let probPrices: [Int] = {
    var p = [Int](repeating: 0, count: 512)
    for i in stride(from: 8, through: 0, by: -1) {
        let start = 1 << (9 - i - 1)
        let end = 1 << (9 - i)
        for j in start..<end {
            p[j] = (i << 6) + (((end - j) << 6) >> (9 - i - 1))
        }
    }
    return p
}()

@inline(__always) private func bitPrice(_ prob: UInt16, _ bit: Int) -> Int {
    let p = Int(prob)
    return probPrices[(((p - bit) ^ (-bit)) & 2047) >> 2]
}

@inline(__always) private func price0(_ prob: UInt16) -> Int { probPrices[Int(prob) >> 2] }
@inline(__always) private func price1(_ prob: UInt16) -> Int { probPrices[(2048 - Int(prob)) >> 2] }

private let fastPos: [UInt8] = {
    var g = [UInt8](repeating: 0, count: 2048)
    g[0] = 0; g[1] = 1
    var c = 2
    for slotFast in 2..<22 {
        let k = 1 << ((slotFast >> 1) - 1)
        for _ in 0..<k { g[c] = UInt8(slotFast); c += 1 }
    }
    return g
}()

@inline(__always) private func getPosSlot(_ pos: Int) -> Int {
    if pos < 2048 { return Int(fastPos[pos]) }
    if pos < 2_097_152 { return Int(fastPos[pos >> 10]) + 20 }
    return Int(fastPos[pos >> 20]) + 40
}

@inline(__always) private func getPosSlot2(_ pos: Int) -> Int {
    if pos < 131_072 { return Int(fastPos[pos >> 6]) + 12 }
    if pos < 134_217_728 { return Int(fastPos[pos >> 16]) + 32 }
    return Int(fastPos[pos >> 26]) + 52
}

@inline(__always) private func lenToPosState(_ len: Int) -> Int {
    let l = len - 2
    return l < 4 ? l : 3
}

@inline(__always) private func stateUpdateChar(_ s: Int) -> Int {
    if s < 4 { return 0 }
    if s < 10 { return s - 3 }
    return s - 6
}

private let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
    var r = UInt32(i)
    for _ in 0..<8 { r = (r & 1) != 0 ? (r >> 1) ^ 0xEDB8_8320 : r >> 1 }
    return r
}

// MARK: - Range encoder

private final class RangeEncoder {
    var out: [UInt8] = []
    var low: UInt64 = 0
    var range: UInt32 = 0xFFFF_FFFF
    var cacheSize: Int = 1
    var cache: UInt8 = 0

    @inline(__always) func encode(_ probs: inout [UInt16], _ index: Int, _ bit: Int) {
        let prob = probs[index]
        let newBound = (range >> 11) &* UInt32(prob)
        if bit == 0 {
            range = newBound
            probs[index] = prob &+ ((2048 &- prob) >> 5)
        } else {
            low &+= UInt64(newBound)
            range &-= newBound
            probs[index] = prob &- (prob >> 5)
        }
        if range & 0xFF00_0000 == 0 {
            range <<= 8
            shiftLow()
        }
    }

    func encodeDirectBits(_ v: Int, _ numTotalBits: Int) {
        var i = numTotalBits - 1
        while i >= 0 {
            range >>= 1
            if (v >> i) & 1 == 1 { low &+= UInt64(range) }
            if range & 0xFF00_0000 == 0 {
                range <<= 8
                shiftLow()
            }
            i -= 1
        }
    }

    func shiftLow() {
        let lowHi = UInt8(truncatingIfNeeded: low >> 32)
        if lowHi != 0 || low < 0xFF00_0000 {
            var temp = cache
            repeat {
                out.append(temp &+ lowHi)
                temp = 0xFF
                cacheSize -= 1
            } while cacheSize != 0
            cache = UInt8(truncatingIfNeeded: low >> 24)
        }
        cacheSize += 1
        low = (low & 0x00FF_FFFF) << 8
    }

    func flush() { for _ in 0..<5 { shiftLow() } }
}

// MARK: - Bit trees

private struct BitTree {
    let numBitLevels: Int
    var models: [UInt16]
    init(_ n: Int) { numBitLevels = n; models = [UInt16](repeating: 1024, count: 1 << n) }

    mutating func encode(_ rc: RangeEncoder, _ symbol: Int) {
        var m = 1
        var bitIndex = numBitLevels
        while bitIndex != 0 {
            bitIndex -= 1
            let bit = (symbol >> bitIndex) & 1
            rc.encode(&models, m, bit)
            m = (m << 1) | bit
        }
    }

    func price(_ symbol: Int) -> Int {
        var m = 1, p = 0, bitIndex = numBitLevels
        while bitIndex != 0 {
            bitIndex -= 1
            let bit = (symbol >> bitIndex) & 1
            p += bitPrice(models[m], bit)
            m = (m << 1) + bit
        }
        return p
    }

    mutating func reverseEncode(_ rc: RangeEncoder, _ symbolIn: Int) {
        var m = 1, symbol = symbolIn
        for _ in 0..<numBitLevels {
            let bit = symbol & 1
            rc.encode(&models, m, bit)
            m = (m << 1) | bit
            symbol >>= 1
        }
    }

    func reversePrice(_ symbolIn: Int) -> Int {
        var m = 1, p = 0, symbol = symbolIn
        for _ in 0..<numBitLevels {
            let bit = symbol & 1
            symbol >>= 1
            p += bitPrice(models[m], bit)
            m = (m << 1) | bit
        }
        return p
    }
}

private func reverseEncode(_ models: inout [UInt16], _ start: Int, _ rc: RangeEncoder, _ numBitLevels: Int, _ symbolIn: Int) {
    var m = 1, symbol = symbolIn
    for _ in 0..<numBitLevels {
        let bit = symbol & 1
        rc.encode(&models, start + m, bit)
        m = (m << 1) | bit
        symbol >>= 1
    }
}

private func reversePrice(_ models: [UInt16], _ start: Int, _ numBitLevels: Int, _ symbolIn: Int) -> Int {
    var m = 1, p = 0, symbol = symbolIn
    for _ in 0..<numBitLevels {
        let bit = symbol & 1
        symbol >>= 1
        p += bitPrice(models[start + m], bit)
        m = (m << 1) | bit
    }
    return p
}

// MARK: - Length encoder

private final class LenPriceTableEncoder {
    var choice = [UInt16](repeating: 1024, count: 2)
    var low = (0..<16).map { _ in BitTree(3) }
    var mid = (0..<16).map { _ in BitTree(3) }
    var high = BitTree(8)
    var prices = [Int](repeating: 0, count: 16 * 272)
    var counters = [Int](repeating: 0, count: 16)
    var tableSize = 0

    func encodeRaw(_ rc: RangeEncoder, _ symbolIn: Int, _ posState: Int) {
        var symbol = symbolIn
        if symbol < 8 {
            rc.encode(&choice, 0, 0)
            low[posState].encode(rc, symbol)
        } else {
            symbol -= 8
            rc.encode(&choice, 0, 1)
            if symbol < 8 {
                rc.encode(&choice, 1, 0)
                mid[posState].encode(rc, symbol)
            } else {
                rc.encode(&choice, 1, 1)
                high.encode(rc, symbol - 8)
            }
        }
    }

    func setPrices(_ posState: Int, _ numSymbols: Int, _ st: Int) {
        let a0 = price0(choice[0])
        let a1 = price1(choice[0])
        let b0 = a1 + price0(choice[1])
        let b1 = a1 + price1(choice[1])
        var i = 0
        while i < 8 {
            if i >= numSymbols { return }
            prices[st + i] = a0 + low[posState].price(i)
            i += 1
        }
        while i < 16 {
            if i >= numSymbols { return }
            prices[st + i] = b0 + mid[posState].price(i - 8)
            i += 1
        }
        while i < numSymbols {
            prices[st + i] = b1 + high.price(i - 16)
            i += 1
        }
    }

    func encode(_ rc: RangeEncoder, _ symbol: Int, _ posState: Int) {
        encodeRaw(rc, symbol, posState)
        counters[posState] -= 1
        if counters[posState] == 0 {
            setPrices(posState, tableSize, posState * 272)
            counters[posState] = tableSize
        }
    }

    @inline(__always) func price(_ symbol: Int, _ posState: Int) -> Int { prices[posState * 272 + symbol] }

    func updateTables(_ numPosStates: Int) {
        for p in 0..<numPosStates {
            setPrices(p, tableSize, p * 272)
            counters[p] = tableSize
        }
    }
}

// MARK: - Literal encoder

private final class LiteralEncoder {
    let numPosBits: Int
    let numPrevBits: Int
    let posMask: Int
    var coders: [[UInt16]]

    init(numPosBits: Int, numPrevBits: Int) {
        self.numPosBits = numPosBits
        self.numPrevBits = numPrevBits
        posMask = (1 << numPosBits) - 1
        coders = Array(repeating: [UInt16](repeating: 1024, count: 768), count: 1 << (numPrevBits + numPosBits))
    }

    @inline(__always) func index(_ pos: Int, _ prevByte: UInt8) -> Int {
        ((pos & posMask) << numPrevBits) + (Int(prevByte) >> (8 - numPrevBits))
    }

    func encode(_ i: Int, _ rc: RangeEncoder, _ symbol: UInt8) {
        var context = 1
        var b = 7
        while b >= 0 {
            let bit = (Int(symbol) >> b) & 1
            rc.encode(&coders[i], context, bit)
            context = (context << 1) | bit
            b -= 1
        }
    }

    func encodeMatched(_ i: Int, _ rc: RangeEncoder, _ matchByte: UInt8, _ symbol: UInt8) {
        var same = true, context = 1
        var b = 7
        while b >= 0 {
            let bit = (Int(symbol) >> b) & 1
            var state = context
            if same {
                let matchBit = (Int(matchByte) >> b) & 1
                state += (1 + matchBit) << 8
                same = matchBit == bit
            }
            rc.encode(&coders[i], state, bit)
            context = (context << 1) | bit
            b -= 1
        }
    }

    func price(_ i: Int, _ matchMode: Bool, _ matchByte: UInt8, _ symbol: UInt8) -> Int {
        let enc = coders[i]
        var context = 1, b = 7, p = 0
        if matchMode {
            while b >= 0 {
                let matchBit = (Int(matchByte) >> b) & 1
                let bit = (Int(symbol) >> b) & 1
                p += bitPrice(enc[((1 + matchBit) << 8) + context], bit)
                context = (context << 1) | bit
                if matchBit != bit { b -= 1; break }
                b -= 1
            }
        }
        while b >= 0 {
            let bit = (Int(symbol) >> b) & 1
            p += bitPrice(enc[context], bit)
            context = (context << 1) | bit
            b -= 1
        }
        return p
    }
}

// MARK: - Match finder (BinTree, BT4) over an in-memory window

private final class BinTree {
    // InWindow
    var bufferBase: [UInt8]
    var bufferOffset = 0
    var blockSize: Int
    var pos = 0
    var keepSizeBefore: Int
    var keepSizeAfter: Int
    var pointerToLastSafePosition: Int
    var posLimit = 0
    var streamPos = 0
    var streamEndWasReached = false
    let input: [UInt8]
    var inputPos = 0

    // BinTree
    var cyclicBufferPos = 0
    let cyclicBufferSize: Int
    let matchMaxLen: Int
    var son: [Int]
    var hash: [Int]
    let cutValue: Int
    let hashMask: Int
    let hashSizeSum: Int
    let kNumHashDirectBytes = 0
    let kMinMatchCheck = 4
    let kFixHashSize = 66560

    init(input: [UInt8], historySize: Int, keepAddBufferBefore: Int, matchMaxLen: Int, keepAddBufferAfter: Int) {
        self.input = input
        cutValue = 16 + (matchMaxLen >> 1)
        let windowReservSize = (historySize + keepAddBufferBefore + matchMaxLen + keepAddBufferAfter) / 2 + 256
        keepSizeBefore = historySize + keepAddBufferBefore
        keepSizeAfter = matchMaxLen + keepAddBufferAfter
        blockSize = keepSizeBefore + keepSizeAfter + windowReservSize
        bufferBase = [UInt8](repeating: 0, count: blockSize)
        pointerToLastSafePosition = blockSize - keepSizeAfter
        self.matchMaxLen = matchMaxLen
        cyclicBufferSize = historySize + 1
        son = [Int](repeating: 0, count: cyclicBufferSize * 2)
        var hs = historySize - 1
        hs |= hs >> 1; hs |= hs >> 2; hs |= hs >> 4; hs |= hs >> 8
        hs >>= 1
        hs |= 0xFFFF
        if hs > 16_777_216 { hs >>= 1 }
        hashMask = hs
        hs += 1
        hs += kFixHashSize
        hashSizeSum = hs
        hash = [Int](repeating: 0, count: hs)
    }

    // InWindow
    func readBlock() {
        if streamEndWasReached { return }
        while true {
            let size = -bufferOffset + blockSize - streamPos
            if size == 0 { return }
            let remaining = input.count - inputPos
            if remaining <= 0 {
                posLimit = streamPos
                let p = bufferOffset + posLimit
                if p > pointerToLastSafePosition { posLimit = pointerToLastSafePosition - bufferOffset }
                streamEndWasReached = true
                return
            }
            let n = min(size, remaining)
            let dst = bufferOffset + streamPos
            for k in 0..<n { bufferBase[dst + k] = input[inputPos + k] }
            inputPos += n
            streamPos += n
            if streamPos >= pos + keepSizeAfter { posLimit = streamPos - keepSizeAfter }
        }
    }

    func moveBlock() {
        var offset = bufferOffset + pos - keepSizeBefore
        if offset > 0 { offset -= 1 }
        let numBytes = bufferOffset + streamPos - offset
        for i in 0..<numBytes { bufferBase[i] = bufferBase[offset + i] }
        bufferOffset -= offset
    }

    func movePosWindow() {
        pos += 1
        if pos > posLimit {
            if bufferOffset + pos > pointerToLastSafePosition { moveBlock() }
            readBlock()
        }
    }

    func reduceOffsets(_ sub: Int) {
        bufferOffset += sub
        posLimit -= sub
        pos -= sub
        streamPos -= sub
    }

    @inline(__always) func indexByte(_ index: Int) -> UInt8 { bufferBase[bufferOffset + pos + index] }

    func matchLen(_ index: Int, _ distanceIn: Int, _ limitIn: Int) -> Int {
        var limit = limitIn
        if streamEndWasReached, pos + index + limit > streamPos { limit = streamPos - (pos + index) }
        let distance = distanceIn + 1
        let pby = bufferOffset + pos + index
        var i = 0
        while i < limit && bufferBase[pby + i] == bufferBase[pby + i - distance] { i += 1 }
        return i
    }

    @inline(__always) var numAvailableBytes: Int { streamPos - pos }

    func initFinder() {
        bufferOffset = 0
        pos = 0
        streamPos = 0
        streamEndWasReached = false
        readBlock()
        cyclicBufferPos = 0
        reduceOffsets(-1)
    }

    func movePos() {
        cyclicBufferPos += 1
        if cyclicBufferPos >= cyclicBufferSize { cyclicBufferPos = 0 }
        movePosWindow()
        if pos == 1_073_741_823 {
            let sub = pos - cyclicBufferSize
            for i in 0..<(cyclicBufferSize * 2) { son[i] = son[i] <= sub ? 0 : son[i] - sub }
            for i in 0..<hashSizeSum { hash[i] = hash[i] <= sub ? 0 : hash[i] - sub }
            reduceOffsets(sub)
        }
    }

    func getMatches(_ distances: inout [Int]) -> Int {
        let lenLimit: Int
        if pos + matchMaxLen <= streamPos {
            lenLimit = matchMaxLen
        } else {
            lenLimit = streamPos - pos
            if lenLimit < kMinMatchCheck { movePos(); return 0 }
        }
        var offset = 0
        let matchMinPos = pos > cyclicBufferSize ? pos - cyclicBufferSize : 0
        let cur = bufferOffset + pos
        var maxLen = 1
        var temp = crcTable[Int(bufferBase[cur])] ^ UInt32(bufferBase[cur + 1])
        let hash2Value = Int(temp & 1023)
        temp ^= UInt32(bufferBase[cur + 2]) << 8
        let hash3Value = Int(temp & 0xFFFF)
        let hashValue = Int((temp ^ (crcTable[Int(bufferBase[cur + 3])] << 5)) & UInt32(hashMask))

        var curMatch = hash[kFixHashSize + hashValue]
        var curMatch2 = hash[hash2Value]
        let curMatch3 = hash[1024 + hash3Value]
        hash[hash2Value] = pos
        hash[1024 + hash3Value] = pos
        if curMatch2 > matchMinPos, bufferBase[bufferOffset + curMatch2] == bufferBase[cur] {
            maxLen = 2
            distances[offset] = 2; offset += 1
            distances[offset] = pos - curMatch2 - 1; offset += 1
        }
        if curMatch3 > matchMinPos, bufferBase[bufferOffset + curMatch3] == bufferBase[cur] {
            if curMatch3 == curMatch2 { offset -= 2 }
            maxLen = 3
            distances[offset] = 3; offset += 1
            distances[offset] = pos - curMatch3 - 1; offset += 1
            curMatch2 = curMatch3
        }
        if offset != 0 && curMatch2 == curMatch {
            offset -= 2
            maxLen = 1
        }
        hash[kFixHashSize + hashValue] = pos

        var ptr0 = (cyclicBufferPos << 1) + 1
        var ptr1 = cyclicBufferPos << 1
        var len0 = kNumHashDirectBytes, len1 = kNumHashDirectBytes
        var count = cutValue
        while true {
            if curMatch <= matchMinPos || count == 0 {
                son[ptr0] = 0; son[ptr1] = 0
                break
            }
            count -= 1
            let delta = pos - curMatch
            let cyclicPos = (delta <= cyclicBufferPos ? cyclicBufferPos - delta : cyclicBufferPos - delta + cyclicBufferSize) << 1
            let pby1 = bufferOffset + curMatch
            var len = min(len0, len1)
            if bufferBase[pby1 + len] == bufferBase[cur + len] {
                len += 1
                while len != lenLimit {
                    if bufferBase[pby1 + len] != bufferBase[cur + len] { break }
                    len += 1
                }
                if maxLen < len {
                    maxLen = len
                    distances[offset] = len; offset += 1
                    distances[offset] = delta - 1; offset += 1
                    if len == lenLimit {
                        son[ptr1] = son[cyclicPos]
                        son[ptr0] = son[cyclicPos + 1]
                        break
                    }
                }
            }
            if bufferBase[pby1 + len] < bufferBase[cur + len] {
                son[ptr1] = curMatch
                ptr1 = cyclicPos + 1
                curMatch = son[ptr1]
                len1 = len
            } else {
                son[ptr0] = curMatch
                ptr0 = cyclicPos
                curMatch = son[ptr0]
                len0 = len
            }
        }
        movePos()
        return offset
    }

    func skip(_ numIn: Int) {
        var num = numIn
        repeat {
            let lenLimit: Int
            if pos + matchMaxLen <= streamPos {
                lenLimit = matchMaxLen
            } else {
                lenLimit = streamPos - pos
                if lenLimit < kMinMatchCheck {
                    movePos()
                    num -= 1
                    continue
                }
            }
            let matchMinPos = pos > cyclicBufferSize ? pos - cyclicBufferSize : 0
            let cur = bufferOffset + pos
            var temp = crcTable[Int(bufferBase[cur])] ^ UInt32(bufferBase[cur + 1])
            hash[Int(temp & 1023)] = pos
            temp ^= UInt32(bufferBase[cur + 2]) << 8
            hash[1024 + Int(temp & 0xFFFF)] = pos
            let hashValue = Int((temp ^ (crcTable[Int(bufferBase[cur + 3])] << 5)) & UInt32(hashMask))
            var curMatch = hash[kFixHashSize + hashValue]
            hash[kFixHashSize + hashValue] = pos
            var ptr0 = (cyclicBufferPos << 1) + 1
            var ptr1 = cyclicBufferPos << 1
            var len0 = kNumHashDirectBytes, len1 = kNumHashDirectBytes
            var count = cutValue
            while true {
                if curMatch <= matchMinPos || count == 0 {
                    son[ptr0] = 0; son[ptr1] = 0
                    break
                }
                count -= 1
                let delta = pos - curMatch
                let cyclicPos = (delta <= cyclicBufferPos ? cyclicBufferPos - delta : cyclicBufferPos - delta + cyclicBufferSize) << 1
                let pby1 = bufferOffset + curMatch
                var len = min(len0, len1)
                if bufferBase[pby1 + len] == bufferBase[cur + len] {
                    len += 1
                    while len != lenLimit {
                        if bufferBase[pby1 + len] != bufferBase[cur + len] { break }
                        len += 1
                    }
                    if len == lenLimit {
                        son[ptr1] = son[cyclicPos]
                        son[ptr0] = son[cyclicPos + 1]
                        break
                    }
                }
                if bufferBase[pby1 + len] < bufferBase[cur + len] {
                    son[ptr1] = curMatch
                    ptr1 = cyclicPos + 1
                    curMatch = son[ptr1]
                    len1 = len
                } else {
                    son[ptr0] = curMatch
                    ptr0 = cyclicPos
                    curMatch = son[ptr0]
                    len0 = len
                }
            }
            movePos()
            num -= 1
        } while num != 0
    }
}

// MARK: - Encoder

private struct Optimal {
    var state = 0
    var prev1IsChar = false
    var prev2 = false
    var posPrev2 = 0
    var backPrev2 = 0
    var price = 0
    var posPrev = 0
    var backPrev = 0
    var backs0 = 0, backs1 = 0, backs2 = 0, backs3 = 0

    mutating func makeAsChar() { backPrev = -1; prev1IsChar = false }
    mutating func makeAsShortRep() { backPrev = 0; prev1IsChar = false }
}

private let kNumOpts = 4096
private let kInfinityPrice = 268_435_455

final class LZMAEncoder {
    // Settings (Supvan's patched $configure).
    let dictionarySize = 8 * 1024
    let numFastBytes = 128
    let lc = 3, lp = 0, pb = 2
    let posStateMask = 3
    let distTableSize: Int

    private let rc = RangeEncoder()
    private var mf: BinTree!
    private var state = 0
    private var previousByte: UInt8 = 0
    private var repDistances = [0, 0, 0, 0]
    private var optimum = [Optimal](repeating: Optimal(), count: kNumOpts)
    private var isMatch = [UInt16](repeating: 1024, count: 192)
    private var isRep = [UInt16](repeating: 1024, count: 12)
    private var isRepG0 = [UInt16](repeating: 1024, count: 12)
    private var isRepG1 = [UInt16](repeating: 1024, count: 12)
    private var isRepG2 = [UInt16](repeating: 1024, count: 12)
    private var isRep0Long = [UInt16](repeating: 1024, count: 192)
    private var posSlotEncoder = (0..<4).map { _ in BitTree(6) }
    private var posEncoders = [UInt16](repeating: 1024, count: 114)
    private var posAlignEncoder = BitTree(4)
    private let lenEncoder = LenPriceTableEncoder()
    private let repMatchLenEncoder = LenPriceTableEncoder()
    private let literalEncoder: LiteralEncoder
    private var matchDistances = [Int](repeating: 0, count: 274 * 2 + 2)
    private var posSlotPrices = [Int](repeating: 0, count: 1 << 8)
    private var distancesPrices = [Int](repeating: 0, count: 4 * 128)
    private var alignPrices = [Int](repeating: 0, count: 16)
    private var alignPriceCount = 0
    private var matchPriceCount = 0
    private var reps = [0, 0, 0, 0]
    private var repLens = [0, 0, 0, 0]
    private var tempPrices = [Int](repeating: 0, count: 128)
    private var longestMatchLength = 0
    private var longestMatchWasFound = false
    private var numDistancePairs = 0
    private var additionalOffset = 0
    private var optimumEndIndex = 0
    private var optimumCurrentIndex = 0
    private var backRes = 0
    private var nowPos64 = 0

    init() {
        var dicLogSize = 0
        while dictionarySize > 1 << dicLogSize { dicLogSize += 1 }
        distTableSize = dicLogSize * 2
        literalEncoder = LiteralEncoder(numPosBits: lp, numPrevBits: lc)
    }

    func encode(_ data: [UInt8]) -> [UInt8] {
        // Properties + size header.
        var header = [UInt8]()
        header.append(UInt8((pb * 5 + lp) * 9 + lc))
        for i in 0..<4 { header.append(UInt8(truncatingIfNeeded: dictionarySize >> (8 * i))) }
        for i in 0..<8 { header.append(UInt8(truncatingIfNeeded: UInt64(data.count) >> (8 * UInt64(i)))) }

        mf = BinTree(input: data, historySize: dictionarySize, keepAddBufferBefore: kNumOpts, matchMaxLen: numFastBytes, keepAddBufferAfter: 274)
        fillDistancesPrices()
        fillAlignPrices()
        lenEncoder.tableSize = numFastBytes + 1 - 2
        lenEncoder.updateTables(1 << pb)
        repMatchLenEncoder.tableSize = numFastBytes + 1 - 2
        repMatchLenEncoder.updateTables(1 << pb)
        nowPos64 = 0

        mf.initFinder()
        codeAll()
        return header + rc.out
    }

    // $CodeOneBlock run to completion (its 4096-byte chunking does not change the output).
    private func codeAll() {
        if nowPos64 == 0 {
            if mf.numAvailableBytes == 0 { flush(); return }
            _ = readMatchDistances()
            let posState = nowPos64 & posStateMask
            rc.encode(&isMatch, (state << 4) + posState, 0)
            state = stateUpdateChar(state)
            let curByte = mf.indexByte(-additionalOffset)
            literalEncoder.encode(literalEncoder.index(nowPos64, previousByte), rc, curByte)
            previousByte = curByte
            additionalOffset -= 1
            nowPos64 += 1
        }
        if mf.numAvailableBytes == 0 { flush(); return }
        while true {
            let len = getOptimum(nowPos64)
            var pos = backRes
            let posState = nowPos64 & posStateMask
            let complexState = (state << 4) + posState
            if len == 1 && pos == -1 {
                rc.encode(&isMatch, complexState, 0)
                let curByte = mf.indexByte(-additionalOffset)
                let sub = literalEncoder.index(nowPos64, previousByte)
                if state < 7 {
                    literalEncoder.encode(sub, rc, curByte)
                } else {
                    let matchByte = mf.indexByte(-repDistances[0] - 1 - additionalOffset)
                    literalEncoder.encodeMatched(sub, rc, matchByte, curByte)
                }
                previousByte = curByte
                state = stateUpdateChar(state)
            } else {
                rc.encode(&isMatch, complexState, 1)
                if pos < 4 {
                    rc.encode(&isRep, state, 1)
                    if pos == 0 {
                        rc.encode(&isRepG0, state, 0)
                        rc.encode(&isRep0Long, complexState, len == 1 ? 0 : 1)
                    } else {
                        rc.encode(&isRepG0, state, 1)
                        if pos == 1 {
                            rc.encode(&isRepG1, state, 0)
                        } else {
                            rc.encode(&isRepG1, state, 1)
                            rc.encode(&isRepG2, state, pos - 2)
                        }
                    }
                    if len == 1 {
                        state = state < 7 ? 9 : 11
                    } else {
                        repMatchLenEncoder.encode(rc, len - 2, posState)
                        state = state < 7 ? 8 : 11
                    }
                    let distance = repDistances[pos]
                    if pos != 0 {
                        var i = pos
                        while i >= 1 { repDistances[i] = repDistances[i - 1]; i -= 1 }
                        repDistances[0] = distance
                    }
                } else {
                    rc.encode(&isRep, state, 0)
                    state = state < 7 ? 7 : 10
                    lenEncoder.encode(rc, len - 2, posState)
                    pos -= 4
                    let posSlot = getPosSlot(pos)
                    posSlotEncoder[lenToPosState(len)].encode(rc, posSlot)
                    if posSlot >= 4 {
                        let footerBits = (posSlot >> 1) - 1
                        let baseVal = (2 | (posSlot & 1)) << footerBits
                        let posReduced = pos - baseVal
                        if posSlot < 14 {
                            reverseEncode(&posEncoders, baseVal - posSlot - 1, rc, footerBits, posReduced)
                        } else {
                            rc.encodeDirectBits(posReduced >> 4, footerBits - 4)
                            posAlignEncoder.reverseEncode(rc, posReduced & 15)
                            alignPriceCount += 1
                        }
                    }
                    var i = 3
                    while i >= 1 { repDistances[i] = repDistances[i - 1]; i -= 1 }
                    repDistances[0] = pos
                    matchPriceCount += 1
                }
                previousByte = mf.indexByte(len - 1 - additionalOffset)
            }
            additionalOffset -= len
            nowPos64 += len
            if additionalOffset == 0 {
                if matchPriceCount >= 128 { fillDistancesPrices() }
                if alignPriceCount >= 16 { fillAlignPrices() }
                if mf.numAvailableBytes == 0 { flush(); return }
            }
        }
    }

    private func flush() {
        // No end marker (Supvan's patch); just flush the range coder.
        rc.flush()
    }

    private func readMatchDistances() -> Int {
        var lenRes = 0
        numDistancePairs = mf.getMatches(&matchDistances)
        if numDistancePairs > 0 {
            lenRes = matchDistances[numDistancePairs - 2]
            if lenRes == numFastBytes {
                lenRes += mf.matchLen(lenRes - 1, matchDistances[numDistancePairs - 1], 273 - lenRes)
            }
        }
        additionalOffset += 1
        return lenRes
    }

    private func movePos(_ num: Int) {
        if num > 0 {
            mf.skip(num)
            additionalOffset += num
        }
    }

    private func fillAlignPrices() {
        for i in 0..<16 { alignPrices[i] = posAlignEncoder.reversePrice(i) }
        alignPriceCount = 0
    }

    private func fillDistancesPrices() {
        for i in 4..<128 {
            let posSlot = getPosSlot(i)
            let footerBits = (posSlot >> 1) - 1
            let baseVal = (2 | (posSlot & 1)) << footerBits
            tempPrices[i] = reversePrice(posEncoders, baseVal - posSlot - 1, footerBits, i - baseVal)
        }
        for lps in 0..<4 {
            let enc = posSlotEncoder[lps]
            let st = lps << 6
            for posSlot in 0..<distTableSize { posSlotPrices[st + posSlot] = enc.price(posSlot) }
            var posSlot = 14
            while posSlot < distTableSize {
                posSlotPrices[st + posSlot] += ((posSlot >> 1) - 1 - 4) << 6
                posSlot += 1
            }
            let st2 = lps * 128
            var i = 0
            while i < 4 { distancesPrices[st2 + i] = posSlotPrices[st + i]; i += 1 }
            while i < 128 {
                distancesPrices[st2 + i] = posSlotPrices[st + getPosSlot(i)] + tempPrices[i]
                i += 1
            }
        }
        matchPriceCount = 0
    }

    private func posLenPrice(_ pos: Int, _ len: Int, _ posState: Int) -> Int {
        let lps = lenToPosState(len)
        let p: Int
        if pos < 128 {
            p = distancesPrices[lps * 128 + pos]
        } else {
            p = posSlotPrices[(lps << 6) + getPosSlot2(pos)] + alignPrices[pos & 15]
        }
        return p + lenEncoder.price(len - 2, posState)
    }

    private func pureRepPrice(_ repIndex: Int, _ state: Int, _ posState: Int) -> Int {
        var p: Int
        if repIndex == 0 {
            p = price0(isRepG0[state])
            p += price1(isRep0Long[(state << 4) + posState])
        } else {
            p = price1(isRepG0[state])
            if repIndex == 1 {
                p += price0(isRepG1[state])
            } else {
                p += price1(isRepG1[state])
                p += bitPrice(isRepG2[state], repIndex - 2)
            }
        }
        return p
    }

    private func repLen1Price(_ state: Int, _ posState: Int) -> Int {
        price0(isRepG0[state]) + price0(isRep0Long[(state << 4) + posState])
    }

    private func litPrice(_ position: Int, _ prev: UInt8, _ matchMode: Bool, _ matchByte: UInt8, _ cur: UInt8) -> Int {
        literalEncoder.price(literalEncoder.index(position, prev), matchMode, matchByte, cur)
    }

    private func backward(_ curIn: Int) -> Int {
        var cur = curIn
        optimumEndIndex = cur
        var posMem = optimum[cur].posPrev
        var backMem = optimum[cur].backPrev
        repeat {
            if optimum[cur].prev1IsChar {
                optimum[posMem].makeAsChar()
                optimum[posMem].posPrev = posMem - 1
                if optimum[cur].prev2 {
                    optimum[posMem - 1].prev1IsChar = false
                    optimum[posMem - 1].posPrev = optimum[cur].posPrev2
                    optimum[posMem - 1].backPrev = optimum[cur].backPrev2
                }
            }
            let posPrev = posMem
            let backCur = backMem
            backMem = optimum[posPrev].backPrev
            posMem = optimum[posPrev].posPrev
            optimum[posPrev].backPrev = backCur
            optimum[posPrev].posPrev = cur
            cur = posPrev
        } while cur > 0
        backRes = optimum[0].backPrev
        optimumCurrentIndex = optimum[0].posPrev
        return optimumCurrentIndex
    }

    private func getOptimum(_ positionIn: Int) -> Int {
        var position = positionIn
        if optimumEndIndex != optimumCurrentIndex {
            let lenRes = optimum[optimumCurrentIndex].posPrev - optimumCurrentIndex
            backRes = optimum[optimumCurrentIndex].backPrev
            optimumCurrentIndex = optimum[optimumCurrentIndex].posPrev
            return lenRes
        }
        optimumCurrentIndex = 0
        optimumEndIndex = 0

        var lenMain: Int
        if longestMatchWasFound {
            lenMain = longestMatchLength
            longestMatchWasFound = false
        } else {
            lenMain = readMatchDistances()
        }
        var numDistancePairs = self.numDistancePairs
        var numAvailableBytes = mf.numAvailableBytes + 1
        if numAvailableBytes < 2 {
            backRes = -1
            return 1
        }
        if numAvailableBytes > 273 { numAvailableBytes = 273 }

        var repMaxIndex = 0
        for i in 0..<4 {
            reps[i] = repDistances[i]
            repLens[i] = mf.matchLen(-1, reps[i], 273)
            if repLens[i] > repLens[repMaxIndex] { repMaxIndex = i }
        }
        if repLens[repMaxIndex] >= numFastBytes {
            backRes = repMaxIndex
            let lenRes = repLens[repMaxIndex]
            movePos(lenRes - 1)
            return lenRes
        }
        if lenMain >= numFastBytes {
            backRes = matchDistances[numDistancePairs - 1] + 4
            movePos(lenMain - 1)
            return lenMain
        }

        var currentByte = mf.indexByte(-1)
        var matchByte = mf.indexByte(-repDistances[0] - 1 - 1)
        if lenMain < 2 && currentByte != matchByte && repLens[repMaxIndex] < 2 {
            backRes = -1
            return 1
        }

        optimum[0].state = state
        var posState = position & posStateMask
        optimum[1].price = price0(isMatch[(state << 4) + posState]) + litPrice(position, previousByte, state >= 7, matchByte, currentByte)
        optimum[1].makeAsChar()

        var matchPrice = price1(isMatch[(state << 4) + posState])
        var repMatchPrice = matchPrice + price1(isRep[state])

        if matchByte == currentByte {
            let shortRepPrice = repMatchPrice + repLen1Price(state, posState)
            if shortRepPrice < optimum[1].price {
                optimum[1].price = shortRepPrice
                optimum[1].makeAsShortRep()
            }
        }

        var lenEnd = lenMain >= repLens[repMaxIndex] ? lenMain : repLens[repMaxIndex]
        if lenEnd < 2 {
            backRes = optimum[1].backPrev
            return 1
        }

        optimum[1].posPrev = 0
        optimum[0].backs0 = reps[0]
        optimum[0].backs1 = reps[1]
        optimum[0].backs2 = reps[2]
        optimum[0].backs3 = reps[3]

        var len = lenEnd
        repeat {
            optimum[len].price = kInfinityPrice
            len -= 1
        } while len >= 2

        for i in 0..<4 {
            var repLen = repLens[i]
            if repLen < 2 { continue }
            let price4 = repMatchPrice + pureRepPrice(i, state, posState)
            repeat {
                let curAndLenPrice = price4 + repMatchLenEncoder.price(repLen - 2, posState)
                if curAndLenPrice < optimum[repLen].price {
                    optimum[repLen].price = curAndLenPrice
                    optimum[repLen].posPrev = 0
                    optimum[repLen].backPrev = i
                    optimum[repLen].prev1IsChar = false
                }
                repLen -= 1
            } while repLen >= 2
        }

        var normalMatchPrice = matchPrice + price0(isRep[state])
        len = repLens[0] >= 2 ? repLens[0] + 1 : 2
        if len <= lenMain {
            var offs = 0
            while len > matchDistances[offs] { offs += 2 }
            while true {
                let distance = matchDistances[offs + 1]
                let curAndLenPrice = normalMatchPrice + posLenPrice(distance, len, posState)
                if curAndLenPrice < optimum[len].price {
                    optimum[len].price = curAndLenPrice
                    optimum[len].posPrev = 0
                    optimum[len].backPrev = distance + 4
                    optimum[len].prev1IsChar = false
                }
                if len == matchDistances[offs] {
                    offs += 2
                    if offs == numDistancePairs { break }
                }
                len += 1
            }
        }

        var cur = 0
        while true {
            cur += 1
            if cur == lenEnd { return backward(cur) }
            var newLen = readMatchDistances()
            numDistancePairs = self.numDistancePairs
            if newLen >= numFastBytes {
                longestMatchLength = newLen
                longestMatchWasFound = true
                return backward(cur)
            }
            position += 1
            var posPrev = optimum[cur].posPrev
            var state: Int
            if optimum[cur].prev1IsChar {
                posPrev -= 1
                if optimum[cur].prev2 {
                    state = optimum[optimum[cur].posPrev2].state
                    if optimum[cur].backPrev2 < 4 {
                        state = state < 7 ? 8 : 11
                    } else {
                        state = state < 7 ? 7 : 10
                    }
                } else {
                    state = optimum[posPrev].state
                }
                state = stateUpdateChar(state)
            } else {
                state = optimum[posPrev].state
            }
            if posPrev == cur - 1 {
                if optimum[cur].backPrev == 0 {
                    state = state < 7 ? 9 : 11
                } else {
                    state = stateUpdateChar(state)
                }
            } else {
                let pos: Int
                if optimum[cur].prev1IsChar && optimum[cur].prev2 {
                    posPrev = optimum[cur].posPrev2
                    pos = optimum[cur].backPrev2
                    state = state < 7 ? 8 : 11
                } else {
                    pos = optimum[cur].backPrev
                    if pos < 4 {
                        state = state < 7 ? 8 : 11
                    } else {
                        state = state < 7 ? 7 : 10
                    }
                }
                let opt = optimum[posPrev]
                if pos < 4 {
                    if pos == 0 {
                        reps[0] = opt.backs0; reps[1] = opt.backs1; reps[2] = opt.backs2; reps[3] = opt.backs3
                    } else if pos == 1 {
                        reps[0] = opt.backs1; reps[1] = opt.backs0; reps[2] = opt.backs2; reps[3] = opt.backs3
                    } else if pos == 2 {
                        reps[0] = opt.backs2; reps[1] = opt.backs0; reps[2] = opt.backs1; reps[3] = opt.backs3
                    } else {
                        reps[0] = opt.backs3; reps[1] = opt.backs0; reps[2] = opt.backs1; reps[3] = opt.backs2
                    }
                } else {
                    reps[0] = pos - 4; reps[1] = opt.backs0; reps[2] = opt.backs1; reps[3] = opt.backs2
                }
            }
            optimum[cur].state = state
            optimum[cur].backs0 = reps[0]
            optimum[cur].backs1 = reps[1]
            optimum[cur].backs2 = reps[2]
            optimum[cur].backs3 = reps[3]
            let curPrice = optimum[cur].price

            currentByte = mf.indexByte(-1)
            matchByte = mf.indexByte(-reps[0] - 1 - 1)
            posState = position & posStateMask

            let curAnd1Price = curPrice + price0(isMatch[(state << 4) + posState]) + litPrice(position, mf.indexByte(-2), state >= 7, matchByte, currentByte)

            var nextIsChar = false
            if curAnd1Price < optimum[cur + 1].price {
                optimum[cur + 1].price = curAnd1Price
                optimum[cur + 1].posPrev = cur
                optimum[cur + 1].backPrev = -1
                optimum[cur + 1].prev1IsChar = false
                nextIsChar = true
            }

            matchPrice = curPrice + price1(isMatch[(state << 4) + posState])
            repMatchPrice = matchPrice + price1(isRep[state])

            if matchByte == currentByte && !(optimum[cur + 1].posPrev < cur && optimum[cur + 1].backPrev == 0) {
                let shortRepPrice = repMatchPrice + repLen1Price(state, posState)
                if shortRepPrice <= optimum[cur + 1].price {
                    optimum[cur + 1].price = shortRepPrice
                    optimum[cur + 1].posPrev = cur
                    optimum[cur + 1].backPrev = 0
                    optimum[cur + 1].prev1IsChar = false
                    nextIsChar = true
                }
            }

            var numAvailableBytesFull = mf.numAvailableBytes + 1
            numAvailableBytesFull = min(kNumOpts - 1 - cur, numAvailableBytesFull)
            numAvailableBytes = numAvailableBytesFull
            if numAvailableBytes < 2 { continue }
            if numAvailableBytes > numFastBytes { numAvailableBytes = numFastBytes }

            if !nextIsChar && matchByte != currentByte {
                let t = min(numAvailableBytesFull - 1, numFastBytes)
                let lenTest2 = mf.matchLen(0, reps[0], t)
                if lenTest2 >= 2 {
                    let state2 = stateUpdateChar(state)
                    let posStateNext = (position + 1) & posStateMask
                    let nextRepMatchPrice = curAnd1Price + price1(isMatch[(state2 << 4) + posStateNext]) + price1(isRep[state2])
                    let offset = cur + 1 + lenTest2
                    while lenEnd < offset { lenEnd += 1; optimum[lenEnd].price = kInfinityPrice }
                    let curAndLenPrice = nextRepMatchPrice + repMatchLenEncoder.price(lenTest2 - 2, posStateNext) + pureRepPrice(0, state2, posStateNext)
                    if curAndLenPrice < optimum[offset].price {
                        optimum[offset].price = curAndLenPrice
                        optimum[offset].posPrev = cur + 1
                        optimum[offset].backPrev = 0
                        optimum[offset].prev1IsChar = true
                        optimum[offset].prev2 = false
                    }
                }
            }

            var startLen = 2
            for repIndex in 0..<4 {
                var lenTest = mf.matchLen(-1, reps[repIndex], numAvailableBytes)
                if lenTest < 2 { continue }
                let lenTestTemp = lenTest
                repeat {
                    while lenEnd < cur + lenTest { lenEnd += 1; optimum[lenEnd].price = kInfinityPrice }
                    let curAndLenPrice = repMatchPrice + repMatchLenEncoder.price(lenTest - 2, posState) + pureRepPrice(repIndex, state, posState)
                    if curAndLenPrice < optimum[cur + lenTest].price {
                        optimum[cur + lenTest].price = curAndLenPrice
                        optimum[cur + lenTest].posPrev = cur
                        optimum[cur + lenTest].backPrev = repIndex
                        optimum[cur + lenTest].prev1IsChar = false
                    }
                    lenTest -= 1
                } while lenTest >= 2
                lenTest = lenTestTemp
                if repIndex == 0 { startLen = lenTest + 1 }

                if lenTest < numAvailableBytesFull {
                    let t = min(numAvailableBytesFull - 1 - lenTest, numFastBytes)
                    let lenTest2 = mf.matchLen(lenTest, reps[repIndex], t)
                    if lenTest2 >= 2 {
                        var state2 = state < 7 ? 8 : 11
                        var posStateNext = (position + lenTest) & posStateMask
                        let curAndLenCharPrice = repMatchPrice
                            + repMatchLenEncoder.price(lenTest - 2, posState) + pureRepPrice(repIndex, state, posState)
                            + price0(isMatch[(state2 << 4) + posStateNext])
                            + litPrice(position + lenTest, mf.indexByte(lenTest - 1 - 1), true,
                                       mf.indexByte(lenTest - 1 - (reps[repIndex] + 1)), mf.indexByte(lenTest - 1))
                        state2 = stateUpdateChar(state2)
                        posStateNext = (position + lenTest + 1) & posStateMask
                        let nextMatchPrice = curAndLenCharPrice + price1(isMatch[(state2 << 4) + posStateNext])
                        let nextRepMatchPrice = nextMatchPrice + price1(isRep[state2])
                        let offset = lenTest + 1 + lenTest2
                        while lenEnd < cur + offset { lenEnd += 1; optimum[lenEnd].price = kInfinityPrice }
                        let curAndLenPrice = nextRepMatchPrice + repMatchLenEncoder.price(lenTest2 - 2, posStateNext) + pureRepPrice(0, state2, posStateNext)
                        if curAndLenPrice < optimum[cur + offset].price {
                            optimum[cur + offset].price = curAndLenPrice
                            optimum[cur + offset].posPrev = cur + lenTest + 1
                            optimum[cur + offset].backPrev = 0
                            optimum[cur + offset].prev1IsChar = true
                            optimum[cur + offset].prev2 = true
                            optimum[cur + offset].posPrev2 = cur
                            optimum[cur + offset].backPrev2 = repIndex
                        }
                    }
                }
            }

            if newLen > numAvailableBytes {
                newLen = numAvailableBytes
                numDistancePairs = 0
                while newLen > matchDistances[numDistancePairs] { numDistancePairs += 2 }
                matchDistances[numDistancePairs] = newLen
                numDistancePairs += 2
            }
            if newLen >= startLen {
                normalMatchPrice = matchPrice + price0(isRep[state])
                while lenEnd < cur + newLen { lenEnd += 1; optimum[lenEnd].price = kInfinityPrice }
                var offs = 0
                while startLen > matchDistances[offs] { offs += 2 }
                var lenTest = startLen
                while true {
                    let curBack = matchDistances[offs + 1]
                    var curAndLenPrice = normalMatchPrice + posLenPrice(curBack, lenTest, posState)
                    if curAndLenPrice < optimum[cur + lenTest].price {
                        optimum[cur + lenTest].price = curAndLenPrice
                        optimum[cur + lenTest].posPrev = cur
                        optimum[cur + lenTest].backPrev = curBack + 4
                        optimum[cur + lenTest].prev1IsChar = false
                    }
                    if lenTest == matchDistances[offs] {
                        if lenTest < numAvailableBytesFull {
                            let t = min(numAvailableBytesFull - 1 - lenTest, numFastBytes)
                            let lenTest2 = mf.matchLen(lenTest, curBack, t)
                            if lenTest2 >= 2 {
                                var state2 = state < 7 ? 7 : 10
                                var posStateNext = (position + lenTest) & posStateMask
                                let curAndLenCharPrice = curAndLenPrice
                                    + price0(isMatch[(state2 << 4) + posStateNext])
                                    + litPrice(position + lenTest, mf.indexByte(lenTest - 1 - 1), true,
                                               mf.indexByte(lenTest - (curBack + 1) - 1), mf.indexByte(lenTest - 1))
                                state2 = stateUpdateChar(state2)
                                posStateNext = (position + lenTest + 1) & posStateMask
                                let nextMatchPrice = curAndLenCharPrice + price1(isMatch[(state2 << 4) + posStateNext])
                                let nextRepMatchPrice = nextMatchPrice + price1(isRep[state2])
                                let offset = lenTest + 1 + lenTest2
                                while lenEnd < cur + offset { lenEnd += 1; optimum[lenEnd].price = kInfinityPrice }
                                curAndLenPrice = nextRepMatchPrice + repMatchLenEncoder.price(lenTest2 - 2, posStateNext) + pureRepPrice(0, state2, posStateNext)
                                if curAndLenPrice < optimum[cur + offset].price {
                                    optimum[cur + offset].price = curAndLenPrice
                                    optimum[cur + offset].posPrev = cur + lenTest + 1
                                    optimum[cur + offset].backPrev = 0
                                    optimum[cur + offset].prev1IsChar = true
                                    optimum[cur + offset].prev2 = true
                                    optimum[cur + offset].posPrev2 = cur
                                    optimum[cur + offset].backPrev2 = curBack + 4
                                }
                            }
                        }
                        offs += 2
                        if offs == numDistancePairs { break }
                    }
                    lenTest += 1
                }
            }
        }
    }
}
