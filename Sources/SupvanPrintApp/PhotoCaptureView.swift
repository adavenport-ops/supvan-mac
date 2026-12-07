#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI
import UniformTypeIdentifiers

/// Dedicated Photo / Scan / PDF capture view with user-selected source crop,
/// sheet segmentation, side-by-side source crops for ambiguous OCR text,
/// verbatim barcode payload re-encoding, and explicit staging confirmation.
struct PhotoCaptureView: View {
    @ObservedObject var model: CaptureImportModel
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var isRenderingBatch = false
    @State private var confirmError: String?
    @State private var dropping = false

    var body: some View {
        HSplitView {
            sourcePane
                .frame(minWidth: 340, idealWidth: 420)
            reviewPane
                .frame(minWidth: 400, idealWidth: 480)
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            guard let provider = providers.first else { return false }
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                Task { @MainActor in model.loadFile(url: url) }
            }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(.tint, lineWidth: 3)
                    .padding(4)
            }
        }
        .onChange(of: model.artworkMode) { _, _ in model.refreshPreparedArtwork() }
        .onChange(of: model.artworkHeightMM) { _, _ in model.refreshPreparedArtwork() }
        .onChange(of: model.artworkThreshold) { _, _ in model.refreshPreparedArtwork() }
    }

    // MARK: - Left Pane: Source Image / PDF, Sheet Segmentation & Interactive Crop

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    openCaptureFilePanel()
                } label: {
                    Label("Choose Photo or PDF…", systemImage: "doc.viewfinder")
                }
                Button {
                    model.pasteImageFromPasteboard()
                } label: {
                    Label("Paste Image", systemImage: "doc.on.clipboard")
                }
                Spacer()
                if model.pageImage != nil {
                    Menu {
                        Button("Auto-Detect Labels") { model.segmentCurrentPage(mode: .automatic) }
                        Divider()
                        Button("2 × 2 Label Grid") { model.segmentCurrentPage(mode: .grid(rows: 2, columns: 2)) }
                        Button("2 × 4 Label Grid") { model.segmentCurrentPage(mode: .grid(rows: 2, columns: 4)) }
                        Button("3 × 5 Label Grid") { model.segmentCurrentPage(mode: .grid(rows: 3, columns: 5)) }
                        Divider()
                        Button("Clear Segments & Full Page") { model.clearSheetSegmentation() }
                    } label: {
                        Label("Sheet", systemImage: "square.grid.2x2")
                    }
                    .fixedSize()
                    .help("Segment a multi-label scan or PDF page into selectable crop regions")
                }
            }

            if let source = model.source, source.pageCount > 1 {
                HStack(spacing: 8) {
                    Text(source.displayName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        model.selectPage(model.pageIndex - 1)
                    } label: {
                        Image(systemName: "chevron.left")
                    }
                    .disabled(model.pageIndex == 0)
                    .accessibilityLabel("Previous PDF page")
                    Text("Page \(model.pageIndex + 1) of \(source.pageCount)")
                        .font(.caption.monospacedDigit())
                    Button {
                        model.selectPage(model.pageIndex + 1)
                    } label: {
                        Image(systemName: "chevron.right")
                    }
                    .disabled(model.pageIndex >= source.pageCount - 1)
                    .accessibilityLabel("Next PDF page")
                }
                .controlSize(.small)
            }

            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                if let nsImage = model.pagePreviewImage {
                    InteractiveCropCanvas(
                        image: nsImage,
                        crop: $model.crop,
                        segments: model.segments,
                        selectedSegmentID: model.selectedSegmentID,
                        onSelectSegment: { model.selectSegment($0) },
                        onCropCommitted: { model.updateCrop($0, reanalyze: true) }
                    )
                    .padding(10)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: "camera.viewfinder")
                            .font(.system(size: 34))
                            .foregroundStyle(.secondary)
                        Text("Drop a photo, scan or PDF here")
                            .font(.headline)
                        Text("Or choose a local file, paste a screenshot, or use Edit → Import from iPhone (Continuity Camera). Everything runs on-device.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 290)
                    }
                    .padding(20)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !model.segments.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Detected sheet regions (\(model.segments.count)) — click to crop:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.segments) { segment in
                                Button(segment.title) {
                                    model.selectSegment(segment)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .tint(model.selectedSegmentID == segment.id ? .accentColor : nil)
                            }
                        }
                    }
                }
            }

            if let cg = model.pageImage {
                let px = model.crop.pixelRect(width: cg.width, height: cg.height)
                HStack(spacing: 8) {
                    Text("Crop: \(px.width) × \(px.height) px · Original preserved")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !model.crop.isFullImage {
                        Button("Reset Crop") { model.resetCrop() }
                            .controlSize(.small)
                    }
                    Button {
                        model.analyzeCurrentCrop()
                    } label: {
                        Label("Re-scan Crop", systemImage: "viewfinder")
                    }
                    .controlSize(.small)
                    .disabled(model.isAnalyzing)
                }
            }
        }
        .padding(14)
    }

    // MARK: - Right Pane: Vision OCR/Barcode Review, Artwork Crop or OCR Lines Batch

    private var reviewPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Picker("Capture output", selection: $model.photoOutputMode) {
                    ForEach(PhotoCaptureOutputMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Capture output mode")
                Spacer()
                if model.isAnalyzing {
                    ProgressView().controlSize(.small)
                    Text("Scanning on-device…").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if let analysisError = model.analysisError {
                ProblemBar(problems: [analysisError])
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }

            switch model.photoOutputMode {
            case .nativeFields:
                nativeFieldsSection
            case .artworkCrop:
                artworkCropSection
            case .linesBatch:
                ocrLinesBatchSection
            }
        }
    }

    // MARK: - Native Fields (OCR + Verbatim Barcodes + Source Crops for Ambiguous Text)

    private var nativeFieldsSection: some View {
        let proof = model.draft.hasContent ? model.nativeProof() : nil
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !model.barcodes.isEmpty {
                        detectedBarcodesSection
                        Divider()
                    }
                    if !model.textBlocks.isEmpty {
                        recognisedTextSection
                        Divider()
                    }
                    editableNativeFieldsForm
                    nativePreviewBox(proof)
                }
                .padding(14)
            }

            if let confirmError {
                ProblemBar(problems: [confirmError])
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            Divider()
            HStack(spacing: 8) {
                Text("Stages only · never auto-prints")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
                Button("Open in Designer") {
                    confirmError = nil
                    do {
                        try model.confirmOpenInDesigner(app)
                        dismiss()
                    } catch {
                        confirmError = error.localizedDescription
                    }
                }
                .fixedSize()
                .disabled(!model.draft.hasContent || model.isAnalyzing)

                Button("Add to Queue") {
                    confirmError = nil
                    do {
                        _ = try model.confirmStageNativeLabel(into: app)
                        app.workspacePage = .queue
                        dismiss()
                    } catch {
                        confirmError = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .fixedSize()
                .disabled(!canStageNative(proof))
            }
            .padding(12)
        }
    }

    private func canStageNative(_ proof: Result<CaptureImportModel.NativeProof, Error>?) -> Bool {
        guard !model.isAnalyzing, case .success = proof else { return false }
        return true
    }

    private var detectedBarcodesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Decoded Barcodes (\(model.barcodes.count))", systemImage: "barcode.viewfinder")
                    .font(.headline)
                Spacer()
                Text("Exact payload preserved")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(model.barcodes) { code in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(code.symbology.displayName)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.quaternary, in: Capsule())
                        if code.rotationDegrees != 0 {
                            Text("Rotated \(code.rotationDegrees)°")
                                .font(.caption.monospacedDigit())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(.quaternary, in: Capsule())
                        }
                        Spacer()
                        Button("Use as QR") {
                            model.useBarcode(code, as: .qr)
                        }
                        .controlSize(.small)
                        if code.supportsNativeCode128 {
                            Button("Use as Code 128") {
                                model.useBarcode(code, as: .code128)
                            }
                            .controlSize(.small)
                        }
                    }
                    Text(code.payload)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(6)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 4))
                }
                .padding(8)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private var recognisedTextSection: some View {
        let ambiguousCount = model.textBlocks.filter(\.isAmbiguous).count
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Recognised Text (\(model.textBlocks.count))", systemImage: "text.viewfinder")
                    .font(.headline)
                Spacer()
                Toggle("Show all crops", isOn: $model.showAllTextCrops)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                Button("Fill Fields") {
                    model.syncDraftFromCorrectedBlocks()
                }
                .controlSize(.small)
                .help("Fill Title and Subtitle from your reviewed text lines")
            }
            if ambiguousCount > 0 {
                Label("\(ambiguousCount) ambiguous \(ambiguousCount == 1 ? "line shows" : "lines show") the source crop beside the text for verification.",
                      systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            ForEach(model.textBlocks) { block in
                textBlockReviewRow(block)
            }
        }
    }

    private func textBlockReviewRow(_ block: CapturedTextBlock) -> some View {
        let showCrop = block.isAmbiguous || model.showAllTextCrops
        let textBinding = Binding<String>(
            get: { model.correctedText(for: block) },
            set: { model.setCorrectedText($0, for: block.id) }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                if showCrop, let snippet = model.textBlockCrops[block.id] {
                    Image(nsImage: snippet)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 140, maxHeight: 38)
                        .padding(2)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 4))
                        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(block.isAmbiguous ? Color.orange.opacity(0.8) : Color.secondary.opacity(0.3)))
                        .accessibilityLabel("Source image crop for recognised text")
                }
                TextField("Recognised text", text: textBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout.monospaced())
                Button("Title") { model.applyBlockAsTitle(block) }
                    .controlSize(.small)
                    .help("Use this line as the label title")
                Button("Sub") { model.applyBlockAsSubtitle(block) }
                    .controlSize(.small)
                    .help("Use this line as the label subtitle")
            }
            if let reason = block.ambiguityReason {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(reason)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.caption2)
            }
            if !block.alternateCandidates.isEmpty {
                HStack(spacing: 6) {
                    Text("Alternates:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    ForEach(block.alternateCandidates, id: \.self) { candidate in
                        Button(candidate) {
                            model.applyCandidate(candidate, for: block.id)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }
        }
        .padding(8)
        .background(block.isAmbiguous ? Color.orange.opacity(0.08) : Color.secondary.opacity(0.06),
                    in: RoundedRectangle(cornerRadius: 6))
    }

    private var editableNativeFieldsForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Editable Native Label Fields").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Title")
                    TextField("Title", text: $model.draft.title)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Subtitle")
                    TextField("Optional subtitle", text: $model.draft.subtitle)
                        .textFieldStyle(.roundedBorder)
                }
                GridRow {
                    Text("Barcode")
                    HStack(spacing: 8) {
                        Picker("Barcode kind", selection: $model.draft.barcodeKind) {
                            ForEach(CaptureBarcodeKind.allCases, id: \.self) { kind in
                                Text(kind.title).tag(kind)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 230)
                    }
                }
                if model.draft.barcodeKind != .none {
                    GridRow {
                        Text("Payload")
                        TextField("Exact barcode payload", text: $model.draft.barcodePayload)
                            .textFieldStyle(.roundedBorder)
                            .font(.callout.monospaced())
                            .accessibilityLabel("Exact barcode payload")
                    }
                }
                GridRow {
                    Text("Style")
                    HStack(spacing: 12) {
                        Picker("Typeface", selection: $model.draft.typeface) {
                            ForEach(FontFamily.allCases) { family in
                                Text(family.title).tag(family)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 175)
                        Toggle("Border", isOn: $model.draft.framed)
                            .toggleStyle(.checkbox)
                    }
                }
                GridRow {
                    Text("Length")
                    HStack(spacing: 10) {
                        Toggle("Custom mm", isOn: $model.useCustomLength)
                            .toggleStyle(.checkbox)
                        if model.useCustomLength {
                            Stepper("\(model.customLengthMM) mm", value: $model.customLengthMM, in: 15...Template.maximumLengthMM)
                                .monospacedDigit()
                                .fixedSize()
                        } else {
                            Text("Automatic").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func nativePreviewBox(_ proof: Result<CaptureImportModel.NativeProof, Error>?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("True-Dot Label Proof").font(.headline)
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                switch proof {
                case .none:
                    Text("Choose a photo or type into the editable fields above to preview exact printer dots.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                case .failure(let error):
                    ProblemBar(problems: [error.localizedDescription]).padding(8)
                case .success(let p):
                    GeometryReader { g in
                        let scale = min(2.5, (g.size.width - 16) / CGFloat(max(1, p.page.width)),
                                        (g.size.height - 16) / CGFloat(max(1, p.page.height)))
                        DotsImage(bitmap: p.page, printed: p.printed, pointsPerDot: max(0.25, scale))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .accessibilityLabel("True-dot preview of captured label, \(p.template.lengthMM) millimetres")
                    }
                }
            }
            .frame(height: 112)

            if case .success(let p) = proof {
                Text("\(p.template.lengthMM) mm · \(p.page.width) × \(p.page.height) dots")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                if !p.warnings.isEmpty {
                    ProblemBar(problems: p.warnings)
                }
            }
        }
    }

    // MARK: - Prepared Artwork Crop Section

    private var artworkCropSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Prepare Cropped Artwork for Tape").font(.headline)
                HStack {
                    Picker("Rendering", selection: $model.artworkMode) {
                        Text("Illustration").tag(ArtworkMode.illustration)
                        Text("Photo").tag(ArtworkMode.photo)
                        Text("Silhouette").tag(ArtworkMode.silhouette)
                    }
                    .pickerStyle(.segmented)
                    Stepper("Height \(model.artworkHeightMM) mm", value: $model.artworkHeightMM, in: 1...12)
                        .fixedSize()
                }
                if model.artworkMode == .illustration || model.artworkMode == .silhouette {
                    HStack {
                        Text(model.artworkMode == .silhouette ? "Outline threshold" : "Ink threshold")
                        Slider(value: Binding(
                            get: { Double(model.artworkThreshold) },
                            set: { model.artworkThreshold = Int($0.rounded()) }
                        ), in: 1...254)
                        Text("\(model.artworkThreshold)").monospacedDigit().frame(width: 30, alignment: .trailing)
                    }
                } else {
                    Text("Grey tones are dithered into 1-bit patterns; original image is unchanged.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(nsColor: .underPageBackgroundColor))
                    if let err = model.artworkError {
                        ProblemBar(problems: [err]).padding()
                    } else if let dots = model.preparedArtwork {
                        let layout = LabelLayout(labelLengthMM: LabelLayout.lengthMM(forWidth: dots.width), profile: model.profile)
                        let page = layout.page(for: dots)
                        GeometryReader { g in
                            let zoom = min((g.size.width - 20) / CGFloat(max(1, page.width)),
                                           (g.size.height - 20) / CGFloat(max(1, page.height)), 3)
                            DotsImage(bitmap: page, printed: try? layout.printedDots(for: dots), pointsPerDot: max(0.25, zoom))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        Text("Load an image or PDF page and adjust the crop on the left.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .frame(height: 150)

                if let dots = model.preparedArtwork {
                    Text("\(dots.width) × \(dots.height) dots · \(LabelLayout.lengthMM(forWidth: dots.width)) mm label")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)

            Spacer()
            if let confirmError {
                ProblemBar(problems: [confirmError]).padding(.horizontal, 14)
            }
            Divider()
            HStack {
                Text("Stages prepared 1-bit dots · Original untouched")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add Artwork to Queue") {
                    confirmError = nil
                    do {
                        _ = try model.confirmStageArtworkCrop(into: app)
                        app.workspacePage = .queue
                        dismiss()
                    } catch {
                        confirmError = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.preparedArtwork == nil || app.busy)
            }
            .padding(12)
        }
    }

    // MARK: - OCR Lines → Shared BatchRowsView

    private var ocrLinesBatchSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text("Target template:")
                    .font(.callout)
                Picker("Target template", selection: Binding(
                    get: { model.selectedTemplateID },
                    set: { model.selectTemplate($0) }
                )) {
                    ForEach(model.templateChoices) { choice in
                        Text(choice.name).tag(choice.id)
                    }
                }
                .labelsHidden()
                Spacer()
                Text("\(model.reviewedOCRLines.count) reviewed \(model.reviewedOCRLines.count == 1 ? "line" : "lines")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            Divider()

            if let review = model.ocrBatchReview {
                BatchRowsView(initial: review, profile: model.profile, gapMM: model.gapMM, isRendering: $isRenderingBatch) { labels in
                    app.add(rendered: labels, requiredTape: review.template.tapeHint)
                    app.workspacePage = .queue
                }
                .id(model.ocrBatchReviewID)
            } else {
                VStack(spacing: 8) {
                    Spacer()
                    Text(model.ocrBatchError ?? "Recognise text from a list photo first, then review each line here.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                Divider()
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
            }
        }
    }

    private func openCaptureFilePanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose Photo, Scan or PDF"
        panel.prompt = "Open"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .jpeg, .heic, .heif, .tiff, .bmp, .gif, .pdf]
        if !app.lastFolder.isEmpty { panel.directoryURL = URL(fileURLWithPath: app.lastFolder) }
        if panel.runModal() == .OK, let url = panel.url {
            app.lastFolder = url.deletingLastPathComponent().path
            model.loadFile(url: url)
        }
    }
}

/// Interactive drag-and-handle crop overlay on the source image or PDF page.
private struct InteractiveCropCanvas: View {
    let image: NSImage
    @Binding var crop: NormalizedCropRect
    let segments: [LabelSheetSegment]
    let selectedSegmentID: String?
    let onSelectSegment: (LabelSheetSegment) -> Void
    let onCropCommitted: (NormalizedCropRect) -> Void

    @State private var dragStartCrop: NormalizedCropRect?

    var body: some View {
        GeometryReader { geo in
            let imageAspect = max(0.05, image.size.width / max(1, image.size.height))
            let fitSize = aspectFit(aspect: imageAspect, in: geo.size)
            let originX = (geo.size.width - fitSize.width) / 2
            let originY = (geo.size.height - fitSize.height) / 2
            let cropRect = CGRect(
                x: CGFloat(crop.x) * fitSize.width,
                y: CGFloat(crop.y) * fitSize.height,
                width: CGFloat(crop.width) * fitSize.width,
                height: CGFloat(crop.height) * fitSize.height
            )

            ZStack(alignment: .topLeading) {
                Image(nsImage: image)
                    .resizable()
                    .frame(width: fitSize.width, height: fitSize.height)

                // Draw detected sheet segments as subtle clickable boxes.
                ForEach(segments) { segment in
                    let segRect = CGRect(
                        x: CGFloat(segment.crop.x) * fitSize.width,
                        y: CGFloat(segment.crop.y) * fitSize.height,
                        width: CGFloat(segment.crop.width) * fitSize.width,
                        height: CGFloat(segment.crop.height) * fitSize.height
                    )
                    let active = segment.id == selectedSegmentID
                    Rectangle()
                        .strokeBorder(active ? Color.accentColor : Color.blue.opacity(0.6),
                                      style: StrokeStyle(lineWidth: active ? 2 : 1, dash: active ? [] : [4, 3]))
                        .background(Color.blue.opacity(active ? 0.08 : 0.02))
                        .frame(width: max(8, segRect.width), height: max(8, segRect.height))
                        .position(x: segRect.midX, y: segRect.midY)
                        .onTapGesture { onSelectSegment(segment) }
                }

                // Dim outside the user-selected crop rectangle.
                if !crop.isFullImage {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: fitSize))
                        path.addRect(cropRect)
                    }
                    .fill(Color.black.opacity(0.35), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                }

                // Crop rectangle border + drag-to-move interior.
                Rectangle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(Color.clear)
                    .contentShape(Rectangle())
                    .frame(width: max(12, cropRect.width), height: max(12, cropRect.height))
                    .position(x: cropRect.midX, y: cropRect.midY)
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                let base = dragStartCrop ?? crop
                                if dragStartCrop == nil { dragStartCrop = base }
                                let dx = Double(value.translation.width / max(1, fitSize.width))
                                let dy = Double(value.translation.height / max(1, fitSize.height))
                                let nx = min(max(0, base.x + dx), 1 - base.width)
                                let ny = min(max(0, base.y + dy), 1 - base.height)
                                crop = NormalizedCropRect(x: nx, y: ny, width: base.width, height: base.height)
                            }
                            .onEnded { _ in
                                dragStartCrop = nil
                                onCropCommitted(crop)
                            }
                    )

                // Four corner handles for resizing the crop.
                cropHandle(corner: .topLeft, rect: cropRect, fitSize: fitSize)
                cropHandle(corner: .topRight, rect: cropRect, fitSize: fitSize)
                cropHandle(corner: .bottomLeft, rect: cropRect, fitSize: fitSize)
                cropHandle(corner: .bottomRight, rect: cropRect, fitSize: fitSize)
            }
            .frame(width: fitSize.width, height: fitSize.height)
            .position(x: originX + fitSize.width / 2, y: originY + fitSize.height / 2)
        }
    }

    private enum Corner { case topLeft, topRight, bottomLeft, bottomRight }

    private func cropHandle(corner: Corner, rect: CGRect, fitSize: CGSize) -> some View {
        let pos: CGPoint = {
            switch corner {
            case .topLeft: return CGPoint(x: rect.minX, y: rect.minY)
            case .topRight: return CGPoint(x: rect.maxX, y: rect.minY)
            case .bottomLeft: return CGPoint(x: rect.minX, y: rect.maxY)
            case .bottomRight: return CGPoint(x: rect.maxX, y: rect.maxY)
            }
        }()
        return Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 2))
            .frame(width: 12, height: 12)
            .position(pos)
            .gesture(
                DragGesture()
                    .onChanged { value in
                        let base = dragStartCrop ?? crop
                        if dragStartCrop == nil { dragStartCrop = base }
                        let dx = Double(value.translation.width / max(1, fitSize.width))
                        let dy = Double(value.translation.height / max(1, fitSize.height))
                        var x0 = base.x
                        var y0 = base.y
                        var x1 = base.x + base.width
                        var y1 = base.y + base.height
                        let minSpan = 0.05
                        switch corner {
                        case .topLeft:
                            x0 = min(max(0, x0 + dx), x1 - minSpan)
                            y0 = min(max(0, y0 + dy), y1 - minSpan)
                        case .topRight:
                            x1 = max(min(1, x1 + dx), x0 + minSpan)
                            y0 = min(max(0, y0 + dy), y1 - minSpan)
                        case .bottomLeft:
                            x0 = min(max(0, x0 + dx), x1 - minSpan)
                            y1 = max(min(1, y1 + dy), y0 + minSpan)
                        case .bottomRight:
                            x1 = max(min(1, x1 + dx), x0 + minSpan)
                            y1 = max(min(1, y1 + dy), y0 + minSpan)
                        }
                        crop = NormalizedCropRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).clamped()
                    }
                    .onEnded { _ in
                        dragStartCrop = nil
                        onCropCommitted(crop)
                    }
            )
    }

    private func aspectFit(aspect: CGFloat, in container: CGSize) -> CGSize {
        let w = max(1, container.width)
        let h = max(1, container.height)
        if w / h > aspect {
            return CGSize(width: h * aspect, height: h)
        } else {
            return CGSize(width: w, height: w / aspect)
        }
    }
}
#endif
