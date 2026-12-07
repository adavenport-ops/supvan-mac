#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI

/// Sheet request for opening the Local Capture & Import Tray at a specific tab,
/// optionally pre-populated with a local file URL or pasted TSV table.
struct CaptureTrayRequest: Identifiable {
    let id = UUID()
    let tab: CaptureTrayTab
    var initialFileURL: URL?
    var initialTSV: String?
}

/// Top-level Local Capture & Import Tray modal.
/// Hosts distinct capture views (`PhotoCaptureView` and `TableCaptureView`) and
/// installs an AppKit responder so macOS Continuity Camera ("Import from iPhone")
/// delivers scanned photos directly into the on-device pipeline.
struct CaptureTrayView: View {
    @EnvironmentObject private var app: AppModel
    @StateObject private var model: CaptureImportModel
    private let initialFileURL: URL?
    private let initialTSV: String?

    init(model: CaptureImportModel, initialFileURL: URL? = nil, initialTSV: String? = nil) {
        _model = StateObject(wrappedValue: model)
        self.initialFileURL = initialFileURL
        self.initialTSV = initialTSV
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Capture & Import")
                        .font(.title2.bold())
                    Label("100% on-device · Photos and scans never leave this Mac", systemImage: "lock.shield")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Import source", selection: $model.tab) {
                    ForEach(CaptureTrayTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("Capture import mode")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            switch model.tab {
            case .photoScan:
                PhotoCaptureView(model: model)
            case .tablePaste:
                TableCaptureView(model: model)
            }
        }
        .frame(minWidth: 860, idealWidth: 940, minHeight: 580, idealHeight: 640)
        .background {
            ContinuityCameraBridge { image in
                model.tab = .photoScan
                if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    model.loadImage(cgImage, displayName: "iPhone Capture")
                }
            }
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .onAppear {
            if let url = initialFileURL {
                model.loadFile(url: url)
            }
            if let tsv = initialTSV {
                model.parseTSV(tsv)
            }
        }
    }
}

/// AppKit `NSServicesMenuRequestor` bridge that allows macOS Continuity Camera
/// ("Import from iPhone or iPad" → Take Photo / Scan Documents) to deliver an
/// on-device image straight into the Capture Tray without leaving the Mac.
private struct ContinuityCameraBridge: NSViewRepresentable {
    let onImage: (NSImage) -> Void

    func makeNSView(context: Context) -> ContinuityCameraReceiverView {
        let view = ContinuityCameraReceiverView()
        view.onImage = onImage
        return view
    }

    func updateNSView(_ nsView: ContinuityCameraReceiverView, context: Context) {
        nsView.onImage = onImage
    }
}

private final class ContinuityCameraReceiverView: NSView, NSServicesMenuRequestor {
    var onImage: ((NSImage) -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let returnType, NSImage.imageTypes.contains(returnType.rawValue) {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    func readSelection(from pboard: NSPasteboard) -> Bool {
        guard let image = NSImage(pasteboard: pboard) else { return false }
        onImage?(image)
        return true
    }
}
#endif
