// Code 128 (ISO/IEC 15417), code sets B and C. Printable ASCII only. The
// encoder starts in C for a leading run of 4+ digits (or an all-digit even
// string) and switches to C inside B for runs of 6+ digits (4+ at the end).
// Pattern table checked against python-barcode 0.16.1 (charsets/code128.py).

public enum Code128 {
    /// Bar/space widths in modules for values 0...105, then the stop pattern.
    static let patterns: [String] = """
    212222 222122 222221 121223 121322 131222 122213 122312 132212 221213 221312 231212 112232 122132 122231 113222 \
    123122 123221 223211 221132 221231 213212 223112 312131 311222 321122 321221 312212 322112 322211 212123 212321 \
    232121 111323 131123 131321 112313 132113 132311 211313 231113 231311 112133 112331 132131 113123 113321 133121 \
    313121 211331 231131 213113 213311 213131 311123 311321 331121 312113 312311 332111 314111 221411 431111 111224 \
    111422 121124 121421 141122 141221 112214 112412 122114 122411 142112 142211 241211 221114 413111 241112 134111 \
    111242 121142 121241 114212 124112 124211 411212 421112 421211 212141 214121 412121 111143 111341 131141 114113 \
    114311 411113 411311 113141 114131 311141 411131 211412 211214 211232 2331112
    """.split(separator: " ").map(String.init)

    static let startB = 104, startC = 105, codeB = 100, codeC = 99, stop = 106

    /// Symbol values including start and checksum, excluding stop.
    public static func values(_ text: String) throws -> [Int] {
        let chars = Array(text.unicodeScalars)
        guard !chars.isEmpty else { throw LabelError.barcode("empty barcode data") }
        guard chars.allSatisfy({ (32...126).contains($0.value) }) else {
            throw LabelError.barcode("Code 128 here takes printable ASCII only")
        }
        func digits(from i: Int) -> Int {
            var n = 0
            while i + n < chars.count, (48...57).contains(chars[i + n].value) { n += 1 }
            return n
        }
        var out: [Int] = []
        var i = 0
        var setC: Bool
        let lead = digits(from: 0)
        if lead >= 4 || (lead == chars.count && lead % 2 == 0) { setC = true; out.append(startC) } else { setC = false; out.append(startB) }
        while i < chars.count {
            if setC {
                if i + 1 < chars.count, (48...57).contains(chars[i].value), (48...57).contains(chars[i + 1].value) {
                    out.append(Int(chars[i].value - 48) * 10 + Int(chars[i + 1].value - 48)); i += 2
                } else { out.append(codeB); setC = false }
            } else {
                let run = digits(from: i)
                let atEnd = i + run == chars.count
                if run >= 6 || (atEnd && run >= 4) {
                    if run % 2 == 1 { out.append(Int(chars[i].value) - 32); i += 1 } // odd digit stays in B
                    out.append(codeC); setC = true
                } else { out.append(Int(chars[i].value) - 32); i += 1 }
            }
        }
        var sum = out[0]
        for (k, v) in out.enumerated().dropFirst() { sum += k * v }
        out.append(sum % 103)
        return out
    }

    /// Module widths, alternating bar and space, starting with a bar; includes stop.
    public static func modules(_ text: String) throws -> [Int] {
        (try values(text) + [stop]).flatMap { patterns[$0].map { Int(String($0))! } }
    }

    // Runs keep memory independent of the chosen dots per module.
    struct Symbol {
        let runs: [Int]
        let moduleDots: Int
        let width: Int
    }

    static func symbol(_ text: String, moduleDots: Int, quietModules: Int = 10) throws -> Symbol {
        let dots = max(1, moduleDots)
        let runs = try modules(text)
        guard quietModules >= 0, quietModules <= Int(Int32.max) / 2 else {
            throw LabelError.barcode("Invalid Code 128 quiet zone")
        }
        let modules = runs.reduce(quietModules * 2, +)
        guard modules <= Int(Int32.max) / dots else {
            throw LabelError.barcode("Code 128 symbol is too wide")
        }
        return Symbol(runs: runs, moduleDots: dots, width: modules * dots)
    }

    /// Bars as 1-dot-wide columns (true = bar), `moduleDots` dots per module, plus quiet zones.
    public static func columns(_ text: String, moduleDots: Int, quietModules: Int = 10) throws -> [Bool] {
        let symbol = try symbol(text, moduleDots: moduleDots, quietModules: quietModules)
        let m = symbol.moduleDots
        var cols = [Bool](repeating: false, count: quietModules * m)
        for (k, w) in symbol.runs.enumerated() { cols += [Bool](repeating: k % 2 == 0, count: w * m) }
        return cols + [Bool](repeating: false, count: quietModules * m)
    }
}
