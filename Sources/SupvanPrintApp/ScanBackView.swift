#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI
import UniformTypeIdentifiers

// Local Scan Back workflow: compare a local photo of a printed reference strip or
// design against its reference dots, correct four reference corners with a manual
// fallback, report measured clipping/contrast/QR results separately from advisory
// suggestions, and export a privacy-safe portable per-unit report.
//
// Safety invariants:
// - File import only (no camera or background permission required).
// - Never triggers printing or writes density/alignment to printer hardware.
// - Guided reference strip enters normal Queue staging for owner approval.

extension AppModel {
    /// Stages the 55 mm Guided Reference Strip in the normal print queue for explicit owner approval.
    /// Never starts printing and never modifies density or printer settings.
    func stageScanBackReferenceStrip() {
        let strip = ScanBackReference.GuidedStrip.bitmap()
        let layout = LabelLayout(labelLengthMM: ScanBackReference.GuidedStrip.lengthMM, profile: profile)
        let warnings = layout.warnings(for: strip)
        add(designed: [(name: ScanBackReference.GuidedStrip.name, bitmap: strip, warnings: warnings, copies: 1)],
            requiredTape: .continuous)
    }

    /// Builds a sanitised, non-private printer summary for portable Scan Back unit reports.
    /// Excludes Bluetooth peripheral UUIDs, roll chip UUIDs, file paths, and personal identifiers.
    func scanBackPrinterSummary(operatorNotedDensity: Int?) -> ScanBackUnitReport.PrinterSummary {
        let reportedDots: Double? = connected ? Replies.reportedDotsPerMM(protocolReplies[Cmd.readDPI]).map(Double.init) : nil
        let unitModel: String? = connected ? (self.model ?? "Connected Supvan Printer") : "Not connected"
        let unitFirmware: Int? = connected ? self.firmware : nil
        let unitTapeKind: TapeKind? = connected ? (self.tape?.kind ?? self.tapeKind) : nil
        let unitTapeWidth: Int? = connected ? self.tape?.widthMM : nil
        let unitTapeLength: Int? = connected ? self.tape?.lengthMM : nil
        let isSimulated: Bool = connected && self.simulatedConnection
        return ScanBackUnitReport.PrinterSummary(
            model: unitModel,
            firmware: unitFirmware,
            reportedDotsPerMM: reportedDots,
            profile: self.profile,
            tapeKind: unitTapeKind,
            tapeWidthMM: unitTapeWidth,
            tapeLengthMM: unitTapeLength,
            operatorNotedDensity: operatorNotedDensity,
            simulatedPrinter: isSimulated
        )
    }
}

@MainActor
final class ScanBackViewModel: ObservableObject {
    enum TargetSource: String, CaseIterable, Identifiable {
        case guidedStrip
        case currentDesign
        case importedFile

        var id: String { rawValue }
    }

    enum CornerMode: String, CaseIterable, Identifiable {
        case automatic
        case manual

        var id: String { rawValue }
        var title: String { self == .automatic ? "Auto Detect" : "Manual Corners" }
    }

    @Published var source: TargetSource
    @Published var target: ScanBackTarget
    @Published var designerTarget: ScanBackTarget?
    @Published var importedTarget: ScanBackTarget?

    @Published var photoImage: CGImage?
    @Published var photoName: String?
    @Published var rectifiedImage: CGImage?
    @Published var cornerMode: CornerMode = .automatic
    @Published var manualQuad: ScanBackQuad = .defaultInset()
    @Published var detectedQuad: ScanBackQuad?

    /// Purely an operator note recorded inside an exported portable report; never written to hardware.
    @Published var reportDensityNote: Int? = nil

    @Published private(set) var isAnalyzing = false
    @Published private(set) var analysis: ScanBackAnalysis?
    @Published var errorMessage: String?
    @Published var statusNotice: String?

    private var analysisTask: Task<Void, Never>?

    init(profile: ProtocolProfile, designerTarget: ScanBackTarget? = nil, initialSource: TargetSource = .guidedStrip) {
        self.designerTarget = designerTarget
        if initialSource == .currentDesign, let designerTarget {
            self.source = .currentDesign
            self.target = designerTarget
        } else {
            self.source = .guidedStrip
            self.target = ScanBackReference.GuidedStrip.target(profile: profile)
        }
    }

    /// Pre-populates state for offscreen snapshots or tests without opening system file panels.
    func seedForPreview(photo: CGImage, photoName: String, result: ScanBackRunResult) {
        self.photoImage = photo
        self.photoName = photoName
        self.rectifiedImage = result.rectifiedImage
        self.detectedQuad = result.appliedQuad
        if let quad = result.appliedQuad { self.manualQuad = quad }
        self.analysis = result.analysis
        self.errorMessage = nil
    }

    func selectSource(_ newSource: TargetSource, profile: ProtocolProfile) {
        source = newSource
        errorMessage = nil
        switch newSource {
        case .guidedStrip:
            target = ScanBackReference.GuidedStrip.target(profile: profile)
            reanalyzeIfPhotoLoaded()
        case .currentDesign:
            if let designerTarget {
                target = designerTarget
                reanalyzeIfPhotoLoaded()
            }
        case .importedFile:
            if let importedTarget {
                target = importedTarget
                reanalyzeIfPhotoLoaded()
            }
        }
    }

    func loadReferenceTarget(from url: URL, profile: ProtocolProfile) {
        do {
            let loaded = try ScanBackAnalyzer.loadReferenceTarget(from: url, profile: profile)
            importedTarget = loaded
            target = loaded
            source = .importedFile
            errorMessage = nil
            statusNotice = "Loaded reference target “\(loaded.name)” (\(loaded.lengthMM) mm)."
            reanalyzeIfPhotoLoaded()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadPhoto(from url: URL) {
        do {
            let image = try ScanBackAnalyzer.loadPhoto(from: url)
            loadPhoto(image, name: url.lastPathComponent)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadPhoto(_ image: CGImage, name: String) {
        photoImage = image
        photoName = name
        errorMessage = nil
        statusNotice = nil
        cornerMode = .automatic
        manualQuad = .defaultInset()
        detectedQuad = nil
        runAnalysis()
    }

    func switchToManualCorners() {
        if let detectedQuad, detectedQuad.isValid {
            manualQuad = detectedQuad
        } else {
            manualQuad = .defaultInset()
        }
        cornerMode = .manual
        runAnalysis()
    }

    func rotateManualQuad180() {
        manualQuad = manualQuad.rotated180
        if cornerMode == .manual { runAnalysis() }
    }

    func resetManualQuad() {
        manualQuad = .defaultInset()
        if cornerMode == .manual { runAnalysis() }
    }

    func reanalyzeIfPhotoLoaded() {
        guard photoImage != nil else { return }
        runAnalysis()
    }

    func runAnalysis() {
        guard let photo = photoImage else { return }
        analysisTask?.cancel()
        let activeTarget = target
        let activeManualQuad = cornerMode == .manual ? manualQuad : nil
        isAnalyzing = true
        analysis = nil
        rectifiedImage = nil
        errorMessage = nil

        analysisTask = Task {
            let outcome: Result<ScanBackRunResult, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try ScanBackAnalyzer.analyze(photo: photo, target: activeTarget, manualQuad: activeManualQuad)
                }
            }.value
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            switch outcome {
            case .success(let result):
                analysis = result.analysis
                rectifiedImage = result.rectifiedImage
                if cornerMode == .automatic {
                    detectedQuad = result.appliedQuad
                    if let quad = result.appliedQuad { manualQuad = quad }
                }
            case .failure(let error):
                errorMessage = error.localizedDescription
            }
        }
    }

    func buildUnitReport(app: AppModel, date: Date = Date()) -> ScanBackUnitReport? {
        guard let analysis else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate, .withTime, .withColonSeparatorInTime, .withTimeZone]
        let dateStr = formatter.string(from: date)
        let summary = app.scanBackPrinterSummary(operatorNotedDensity: reportDensityNote)
        return ScanBackUnitReport(analysis: analysis, printer: summary, generatedDateISO: dateStr)
    }

    func exportReferenceTarget(asPNG: Bool) {
        let panel = NSSavePanel()
        if asPNG {
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = sanitizedFileStem(target.name) + "-reference.png"
        } else {
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = sanitizedFileStem(target.name) + "-scanback-target.json"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if asPNG {
                try PNG.encode(target.bitmap, scale: 1).write(to: url, options: .atomic)
            } else {
                try target.encodeJSON().write(to: url, options: .atomic)
            }
            statusNotice = "Exported reference target to \(url.lastPathComponent)."
            errorMessage = nil
        } catch {
            errorMessage = "Could not export reference target: \(error.localizedDescription)"
        }
    }

    func exportUnitReport(app: AppModel, asJSON: Bool) {
        guard let report = buildUnitReport(app: app) else { return }
        let panel = NSSavePanel()
        if asJSON {
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = "supvan-scanback-report.json"
        } else {
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = "supvan-scanback-report.md"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if asJSON {
                try report.jsonData().write(to: url, options: .atomic)
            } else {
                try Data(report.markdown().utf8).write(to: url, options: .atomic)
            }
            statusNotice = "Saved portable report to \(url.lastPathComponent) (no private IDs included)."
            errorMessage = nil
        } catch {
            errorMessage = "Could not save report: \(error.localizedDescription)"
        }
    }

    func copyUnitReportMarkdown(app: AppModel) {
        guard let report = buildUnitReport(app: app) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report.markdown(), forType: .string)
        statusNotice = "Copied portable Markdown report to clipboard (no private IDs included)."
        errorMessage = nil
    }

    private func sanitizedFileStem(_ raw: String) -> String {
        let cleaned = raw.lowercased().map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : "-"
        }
        let collapsed = String(cleaned).split(separator: "-").joined(separator: "-")
        return collapsed.isEmpty ? "scanback-target" : collapsed
    }
}

// MARK: - Main Scan Back Sheet

struct ScanBackView: View {
    @ObservedObject var app: AppModel
    @StateObject private var vm: ScanBackViewModel
    @Environment(\.dismiss) private var dismiss

    @MainActor
    init(app: AppModel, designerTarget: ScanBackTarget? = nil, initialSource: ScanBackViewModel.TargetSource = .guidedStrip) {
        self.app = app
        _vm = StateObject(wrappedValue: ScanBackViewModel(profile: app.profile, designerTarget: designerTarget, initialSource: initialSource))
    }

    @MainActor
    init(app: AppModel, viewModel: ScanBackViewModel) {
        self.app = app
        _vm = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HSplitView {
                leftWorkspace
                    .frame(minWidth: 470, idealWidth: 540, maxWidth: .infinity)
                rightReportColumn
                    .frame(minWidth: 360, idealWidth: 400, maxWidth: 460)
            }
        }
        .frame(minWidth: 880, idealWidth: 960, minHeight: 580, idealHeight: 660)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.viewfinder")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Scan Back")
                    .font(.headline)
                Text("Import a local photo of a printed label or reference strip. No camera permission or printer writes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Done") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Left Column — Reference Target & Photo Alignment

    private var leftWorkspace: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                targetSection
                photoSection
                if let rectified = vm.rectifiedImage {
                    rectifiedComparisonSection(rectified)
                }
            }
            .padding(16)
        }
    }

    private var targetSection: some View {
        GroupBox("1. Reference Target") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Picker("Target", selection: Binding(
                        get: { vm.source },
                        set: { vm.selectSource($0, profile: app.profile) }
                    )) {
                        Text("Guided Strip (55 mm)").tag(ScanBackViewModel.TargetSource.guidedStrip)
                        if vm.designerTarget != nil {
                            Text("Current Design").tag(ScanBackViewModel.TargetSource.currentDesign)
                        }
                        if vm.importedTarget != nil {
                            Text("Exported Target").tag(ScanBackViewModel.TargetSource.importedFile)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Spacer()
                    Button("Load Target…") { openReferencePanel() }
                        .help("Load an exported Scan Back target JSON, Designer template JSON, or 1-bit reference PNG")
                }

                HStack(spacing: 12) {
                    DotsImage(bitmap: vm.target.bitmap, pointsPerDot: previewScale(for: vm.target.bitmap, maxWidth: 210))
                        .border(Color.secondary.opacity(0.35))
                        .accessibilityLabel("Reference target preview")
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vm.target.name)
                            .font(.callout.weight(.medium))
                            .lineLimit(2)
                        Text("\(vm.target.lengthMM) mm · \(vm.target.widthDots) × \(vm.target.heightDots) dots · \(vm.target.profile.rawValue)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        let codeCount = vm.target.expectedCodes.count
                        Text(codeCount == 0
                             ? "No expected QR/Code 128 layers"
                             : "\(codeCount) expected \(codeCount == 1 ? "code" : "codes"): \(vm.target.expectedCodes.map(\.kind.displayName).joined(separator: ", "))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    if vm.source == .guidedStrip {
                        Button {
                            app.stageScanBackReferenceStrip()
                            vm.statusNotice = "Staged 55 mm Guided Reference Strip in Queue for approval. Nothing was printed."
                        } label: {
                            Label("Stage Strip in Queue", systemImage: "tray.and.arrow.down")
                        }
                        .help("Add the Guided Reference Strip to Queue for normal approval before printing")
                    }
                    Menu {
                        Button("Export Scan Back Target (.json)…") { vm.exportReferenceTarget(asPNG: false) }
                        Button("Export 1-bit Reference Image (.png)…") { vm.exportReferenceTarget(asPNG: true) }
                    } label: {
                        Label("Export Reference…", systemImage: "square.and.arrow.up")
                    }
                    .fixedSize()
                    Spacer()
                }
            }
            .padding(6)
        }
    }

    private var photoSection: some View {
        GroupBox("2. Printed strip") {
            VStack(alignment: .leading, spacing: 10) {
                FlatbedScanSection(model: vm)
                HStack(spacing: 8) {
                    Button { openPhotoPanel() } label: {
                        Label(vm.photoImage == nil ? "Import Photo…" : "Choose Another Photo…", systemImage: "photo.badge.plus")
                    }
                    if vm.photoImage != nil {
                        Picker("Alignment", selection: Binding(
                            get: { vm.cornerMode },
                            set: { mode in
                                if mode == .manual {
                                    vm.switchToManualCorners()
                                } else {
                                    vm.cornerMode = .automatic
                                    vm.runAnalysis()
                                }
                            }
                        )) {
                            ForEach(ScanBackViewModel.CornerMode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Spacer()
                    if vm.photoImage != nil && vm.cornerMode == .manual {
                        Button { vm.rotateManualQuad180() } label: {
                            Label("Flip 180°", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .controlSize(.small)
                        Button("Reset") { vm.resetManualQuad() }
                            .controlSize(.small)
                    }
                }

                if let photo = vm.photoImage {
                    ScanBackPhotoCanvas(
                        image: photo,
                        mode: vm.cornerMode,
                        detectedQuad: vm.detectedQuad,
                        manualQuad: $vm.manualQuad,
                        referenceFound: vm.analysis?.measured.referenceFound ?? false,
                        onManualCommit: { vm.runAnalysis() }
                    )
                    .frame(height: 196)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))

                    HStack(spacing: 10) {
                        if let photoName = vm.photoName {
                            Text(photoName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        if vm.cornerMode == .automatic {
                            Button("Adjust Corners Manually") { vm.switchToManualCorners() }
                                .controlSize(.small)
                        } else {
                            Text("Drag TL, TR, BR, BL onto the printed strip corners.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Import a local photo of the printed strip (PNG, JPEG, HEIC, TIFF)")
                            .font(.callout)
                        Text("Place the printed strip flat on a contrasting surface in even light, or drag an image file here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 170)
                    .padding()
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                }

                HStack(spacing: 8) {
                    Text("Density noted for report:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Picker("Density note", selection: $vm.reportDensityNote) {
                        Text("Unspecified").tag(Int?.none)
                        ForEach(1...19, id: \.self) { value in
                            Text("Density \(value)").tag(Int?.some(value))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 130)
                    Text("(Report note only — never changes printer settings)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
            .padding(6)
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            guard let provider = providers.first else { return false }
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in vm.loadPhoto(from: url) }
            }
            return true
        }
    }

    private func rectifiedComparisonSection(_ rectified: CGImage) -> some View {
        GroupBox("Rectified Photo vs Reference Dots") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Perspective-corrected photo (top) aligned above expected 1-bit reference dots (bottom).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Image(nsImage: NSImage(cgImage: rectified, size: NSSize(width: rectified.width, height: rectified.height)))
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity, maxHeight: 74, alignment: .leading)
                        .border(Color.secondary.opacity(0.35))
                    DotsImage(bitmap: vm.target.bitmap, pointsPerDot: previewScale(for: vm.target.bitmap, maxWidth: 440))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .border(Color.secondary.opacity(0.35))
                }
            }
            .padding(6)
        }
    }

    // MARK: Right Column — Measured Results, Advisory Suggestions, Limits, Report

    private var rightReportColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let err = vm.errorMessage {
                    ProblemBar(problems: [err])
                }
                if let notice = vm.statusNotice {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if vm.isAnalyzing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Inspecting photo alignment, contrast, edges, and codes…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                } else if let analysis = vm.analysis {
                    summaryCard(analysis)
                    measuredSection(analysis.measured)
                    suggestionsSection(analysis.suggestions)
                    limitsSection(analysis.limits)
                    portableReportSection
                } else {
                    GroupBox("Ready to Check") {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("1. Stage and print the Guided Reference Strip (or pick the current design / an exported target).")
                            Text("2. Photograph the printed strip flat on a contrasting surface and import the local photo.")
                            Text("3. Review measured clipping, contrast, and decoded QR matches separately from advisory suggestions.")
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(6)
                    }
                }
            }
            .padding(16)
        }
    }

    private func summaryCard(_ analysis: ScanBackAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                confidenceBadge(analysis.measured.overallConfidence)
                Text(analysis.measured.alignmentSummary)
                    .font(.callout.weight(.semibold))
                Spacer()
            }
            Text(analysis.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func measuredSection(_ m: ScanBackMeasuredMetrics) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Alignment") {
                    Text("\(m.alignmentMode.title) (\(m.alignmentConfidence.title))")
                        .font(.caption)
                        .multilineTextAlignment(.trailing)
                }
                LabeledContent("Reference match") {
                    Text("\(Int((m.referenceMatchScore * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                }
                if let found = m.fiducialsDetected, let expected = m.fiducialsExpected {
                    LabeledContent("Fiducials detected") {
                        Text("\(found) of \(expected)")
                            .font(.caption.monospacedDigit())
                    }
                }

                Divider()
                Text("Edge clipping (measured)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                edgeRow("Top", m.edgeClipping.top)
                edgeRow("Bottom", m.edgeClipping.bottom)
                edgeRow("Leading (left)", m.edgeClipping.left)
                edgeRow("Trailing (right)", m.edgeClipping.right)

                Divider()
                Text("Contrast & sharpness (measured)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if let c = m.contrast {
                    LabeledContent("Assessment") {
                        Text(c.classification.title)
                            .font(.caption)
                            .foregroundStyle(c.blurDetected || c.classification == .faint || c.classification == .unreadable ? .orange : .primary)
                    }
                    LabeledContent("Contrast delta / ratio") {
                        Text("\(Int((c.contrastDelta * 100).rounded()))% · \(String(format: "%.2f", c.contrastRatio)):1")
                            .font(.caption.monospacedDigit())
                    }
                    LabeledContent("Sharpness score") {
                        Text("\(Int((c.sharpnessScore * 100).rounded()))%\(c.blurDetected ? " (blur)" : "")")
                            .font(.caption.monospacedDigit())
                    }
                    if let m1 = c.linePair1DotModulation, let m2 = c.linePair2DotModulation {
                        LabeledContent("Line-pair modulation") {
                            Text("1-dot \(Int((m1 * 100).rounded()))% · 2-dot \(Int((m2 * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                        }
                    }
                } else {
                    Text("Unavailable without a locked reference target.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Divider()
                Text("QR & Code 128 decode (measured)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                if m.codeComparisons.isEmpty {
                    Text("No expected or decoded QR/Code 128 codes.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(m.codeComparisons) { comp in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Image(systemName: codeOutcomeSymbol(comp.outcome))
                                    .foregroundStyle(codeOutcomeColor(comp.outcome))
                                Text("\(comp.kind.displayName) · \(comp.outcome.title)")
                                    .font(.caption.weight(.semibold))
                            }
                            Text(comp.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(6)
        } label: {
            Label("Measured (From Photo)", systemImage: "ruler")
        }
    }

    private func suggestionsSection(_ suggestions: [ScanBackSuggestion]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("Advisory only. Scan Back never writes an uncalibrated density or setting to printer hardware.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if suggestions.isEmpty {
                    Text("No adjustments suggested from this photo.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(suggestions) { s in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.title)
                                .font(.caption.weight(.semibold))
                            Text(s.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .padding(6)
        } label: {
            Label("Suggested (Not Applied to Hardware)", systemImage: "lightbulb")
        }
    }

    private func limitsSection(_ limits: [String]) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(limits, id: \.self) { limit in
                    Text("• \(limit)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(6)
        } label: {
            Label("Limits & Conditions", systemImage: "info.circle")
        }
    }

    private var portableReportSection: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Text("Portable per-unit report excludes Bluetooth UUIDs, roll chip IDs, file paths, and private label payloads.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Copy Markdown") { vm.copyUnitReportMarkdown(app: app) }
                    Button("Save .md…") { vm.exportUnitReport(app: app, asJSON: false) }
                    Button("Save .json…") { vm.exportUnitReport(app: app, asJSON: true) }
                }
                .controlSize(.small)
            }
            .padding(6)
        } label: {
            Label("Portable Unit Report", systemImage: "doc.text")
        }
    }

    // MARK: Small UI Helpers

    private func edgeRow(_ name: String, _ side: ScanBackEdgeSideResult) -> some View {
        LabeledContent(name) {
            if let dots = side.missingDots {
                Text("\(dots) \(dots == 1 ? "dot" : "dots") missing (\(side.confidence.title.lowercased()))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(dots > 0 ? .orange : .primary)
            } else {
                Text("Unmeasurable")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .help(side.note)
    }

    private func confidenceBadge(_ confidence: ScanBackConfidence) -> some View {
        Text("Confidence: \(confidence.title)")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(confidenceColor(confidence).opacity(0.18), in: Capsule())
            .foregroundStyle(confidenceColor(confidence))
    }

    private func confidenceColor(_ confidence: ScanBackConfidence) -> Color {
        switch confidence {
        case .high: return .green
        case .medium: return .blue
        case .low: return .orange
        case .unavailable: return .red
        }
    }

    private func codeOutcomeSymbol(_ outcome: ScanBackCodeComparison.Outcome) -> String {
        switch outcome {
        case .matched: return "checkmark.circle.fill"
        case .payloadMismatch: return "xmark.octagon.fill"
        case .notDecoded: return "exclamationmark.triangle.fill"
        case .unexpectedExtra: return "questionmark.circle.fill"
        }
    }

    private func codeOutcomeColor(_ outcome: ScanBackCodeComparison.Outcome) -> Color {
        switch outcome {
        case .matched: return .green
        case .payloadMismatch: return .red
        case .notDecoded: return .orange
        case .unexpectedExtra: return .blue
        }
    }

    private func previewScale(for bitmap: Bitmap, maxWidth: CGFloat) -> CGFloat {
        let w = CGFloat(max(1, bitmap.width))
        let h = CGFloat(max(1, bitmap.height))
        return min(maxWidth / w, 64.0 / h, 2.0)
    }

    private func openPhotoPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Printed Strip Photo"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .tiff, .bmp, .gif]
        if panel.runModal() == .OK, let url = panel.url {
            vm.loadPhoto(from: url)
        }
    }

    private func openReferencePanel() {
        let panel = NSOpenPanel()
        panel.title = "Load Exported Reference Target"
        panel.prompt = "Load"
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json, .png, .bmp, .tiff, .gif]
        if panel.runModal() == .OK, let url = panel.url {
            vm.loadReferenceTarget(from: url, profile: app.profile)
        }
    }
}

// MARK: - Interactive Photo Canvas with Draggable 4-Corner Manual Fallback

private struct ScanBackPhotoCanvas: View {
    let image: CGImage
    let mode: ScanBackViewModel.CornerMode
    let detectedQuad: ScanBackQuad?
    @Binding var manualQuad: ScanBackQuad
    let referenceFound: Bool
    let onManualCommit: () -> Void

    var body: some View {
        GeometryReader { geo in
            let fitted = aspectFitRect(imageWidth: CGFloat(image.width), imageHeight: CGFloat(image.height), in: geo.size)
            ZStack(alignment: .topLeading) {
                Image(nsImage: NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)))
                    .resizable()
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: fitted.midX, y: fitted.midY)

                if mode == .manual {
                    quadOutline(manualQuad, in: fitted, color: .accentColor, dashed: false)
                    cornerHandle(label: "TL", point: $manualQuad.topLeft, in: fitted)
                    cornerHandle(label: "TR", point: $manualQuad.topRight, in: fitted)
                    cornerHandle(label: "BR", point: $manualQuad.bottomRight, in: fitted)
                    cornerHandle(label: "BL", point: $manualQuad.bottomLeft, in: fitted)
                } else if let quad = detectedQuad {
                    quadOutline(quad, in: fitted, color: referenceFound ? .green : .orange, dashed: true)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func quadOutline(_ quad: ScanBackQuad, in rect: CGRect, color: Color, dashed: Bool) -> some View {
        Path { path in
            let pts = quad.corners.map { CGPoint(x: rect.minX + CGFloat($0.x) * rect.width, y: rect.minY + CGFloat($0.y) * rect.height) }
            path.move(to: pts[0])
            path.addLine(to: pts[1])
            path.addLine(to: pts[2])
            path.addLine(to: pts[3])
            path.closeSubpath()
        }
        .stroke(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [6, 4] : []))
        .allowsHitTesting(false)
    }

    private func cornerHandle(label: String, point: Binding<ScanBackPoint>, in rect: CGRect) -> some View {
        let pos = CGPoint(
            x: rect.minX + CGFloat(point.wrappedValue.x) * rect.width,
            y: rect.minY + CGFloat(point.wrappedValue.y) * rect.height
        )
        return Text(label)
            .font(.system(size: 9, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(Color.accentColor, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
            .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            .position(pos)
            .accessibilityLabel("Corner \(label)")
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard rect.width > 1, rect.height > 1 else { return }
                        let nx = Double((value.location.x - rect.minX) / rect.width)
                        let ny = Double((value.location.y - rect.minY) / rect.height)
                        point.wrappedValue = ScanBackPoint(x: nx, y: ny).clamped()
                    }
                    .onEnded { _ in
                        onManualCommit()
                    }
            )
    }

    private func aspectFitRect(imageWidth: CGFloat, imageHeight: CGFloat, in container: CGSize) -> CGRect {
        let pad: CGFloat = 12
        let availW = max(1, container.width - 2 * pad)
        let availH = max(1, container.height - 2 * pad)
        let scale = min(availW / max(1, imageWidth), availH / max(1, imageHeight))
        let w = imageWidth * scale
        let h = imageHeight * scale
        return CGRect(x: (container.width - w) * 0.5, y: (container.height - h) * 0.5, width: w, height: h)
    }
}

// MARK: - Compact Entry Point for Printer Workspace

struct ScanBackPrinterSection: View {
    @EnvironmentObject var m: AppModel
    @State private var showScanBack = false
    @State private var stagedNotice = false

    var body: some View {
        GroupBox {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Check a printed strip from a local photo")
                        .font(.callout.weight(.medium))
                    Text("Stage the 55 mm Guided Reference Strip for approval, then import a local photo to measure edge clipping, contrast, and QR reads. Never writes uncalibrated density to hardware.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if stagedNotice {
                        Text("Staged 55 mm Guided Reference Strip in Queue for approval.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Button {
                        showScanBack = true
                    } label: {
                        Label("Open Scan Back…", systemImage: "doc.viewfinder")
                    }
                    Button("Stage Reference Strip") {
                        m.stageScanBackReferenceStrip()
                        stagedNotice = true
                    }
                    .controlSize(.small)
                    .help("Add the 55 mm Guided Reference Strip to Queue for normal approval before printing")
                }
            }
            .padding(4)
        } label: {
            Label("Scan Back", systemImage: "doc.viewfinder")
        }
        .sheet(isPresented: $showScanBack) {
            ScanBackView(app: m, initialSource: .guidedStrip)
        }
    }
}
#endif
