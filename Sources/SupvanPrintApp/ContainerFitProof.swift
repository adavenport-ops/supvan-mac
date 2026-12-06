#if os(macOS)
import AppKit
import CoreText
import SupvanCore
import SupvanLabels
import UniformTypeIdentifiers

/// A paper cutout of the current design, at the E11's native physical scale.
enum ContainerFitProof {
    @MainActor
    static func save(bitmap: Bitmap, lengthMm: Int, tapeWidthMm: Double) throws {
        let pdf = try document(bitmap: bitmap, lengthMm: lengthMm, tapeWidthMm: tapeWidthMm)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = "Label fit proof.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try pdf.write(to: url, options: .atomic)
    }

    /// `bitmap` contains the head profile's printed dots, including any unprinted edges.
    static func document(bitmap: Bitmap, lengthMm: Int, tapeWidthMm: Double) throws -> Data {
        let mm = 72.0 / 25.4
        let headWidth = Double(headDots) / Double(dotsPerMM)
        guard (5...Template.maximumLengthMM).contains(lengthMm),
              tapeWidthMm.isFinite, tapeWidthMm >= headWidth,
              bitmap.width == lengthMm * dotsPerMM, bitmap.height == headDots,
              bitmap.data.count == bitmap.width * bitmap.height else {
            throw LabelError.template("Check the tape width and render the current label before saving a fit proof.")
        }

        // Keep standard paper, even for a 300 mm label. Longer cuts tile at a whole mm.
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let left = 48.0, top = 620.0
        let stockHeight = tapeWidthMm * mm
        guard stockHeight <= top - 110 else {
            throw LabelError.template("This tape is too wide for a fit proof on Letter paper.")
        }
        let segmentMm = Int((page.width - 2 * left) / mm)
        let pageCount = (lengthMm + segmentMm - 1) / segmentMm
        let pixels = Data(bitmap.data.map { $0 == 0 ? UInt8(255) : UInt8(0) })
        let buffer = NSMutableData()
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: bitmap.width, height: bitmap.height, bitsPerComponent: 8,
                                  bitsPerPixel: 8, bytesPerRow: bitmap.width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: [], provider: provider, decode: nil, shouldInterpolate: false,
                                  intent: .defaultIntent),
              let consumer = CGDataConsumer(data: buffer),
              let pdf = CGContext(consumer: consumer, mediaBox: &page, nil) else {
            throw LabelError.template("Could not create the fit proof PDF.")
        }

        for index in 0..<pageCount {
            let start = index * segmentMm
            let end = min(lengthMm, start + segmentMm)
            let cutout = CGRect(x: left, y: top - stockHeight, width: Double(end - start) * mm, height: stockHeight)
            pdf.beginPDFPage(nil)
            func text(_ value: String, y: Double, size: Double, bold: Bool = false) {
                let font = CTFontCreateWithName((bold ? "Helvetica-Bold" : "Helvetica") as CFString, size, nil)
                let line = NSAttributedString(string: value, attributes: [.font: font])
                pdf.textPosition = CGPoint(x: left, y: y)
                CTLineDraw(CTLineCreateWithAttributedString(line), pdf)
            }
            text("Label fit proof", y: 730, size: 23, bold: true)
            text("Print on plain paper at 100% (Actual Size). Measure the 20 mm line before cutting.", y: 702, size: 12)
            text("Cut along the outline. Wrap the strip around the straight wall and check both edges.", y: 684, size: 12)
            let dimensions = "\(lengthMm) × \(tapeWidthMm.formatted(.number.precision(.fractionLength(0...2)))) mm"
            let section = pageCount > 1 ? "   •   Part \(index + 1) of \(pageCount), \(start)–\(end) mm" : ""
            text(dimensions + section, y: top + 13, size: 12, bold: true)
            pdf.saveGState()
            pdf.clip(to: cutout)
            pdf.interpolationQuality = .none
            pdf.draw(image, in: CGRect(x: left - Double(start) * mm, y: cutout.midY - headWidth * mm / 2,
                                       width: Double(lengthMm) * mm, height: headWidth * mm))
            pdf.restoreGState()
            pdf.setStrokeColor(gray: 0.35, alpha: 1)
            pdf.setLineWidth(0.5)
            pdf.stroke(cutout)
            let rulerY = cutout.minY - 32
            pdf.setStrokeColor(gray: 0, alpha: 1)
            pdf.move(to: CGPoint(x: left, y: rulerY))
            pdf.addLine(to: CGPoint(x: left + 20 * mm, y: rulerY))
            for tick in [left, left + 20 * mm] {
                pdf.move(to: CGPoint(x: tick, y: rulerY - 4))
                pdf.addLine(to: CGPoint(x: tick, y: rulerY + 4))
            }
            pdf.strokePath()
            text("20 mm", y: rulerY - 19, size: 11)
            if pageCount > 1 { text("Join the cutouts end to end in page order.", y: rulerY - 45, size: 11) }
            pdf.endPDFPage()
        }
        pdf.closePDF()
        return buffer as Data
    }
}
#endif
