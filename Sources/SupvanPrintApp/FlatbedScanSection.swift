#if os(macOS)
import AppKit
import SupvanLabels
import SupvanMac
import SwiftUI
import UniformTypeIdentifiers

struct FlatbedScanSection: View {
    @ObservedObject var model: ScanBackViewModel
    private struct Selection: Equatable {
        let url: URL
        let page: Int
    }
    @State private var selection: Selection?
    @State private var page: FlatbedScanPage?
    @State private var error: String?
    private struct Reading: Identifiable {
        let id: String
        let title: String
        let result: String
    }
    @State private var readings: [Reading] = []
    @State private var currentStrip: String?
    @State private var stripNumber = 1
    @State private var crop = initialRegion
    private static let initialRegion = NormalizedCropRect(x: 0.15, y: 0.18, width: 0.55, height: 0.12)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Open Scan Sheet…", action: chooseFile)
                if selection != nil {
                    Button("Close Sheet") { selection = nil; page = nil; error = nil }
                }
            }
            if let selection, let page {
                Text(selection.url.lastPathComponent)
                    .font(.callout.weight(.medium)).lineLimit(1)
                HStack {
                    Text("\(page.width) × \(page.height) px")
                    if let dpi = page.dpi { Text("\(Int(dpi.rounded())) dpi") }
                    if page.count > 1 {
                        Stepper("Page \(page.index + 1) of \(page.count)", value: Binding(
                            get: { page.index + 1 },
                            set: { change(to: Selection(url: selection.url, page: $0 - 1)) }
                        ), in: 1...page.count)
                    }
                }.font(.caption.monospacedDigit())
                InteractiveCropCanvas(image: NSImage(cgImage: page.overview, size: NSSize(width: page.overview.width, height: page.overview.height)),
                                      crop: $crop, segments: [], selectedSegmentID: nil,
                                      onSelectSegment: { _ in }, onCropCommitted: { _ in })
                    .frame(height: 245)
                    .accessibilityLabel("Strip selection on the scan sheet")
                Text("Move the box around one strip. Drag a corner to include a little backing on each side.")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("Adjust selection by percentage") {
                    ForEach([("Left", \NormalizedCropRect.x), ("Top", \.y), ("Width", \.width), ("Height", \.height)], id: \.0) { label, field in
                        Stepper("\(label) \(Int((crop[keyPath: field] * 100).rounded()))%", value: Binding(
                            get: { Int((crop[keyPath: field] * 100).rounded()) },
                            set: { var updated = crop; updated[keyPath: field] = Double($0) / 100; crop = updated.clamped(minSize: 0.01) }
                        ), in: (label == "Left" || label == "Top" ? 0 : 1)...100)
                    }
                }
                Button("Analyse selected strip") {
                    do {
                        let image = try page.strip(in: crop)
                        let name = "\(selection.url.lastPathComponent) · page \(page.index + 1) · strip \(stripNumber)"
                        currentStrip = name
                        model.loadPhoto(image, name: name)
                        stripNumber += 1
                        error = nil
                    } catch { self.error = error.localizedDescription }
                }
                if let currentStrip, model.photoName == currentStrip, let analysis = model.analysis {
                    Button("Keep result for comparison") {
                        let measured = analysis.measured
                        var details = [measured.alignmentSummary]
                        if measured.referenceFound, let contrast = measured.contrast {
                            details.append(contrast.classification.title)
                            if let modulation = contrast.linePair1DotModulation {
                                details.append("1-dot modulation " + modulation.formatted(.percent.precision(.fractionLength(0))))
                            }
                        }
                        let codes = measured.codeComparisons
                        if !codes.isEmpty {
                            details.append("\(codes.filter { $0.outcome == .matched }.count)/\(codes.count) codes matched")
                        }
                        let row = Reading(id: currentStrip, title: currentStrip + " · " + analysis.targetName,
                                          result: details.joined(separator: " · "))
                        readings.removeAll { $0.id == row.id }
                        readings.append(row)
                    }
                }
                if !readings.isEmpty {
                    DisclosureGroup("Compared strips (\(readings.count))") {
                        ForEach(readings) { reading in
                            VStack(alignment: .leading) {
                                Text(reading.title).font(.caption.bold())
                                Text(reading.result).font(.caption)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            } else if selection != nil && error == nil {
                ProgressView("Opening scan sheet…").controlSize(.small)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.secondary) }
        }
        .task(id: selection) {
            guard let selected = selection else { return }
            do {
                let loaded = try await Task.detached(priority: .userInitiated) {
                    try FlatbedScanPage(url: selected.url, index: selected.page)
                }.value
                guard !Task.isCancelled, selected == selection else { return }
                page = loaded
            } catch {
                guard !Task.isCancelled, selected == selection else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func change(to value: Selection) {
        guard value != selection else { return }
        if selection?.url != value.url { readings.removeAll() }
        currentStrip = nil
        page = nil
        error = nil
        crop = Self.initialRegion
        stripNumber = 1
        selection = value
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose a flatbed scan"
        panel.allowedContentTypes = [.tiff, .png]
        if panel.runModal() == .OK, let url = panel.url { change(to: Selection(url: url, page: 0)) }
    }
}
#endif
