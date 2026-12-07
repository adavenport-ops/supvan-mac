#if os(macOS)
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

/// Bridges SupvanMac's Apple Vision scanner into SupvanLabels' ScanPreflight engine.
enum MacScanPreflight {
    static func decoder() -> BarcodeDecoder {
        ClosureBarcodeDecoder(engineName: "Apple Vision") { bitmap in
            try VisionBarcodeScanner.decode(bitmap).map {
                ScanPreflight.DecodedCode(
                    kind: $0.symbology == .qr ? .qr : .code128,
                    payload: $0.payload,
                    boundingBox: DotRect(x: $0.x, y: $0.y, w: $0.width, h: $0.height)
                )
            }
        }
    }

    static func evaluate(template: Template,
                         record: [String: String],
                         profile: ProtocolProfile,
                         dateContext: LabelDateContext = .init()) -> Result<ScanPreflight.Report, Error> {
        Result {
            try ScanPreflight.evaluate(template: template, record: record,
                                       dateContext: dateContext, profile: profile, decoder: decoder())
        }
    }
}

/// Unobtrusive Designer popover inspecting QR / Code 128 scanability on the exact
/// post-layout printed dots, including quiet zones, rotation, Vision decode evidence
/// (raw + simulated thermal bloom) and honest limitations.
struct ScanProofView: View {
    let template: Template
    let record: [String: String]
    let profile: ProtocolProfile

    @State private var result: Result<ScanPreflight.Report, Error>?
    @State private var revision = 0

    private struct ProofInput: Equatable {
        let template: Template
        let record: [String: String]
        let profile: ProtocolProfile
        let revision: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Scan Proof", systemImage: "qrcode.viewfinder")
                    .font(.headline)
                Spacer()
                Button {
                    revision += 1
                } label: {
                    Label("Recheck", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Re-run Apple Vision scan preflight on the current printed dots")
            }

            Divider()

            switch result {
            case .none:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking rendered printer dots with Apple Vision…")
                        .font(.callout).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 120)

            case .failure(let error):
                ProblemBar(problems: [String(describing: error)])

            case .success(let report):
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        statusHeader(report)
                        if report.findings.isEmpty {
                            Text("Add a QR code or Code 128 barcode layer to check quiet zones and on-device Vision decoding.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(report.findings) { finding in
                                findingCard(finding)
                            }
                        }
                        evidenceSection(report)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .frame(width: 440, height: 420)
        .task(id: ProofInput(template: template, record: record, profile: profile, revision: revision)) {
            let t = template
            let r = record
            let p = profile
            result = nil
            let evaluated = await Task.detached(priority: .userInitiated) {
                MacScanPreflight.evaluate(template: t, record: r, profile: p)
            }.value
            guard !Task.isCancelled else { return }
            result = evaluated
        }
    }

    private func statusHeader(_ report: ScanPreflight.Report) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: statusSymbol(report.status))
                .foregroundStyle(statusColor(report.status))
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(report.summary)
                    .font(.callout.weight(.semibold))
                Text("Checked exact printed dots for \(report.labelLengthMM) mm (\(report.profile.rawValue) profile).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func findingCard(_ finding: ScanPreflight.Finding) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: statusSymbol(finding.severity))
                    .foregroundStyle(statusColor(finding.severity))
                Text(finding.title)
                    .font(.callout.weight(.semibold))
                if let dots = finding.moduleDots {
                    Text("\(dots)-dot modules")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                if let rot = finding.rotation, rot != .upright {
                    Text("\(rot.rawValue)°")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
            }

            Text(finding.detail)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)

            if let guidance = finding.guidance {
                Text("Fix: \(guidance)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 2) {
                if let expected = finding.expectedPayload {
                    payloadRow(label: "Expected", value: expected, ok: nil)
                }
                payloadRow(label: "Raw decode",
                           value: finding.rawDecodedPayload ?? "Not decoded",
                           ok: finding.rawDecodedPayload != nil && (finding.expectedPayload == nil || finding.rawDecodedPayload == finding.expectedPayload))
                payloadRow(label: "Bloom decode",
                           value: finding.bloomDecodedPayload ?? "Not decoded",
                           ok: finding.bloomDecodedPayload != nil && (finding.expectedPayload == nil || finding.bloomDecodedPayload == finding.expectedPayload))
                if let qz = finding.quietZone {
                    let minEdge = qz.minimumEdgeClearance
                    let inkText = qz.minimumInkClearance.map { "intrusion at \($0) dots" } ?? "no nearby ink intrusion"
                    Text("Quiet zone (\(qz.requiredModules) modules = \(qz.requiredDots) dots): min edge \(minEdge) dots, \(inkText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.top, 2)
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }

    private func payloadRow(label: String, value: String, ok: Bool?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("\(label):")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.caption2.monospaced())
                .lineLimit(2)
                .textSelection(.enabled)
                .foregroundStyle(ok == false ? .orange : .primary)
        }
    }

    private func evidenceSection(_ report: ScanPreflight.Report) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Evidence & Limitations")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if let evidence = report.evidence {
                Text("Engine: \(evidence.engine) · raw matches: \(evidence.rawDecoded.count) · bloom matches: \(evidence.bloomDecoded.count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            ForEach(report.limitations, id: \.self) { note in
                Text("• \(note)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 4)
    }

    private func statusSymbol(_ severity: ScanPreflight.Severity) -> String {
        switch severity {
        case .pass: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .fail: return "xmark.octagon.fill"
        }
    }

    private func statusColor(_ severity: ScanPreflight.Severity) -> Color {
        switch severity {
        case .pass: return .green
        case .warning: return .orange
        case .fail: return .red
        }
    }
}
#endif
