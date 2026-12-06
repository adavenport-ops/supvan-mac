// Template -> 1-bit Bitmap. Deterministic and platform-independent: the same
// template renders to the same dots on macOS and Linux.

import SupvanCore

public struct RenderResult: Sendable {
    public let bitmap: Bitmap
    /// Things the user should know: text cut off, barcode too wide, and so on.
    public let warnings: [String]
}

public enum Renderer {
    public static func render(_ t: Template, record: [String: String] = [:]) throws -> RenderResult {
        let t = try t.filled(with: record)
        var c = Canvas(width: t.widthDots, height: t.heightDots)
        var warnings: [String] = []
        for (n, e) in t.elements.enumerated() {
            switch e {
            case .box(let b):
                if b.fill == true { c.fill(x: b.x, y: b.y, w: b.w, h: b.h) }
                else { c.box(x: b.x, y: b.y, w: b.w, h: b.h, thickness: max(1, b.thickness ?? 2)) }
            case .line(let l):
                c.line(x0: l.x1, y0: l.y1, x1: l.x2, y1: l.y2, thickness: max(1, l.thickness ?? 2))
            case .text(let tx):
                warnings += drawText(tx, on: &c, index: n)
            case .barcode(let b):
                warnings += try drawBarcode(b, on: &c, index: n)
            case .qr(let q):
                warnings += try drawQR(q, on: &c, index: n)
            case .icon(let i):
                warnings += try drawIcon(i, on: &c, index: n)
            case .image(let i):
                guard i.hasValidDimensions, let bitmap = i.bitmap.bitmap else {
                    throw LabelError.template("Image \(n + 1) has an invalid bitmap")
                }
                let label = DotRect(x: 0, y: 0, w: c.width, h: c.height)
                let fits = label.contains(i.x, i.y) && label.contains(i.x + bitmap.width - 1, i.y + bitmap.height - 1)
                if !fits, bitmap.data.indices.contains(where: { dot in
                    bitmap.data[dot] != 0 && !label.contains(i.x + dot % bitmap.width, i.y + dot / bitmap.width)
                }) {
                    warnings.append("Image \(n + 1) has ink outside the label that will be clipped")
                }
                c.draw(bitmap, x: i.x, y: i.y)
            }
        }
        return RenderResult(bitmap: c.bitmap, warnings: warnings)
    }

    /// Lines after splitting on newlines and word-wrapping to `width`.
    static func wrap(_ s: String, face: FontFace, width: Int) -> [String] {
        var out: [String] = []
        for para in s.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = ""
            for word in para.split(separator: " ", omittingEmptySubsequences: false) {
                let candidate = line.isEmpty ? String(word) : line + " " + word
                if face.width(of: candidate) <= width || line.isEmpty { line = candidate }
                else { out.append(line); line = String(word) }
            }
            out.append(line)
        }
        return out
    }

    static func drawText(_ t: Template.Element.Text, on c: inout Canvas, index: Int) -> [String] {
        let font = BitmapFont.named(t.weight ?? .bold)
        var face = font.face(atMost: t.size)
        var lines = wrap(t.text, face: face, width: t.w)
        func fits(_ f: FontFace, _ ls: [String]) -> Bool {
            ls.count * f.lineHeight <= t.h && ls.allSatisfy { f.width(of: $0) <= t.w }
        }
        if t.fit == true {
            for f in font.faces.reversed() where f.pixelSize <= t.size {
                let ls = wrap(t.text, face: f, width: t.w)
                face = f; lines = ls
                if fits(f, ls) { break }
            }
        }
        var warnings: [String] = []
        if !fits(face, lines) {
            warnings.append("Text \(index + 1) (\"\(t.text.prefix(24))\") does not fit its \(t.w) x \(t.h) dot box at \(face.pixelSize) px; it is clipped")
        }
        let block = lines.count * face.lineHeight
        var top: Int
        switch t.valign ?? .middle {
        case .top: top = t.y
        case .middle: top = t.y + (t.h - block) / 2
        case .bottom: top = t.y + t.h - block
        }
        var box = Canvas(width: t.w, height: t.h)
        for l in lines {
            let w = face.width(of: l)
            let x: Int
            switch t.align ?? .left {
            case .left: x = 0
            case .center: x = (t.w - w) / 2
            case .right: x = t.w - w
            }
            box.text(l, face: face, x: x, baseline: top - t.y + face.ascent)
            top += face.lineHeight
        }
        if t.invert == true { c.fill(x: t.x, y: t.y, w: t.w, h: t.h) }
        for yy in 0..<t.h { for xx in 0..<t.w where box[xx, yy] { c.set(t.x + xx, t.y + yy, t.invert != true) } }
        return warnings
    }

    static func drawQR(_ q: Template.Element.QR, on c: inout Canvas, index: Int) throws -> [String] {
        guard let ecc = QRCode.Ecc(letter: q.ecc ?? "M") else { throw LabelError.barcode("QR \(index + 1): ecc is L, M, Q or H") }
        let code = try QRCode.encode(text: q.data, ecc: ecc)
        let m = q.size / code.size
        guard m >= 1 else { throw LabelError.barcode("QR \(index + 1) needs at least \(code.size) dots; it has \(q.size)") }
        let off = (q.size - m * code.size) / 2
        for y in 0..<code.size { for x in 0..<code.size where code.module(x, y) { c.fill(x: q.x + off + x * m, y: q.y + off + y * m, w: m, h: m) } }
        var warnings: [String] = []
        if m < 2 { warnings.append("QR \(index + 1): \(code.size) modules in \(q.size) dots gives 1-dot modules, which may not scan; shorten the data or enlarge it") }
        if q.x + q.size > c.width || q.y + q.size > c.height || q.x < 0 || q.y < 0 { warnings.append("QR \(index + 1) runs off the label") }
        return warnings
    }

    static func drawIcon(_ i: Template.Element.Icon, on c: inout Canvas, index: Int) throws -> [String] {
        guard let (set, name) = Icons.find(i.name), let bm = set.bitmap(name, atMost: i.size) else {
            let near = Icons.search(i.name, limit: 3).map(\.name)
            throw LabelError.template("Icon \(index + 1): no icon named \"\(i.name)\"" + (near.isEmpty ? "" : ". Did you mean \(near.joined(separator: ", "))?"))
        }
        let off = (i.size - bm.size) / 2
        if i.invert == true { c.fill(x: i.x, y: i.y, w: i.size, h: i.size) }
        for (y, row) in bm.ink.enumerated() { for (x, ink) in row.enumerated() where ink { c.set(i.x + off + x, i.y + off + y, i.invert != true) } }
        var warnings: [String] = []
        if bm.size > i.size { warnings.append("Icon \(index + 1): \(i.size) dots is below the smallest size (\(bm.size)); it overflows its box") }
        if i.x < 0 || i.y < 0 || i.x + i.size > c.width || i.y + i.size > c.height { warnings.append("Icon \(index + 1) runs off the label") }
        return warnings
    }

    static func drawBarcode(_ b: Template.Element.Barcode, on c: inout Canvas, index: Int) throws -> [String] {
        let sym = (b.symbology ?? "code128").lowercased()
        guard sym == "code128" else { throw LabelError.barcode("Barcode \(index + 1): symbology \(sym) is not supported yet (code128)") }
        let cols = try Code128.columns(b.data, moduleDots: b.moduleDots ?? 2)
        let x0 = b.w.map { b.x + ($0 - cols.count) / 2 } ?? b.x
        for (i, bar) in cols.enumerated() where bar { c.fill(x: x0 + i, y: b.y, w: 1, h: b.h) }
        var warnings: [String] = []
        if x0 < 0 || x0 + cols.count > c.width || (b.w.map { cols.count > $0 } ?? false) {
            warnings.append("Barcode \(index + 1) is \(cols.count) dots wide with quiet zones and does not fit; it will not scan")
        }
        if (b.moduleDots ?? 2) < 2 { warnings.append("Barcode \(index + 1): 1-dot modules may not scan reliably on thermal paper") }
        return warnings
    }
}
