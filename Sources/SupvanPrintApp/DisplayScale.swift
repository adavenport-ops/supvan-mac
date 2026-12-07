#if os(macOS)
import AppKit
import CoreGraphics
import SupvanCore
import SupvanLabels
import SwiftUI

// The Mac side of the Actual Size proof: which display the window is on, what
// macOS says about its physical size, and the user's own calibration. The
// arithmetic and storage format are in SupvanLabels/PhysicalScale.swift.

/// One display as macOS describes it right now.
struct DisplayProbe: Equatable {
    let identity: DisplayIdentity
    /// Physical width macOS reports for the panel, in millimetres. Nil when it reports none.
    let reportedWidthMM: Double?

    init(identity: DisplayIdentity, reportedWidthMM: Double?) {
        self.identity = identity; self.reportedWidthMM = reportedWidthMM
    }

    @MainActor
    init?(screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = CGDirectDisplayID(number.uint32Value)
        let hardware = "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
            + (CGDisplayIsBuiltin(id) != 0 ? "-builtin" : "")
        let frame = screen.frame
        identity = DisplayIdentity(hardwareKey: hardware, pointsWide: Int(frame.width.rounded()), pointsHigh: Int(frame.height.rounded()),
                                   name: screen.localizedName.isEmpty ? "This display" : screen.localizedName)
        let size = CGDisplayScreenSize(id)
        reportedWidthMM = size.width > 0 ? Double(size.width) : nil
    }
}

struct DisplayCalibrationStore {
    static let defaultsKey = "displayCalibrations.v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> DisplayCalibrationBook { .decoded(defaults.data(forKey: Self.defaultsKey)) }

    func save(_ book: DisplayCalibrationBook) {
        if let data = book.encoded() { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

@MainActor
final class DisplayScaleModel: ObservableObject {
    @Published private(set) var probe: DisplayProbe?
    @Published private(set) var book: DisplayCalibrationBook
    private let store: DisplayCalibrationStore

    init(store: DisplayCalibrationStore = .init(), probe: DisplayProbe? = nil) {
        self.store = store
        self.probe = probe
        book = store.load()
    }

    /// The scale to draw with: calibrated if the user calibrated this display mode, else what macOS reports.
    var scale: PhysicalScale? {
        probe.flatMap { PhysicalScale.resolve(display: $0.identity, reportedWidthMM: $0.reportedWidthMM, calibration: book.calibration(for: $0.identity)) }
    }

    var isCalibrated: Bool { scale?.isUserMeasured ?? false }

    var statusLine: String { scale?.statusLine() ?? PhysicalScale.unavailableStatus }

    var displayName: String { probe?.identity.name ?? "This display" }

    /// A window that is not on a screen yet (nil) keeps the last display known.
    func update(screen: NSScreen?) {
        guard let screen, let next = DisplayProbe(screen: screen) else { return }
        if next != probe { probe = next }
    }

    /// Record that the on-screen `reference` was `matchedPoints` wide when it matched the physical object.
    @discardableResult
    func calibrate(reference: ScaleReference, matchedPoints: Double) -> Bool {
        guard let probe, let cal = DisplayCalibration(reference: reference, matchedPoints: matchedPoints) else { return false }
        book.set(cal, for: probe.identity)
        store.save(book)
        return true
    }

    func clearCalibration() {
        guard let probe else { return }
        book.remove(for: probe.identity)
        store.save(book)
    }
}

/// Reports the screen its window is on, and again when the window moves or the display setup changes.
struct ScreenObserver: NSViewRepresentable {
    let onChange: (NSScreen?) -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView(onChange: onChange) }
    func updateNSView(_ view: ObserverView, context: Context) { view.onChange = onChange }

    final class ObserverView: NSView {
        var onChange: (NSScreen?) -> Void
        private var tokens: [NSObjectProtocol] = []

        init(onChange: @escaping (NSScreen?) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { nil }
        deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            report()
            guard let window else { return }
            let center = NotificationCenter.default
            tokens.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
            tokens.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
        }

        private func report() {
            let screen = window?.screen
            // Not during a view update: the model publishes.
            DispatchQueue.main.async { [onChange] in onChange(screen) }
        }
    }
}

/// Match a drawn reference to a physical one. Saving stores the user's measurement for this display mode.
struct DisplayCalibrationView: View {
    @ObservedObject var model: DisplayScaleModel
    @Environment(\.dismiss) private var dismiss

    private enum Choice: String, CaseIterable, Identifiable {
        case card, ruler, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .card: return "Bank card"
            case .ruler: return "100 mm of a ruler"
            case .custom: return "Other length"
            }
        }
    }

    @State private var choice: Choice = .card
    @State private var customMM = 150.0
    @State private var pointsPerMM: Double
    @State private var failed = false

    init(model: DisplayScaleModel) {
        self.model = model
        _pointsPerMM = State(initialValue: model.scale?.pointsPerMillimetre ?? 5.0)
    }

    private var reference: ScaleReference {
        switch choice {
        case .card: return .bankCard
        case .ruler: return .ruler100
        case .custom:
            // A typed value outside the accepted range, or not a number, is drawn and saved as the nearest accepted length.
            let range = ScaleReference.customRange
            return .custom(millimetres: customMM.isFinite ? min(max(customMM, range.lowerBound), range.upperBound) : 150)
        }
    }

    private var matchedPoints: Double { reference.lengthMM * pointsPerMM }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Calibrate \(model.displayName)").font(.title3.weight(.semibold))
            Text("Hold the physical object flat against the screen and adjust until the drawn shape matches it edge to edge. This saves your measurement for this display at its current resolution, and only changes the Actual Size proof.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Picker("Reference", selection: $choice) {
                ForEach(Choice.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented)
            if choice == .custom {
                HStack {
                    Text("Measured length")
                    TextField("mm", value: $customMM, format: .number.precision(.fractionLength(0...1)))
                        .frame(width: 70).multilineTextAlignment(.trailing)
                    Text("mm")
                    Text("(\(Int(ScaleReference.customRange.lowerBound)) to \(Int(ScaleReference.customRange.upperBound)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollView(.horizontal) {
                referenceShape.padding(8)
            }
            .frame(height: choice == .card ? CGFloat(ScaleReference.bankCardHeightMM * pointsPerMM) + 28 : 72)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Button { pointsPerMM = max(PhysicalScale.plausible.lowerBound, pointsPerMM - 0.01) } label: { Image(systemName: "minus") }
                    .help("Make the shape slightly smaller")
                Slider(value: $pointsPerMM, in: PhysicalScale.plausible, step: 0.01)
                    .accessibilityLabel("On-screen size of the reference")
                Button { pointsPerMM = min(PhysicalScale.plausible.upperBound, pointsPerMM + 0.01) } label: { Image(systemName: "plus") }
                    .help("Make the shape slightly larger")
            }
            Text("\(String(format: "%.2f", pointsPerMM)) points per mm · \(String(format: "%.1f", pointsPerMM * 25.4)) points per inch · the shape is \(String(format: "%.1f", matchedPoints)) points wide")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            if failed {
                Label("That measurement is outside what a computer display can be. Check the reference length.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout)
            }
            Divider()
            HStack {
                if model.isCalibrated {
                    Button("Use macOS Size") { model.clearCalibration(); dismiss() }
                        .help("Forget your calibration and use the size macOS reports, if it reports a usable one")
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Calibration") {
                    if model.calibrate(reference: reference, matchedPoints: matchedPoints) { dismiss() } else { failed = true }
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 640)
    }

    @ViewBuilder private var referenceShape: some View {
        let w = CGFloat(matchedPoints)
        switch choice {
        case .card:
            RoundedRectangle(cornerRadius: CGFloat(3.18 * pointsPerMM))
                .stroke(Color.accentColor, lineWidth: 1.5)
                .frame(width: w, height: CGFloat(ScaleReference.bankCardHeightMM * pointsPerMM))
                .accessibilityLabel("Bank card outline, 85.60 by 53.98 millimetres")
        case .ruler, .custom:
            Canvas { context, size in
                var path = Path()
                path.addRect(CGRect(x: 0.5, y: 8, width: w, height: 44))
                let mm = CGFloat(pointsPerMM)
                for tick in 0...Int(reference.lengthMM.rounded(.down)) {
                    let x = CGFloat(tick) * mm
                    let length: CGFloat = tick % 10 == 0 ? 16 : tick % 5 == 0 ? 11 : 6
                    path.move(to: CGPoint(x: x + 0.5, y: 8)); path.addLine(to: CGPoint(x: x + 0.5, y: 8 + length))
                }
                context.stroke(path, with: .color(.accentColor), lineWidth: 1)
            }
            .frame(width: w + 2, height: 56)
            .accessibilityLabel("Ruler segment, \(PhysicalScale.format(reference.lengthMM)) millimetres")
        }
    }
}
#endif
