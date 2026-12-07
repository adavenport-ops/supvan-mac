#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

/// Entry mode for the Local Capture & Import Tray.
enum CaptureTrayTab: String, CaseIterable, Identifiable {
    case photoScan = "Photo / PDF"
    case tablePaste = "Table (TSV)"
    var id: Self { self }
}

/// Output workflow for a captured photo, scan or PDF page.
enum PhotoCaptureOutputMode: String, CaseIterable, Identifiable {
    case nativeFields = "Native Fields"
    case artworkCrop = "Artwork Crop"
    case linesBatch = "Lines to Batch"
    var id: Self { self }
}

/// Target template choice for TSV or OCR-line batch review.
struct CaptureTemplateChoice: Identifiable, Hashable {
    let id: String
    let name: String
    let template: Template
    let values: [String: String]

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// State model for the Local Capture & Import Tray.
/// All OCR, barcode decoding, cropping, PDF rendering and artwork conversion stay
/// 100% on-device. Nothing is queued or printed until an explicit confirmation method is called.
@MainActor
final class CaptureImportModel: ObservableObject {
    @Published var tab: CaptureTrayTab
    @Published var photoOutputMode: PhotoCaptureOutputMode = .nativeFields

    // MARK: - Source & PDF / Sheet State (original files are never mutated)
    @Published private(set) var source: LocalCaptureSource?
    @Published private(set) var pageIndex = 0
    @Published private(set) var pageImage: CGImage?
    @Published private(set) var pagePreviewImage: NSImage?
    @Published var crop: NormalizedCropRect = .full
    @Published private(set) var segments: [LabelSheetSegment] = []
    @Published private(set) var selectedSegmentID: String?
    @Published private(set) var sheetMode: LocalCaptureSheetMode = .automatic

    // MARK: - On-Device Vision OCR & Barcode Results
    @Published private(set) var isAnalyzing = false
    @Published private(set) var analysisError: String?
    @Published private(set) var textBlocks: [CapturedTextBlock] = []
    @Published var editedBlockTexts: [UUID: String] = [:]
    @Published private(set) var barcodes: [CapturedBarcode] = []
    @Published private(set) var textBlockCrops: [UUID: NSImage] = [:]
    @Published var showAllTextCrops = false

    // MARK: - Editable Native Label Fields
    @Published var draft = CaptureLabelDraft()
    @Published var useCustomLength = false {
        didSet {
            draft.lengthMM = useCustomLength ? customLengthMM : nil
        }
    }
    @Published var customLengthMM = 50 {
        didSet {
            if useCustomLength { draft.lengthMM = customLengthMM }
        }
    }
    @Published var showScanWarnings = true

    // MARK: - Prepared Artwork Crop Settings
    @Published var artworkMode: ArtworkMode = .illustration
    @Published var artworkHeightMM = 11
    @Published var artworkThreshold = 144
    @Published private(set) var preparedArtwork: Bitmap?
    @Published private(set) var artworkError: String?

    // MARK: - TSV & OCR-Lines Batch Review (reuses BatchReviewModel & BatchRowsView)
    @Published var rawTSVText = ""
    @Published private(set) var tsvError: String?
    @Published private(set) var tsvReview: BatchReviewModel?
    @Published private(set) var tsvReviewID = UUID()

    @Published private(set) var ocrBatchReview: BatchReviewModel?
    @Published private(set) var ocrBatchError: String?
    @Published private(set) var ocrBatchReviewID = UUID()

    @Published var selectedTemplateID: String
    let templateChoices: [CaptureTemplateChoice]
    let profile: ProtocolProfile
    let defaultCopies: Int
    let gapMM: Int
    let dateContext: LabelDateContext
    private let preferences: UserDefaults

    private var analyzeTask: Task<Void, Never>?

    init(initialTab: CaptureTrayTab = .photoScan,
         templateChoices: [CaptureTemplateChoice],
         selectedTemplateID: String? = nil,
         profile: ProtocolProfile = .eSeries,
         defaultCopies: Int = 1,
         gapMM: Int = 0,
         dateContext: LabelDateContext = .init(),
         preferences: UserDefaults = .standard) {
        self.tab = initialTab
        self.templateChoices = templateChoices
        self.selectedTemplateID = selectedTemplateID ?? templateChoices.first?.id ?? "current"
        self.profile = profile
        self.defaultCopies = defaultCopies
        self.gapMM = gapMM
        self.dateContext = dateContext
        self.preferences = preferences
    }

    static func templateChoices(from app: AppModel) -> [CaptureTemplateChoice] {
        var choices: [CaptureTemplateChoice] = []
        let currentTemplate = app.designer.template
        let currentID = app.designer.fileURL?.standardizedFileURL.path
            ?? StarterTemplates.all.first { $0.template == currentTemplate }?.id
            ?? app.designer.documentID.uuidString
        choices.append(CaptureTemplateChoice(
            id: currentID,
            name: "Current Designer · \(currentTemplate.name)",
            template: currentTemplate,
            values: app.designer.values
        ))
        for starter in StarterTemplates.all where starter.id != currentID {
            choices.append(CaptureTemplateChoice(
                id: starter.id,
                name: starter.template.name,
                template: starter.template,
                values: starter.template.sample ?? [:]
            ))
        }
        return choices
    }

    var selectedTemplateChoice: CaptureTemplateChoice? {
        templateChoices.first { $0.id == selectedTemplateID } ?? templateChoices.first
    }

    // MARK: - Loading Local Files, PDFs & Images (read-only on originals)

    func loadFile(url: URL) {
        do {
            let loaded = try LocalCaptureSource(url: url)
            installSource(loaded)
        } catch {
            analysisError = error.localizedDescription
        }
    }

    func loadImage(_ cgImage: CGImage, displayName: String = "Captured Image") {
        do {
            let loaded = try LocalCaptureSource(cgImage: cgImage, displayName: displayName)
            installSource(loaded)
        } catch {
            analysisError = error.localizedDescription
        }
    }

    func loadImageData(_ data: Data, displayName: String = "Pasted Image") {
        do {
            let loaded = try LocalCaptureSource(imageData: data, displayName: displayName)
            installSource(loaded)
        } catch {
            analysisError = error.localizedDescription
        }
    }

    @discardableResult
    func pasteImageFromPasteboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type) {
                loadImageData(data, displayName: "Pasted Image")
                return analysisError == nil
            }
        }
        if let image = NSImage(pasteboard: pasteboard),
           let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            loadImage(cgImage, displayName: "Pasted Image")
            return analysisError == nil
        }
        analysisError = "No image found on the clipboard."
        return false
    }

    private func installSource(_ loaded: LocalCaptureSource) {
        analyzeTask?.cancel()
        source = loaded
        pageIndex = 0
        crop = .full
        selectedSegmentID = nil
        sheetMode = .automatic
        analysisError = nil
        renderCurrentPageAndAnalyze()
    }

    func selectPage(_ index: Int) {
        guard let source, index >= 0, index < source.pageCount, index != pageIndex else { return }
        pageIndex = index
        crop = .full
        selectedSegmentID = nil
        renderCurrentPageAndAnalyze()
    }

    func segmentCurrentPage(mode: LocalCaptureSheetMode) {
        guard let pageImage else { return }
        sheetMode = mode
        segments = LocalCaptureAnalyzer.segmentSheet(pageImage, pageIndex: pageIndex, mode: mode)
        selectedSegmentID = nil
    }

    func clearSheetSegmentation() {
        segments = []
        selectedSegmentID = nil
        crop = .full
        analyzeCurrentCrop()
    }

    func selectSegment(_ segment: LabelSheetSegment) {
        selectedSegmentID = segment.id
        crop = segment.crop
        analyzeCurrentCrop()
    }

    func resetCrop() {
        selectedSegmentID = nil
        crop = .full
        analyzeCurrentCrop()
    }

    func updateCrop(_ newCrop: NormalizedCropRect, reanalyze: Bool = true) {
        crop = newCrop.clamped()
        selectedSegmentID = nil
        refreshPreparedArtwork()
        if reanalyze { analyzeCurrentCrop() }
    }

    private func renderCurrentPageAndAnalyze() {
        guard let source else { return }
        do {
            let rendered = try source.renderPage(index: pageIndex)
            pageImage = rendered
            pagePreviewImage = NSImage(cgImage: rendered, size: NSSize(width: rendered.width, height: rendered.height))
            // Auto-detect distinct label islands on PDF pages; for standalone photos the user
            // can still invoke Sheet -> Auto-Detect Labels or a uniform grid on demand.
            if source.isPDF {
                let detected = LocalCaptureAnalyzer.segmentSheet(rendered, pageIndex: pageIndex, mode: .automatic)
                segments = detected.count > 1 ? detected : []
            } else {
                segments = []
            }
            analyzeCurrentCrop()
        } catch {
            pageImage = nil
            pagePreviewImage = nil
            segments = []
            analysisError = error.localizedDescription
        }
    }

    /// Synchronous analysis entry point for deterministic tests and direct triggers.
    func analyzeCurrentCropSynchronously() {
        guard let pageImage else { return }
        analyzeTask?.cancel()
        isAnalyzing = false
        analysisError = nil
        do {
            let result = try LocalCaptureAnalyzer.analyze(pageImage, crop: crop)
            applyAnalysis(result)
        } catch {
            analysisError = error.localizedDescription
        }
    }

    func analyzeCurrentCrop() {
        guard let pageImage else { return }
        let requestedCrop = crop
        analyzeTask?.cancel()
        isAnalyzing = true
        analysisError = nil
        analyzeTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try LocalCaptureAnalyzer.analyze(pageImage, crop: requestedCrop) }
            }.value
            guard !Task.isCancelled else { return }
            isAnalyzing = false
            switch result {
            case .success(let analysis):
                applyAnalysis(analysis)
            case .failure(let error):
                analysisError = error.localizedDescription
            }
        }
    }

    private func applyAnalysis(_ analysis: LocalCaptureAnalysis) {
        textBlocks = analysis.textBlocks
        barcodes = analysis.barcodes
        var edits: [UUID: String] = [:]
        var crops: [UUID: NSImage] = [:]
        for block in analysis.textBlocks {
            edits[block.id] = block.text
            if let cg = analysis.textBlockCrops[block.id] {
                crops[block.id] = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
            }
        }
        editedBlockTexts = edits
        textBlockCrops = crops
        draft = analysis.suggestedDraft
        useCustomLength = false
        refreshPreparedArtwork()
        rebuildOCRBatchReview()
    }

    // MARK: - Explicit User Corrections (OCR & Barcodes)

    func correctedText(for block: CapturedTextBlock) -> String {
        editedBlockTexts[block.id] ?? block.text
    }

    func setCorrectedText(_ text: String, for blockID: UUID) {
        editedBlockTexts[blockID] = text
        rebuildOCRBatchReview()
    }

    func applyCandidate(_ candidate: String, for blockID: UUID) {
        editedBlockTexts[blockID] = candidate
        if let firstBlock = textBlocks.first, firstBlock.id == blockID {
            draft.title = candidate
        }
        rebuildOCRBatchReview()
    }

    func applyBlockAsTitle(_ block: CapturedTextBlock) {
        draft.title = correctedText(for: block)
    }

    func applyBlockAsSubtitle(_ block: CapturedTextBlock) {
        draft.subtitle = correctedText(for: block)
    }

    /// Copy the exact barcode payload verbatim into the editable draft.
    func useBarcode(_ barcode: CapturedBarcode, as kind: CaptureBarcodeKind? = nil) {
        draft.barcodePayload = barcode.payload
        draft.barcodeKind = kind ?? barcode.recommendedNativeKind
    }

    /// Populate title/subtitle from the user's currently corrected OCR lines.
    func syncDraftFromCorrectedBlocks() {
        let updatedBlocks = textBlocks.map { block in
            CapturedTextBlock(id: block.id, text: correctedText(for: block),
                              confidence: block.confidence, boundingBox: block.boundingBox,
                              candidates: block.candidates)
        }
        let suggested = CaptureLabelDraft.suggested(textBlocks: updatedBlocks, barcodes: barcodes)
        draft.title = suggested.title
        draft.subtitle = suggested.subtitle
    }

    // MARK: - Native Preview & Artwork Crop Preparation

    struct NativeProof {
        let template: Template
        let render: RenderResult
        let page: Bitmap
        let printed: Bitmap?
        let warnings: [String]
    }

    func nativeProof() -> Result<NativeProof, Error> {
        Result {
            let template = try draft.buildTemplate(profile: profile)
            let render = try Renderer.render(template, dateContext: dateContext)
            let layout = LabelLayout(labelLengthMM: template.lengthMM, profile: profile)
            let page = layout.page(for: render.bitmap)
            let printed = try? layout.printedDots(for: render.bitmap)
            let warnings = render.warnings + layout.warnings(for: render.bitmap)
            return NativeProof(template: template, render: render, page: page, printed: printed, warnings: warnings)
        }
    }

    func refreshPreparedArtwork() {
        guard let pageImage else {
            preparedArtwork = nil
            artworkError = nil
            return
        }
        do {
            let cropped = try LocalCaptureAnalyzer.crop(pageImage, to: crop)
            let raw = try ArtworkPreparer.prepare(
                cgImage: cropped,
                heightDots: artworkHeightMM * dotsPerMM,
                mode: artworkMode,
                threshold: artworkMode == .photo ? 144 : UInt8(clamping: artworkThreshold)
            )
            preparedArtwork = raw.width < 5 * dotsPerMM
                ? raw.centred(onWidth: 5 * dotsPerMM, height: raw.height)
                : raw
            artworkError = nil
        } catch {
            preparedArtwork = nil
            artworkError = error.localizedDescription
        }
    }

    // MARK: - OCR Lines → Shared BatchReviewModel

    var reviewedOCRLines: [String] {
        textBlocks.map { correctedText(for: $0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func rebuildOCRBatchReview() {
        guard let choice = selectedTemplateChoice else {
            ocrBatchReview = nil
            ocrBatchError = "Choose a template first."
            return
        }
        let lines = reviewedOCRLines
        guard !lines.isEmpty else {
            ocrBatchReview = nil
            ocrBatchError = "No recognised text lines yet. Load a photo or edit lines first."
            return
        }
        do {
            let table = try CapturedTableParser.tableFromLines(lines, columnHeader: "Line")
            var model = BatchReviewModel(
                template: choice.template,
                table: table,
                values: choice.values,
                templateID: "capture-ocr-\(choice.id)",
                dateContext: dateContext,
                defaultCopies: defaultCopies,
                preferences: preferences
            )
            // Bind the first template field to column 0 automatically if unresolved.
            if let firstField = choice.template.fields.first, model.mapping.bindings[firstField] == nil {
                model.bind(firstField, to: .column(0))
            }
            ocrBatchReview = model
            ocrBatchError = nil
            ocrBatchReviewID = UUID()
        } catch {
            ocrBatchReview = nil
            ocrBatchError = error.localizedDescription
        }
    }

    // MARK: - TSV Table Paste → Shared BatchReviewModel

    func pasteTSVFromPasteboard(_ pasteboard: NSPasteboard = .general) {
        let clip = pasteboard.string(forType: .string) ?? ""
        parseTSV(clip)
    }

    func parseTSV(_ text: String) {
        rawTSVText = text
        rebuildTSVReview()
    }

    func rebuildTSVReview() {
        guard let choice = selectedTemplateChoice else {
            tsvReview = nil
            tsvError = "Choose a template first."
            return
        }
        do {
            let table = try CapturedTableParser.parseTSV(rawTSVText)
            tsvReview = BatchReviewModel(
                template: choice.template,
                table: table,
                values: choice.values,
                templateID: choice.id,
                dateContext: dateContext,
                defaultCopies: defaultCopies,
                preferences: preferences
            )
            tsvError = nil
            tsvReviewID = UUID()
        } catch {
            tsvReview = nil
            tsvError = error.localizedDescription
        }
    }

    func selectTemplate(_ id: String) {
        selectedTemplateID = id
        if !rawTSVText.isEmpty { rebuildTSVReview() }
        if !textBlocks.isEmpty { rebuildOCRBatchReview() }
    }

    // MARK: - Explicit Confirmation Actions (only path into Queue or Designer)

    /// Stage the explicitly reviewed native label into `AppModel.queue`. Never prints.
    @discardableResult
    func confirmStageNativeLabel(into app: AppModel) throws -> QueueItem {
        let proof = try nativeProof().get()
        app.add(
            designed: [(name: proof.template.name, bitmap: proof.render.bitmap, warnings: proof.render.warnings, copies: nil)],
            requiredTape: proof.template.tapeHint
        )
        guard let added = app.queue.last else {
            throw LabelError.template("Could not stage the captured label.")
        }
        return added
    }

    /// Open the explicitly reviewed native template in Designer for further editing. Never prints.
    func confirmOpenInDesigner(_ app: AppModel) throws {
        let template = try draft.buildTemplate(profile: profile)
        app.designer.replace(with: template)
        app.workspacePage = .designer
    }

    /// Stage the explicitly reviewed prepared artwork crop into `AppModel.queue`. Never prints.
    @discardableResult
    func confirmStageArtworkCrop(into app: AppModel) throws -> QueueItem {
        refreshPreparedArtwork()
        guard let dots = preparedArtwork else {
            throw LabelError.template(artworkError ?? "Load and crop an image before staging artwork.")
        }
        let stem = (source?.displayName as NSString?)?.deletingPathExtension ?? "captured-crop"
        let pageSuffix = (source?.pageCount ?? 1) > 1 ? "-p\(pageIndex + 1)" : ""
        let name = "\(stem)\(pageSuffix).png"
        app.add(designed: [(name: name, bitmap: dots, warnings: [], copies: nil)], requiredTape: nil)
        guard let added = app.queue.last else {
            throw LabelError.template("Could not stage the cropped artwork.")
        }
        return added
    }
}
#endif
