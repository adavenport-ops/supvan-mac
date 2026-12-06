#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

extension DesignerModel {
    /// Fresh render with the current field values, including the active print head's edge loss.
    func containerPrintedDots() throws -> Bitmap {
        let rendered = try Renderer.render(template, record: previewRecord)
        return try LabelLayout(labelLengthMM: template.lengthMM, profile: profile).printedDots(for: rendered.bitmap)
    }
}

struct CylinderPreview: View {
    @ObservedObject var m: DesignerModel
    let wrap: CylinderWrap?
    @State private var rotation = 0.0
    @State private var dots: Bitmap?
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Wrap preview").font(.headline)
                Spacer()
                Text(m.profile.rawValue).font(.caption).foregroundStyle(.secondary)
                    .accessibilityLabel("Print profile \(m.profile.rawValue)")
            }
            if let wrap, let dots {
                WrapDrawing(wrap: wrap, dots: dots, rotation: rotation)
                    .frame(height: 192)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Cylindrical label preview")
                    .accessibilityValue("\(wrap.lengthMM) mm label, rotated \(Int(rotation)) degrees")
                HStack {
                    Button("Front") { rotation = 0 }
                    Button("Back") { rotation = 180 }
                    Spacer()
                    Text("\(Int(rotation))°").monospacedDigit()
                }
                Slider(value: $rotation, in: 0...360, step: 5)
                    .accessibilityLabel("Rotate vial")
                    .accessibilityValue("\(Int(rotation)) degrees")
                if Double(wrap.lengthMM) > wrap.circumferenceMM {
                    Text("Amber edges mark the trailing end where it overlaps earlier tape.")
                        .font(.caption)
                } else if Double(wrap.lengthMM) < wrap.circumferenceMM {
                    Text("Blue-grey shows the glass between the cut ends.").font(.caption)
                }
                if wrap.wallHeightMM == nil {
                    Text("Showing the tape band only. Enter the straight-wall height to see its edges.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if wrap.tapeWidthMM > wrap.shownHeightMM {
                    Text("The preview clips the tape at the measured straight-wall edges.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(problem.isEmpty
                     ? "Enter the vial measurement and physical tape width. The diameter, tape width and optional wall height must each span at least one printer dot (0.125 mm)."
                     : problem)
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: updateDots)
        .onChange(of: m.template) { updateDots() }
        .onChange(of: m.previewRecord) { updateDots() }
        .onChange(of: m.profile) { updateDots() }
    }

    private func updateDots() {
        do {
            dots = try m.containerPrintedDots()
            problem = ""
        } catch {
            dots = nil
            problem = "Preview unavailable. \(error)"
        }
    }
}

private struct WrapDrawing: View {
    let wrap: CylinderWrap
    let dots: Bitmap
    let rotation: Double
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            let available = CGSize(width: max(1, geometry.size.width - 24), height: max(1, geometry.size.height - 20))
            let scale = min(available.width / wrap.diameterMM, available.height / wrap.shownHeightMM)
            let size = CGSize(width: wrap.diameterMM * scale, height: wrap.shownHeightMM * scale)
            if min(size.width, size.height, wrap.tapeWidthMM * scale) < 2 {
                Text("The dimensions are too disproportionate to show the tape at this scale.")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Canvas { context, canvas in
                    let body = CGRect(x: (canvas.width - size.width) / 2, y: (canvas.height - size.height) / 2,
                                      width: size.width, height: size.height)
                    draw(in: &context, body: body, scale: scale)
                }
            }
        }
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private func draw(in context: inout GraphicsContext, body: CGRect, scale: Double) {
        context.clip(to: Path(body))
        context.fill(Path(body), with: .color(Color(red: 0.62, green: 0.75, blue: 0.79)))
        let columns = max(1, Int(ceil(body.width * displayScale)))
        let width = body.width / Double(columns)
        let tapeHeight = min(wrap.tapeWidthMM, wrap.shownHeightMM) * scale
        let tapeTop = body.midY - tapeHeight / 2
        let dotHeight = scale / Double(dotsPerMM)
        let inkTop = body.midY - Double(dots.height) * dotHeight / 2
        var paper = Path(), ink = Path(), overlap = Path()
        let edgeHeight = min(2.0, tapeHeight / 5)
        for column in 0..<columns {
            let x = 2 * (Double(column) + 0.5) / Double(columns) - 1
            guard let surface = wrap.tapeColumn(at: x, rotationDegrees: rotation) else { continue }
            let left = body.minX + Double(column) * width
            paper.addRect(CGRect(x: left, y: tapeTop, width: width, height: tapeHeight))
            if surface.overlaps {
                overlap.addRect(CGRect(x: left, y: tapeTop, width: width, height: edgeHeight))
                overlap.addRect(CGRect(x: left, y: tapeTop + tapeHeight - edgeHeight, width: width, height: edgeHeight))
            }
            let sourceX = min(dots.width - 1, Int(surface.distanceMM * Double(dotsPerMM)))
            var row = 0
            while row < dots.height {
                if !dots[sourceX, row] { row += 1; continue }
                let start = row
                repeat { row += 1 } while row < dots.height && dots[sourceX, row]
                ink.addRect(CGRect(x: left, y: inkTop + Double(start) * dotHeight, width: width,
                                   height: Double(row - start) * dotHeight))
            }
        }
        context.fill(paper, with: .color(.white))
        var inkContext = context
        inkContext.clip(to: Path(CGRect(x: body.minX, y: tapeTop, width: body.width, height: tapeHeight)))
        inkContext.fill(ink, with: .color(.black))
        context.fill(overlap, with: .color(.orange))
        let shade = Gradient(colors: [.black.opacity(0.22), .clear, .clear, .black.opacity(0.22)])
        context.fill(Path(body), with: .linearGradient(shade, startPoint: CGPoint(x: body.minX, y: body.midY),
                                                      endPoint: CGPoint(x: body.maxX, y: body.midY)))
        context.stroke(Path(body), with: .color(.black.opacity(0.22)), lineWidth: 0.8)
    }
}
#endif
