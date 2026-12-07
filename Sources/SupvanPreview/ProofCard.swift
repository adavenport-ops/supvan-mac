// The shareable proof card: one self-contained HTML page showing the exact dots that would print.
// Everything dynamic is escaped, the PNG is inlined as a data URI, and the page loads nothing.
// It has no buttons that print; opening it, and the handoff URL on it, stage nothing.

import Foundation
import SupvanCore
import SupvanLabels

enum ProofCard {
    static func escape(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.unicodeScalars.append(c)
            }
        }
        return out
    }

    static func html(for t: Ticket) -> String {
        let link = ProofLinks.importURL(jobID: t.id, digest: t.digest)
        let qr = (try? QRCode.encode(text: link, ecc: .medium)).map { code in
            let side = code.size + 8
            let bitmap = Bitmap(width: side, height: side) { x, y in code.module(x - 4, y - 4) }
            let encoded = PNG.encode(bitmap, scale: 4).base64EncodedString()
            return "<img style=\"width:9rem\" alt=\"QR code for the same review link\" src=\"data:image/png;base64,\(encoded)\">"
        } ?? ""
        let png = t.proofPNG.base64EncodedString()
        let warnings = t.warnings.isEmpty ? "" : "<ul class=\"warn\">" + t.warnings.map { "<li>\(escape($0))</li>" }.joined() + "</ul>"
        return """
        <!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="no-referrer"><title>Label proof</title>
        <style>:root{color-scheme:light dark}body{font:16px/1.4 system-ui,sans-serif;margin:0 auto;max-width:40rem;padding:1.5rem 1rem}
        img{image-rendering:pixelated;width:100%;border:1px solid #8886;background:#fff}dl{display:grid;grid-template-columns:max-content 1fr;gap:.25rem 1rem}
        dd{margin:0;overflow-wrap:anywhere}code{font-size:.8rem}.warn{color:#b45309}</style></head><body>
        <h1>\(escape(t.name))</h1>
        <img alt="Label proof at true dot size" src="data:image/png;base64,\(png)">
        \(warnings)
        <dl><dt>Length</dt><dd>\(t.lengthMM) mm (\(t.dots.width) × \(t.dots.height) dots)</dd>
        <dt>Copies</dt><dd>\(t.copies)</dd><dt>Tape</dt><dd>\(t.tape == .dieCut ? "die-cut" : "continuous")</dd>
        <dt>Expires</dt><dd>\(escape(ISO.string(t.expiresAt)))</dd>
        <dt>SHA-256</dt><dd><code>\(t.digest)</code></dd></dl>
        <p>This page is a proof only. Nothing prints until a person approves this exact label on the Mac.</p>
        <p><a href="\(escape(link))">Review in Supvan Print on this Mac</a></p>
        \(qr)
        </body></html>
        """
    }
}
