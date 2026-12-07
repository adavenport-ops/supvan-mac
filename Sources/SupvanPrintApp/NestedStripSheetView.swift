#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

/// Bridges AppModel's pending queue or HouseholdKitPlan into `NestedStrip` with
/// automatic Apple Vision QR/barcode detection and explicit, non-destructive staging
/// back through the normal print/cut queue.
enum MacNestedStripBuilder {
    @MainActor
    static func activeTape(for model: AppModel) -> TapeKind {
        model.tape?.kind ?? model.tapeKind
    }

    @MainActor
    static func remainingContinuousRollMM(for model: AppModel) -> Int? {
        guard model.usageError == nil,
              let printer = model.usagePrinter,
              let roll = model.usageRoll,
              roll.kind == .continuous else { return nil }
        return model.printUsage.remaining(for: roll, printer: printer)
    }

    /// Build `NestedStrip.Item` entries from the currently pending Queue rows.
    /// Imported images (`!item.designed`) are marked `.photo` so they are never scaled
    /// or trimmed. QR and Code 128 symbols are detected via Apple Vision so their quiet
    /// zones and decode health are strictly preserved on the emitted strip.
    @MainActor
    static func items(fromPending model: AppModel, detectBarcodes: Bool = true) -> [NestedStrip.Item] {
        let items = model.pending.map { item in
            let restriction: NestedStrip.RefusalReason?
            if item.sensitive { restriction = .privateLabel }
            else if item.copyReview != nil { restriction = .pendingCopyReview }
            else if item.reminder != nil { restriction = .expiryReminder }
            else { restriction = nil }
            return NestedStrip.Item(id: item.id.uuidString, name: item.displayName, bitmap: item.image,
                             copies: model.copies(for: item), separateLengthMM: model.layout(for: item).labelLengthMM,
                             requiredTape: item.requiredTape, contentKind: item.designed ? .general : .photo,
                             allowsTrimBlankMargin: item.designed, restriction: restriction)
        }
        return detectBarcodes ? items.map(scanningBarcodes) : items
    }

    static func scanningBarcodes(_ item: NestedStrip.Item) -> NestedStrip.Item {
        guard item.restriction == nil else { return item }
        let codes = detectBarcodeRequirements(in: item.bitmap)
        guard !codes.isEmpty else { return item }
        return NestedStrip.Item(id: item.id, name: item.name, bitmap: item.bitmap, copies: item.copies,
                                separateLengthMM: item.separateLengthMM, requiredTape: item.requiredTape,
                                contentKind: item.contentKind == .photo ? .photo : .barcode, barcodes: codes,
                                allowsTrimBlankMargin: item.allowsTrimBlankMargin, allowsRotation: item.allowsRotation)
    }

    /// Build `NestedStrip.Item` entries directly from a `HouseholdKitPlan`, retaining
    /// exact template barcode quiet-zone metadata.
    static func items(fromKit plan: HouseholdKitPlan) throws -> [NestedStrip.Item] {
        try plan.items.enumerated().map { offset, planned in
            try NestedStrip.Item.fromTemplate(
                planned.template,
                id: "kit-\(offset + 1)-\(planned.name)",
                name: planned.name,
                copies: planned.copies
            )
        }
    }

    @MainActor
    static func defaultOptions(for model: AppModel, mode: NestedStrip.Mode = .twoUp) -> NestedStrip.Options {
        NestedStrip.Options(
            mode: mode,
            profile: model.profile,
            activeTape: activeTape(for: model),
            gapMM: model.estimatedGapMM,
            cutClearanceDots: NestedStrip.defaultCutClearanceDots,
            allowRotation: false,
            includeFeedMarkers: true,
            maxStripLengthMM: NestedStrip.defaultMaxStripLengthMM,
            remainingRollMM: remainingContinuousRollMM(for: model)
        )
    }

    static func plan(items: [NestedStrip.Item], options: NestedStrip.Options) -> NestedStrip.Plan {
        NestedStrip.plan(items, options: options, decoder: MacScanPreflight.decoder())
    }

    /// Explicitly stage emitted continuous strip(s) into the normal print/cut queue.
    /// Never starts printing automatically. Optionally marks packed source queue rows
    /// skipped (preserving originals non-destructively while avoiding duplicate prints).
    @MainActor
    @discardableResult
    static func stage(_ plan: NestedStrip.Plan,
                      into model: AppModel,
                      skipPackedSourceRows: Bool = false,
                      originalRows: [NestedStrip.Item]? = nil) -> Int {
        guard plan.canStage, !model.busy, plan.options.activeTape == activeTape(for: model),
              plan.options.profile == model.profile else { return 0 }
        if let originalRows, originalRows != items(fromPending: model, detectBarcodes: false) { return 0 }
        let labels = plan.strips.map(\.labelBatchLabel)
        let placedIDs = Set(plan.strips.flatMap { $0.placements.map(\.itemID) })

        let firstIndexBefore = model.queue.count
        let skipped = skipPackedSourceRows ? Set(placedIDs.compactMap(UUID.init(uuidString:))) : []
        model.add(rendered: labels, requiredTape: .continuous, skipping: skipped)
        if model.queue.indices.contains(firstIndexBefore) {
            model.selection = model.queue[firstIndexBefore].id
        }
        model.workspacePage = .queue
        return labels.count
    }

    /// Auto-detect QR / Code 128 footprints in an arbitrary queue bitmap using Apple Vision,
    /// snapping each Vision bounding box to the exact dark ink dots inside it.
    static func detectBarcodeRequirements(in bitmap: Bitmap) -> [NestedStrip.BarcodeRequirement] {
        guard bitmap.width > 0, bitmap.height > 0,
              let decoded = try? VisionBarcodeScanner.decode(bitmap), !decoded.isEmpty else {
            return []
        }
        return decoded.compactMap { code in
            let scanCode = ScanPreflight.DecodedCode(
                kind: code.symbology == .qr ? .qr : .code128,
                payload: code.payload,
                boundingBox: DotRect(x: code.x, y: code.y, w: code.width, h: code.height)
            )
            return NestedStrip.barcodeRequirement(from: scanCode, in: bitmap)
        }
    }
}

/// Opt-in physical nested strip planner and proof sheet.
/// Compares separate prints against continuous single-row or two-up nested strips,
/// displays exact tape use, edge loss, die-cut restrictions, cut orientation, feed-direction
/// markers and refusals, and explicitly stages through the normal print/cut queue.
struct NestedStripSheetView: View {
    enum Source {
        case queue
        case custom(title: String, items: [NestedStrip.Item], onStage: ([LabelBatch.Label]) -> Void)
    }

    @EnvironmentObject var m: AppModel
    @Environment(\.dismiss) private var dismiss

    let source: Source

    @State private var mode: NestedStrip.Mode = .twoUp
    @State private var cutClearanceDots: Int = NestedStrip.defaultCutClearanceDots
    @State private var maxStripLengthMM: Int = NestedStrip.defaultMaxStripLengthMM
    @State private var allowRotation = false
    @State private var includeFeedMarkers = true
    @State private var skipPackedSourceRows = true
    @State private var selectedStripIndex = 0
    @State private var zoom: CGFloat = 0

    private struct PreviewRequest: Equatable {
        let options: NestedStrip.Options
        let revision: Int
    }

    @State private var cachedItems: [NestedStrip.Item]?
    @State private var originalRows: [NestedStrip.Item]?
    @State private var revision = 0
    @State private var queueChanged = false
    @State private var plan: NestedStrip.Plan?

    init(source: Source = .queue, initialMode: NestedStrip.Mode = .twoUp) {
        self.source = source
        _mode = State(initialValue: initialMode)
    }

    private var sourceTitle: String {
        switch source {
        case .queue: return "Nested Strip Layout"
        case .custom(let title, _, _): return "Nested Strip · \(title)"
        }
    }

    private var isQueueSource: Bool {
        if case .queue = source { return true }
        return false
    }

    private var currentOptions: NestedStrip.Options {
        NestedStrip.Options(
            mode: mode,
            profile: m.profile,
            activeTape: MacNestedStripBuilder.activeTape(for: m),
            gapMM: m.estimatedGapMM,
            cutClearanceDots: cutClearanceDots,
            allowRotation: allowRotation,
            includeFeedMarkers: includeFeedMarkers,
            maxStripLengthMM: maxStripLengthMM,
            remainingRollMM: MacNestedStripBuilder.remainingContinuousRollMM(for: m)
        )
    }

    var body: some View {
        let request = PreviewRequest(options: currentOptions, revision: revision)
        Group {
            if let activePlan = plan {
                planView(activePlan)
            } else {
                VStack(spacing: 16) {
                    ProgressView("Preparing strip proof…")
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }
        .frame(width: 900, height: 650)
        .task(id: request) { await prepare(request.options) }
    }

    private func planView(_ activePlan: NestedStrip.Plan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar(plan: activePlan)
            Divider()
            controlsBar(plan: activePlan)
            Divider()

            if let restriction = activePlan.dieCutRestriction {
                ProblemBar(problems: [restriction])
                    .padding(14)
                Divider()
            }

            if queueChanged {
                Text("The queue or printer changed. Review this updated proof before staging.")
                    .font(.callout).padding(8)
            }
            comparisonStrip(plan: activePlan)
            Divider()

            HSplitView {
                previewColumn(plan: activePlan)
                    .frame(minWidth: 460)
                manifestColumn(plan: activePlan)
                    .frame(minWidth: 260, idealWidth: 300, maxWidth: 360)
            }

            if let shortage = activePlan.comparison.rollShortageMM {
                Divider()
                ProblemBar(problems: ["Estimated strip requires \(activePlan.comparison.stripTapeMM) mm, exceeding tracked roll balance by \(shortage) mm."])
                    .padding(.horizontal, 14).padding(.vertical, 6)
            }

            Divider()
            footerBar(plan: activePlan)
        }
    }

    // MARK: Sections

    private func headerBar(plan: NestedStrip.Plan) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(sourceTitle).font(.title2.bold())
                let g = plan.geometry
                let tapeLabel = TapePreflight.name(of: plan.options.activeTape)
                let laneSummary = plan.options.mode == .twoUp
                    ? "\(g.maxLaneHeight) dots/lane max"
                    : "\(g.printableHeight) printable rows"
                Text("Opt-in continuous strip · \(tapeLabel) tape · \(plan.options.profile.rawValue) (\(laneSummary), no scaling)")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(plan.dieCutRestriction == nil ? Color.secondary : Color.orange)
            }
            Spacer()
            Picker("Strip layout mode", selection: $mode) {
                ForEach(NestedStrip.Mode.allCases) { m in
                    Text(m.title).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 240)
            .accessibilityLabel("Strip layout mode")
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }

    private func controlsBar(plan: NestedStrip.Plan) -> some View {
        HStack(spacing: 16) {
            let clearanceMM = String(format: "%.2f", Double(cutClearanceDots) / Double(dotsPerMM))
            Stepper("Cut clearance: \(cutClearanceDots) dots (\(clearanceMM) mm)",
                    value: $cutClearanceDots, in: NestedStrip.minimumCutClearanceDots...12)
                .monospacedDigit()
                .help("Blank margin on each side of every 1-dot cut line.")
            Stepper("Max strip: \(maxStripLengthMM) mm",
                    value: $maxStripLengthMM, in: 40...300, step: 20)
                .monospacedDigit()
                .help("Batches longer than this split into multiple continuous strips.")
            Toggle("90° rotation", isOn: $allowRotation)
                .help("Rotate upright labels 90° clockwise (1:1 dots, never scaled) when they fit rotated.")
            Toggle("Feed markers", isOn: $includeFeedMarkers)
                .help("Print an accessible leading FEED arrow, TOP corner triangle and trim line.")
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 9)
    }

    private func comparisonStrip(plan: NestedStrip.Plan) -> some View {
        let c = plan.comparison
        let e = plan.geometry.edgeLoss
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                metricCard(
                    title: "Separate prints",
                    primary: "\(c.separateTapeMM) mm",
                    detail: "\(c.separateJobCount) \(c.separateJobCount == 1 ? "job" : "jobs") · \(c.separateEdgeLossHorizontalDots) end-loss dots"
                )
                metricCard(
                    title: "Nested strip\(c.stripJobCount == 1 ? "" : "s")",
                    primary: "\(c.stripTapeMM) mm",
                    detail: "\(c.stripJobCount) \(c.stripJobCount == 1 ? "strip" : "strips") · \(c.stripEdgeLossHorizontalDots) end-loss + \(c.cutAndMarkerOverheadDots) cut/marker dots"
                )
                let diffPrimary: String = {
                    if c.stripJobCount == 0 { return "—" }
                    if c.savedTapeMM > 0 { return "−\(c.savedTapeMM) mm (\(String(format: "%.0f", c.savedPercent))%)" }
                    if c.savedTapeMM < 0 { return "+\(-c.savedTapeMM) mm raster" }
                    return "0 mm delta"
                }()
                let diffDetail = c.stripJobCount == 0
                    ? "No labels placed"
                    : "\(c.fewerPrintStarts) fewer print starts · \(c.placedLabels) placed\(c.refusedLabels > 0 ? ", \(c.refusedLabels) refused" : "")"
                metricCard(
                    title: "Comparison",
                    primary: diffPrimary,
                    detail: diffDetail,
                    accent: c.savedTapeMM > 0
                )
            }
            HStack(spacing: 10) {
                Text("Edge loss (\(plan.options.profile.rawValue)): top \(e.top), bottom \(e.bottom) rows · leading \(e.left), trailing \(e.right) cols — all ink and cut marks stay inside the printable band.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            if let notice = c.honestNotice {
                Text(notice)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(plan.accessibilitySummary)
    }

    private func metricCard(title: String, primary: String, detail: String, accent: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(primary)
                .font(.headline.monospacedDigit())
                .foregroundStyle(accent ? Color.accentColor : Color.primary)
            Text(detail)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
    }

    private func previewColumn(plan: NestedStrip.Plan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let strip = currentStrip(in: plan) {
                HStack(spacing: 10) {
                    if plan.strips.count > 1 {
                        Button("Previous") { selectedStripIndex = max(0, selectedStripIndex - 1) }
                            .disabled(selectedStripIndex <= 0)
                        Text("Strip \(strip.index) of \(plan.strips.count)")
                            .font(.callout.monospacedDigit().weight(.medium))
                        Button("Next") { selectedStripIndex = min(plan.strips.count - 1, selectedStripIndex + 1) }
                            .disabled(selectedStripIndex >= plan.strips.count - 1)
                    } else {
                        Text("\(strip.name) · \(strip.lengthMM) mm (\(strip.bitmap.width) × \(strip.bitmap.height) dots)")
                            .font(.callout.monospacedDigit().weight(.medium))
                    }
                    Spacer()
                    Picker("Zoom", selection: $zoom) {
                        Text("Fit").tag(CGFloat(0))
                        Text("1×").tag(CGFloat(1))
                        Text("2×").tag(CGFloat(2))
                        Text("3×").tag(CGFloat(3))
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 170)
                    .accessibilityLabel("Strip preview zoom")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()

                // Clear feed-direction and top-edge indicator bar above the rendered tape strip.
                HStack(spacing: 10) {
                    Label("Leading end first (x = 0)", systemImage: "arrow.left.circle")
                    Text("·")
                    Label("TOP edge", systemImage: "arrow.up.square")
                    Spacer()
                    Text(plan.options.mode == .twoUp ? "Cut: ·· slit, then — — cross" : "Cut: — — cross-cuts")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 12).padding(.vertical, 6)

                GeometryReader { viewport in
                    let fit = max(0.25, min(2.0, (viewport.size.width - 48) / CGFloat(max(1, strip.bitmap.width))))
                    let scale = zoom == 0 ? fit : zoom
                    ScrollView([.horizontal, .vertical]) {
                        VStack(alignment: .leading, spacing: 8) {
                            DotsImage(bitmap: strip.bitmap, printed: strip.printedDots, pointsPerDot: scale)
                                .padding(6)
                                .background(Color.white)
                                .overlay(Rectangle().stroke(Color.black.opacity(0.2), lineWidth: 1))
                                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                                .accessibilityElement()
                                .accessibilityLabel("Emitted nested strip preview, \(strip.lengthMM) millimetres, \(strip.placements.count) labels")
                                .accessibilityValue(plan.cutOrientationSummary)
                        }
                        .padding(16)
                        .frame(minWidth: viewport.size.width, minHeight: viewport.size.height, alignment: .center)
                    }
                }
                .background(Color(nsColor: .underPageBackgroundColor))

                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Label("Cut orientation & feed guide", systemImage: "scissors")
                        .font(.caption.weight(.semibold))
                    Text(plan.cutOrientationSummary)
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(plan.feedDirectionSummary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
            } else {
                ContentUnavailableView {
                    Label("No strip ready", systemImage: "scissors")
                } description: {
                    Text(plan.dieCutRestriction
                         ?? (plan.refusals.isEmpty
                             ? "Add labels to the queue before planning a nested strip."
                             : "Every label was refused under the current mode or clearance. Review the refusal reasons on the right, enable 90° rotation, or switch to Single-row strip."))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func manifestColumn(plan: NestedStrip.Plan) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Placements & guards")
                    .font(.headline)
                Spacer()
                Text("\(plan.comparison.placedLabels) placed · \(plan.refusals.count) refused")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            Divider()

            List {
                if !plan.refusals.isEmpty {
                    Section("Refused (never scaled)") {
                        ForEach(plan.refusals) { refusal in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(.orange)
                                        .accessibilityHidden(true)
                                    Text(refusal.itemName)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                }
                                Text(refusal.message)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                ForEach(plan.strips) { strip in
                    Section(plan.strips.count > 1 ? "\(strip.name) · \(strip.lengthMM) mm" : "Placed slots (\(strip.lengthMM) mm)") {
                        ForEach(strip.placements) { slot in
                            HStack(spacing: 6) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slot.totalCopies > 1 ? "\(slot.itemName) (\(slot.copyIndex)/\(slot.totalCopies))" : slot.itemName)
                                        .font(.callout)
                                        .lineLimit(1).truncationMode(.middle)
                                    Text("Col \(slot.columnIndex) · \(slot.lane.title) · \(slot.rect.w) × \(slot.rect.h) dots")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if slot.rotation == .clockwise90 {
                                    Text("90°")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5).padding(.vertical, 1)
                                        .background(.quaternary, in: Capsule())
                                        .help("Rotated 90° clockwise at 1:1 native dots")
                                }
                                if !slot.verifiedBarcodes.isEmpty {
                                    Label("QR", systemImage: "checkmark.seal")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .help("Quiet zone and barcode decode verified on emitted strip")
                                }
                            }
                            .padding(.vertical, 1)
                        }
                    }
                }
            }
        }
    }

    private func footerBar(plan: NestedStrip.Plan) -> some View {
        HStack(spacing: 12) {
            if isQueueSource {
                Toggle("Skip packed source rows in queue", isOn: $skipPackedSourceRows)
                    .font(.callout)
                    .help("Keeps original queue rows intact but marks packed rows skipped so Print sends only the staged strip.")
            } else {
                Text("Stages into Queue for normal print and cut confirmation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            let count = plan.strips.count
            Button(count <= 1 ? "Stage Strip in Queue" : "Stage \(count) Strips in Queue") {
                stage(plan)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!plan.canStage || plan.options != currentOptions || m.busy)
        }
        .padding(12)
    }

    // MARK: Actions

    private func currentStrip(in plan: NestedStrip.Plan) -> NestedStrip.EmittedStrip? {
        guard !plan.strips.isEmpty else { return nil }
        return plan.strips[min(max(0, selectedStripIndex), plan.strips.count - 1)]
    }

    private func prepare(_ options: NestedStrip.Options) async {
        let inputs: [NestedStrip.Item]
        if let cachedItems {
            inputs = cachedItems
        } else {
            switch source {
            case .queue:
                let rows = MacNestedStripBuilder.items(fromPending: m, detectBarcodes: false)
                originalRows = rows
                let scan = Task.detached(priority: .userInitiated) {
                    var prepared: [NestedStrip.Item] = []
                    for row in rows {
                        if Task.isCancelled { break }
                        prepared.append(MacNestedStripBuilder.scanningBarcodes(row))
                    }
                    return prepared
                }
                inputs = await withTaskCancellationHandler { await scan.value } onCancel: { scan.cancel() }
            case .custom(_, let items, _):
                inputs = items
            }
            guard !Task.isCancelled else { return }
            cachedItems = inputs
        }
        let result = await Task.detached(priority: .userInitiated) {
            MacNestedStripBuilder.plan(items: inputs, options: options)
        }.value
        guard !Task.isCancelled else { return }
        plan = result
        selectedStripIndex = min(selectedStripIndex, max(0, result.strips.count - 1))
    }

    private func stage(_ plan: NestedStrip.Plan) {
        guard plan.canStage else { return }
        switch source {
        case .queue:
            if MacNestedStripBuilder.stage(plan, into: m, skipPackedSourceRows: skipPackedSourceRows, originalRows: originalRows) > 0 {
                dismiss()
            } else {
                queueChanged = true
                cachedItems = nil
                self.plan = nil
                revision += 1
            }
        case .custom(_, _, let onStage):
            onStage(plan.strips.map(\.labelBatchLabel))
            dismiss()
        }
    }
}
#endif
