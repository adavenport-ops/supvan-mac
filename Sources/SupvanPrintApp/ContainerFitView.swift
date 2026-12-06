#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

struct ContainerMeasurements {
    var kind = CylinderFit.Measurement.diameter
    var diameter = ""
    var circumference = ""
    var straightWall = ""
    var tapeWidth = "15"
    var seamGap = "3"

    mutating func useThreeMillilitreVial() {
        kind = .diameter
        diameter = "17"
        circumference = ""
        straightWall = ""
    }

    func applicableLength(currentLength: Int) -> Int? {
        guard let length = fit?.maximumLabelLengthMM, length != currentLength, physicalTapeWidth != nil else { return nil }
        guard wallHeightIsBlank || (wallClearance.map { $0 >= 0 } ?? false) else { return nil }
        return length
    }

    @discardableResult
    func apply(to editor: inout TemplateEditor) -> Bool {
        guard let length = applicableLength(currentLength: editor.template.lengthMM) else { return false }
        editor.setTemplate { $0.lengthMM = length }
        return true
    }

    private func number(_ input: String) -> Double? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let decimal = Locale.current.decimalSeparator ?? "."
        return Double(trimmed.replacingOccurrences(of: decimal, with: "."))
    }

    var wallHeightIsBlank: Bool {
        straightWall.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var physicalTapeWidth: Double? {
        guard let width = number(tapeWidth), width.isFinite, width > 0 else { return nil }
        return width
    }

    var proofTapeWidth: Double? {
        guard let width = physicalTapeWidth, width >= Double(headDots) / Double(dotsPerMM) else { return nil }
        return width
    }

    var fit: CylinderFit? {
        let body = kind == .diameter ? diameter : circumference
        guard let measured = number(body), let gap = number(seamGap) else { return nil }
        return CylinderFit(measurement: kind, millimetres: measured, seamGapMM: gap)
    }

    func wrap(for length: Int) -> CylinderWrap? {
        let body = kind == .diameter ? diameter : circumference
        guard let measured = number(body), let width = physicalTapeWidth,
              let container = CylinderFit(measurement: kind, millimetres: measured, seamGapMM: 0) else { return nil }
        let wall = number(straightWall)
        guard wallHeightIsBlank || wall != nil else { return nil }
        return CylinderWrap(circumferenceMM: container.circumferenceMM, lengthMM: length,
                            tapeWidthMM: width, wallHeightMM: wall)
    }

    var wallClearance: Double? {
        guard let wall = number(straightWall), let width = physicalTapeWidth else { return nil }
        return CylinderFit.wallClearanceMM(straightWallMM: wall, tapeWidthMM: width)
    }
}

struct ContainerFitButton: View {
    @ObservedObject var m: DesignerModel
    @State private var presented = false
    @State private var measurements = ContainerMeasurements()

    var body: some View {
        Button { presented = true } label: {
            Label("Fit to Container…", systemImage: "ruler")
        }
        .sheet(isPresented: $presented) {
            ContainerFitSheet(m: m, values: $measurements)
        }
    }
}

private struct ContainerFitSheet: View {
    @ObservedObject var m: DesignerModel
    @Binding var values: ContainerMeasurements
    @Environment(\.dismiss) private var dismiss
    @State private var proofError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Fit to Container").font(.title2.bold())
            Text("The current cut is \(m.template.lengthMM) mm. Measure where the label will sit on the vial.")
            ScrollView {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        measurements
                        Divider()
                        results
                    }
                    .frame(width: 328, alignment: .leading)
                    Divider()
                    CylinderPreview(m: m, wrap: values.wrap(for: m.template.lengthMM))
                        .frame(width: 272, alignment: .leading)
                }
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Button("Save Fit Proof…") { saveProof() }
                    .disabled(values.proofTapeWidth == nil)
                    .help("Save the current \(m.template.lengthMM) mm design as an actual-size paper proof.")
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply Length") {
                    if values.apply(to: &m.editor) { dismiss() }
                }
                .disabled(values.applicableLength(currentLength: m.template.lengthMM) == nil)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 694, height: 516)
        .alert("Couldn’t save the fit proof", isPresented: Binding(
            get: { proofError != nil }, set: { if !$0 { proofError = nil } }
        )) {
            Button("OK") { proofError = nil }
        } message: {
            Text(proofError ?? "")
        }
    }

    @ViewBuilder private var measurements: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Vial measurement", selection: $values.kind) {
                Text("Outside diameter").tag(CylinderFit.Measurement.diameter)
                Text("Circumference").tag(CylinderFit.Measurement.circumference)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Vial measurement")
            if values.kind == .diameter {
                entry("Outside diameter", $values.diameter)
            } else {
                entry("Measured circumference", $values.circumference)
            }
            Button("Use 3 mL vial diameter (17 mm)") {
                values.useThreeMillilitreVial()
            }
            Text("40 mm includes the neck. Measure the straight wall.")
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption).foregroundStyle(.secondary)
            entry("Minimum seam gap", $values.seamGap)
            entry("Straight-wall height", $values.straightWall)
            entry("Physical tape width", $values.tapeWidth)
        }
        Text(values.proofTapeWidth == nil
                ? "The fit proof needs a tape width of at least 12 mm to hold the full E11 print head."
                : "Measure the whole tape. On the 15 mm E11 roll, artwork may occupy only 11 mm.")
            .font(.caption).foregroundStyle(.secondary)
    }

    private func saveProof() {
        guard let width = values.proofTapeWidth else { return }
        do {
            let printed = try m.containerPrintedDots()
            try ContainerFitProof.save(bitmap: printed, lengthMm: m.template.lengthMM, tapeWidthMm: width)
        } catch let error as LabelError {
            proofError = error.description
        } catch {
            proofError = error.localizedDescription
        }
    }

    private func entry(_ title: String, _ text: Binding<String>) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Spacer()
            TextField(title, text: text).labelsHidden().frame(width: 78)
                .accessibilityLabel("\(title) in millimetres")
            Text("mm").foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    private func magnitude(_ value: Double) -> String {
        if value > 0, value < 0.01 { return "<0.01 mm" }
        if value >= 1_000_000 { return "\(value.formatted(.number.notation(.scientific).precision(.significantDigits(1...3)))) mm" }
        return "\(value.formatted(.number.precision(.fractionLength(0...2)))) mm"
    }

    private func seam(_ clearance: Double) -> String {
        if clearance == 0 { return "Ends meet" }
        return "\(magnitude(abs(clearance))) \(clearance > 0 ? "gap" : "overlap")"
    }

    private func clippedLayers(at length: Int) -> Int {
        var proposed = m.template
        proposed.lengthMM = length
        return TemplateEditor(proposed).outOfBounds(record: m.previewRecord).count
    }

    @ViewBuilder private var results: some View {
        if let fit = values.fit {
            LabeledContent("Current seam", value: seam(fit.seamClearanceMM(labelLengthMM: m.template.lengthMM)))
            if let length = fit.maximumLabelLengthMM {
                LabeledContent("Maximum label length", value: "\(length) mm")
                LabeledContent("Seam at \(length) mm", value: seam(fit.seamClearanceMM(labelLengthMM: length)))
                let clipped = clippedLayers(at: length)
                if clipped > 0 {
                    Label("\(clipped) \(clipped == 1 ? "layer extends" : "layers extend") beyond this canvas. Applying keeps all layers at their current size and position.", systemImage: "exclamationmark.triangle")
                        .font(.callout)
                }
            } else {
                Text("The available wrap is shorter than the 5 mm minimum label length. Check the measurement and seam gap.")
            }
        } else {
            Text("Enter a positive vial measurement and a gap of zero or more to calculate the wrap.")
                .foregroundStyle(.secondary)
        }
        if let clearance = values.wallClearance {
            if clearance < 0 {
                LabeledContent("Tape is too wide", value: "\(magnitude(abs(clearance))) over the wall height")
            } else {
                LabeledContent("Tape fits the wall", value: "\(magnitude(clearance)) to spare")
            }
        } else if values.wallHeightIsBlank {
            Text("Tape height unchecked. Measure the straight wall to check the vertical fit.")
                .foregroundStyle(.secondary)
        } else {
            Text("Enter a positive straight-wall height and physical tape width to check the fit.")
                .foregroundStyle(.secondary)
        }
    }
}
#endif
