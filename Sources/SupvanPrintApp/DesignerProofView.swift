#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

// Designer proof: the label at true size on this display, and on a simulated
// tape. A separate sheet from the editing canvas, so nothing here changes the
// design, the dots, or the Inspector. It draws from the rendered Bitmap by
// value and never writes back.

enum ProofLook: String, CaseIterable, Identifiable {
    case paper, rawDots
    var id: String { rawValue }
    var title: String { self == .paper ? "Paper" : "Raw dots" }
}

enum ProofZoom: String, CaseIterable, Identifiable {
    case actual, double, quadruple, fit
    var id: String { rawValue }

    var title: String {
        switch self {
        case .actual: return "Actual size"
        case .double: return "2×"
        case .quadruple: return "4×"
        case .fit: return "Fit"
        }
    }

    /// Whole-number multiple of the true physical size, for the physical modes.
    var physicalMultiple: Double? {
        switch self {
        case .actual: return 1
        case .double: return 2
        case .quadruple: return 4
        case .fit: return nil
        }
    }

    /// On-screen points per printer dot. Nil when a physical size is requested but unknown for this display.
    func pointsPerDot(scale: PhysicalScale?, width: Int, height: Int, viewport: CGSize) -> CGFloat? {
        if let multiple = physicalMultiple {
            return scale.map { CGFloat($0.pointsPerDot * multiple) }
        }
        let availableWidth = max(1, viewport.width - 2 * DesignerZoom.canvasPadding)
        let availableHeight = max(1, viewport.height - 2 * DesignerZoom.canvasPadding)
        return min(availableWidth / CGFloat(max(1, width)), availableHeight / CGFloat(max(1, height)), 12)
    }
}

struct DesignerProofView: View {
    @ObservedObject var m: DesignerModel
    @StateObject private var display: DisplayScaleModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("proofLook") private var look: ProofLook = .paper
    @Binding private var substrate: PaperSubstrate
    @AppStorage("proofZoom") private var zoom: ProofZoom = .actual
    @State private var calibrating = false

    @MainActor
    init(m: DesignerModel, substrate: Binding<PaperSubstrate> = .constant(.whiteTape), display: DisplayScaleModel? = nil) {
        _substrate = substrate
        self.m = m
        _display = StateObject(wrappedValue: display ?? DisplayScaleModel())
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let bitmap = try? m.renderedPreview().bitmap {
                ProofCanvas(bitmap: bitmap, look: look, substrate: substrate, zoom: zoom, scale: display.scale)
            } else {
                ContentUnavailable(text: "Resolve the rendering warnings to proof the label.")
            }
            Divider()
            footer
        }
        .frame(minWidth: 840, idealWidth: 900, minHeight: 460, idealHeight: 560)
        .background(ScreenObserver { display.update(screen: $0) })
        .sheet(isPresented: $calibrating) { DisplayCalibrationView(model: display) }
    }

    private var controls: some View {
        HStack(spacing: 14) {
            Picker("Look", selection: $look) {
                ForEach(ProofLook.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize().accessibilityLabel("Proof look")
            .help("Paper simulates tape colour. Raw dots shows only the black and white dots the printer receives.")
            Picker("Tape", selection: $substrate) {
                ForEach(PaperSubstrate.allCases) { Text($0.title).tag($0) }
            }
            .frame(width: 220).disabled(look != .paper).accessibilityLabel("Simulated tape")
            Spacer()
            Picker("Size", selection: $zoom) {
                ForEach(ProofZoom.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize().accessibilityLabel("Proof size")
            .help("Actual size draws the label at its printed length on this display, using the display size shown below")
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).fixedSize()
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: display.isCalibrated ? "checkmark.circle" : "ruler").foregroundStyle(.secondary)
                Text("\(display.displayName): \(display.statusLine)").font(.callout).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(display.isCalibrated ? "Recalibrate…" : "Calibrate…") { calibrating = true }
                    .help("Match an on-screen shape to a bank card or ruler to set this display's size yourself")
            }
            if zoom.physicalMultiple != nil && display.scale == nil {
                Label("Actual size needs a calibrated display. Showing the label fitted to the window instead.", systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if look == .paper {
                Text(substrate.detail + " " + (substrate.lowContrastNote ?? ""))
                    .font(.callout).foregroundStyle(substrate.lowContrastNote == nil ? Color.secondary : Color.orange)
                Text("Visual inspection only. Tape colours are approximate and burn density, heat spread and printer contrast are not modelled. Confirm on a real label.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Raw dots: the black and white dots the printer receives, with no tape colour or smoothing.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }
}

private struct ContentUnavailable: View {
    let text: String
    var body: some View {
        ContentUnavailableView("Proof unavailable", systemImage: "rectangle.on.rectangle", description: Text(text))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The label at the chosen size, with a millimetre ruler, a 20 mm reference bar and drag-to-measure.
private struct ProofCanvas: View {
    let bitmap: Bitmap
    let look: ProofLook
    let substrate: PaperSubstrate
    let zoom: ProofZoom
    let scale: PhysicalScale?

    @State private var measure: (from: CGPoint, to: CGPoint)?

    var body: some View {
        GeometryReader { viewport in
            // A physical size that cannot be known falls back to Fit rather than guessing.
            let ppd = zoom.pointsPerDot(scale: scale, width: bitmap.width, height: bitmap.height, viewport: viewport.size)
                ?? ProofZoom.fit.pointsPerDot(scale: nil, width: bitmap.width, height: bitmap.height, viewport: viewport.size)!
            let w = CGFloat(bitmap.width) * ppd, h = CGFloat(bitmap.height) * ppd
            ScrollView([.horizontal, .vertical]) {
                VStack(alignment: .leading, spacing: 14) {
                    ZStack(alignment: .topLeading) {
                        ProofImage(bitmap: bitmap, look: look, substrate: substrate, pointsPerDot: ppd)
                        measurement(ppd: ppd)
                    }
                    .frame(width: w, height: h)
                    .border(Color.secondary.opacity(0.4))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                        .onChanged { g in measure = (g.startLocation, g.location) })
                    .overlay(alignment: .topLeading) {
                        LabelMillimetreRuler(widthDots: bitmap.width, zoom: ppd)
                            .frame(width: w, height: 19).offset(y: -21)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                    .accessibilityLabel("Label proof, \(bitmap.width / dotsPerMM) by \(PhysicalScale.format(Double(bitmap.height) / Double(dotsPerMM))) millimetres")
                    referenceBar(ppd: ppd)
                    Text("Drag across the label to measure it in printed millimetres.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(DesignerZoom.canvasPadding)
                .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .topLeading)
            }
            .background(Color(nsColor: .controlBackgroundColor))
        }
    }

    @ViewBuilder private func measurement(ppd: CGFloat) -> some View {
        if let m = measure {
            let dots = hypot(m.to.x - m.from.x, m.to.y - m.from.y) / ppd
            let mm = Double(dots) / Double(dotsPerMM)
            Path { $0.move(to: m.from); $0.addLine(to: m.to) }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            Text("\(PhysicalScale.format(mm)) mm · \(Int(dots.rounded())) dots")
                .font(.caption2.monospacedDigit()).padding(.horizontal, 5).padding(.vertical, 1)
                .background(.thinMaterial, in: Capsule())
                .offset(x: min(m.to.x + 6, CGFloat(bitmap.width) * ppd - 90), y: max(0, m.to.y - 22))
                .allowsHitTesting(false)
        }
    }

    /// A 20 mm bar at the proof's scale (printed millimetres, so it grows with 2× and 4×).
    private func referenceBar(ppd: CGFloat) -> some View {
        let length = ppd * CGFloat(20 * dotsPerMM)
        return HStack(spacing: 8) {
            Canvas { context, size in
                var p = Path()
                p.move(to: CGPoint(x: 0.5, y: 2)); p.addLine(to: CGPoint(x: 0.5, y: size.height - 2))
                p.move(to: CGPoint(x: length - 0.5, y: 2)); p.addLine(to: CGPoint(x: length - 0.5, y: size.height - 2))
                p.move(to: CGPoint(x: 0.5, y: size.height / 2)); p.addLine(to: CGPoint(x: length - 0.5, y: size.height / 2))
                context.stroke(p, with: .color(.primary), lineWidth: 1)
            }
            .frame(width: length, height: 12)
            Text(zoom.physicalMultiple == 1 && scale != nil ? "20 mm: hold a ruler here" : "20 mm of printed length")
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The bitmap in the chosen look at `pointsPerDot`, sharp at this display's pixel density.
struct ProofImage: View {
    let bitmap: Bitmap
    let look: ProofLook
    let substrate: PaperSubstrate
    let pointsPerDot: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let device = pointsPerDot * displayScale
        // Draw at a whole number of pixels per dot at or above the device density, then let the system filter down.
        let s = InkPreview.scale(for: bitmap, wanted: max(1, Int(device.rounded(.up))))
        let exact = abs(device - CGFloat(s)) < 0.001
        Image(nsImage: ProofImageCache.shared.image(bitmap, look, substrate, s))
            .interpolation(exact ? .none : .high)
            .resizable()
            .frame(width: CGFloat(bitmap.width) * pointsPerDot, height: CGFloat(bitmap.height) * pointsPerDot)
    }
}

@MainActor
final class ProofImageCache {
    static let shared = ProofImageCache()
    private var entries: [(bitmap: Bitmap, look: ProofLook, substrate: PaperSubstrate, scale: Int, image: NSImage)] = []

    func image(_ bitmap: Bitmap, _ look: ProofLook, _ substrate: PaperSubstrate, _ scale: Int) -> NSImage {
        // Raw dots has no tape colour, so the substrate does not distinguish its entries.
        let key = look == .rawDots ? PaperSubstrate.whiteTape : substrate
        if let hit = entries.first(where: { $0.scale == scale && $0.look == look && $0.substrate == key && $0.bitmap == bitmap }) {
            return hit.image
        }
        let rgba = look == .paper ? PaperLook.render(bitmap, substrate: substrate, scale: scale) : PaperLook.rawDots(bitmap, scale: scale)
        let image = Self.nsImage(rgba)
        entries.insert((bitmap, look, key, scale, image), at: 0)
        if entries.count > 8 { entries.removeLast() }
        return image
    }

    static func nsImage(_ rgba: RGBAImage) -> NSImage {
        var px = rgba.pixels
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rgba.width, pixelsHigh: rgba.height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: rgba.width * 4, bitsPerPixel: 32)!
        px.withUnsafeMutableBytes { src in rep.bitmapData!.update(from: src.bindMemory(to: UInt8.self).baseAddress!, count: src.count) }
        let img = NSImage(size: NSSize(width: rgba.width, height: rgba.height))
        img.addRepresentation(rep)
        return img
    }
}
#endif
