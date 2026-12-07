// Template -> 1-bit Bitmap. The same template, record and date context render
// to the same dots on macOS and Linux.

import SupvanCore

public struct RenderResult: Sendable {
    public let bitmap: Bitmap
    /// Things the user should know: text cut off, barcode too wide, and so on.
    public let warnings: [String]
}

public enum Renderer {
    public static func render(_ t: Template, record: [String: String] = [:],
                              dateContext: LabelDateContext = .init(),
                              redactWarnings: Bool = false) throws -> RenderResult {
        try renderResolved(t.filled(with: record, dateContext: dateContext), redactWarnings: redactWarnings)
    }

    /// Draw a template returned by Template.filled. Field values are literal, even when they contain braces.
    public static func renderResolved(_ t: Template, redactWarnings: Bool = false) throws -> RenderResult {
        guard (5...Template.maximumLengthMM).contains(t.lengthMM), (8...headDots).contains(t.heightDots) else {
            throw LabelError.template("Invalid label dimensions")
        }
        var c = Canvas(width: t.widthDots, height: t.heightDots)
        var warnings: [String] = []
        for (n, e) in t.elements.enumerated() {
            guard e.hasValidGeometry else { throw LabelError.template("\(e.kindName) \(n + 1) geometry is out of range") }
            c.transform = e.rotation == .upright ? nil : ElementTransform(frame: e.unrotatedBounds, rotation: e.rotation)
            switch e {
            case .box(let b):
                if b.fill == true { c.fill(x: b.x, y: b.y, w: b.w, h: b.h) }
                else { c.box(x: b.x, y: b.y, w: b.w, h: b.h, thickness: max(1, b.thickness ?? 2)) }
            case .line(let l):
                c.line(x0: l.x1, y0: l.y1, x1: l.x2, y1: l.y2, thickness: max(1, l.thickness ?? 2))
            case .text(let tx):
                warnings += drawText(tx, on: &c, index: n, redactWarnings: redactWarnings)
            case .barcode(let b):
                warnings += try drawBarcode(b, on: &c, index: n)
            case .qr(let q):
                warnings += try drawQR(q, on: &c, index: n)
            case .icon(let i):
                warnings += try drawIcon(i, on: &c, index: n)
            case .frame(let f):
                warnings += drawFrame(f, on: &c, index: n)
            case .image(let i):
                guard i.hasValidDimensions, let bitmap = i.bitmap.bitmap else {
                    throw LabelError.template("Image \(n + 1) has an invalid bitmap")
                }
                if !c.bounds.contains(c.mapped(e.unrotatedBounds)), bitmap.data.indices.contains(where: { index in
                    guard bitmap.data[index] != 0 else { return false }
                    let dot = DotRect(x: i.x + index % bitmap.width, y: i.y + index / bitmap.width, w: 1, h: 1)
                    return !c.bounds.contains(c.mapped(dot))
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

    static func drawText(_ t: Template.Element.Text, on c: inout Canvas, index: Int, redactWarnings: Bool = false) -> [String] {
        let font = BitmapFont.named(t.font ?? .sans, t.weight ?? .bold)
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
        let unsupported = face.unsupportedCharacters(in: t.text)
        if !unsupported.isEmpty {
            let plural = unsupported.count == 1 ? "" : "s"
            if redactWarnings {
                warnings.append("Text \(index + 1) contains \(unsupported.count) unsupported glyph\(plural) (redacted) that will print as ?. In the Mac app, Add Layer > Text as Artwork… draws other scripts")
            } else {
                let list = unsupported.prefix(6).map(String.init).joined(separator: " ")
                warnings.append("Text \(index + 1) contains unsupported glyph\(plural) (\(list)\(unsupported.count > 6 ? " …" : "")) that will print as ?. In the Mac app, Add Layer > Text as Artwork… draws other scripts")
            }
        }
        if !fits(face, lines) {
            if redactWarnings {
                warnings.append("Text \(index + 1) (redacted) does not fit its \(t.w) x \(t.h) dot box at \(face.pixelSize) px; it is clipped")
            } else {
                warnings.append("Text \(index + 1) (\"\(t.text.prefix(24))\") does not fit its \(t.w) x \(t.h) dot box at \(face.pixelSize) px; it is clipped")
            }
        }
        let block = lines.count * face.lineHeight
        var top: Int
        switch t.valign ?? .middle {
        case .top: top = t.y
        case .middle: top = t.y + (t.h - block) / 2
        case .bottom: top = t.y + t.h - block
        }
        let clip = DotRect(x: t.x, y: t.y, w: t.w, h: t.h)
        if t.invert == true { c.fill(x: t.x, y: t.y, w: t.w, h: t.h) }
        for l in lines {
            let w = face.width(of: l)
            let x: Int
            switch t.align ?? .left {
            case .left: x = t.x
            case .center: x = t.x + (t.w - w) / 2
            case .right: x = t.x + t.w - w
            }
            c.text(l, face: face, x: x, baseline: top + face.ascent, ink: t.invert != true, clip: clip)
            top += face.lineHeight
        }
        return warnings
    }

    static func drawQR(_ q: Template.Element.QR, on c: inout Canvas, index: Int) throws -> [String] {
        guard let ecc = QRCode.Ecc(letter: q.ecc ?? "M") else { throw LabelError.barcode("QR \(index + 1): ecc is L, M, Q or H") }
        let code = try QRCode.encode(text: q.data, ecc: ecc)
        let m = q.moduleDots(for: code.size)
        guard m >= 1 else { throw LabelError.barcode("QR \(index + 1) needs at least \(code.size + (q.includesQuietZone == true ? 8 : 0)) dots; it has \(q.size)") }
        let off = (q.size - m * code.size) / 2
        for y in 0..<code.size { for x in 0..<code.size where code.module(x, y) { c.fill(x: q.x + off + x * m, y: q.y + off + y * m, w: m, h: m) } }
        var warnings: [String] = []
        if m < 2 { warnings.append("QR \(index + 1): \(code.size) modules in \(q.size) dots gives 1-dot modules, which may not scan; shorten the data or enlarge it") }
        if !c.bounds.contains(c.mapped(DotRect(x: q.x, y: q.y, w: q.size, h: q.size))) {
            warnings.append("QR \(index + 1) runs off the label")
        }
        return warnings
    }

    static func drawIcon(_ i: Template.Element.Icon, on c: inout Canvas, index: Int) throws -> [String] {
        guard let (set, name) = Icons.find(i.name), let bm = set.bitmap(name, atMost: i.size) else {
            let near = Icons.search(i.name, limit: 3).map(\.name)
            throw LabelError.template("Icon \(index + 1): no icon named \"\(i.name)\"" + (near.isEmpty ? "" : ". Did you mean \(near.joined(separator: ", "))?"))
        }
        let frame = i.frame(bitmapSize: bm.size)
        if let rotation = i.rotation, rotation != .upright { c.transform = ElementTransform(frame: frame, rotation: rotation) }
        let off = (i.size - bm.size) / 2
        if i.invert == true { c.fill(x: i.x, y: i.y, w: i.size, h: i.size) }
        for (y, row) in bm.ink.enumerated() { for (x, ink) in row.enumerated() where ink { c.set(i.x + off + x, i.y + off + y, i.invert != true) } }
        var warnings: [String] = []
        if bm.size > i.size { warnings.append("Icon \(index + 1): \(i.size) dots is below the smallest size (\(bm.size)); it overflows its box") }
        if !c.bounds.contains(c.mapped(frame)) { warnings.append("Icon \(index + 1) runs off the label") }
        return warnings
    }

    static func drawBarcode(_ b: Template.Element.Barcode, on c: inout Canvas, index: Int) throws -> [String] {
        let sym = (b.symbology ?? "code128").lowercased()
        guard sym == "code128" else { throw LabelError.barcode("Barcode \(index + 1): symbology \(sym) is not supported yet (code128)") }
        let symbol = try Code128.symbol(b.data, moduleDots: b.moduleDots ?? 2)
        let x0 = b.symbolStart(symbol.width)
        if let rotation = b.rotation, rotation != .upright {
            c.transform = ElementTransform(frame: b.frame(symbolWidth: symbol.width), rotation: rotation)
        }
        var x = x0 + 10 * symbol.moduleDots
        for (i, run) in symbol.runs.enumerated() {
            let width = run * symbol.moduleDots
            if i % 2 == 0 { c.fill(x: x, y: b.y, w: width, h: b.h) }
            x += width
        }
        var warnings: [String] = []
        let footprint = c.mapped(DotRect(x: x0, y: b.y, w: symbol.width, h: b.h))
        if !c.bounds.contains(footprint) || (b.w.map { symbol.width > $0 } ?? false) {
            warnings.append("Barcode \(index + 1) is \(symbol.width) dots wide with quiet zones and does not fit; it will not scan")
        }
        if (b.moduleDots ?? 2) < 2 { warnings.append("Barcode \(index + 1): 1-dot modules may not scan reliably on thermal paper") }
        return warnings
    }
}
