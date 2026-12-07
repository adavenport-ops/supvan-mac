#if os(macOS)
import SwiftUI
import SupvanCore
import SupvanLabels

/// Make a graduated patch-panel strip from your own port spacing and printable width, check its
/// geometry, save it to My Templates and fill it like any other template.
struct PatchPanelStripView: View {
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var ports = 12
    @State private var pitchText = "14.5"
    @State private var widthMM = 12
    @State private var leadInMM = 1
    @State private var font: FontFamily = .sans
    @State private var labelText = ""
    @State private var saved: PersonalTemplate?
    @State private var failure: String?

    private var spec: Result<PatchPanelStrip.Spec, LabelError> {
        guard let pitch = PatchPanelStrip.parseMillimetres(pitchText) else {
            return .failure(.template("Enter the port spacing in mm with at most two decimals, for example 14.5."))
        }
        return .success(.init(ports: ports, pitchHundredthsMM: pitch, printableWidthMM: widthMM, leadInMM: leadInMM,
                              font: font == .sans ? nil : font))
    }

    private var labels: [String] {
        labelText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Patch panel strip").font(.title2.bold())
            Text("A divider at every port pitch and a tick at every port centre, with one named label per port. Align the first divider with the left edge of port 1.")
                .font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 20) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                    GridRow {
                        Text("Ports")
                        Stepper(value: $ports, in: PatchPanelStrip.portRange) { Text("\(ports)").monospacedDigit() }
                    }
                    GridRow {
                        Text("Port spacing")
                        HStack { TextField("14.5", text: $pitchText).frame(width: 70).textFieldStyle(.roundedBorder)
                            .accessibilityLabel("Port spacing in millimetres, centre to centre"); Text("mm centre to centre") }
                    }
                    GridRow {
                        Text("Printable width")
                        Stepper(value: $widthMM, in: PatchPanelStrip.printableWidthRange) { Text("\(widthMM) mm").monospacedDigit() }
                            .help("Across the tape. The E11 prints 96 dots, 12 mm.")
                    }
                    GridRow {
                        Text("Lead-in")
                        Stepper(value: $leadInMM, in: PatchPanelStrip.leadInRange) { Text("\(leadInMM) mm blank").monospacedDigit() }
                    }
                    GridRow {
                        Text("Typeface")
                        Picker("Typeface", selection: $font) {
                            ForEach(FontFamily.allCases) { Text($0.title).tag($0) }
                        }.labelsHidden().frame(width: 190)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Labels, one per line").font(.callout)
                    TextEditor(text: $labelText)
                        .font(.body.monospaced())
                        .frame(height: 112)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
                        .accessibilityLabel("Port labels, one per line")
                    Text("Blank lines keep the port number. You can fill these in later.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            review
            if let saved {
                Label("Saved as \(saved.id). Find it in Fill and Print Form under My Templates.", systemImage: "checkmark.circle")
                    .foregroundStyle(.green).font(.callout)
            }
            if let failure { ProblemBar(problems: [failure]) }
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save to My Templates") { save(thenFill: false) }.disabled(!isValid)
                Button("Save and Fill…") { save(thenFill: true) }
                    .keyboardShortcut(.defaultAction).disabled(!isValid)
            }
        }
        .padding(22)
        .frame(width: 700)
        .onChange(of: ports) { _, _ in saved = nil; failure = nil }
        .onChange(of: [pitchText, labelText]) { _, _ in saved = nil; failure = nil }
        .onChange(of: [widthMM, leadInMM]) { _, _ in saved = nil; failure = nil }
        .onChange(of: font) { _, _ in saved = nil; failure = nil }
    }

    private var isValid: Bool {
        guard case .success(let spec) = spec else { return false }
        return (try? PatchPanelStrip.template(for: spec, labels: labels)) != nil
    }

    @ViewBuilder private var review: some View {
        switch spec {
        case .failure(let error): ProblemBar(problems: [String(describing: error)])
        case .success(let spec):
            switch Result(catching: { (try PatchPanelStrip.check(spec), try PatchPanelStrip.template(for: spec, labels: labels)) }) {
            case .failure(let error): ProblemBar(problems: [String(describing: error)])
            case .success(let (check, template)):
                let problems = PatchPanelStrip.verify(template, against: spec)
                VStack(alignment: .leading, spacing: 6) {
                    Text(geometrySummary(check, spec)).font(.callout.monospacedDigit())
                    Label(problems.isEmpty
                          ? "Geometry check passed: \(check.geometry.dividerColumns.count) dividers sit on the exact columns."
                          : problems.joined(separator: " "),
                          systemImage: problems.isEmpty ? "checkmark.seal" : "exclamationmark.triangle")
                        .font(.callout).foregroundStyle(problems.isEmpty ? Color.green : Color.orange)
                    if let result = try? Renderer.render(template, record: Dictionary(uniqueKeysWithValues: template.fields.enumerated().map { index, name in
                        (name, template.savedValues?[name] ?? String(index + 1))
                    })) {
                        let layout = LabelLayout(labelLengthMM: template.lengthMM, profile: app.profile)
                        let width = CGFloat(result.bitmap.width)
                        let scale = max(0.5, min(1, 640 / width))
                        ScrollView(.horizontal, showsIndicators: width * scale > 640) {
                            DotsImage(bitmap: layout.page(for: result.bitmap), printed: try? layout.printedDots(for: result.bitmap), pointsPerDot: scale).padding(6)
                        }
                        .frame(height: 112 * scale + 20)
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Preview of the \(template.name) strip")
                        let warnings = result.warnings + layout.warnings(for: result.bitmap)
                        if !warnings.isEmpty { ProblemBar(problems: warnings) }
                    }
                    Text("Feed accuracy over a long strip is not yet verified on hardware: measure the first print against your panel before labelling the rest.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func geometrySummary(_ check: PatchPanelStrip.Check, _ spec: PatchPanelStrip.Spec) -> String {
        let pitch = check.wholeDotPitch
            ? "\(Int(check.pitchDots)) dots (exact)"
            : String(format: "%.2f dots, rounded from the strip start; worst divider %.3f mm off, not cumulative", check.pitchDots, check.maxPlacementErrorMM)
        return "\(spec.ports) ports × \(PatchPanelStrip.format(hundredths: spec.pitchHundredthsMM)) mm = \(check.geometry.lengthMM) mm label · pitch \(pitch)"
    }

    private func save(thenFill: Bool) {
        guard case .success(let spec) = spec else { return }
        do {
            let template = try PatchPanelStrip.template(for: spec, labels: labels)
            let item = try app.personalTemplates.save(template, tags: ["Workshop"], overwrite: false)
            saved = item
            failure = nil
            if thenFill { app.openFormStation(template: item.id) }
        } catch { failure = "\(error)" }
    }
}
#endif
