#if os(macOS)
import AppKit
import SupvanCore
import SupvanMac
import SwiftUI

struct ArtworkRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
    var replacing: UUID?
}

private struct ProofSettings: Equatable, Sendable {
    var mode = ArtworkMode.illustration
    var heightMM = 11
    var threshold = 144
}

enum ArtworkPreviewScale: String, CaseIterable, Equatable, Sendable {
    case fit
    case native

    func pointsPerDot(pageWidth: Int, pageHeight: Int, viewport: CGSize) -> CGFloat {
        switch self {
        case .native:
            return 1
        case .fit:
            let availableWidth = max(1, viewport.width - 32)
            let availableHeight = max(1, viewport.height - 24)
            return min(availableWidth / CGFloat(max(1, pageWidth)), availableHeight / CGFloat(max(1, pageHeight)), 4)
        }
    }
}

/// Serialise decoding across slider updates so a cancelled proof never overlaps a new decode.
private actor ArtworkProofRenderer {
    static let shared = ArtworkProofRenderer()

    func render(_ urls: [URL], settings: ProofSettings) throws -> [(file: ArtworkFile, dots: Bitmap)] {
        try Task.checkCancellation()
        var proofs: [(file: ArtworkFile, dots: Bitmap)] = []
        var totalBytes = 0
        for file in try ArtworkFile.collect(urls) {
            try Task.checkCancellation()
            let dots = try autoreleasepool {
                try file.prepare(heightDots: settings.heightMM * dotsPerMM, mode: settings.mode,
                                 threshold: settings.mode == .photo ? 144 : UInt8(settings.threshold))
            }
            totalBytes += dots.data.count
            guard totalBytes <= 64 * 1024 * 1024 else {
                throw CocoaError(.fileReadTooLarge, userInfo: [
                    NSLocalizedDescriptionKey: "These proofs exceed 64 MiB. Select a smaller group or export the folder with e11print prepare."
                ])
            }
            proofs.append((file, dots))
        }
        return proofs
    }
}

struct ArtworkSheet: View {
    let request: ArtworkRequest
    @EnvironmentObject private var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var settings = ProofSettings()
    @State private var previewScale = ArtworkPreviewScale.fit
    @State private var renderedSettings: ProofSettings?
    @State private var proofs: [(file: ArtworkFile, dots: Bitmap)] = []
    @State private var index = 0
    @State private var error: String?

    private var ready: Bool { renderedSettings == settings && !proofs.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Prepare Artwork").font(.title2.bold())
                Spacer()
                Picker("Preview scale", selection: $previewScale) {
                    Text("Fit").tag(ArtworkPreviewScale.fit)
                    Text("Native 1:1").tag(ArtworkPreviewScale.native)
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityLabel("Preview scale")
                .help("Fit the proof in the panel or inspect exact 1:1 printer dots")
            }
            HStack {
                Picker("Rendering", selection: $settings.mode) {
                    Text("Illustration").tag(ArtworkMode.illustration)
                    Text("Photo").tag(ArtworkMode.photo)
                    Text("Silhouette").tag(ArtworkMode.silhouette)
                }.pickerStyle(.segmented)
                Stepper("Height \(settings.heightMM) mm", value: $settings.heightMM, in: 1...12).fixedSize()
            }
            HStack {
                if settings.mode == .illustration || settings.mode == .silhouette {
                    let label = settings.mode == .silhouette ? "Outline threshold" : "Ink threshold"
                    Text(label)
                    Slider(value: Binding(get: { Double(settings.threshold) }, set: { settings.threshold = Int($0.rounded()) }),
                           in: 1...254).accessibilityLabel(label)
                    Text("\(settings.threshold)").monospacedDigit()
                } else {
                    Text("Grey tones are represented by patterns of black dots.").foregroundStyle(.secondary)
                }
            }.frame(height: 24)

            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .underPageBackgroundColor))
                if let error {
                    Text(error).foregroundStyle(.secondary).padding()
                } else if ready, proofs.indices.contains(index) {
                    let b = proofs[index].dots
                    let layout = LabelLayout(labelLengthMM: LabelLayout.lengthMM(forWidth: b.width), profile: app.profile)
                    let page = layout.page(for: b)
                    GeometryReader { g in
                        let zoom = previewScale.pointsPerDot(pageWidth: page.width, pageHeight: page.height, viewport: g.size)
                        let preview = Image(nsImage: nsImage(page, printed: try? layout.printedDots(for: b)))
                            .resizable().interpolation(.none)
                            .frame(width: CGFloat(page.width) * zoom, height: CGFloat(page.height) * zoom)
                            .accessibilityLabel(previewScale == .native
                                ? "Native-size printer dot preview, \(page.width) by \(page.height) dots"
                                : "Printer dot preview, \(page.width) by \(page.height) dots")
                        if previewScale == .native {
                            ScrollView([.horizontal, .vertical]) {
                                preview
                                    .padding(12)
                                    .frame(minWidth: g.size.width, minHeight: g.size.height)
                            }
                        } else {
                            preview
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                } else {
                    ProgressView("Preparing artwork…")
                }
            }.frame(height: 150)

            if ready, proofs.indices.contains(index) {
                let proof = proofs[index]
                HStack {
                    VStack(alignment: .leading) {
                        Text(proof.file.relativePNG).lineLimit(1).truncationMode(.middle)
                        Text("\(proof.dots.width) × \(proof.dots.height) dots · \(LabelLayout.lengthMM(forWidth: proof.dots.width)) mm label")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if proofs.count > 1 {
                        Button { index -= 1 } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Previous label").disabled(index == 0)
                        Text("\(index + 1) of \(proofs.count)").monospacedDigit()
                        Button { index += 1 } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("Next label").disabled(index == proofs.count - 1)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.replacing != nil ? "Replace Queued Image" : (proofs.count > 1 ? "Queue \(proofs.count) Labels" : "Add to Queue")) {
                    app.applyArtwork(proofs, replacing: request.replacing)
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(!ready || app.busy)
            }
        }
        .padding(22).frame(width: 620)
        .task(id: settings) { await render(settings) }
    }

    @MainActor
    private func render(_ requested: ProofSettings) async {
        error = nil
        renderedSettings = nil
        proofs = []
        do {
            try await Task.sleep(nanoseconds: 150_000_000)
            let result = try await ArtworkProofRenderer.shared.render(request.urls, settings: requested)
            try Task.checkCancellation()
            proofs = result
            index = min(index, result.count - 1)
            renderedSettings = requested
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}
#endif
