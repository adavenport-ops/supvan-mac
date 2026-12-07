#if os(macOS)
import AppKit
import SupvanCore
import SupvanLabels
import SwiftUI
import UniformTypeIdentifiers

struct PrinterDoctorView: View {
    @EnvironmentObject var m: AppModel
    @Binding var showSupportedPrinters: Bool
    @State private var showSupportBundle: Bool
    @State private var runningAction = false
    @State private var copiedBundle = false
    @State private var exportFeedback: String?

    init(showSupportedPrinters: Binding<Bool>, initiallyExpandSupportBundle: Bool = false) {
        _showSupportedPrinters = showSupportedPrinters
        _showSupportBundle = State(initialValue: initiallyExpandSupportBundle)
    }

    var body: some View {
        Group {
            if m.connected && m.doctorNowOverride == nil {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    content(now: context.date)
                }
            } else {
                content(now: m.doctorNowOverride ?? Date())
            }
        }
        .onAppear { m.refreshBluetoothState() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            m.refreshBluetoothState()
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let diagnosis = m.printerDoctorDiagnosis(now: now)
        let bundle = m.supportBundle(now: now)
        let bundleJSON = (try? bundle.prettyJSON()) ?? "{}"

        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                diagnosisHeader(diagnosis)

                if let note = diagnosis.readOnlyQualificationNote {
                    readOnlyCallout(note)
                }

                Divider()
                summaryGrid(diagnosis: diagnosis, bundle: bundle)
                Divider()

                DisclosureGroup("Inspect sanitised support bundle", isExpanded: $showSupportBundle) {
                    supportBundleInspector(json: bundleJSON, now: now)
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            HStack {
                Label("Printer Doctor", systemImage: "stethoscope")
                Spacer()
                Text(freshnessBadge(diagnosis))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(freshnessColor(diagnosis.telemetryFreshness))
            }
        }
    }

    private func diagnosisHeader(_ diagnosis: PrinterDoctorDiagnosis) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: severityIcon(diagnosis.severity))
                .font(.title2)
                .foregroundStyle(severityColor(diagnosis.severity))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(diagnosis.headline)
                    .font(.headline)
                Text(diagnosis.explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)

            Spacer(minLength: 12)

            actionButton(for: diagnosis)
                .fixedSize()
        }
    }

    @ViewBuilder
    private func actionButton(for diagnosis: PrinterDoctorDiagnosis) -> some View {
        let label = Label(
            runningAction ? "Working…" : diagnosis.nextAction.title,
            systemImage: diagnosis.nextAction.systemImage
        )
        let disabled = runningAction || !diagnosis.actionEnabled

        if diagnosis.severity == .actionRequired || diagnosis.severity == .warning {
            Button { perform(diagnosis.nextAction) } label: { label }
                .buttonStyle(.borderedProminent)
                .disabled(disabled)
        } else {
            Button { perform(diagnosis.nextAction) } label: { label }
                .buttonStyle(.bordered)
                .disabled(disabled)
        }
    }

    private func readOnlyCallout(_ note: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "eye")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(note)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
    }

    private func summaryGrid(diagnosis: PrinterDoctorDiagnosis, bundle: SupportBundle) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                factRow("Hardware", "\(bundle.printer.model) · \(bundle.printer.qualification.displayName)")
                factRow("Profile", bundle.printer.protocolProfile)
            }
            GridRow {
                factRow("Telemetry", freshnessBadge(diagnosis))
                factRow("Recent error", bundle.diagnostics.recentErrorCategory.displayName)
            }
        }
        .font(.caption)
    }

    private func factRow(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(title)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .fontWeight(.medium)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func supportBundleInspector(json: String, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(SupportBundle.defaultPrivacyNotice)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: json)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .frame(height: 180)
            .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator.opacity(0.5), lineWidth: 1))
            .accessibilityLabel("Sanitised support bundle JSON")

            HStack(spacing: 10) {
                Button {
                    copiedBundle = m.copySupportBundle(now: now)
                    exportFeedback = nil
                } label: {
                    Label(copiedBundle ? "Copied Bundle" : "Copy Bundle", systemImage: copiedBundle ? "checkmark" : "doc.on.doc")
                }

                Button {
                    exportBundle(now: now)
                } label: {
                    Label("Export JSON…", systemImage: "square.and.arrow.up")
                }

                if let exportFeedback {
                    Text(exportFeedback)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func perform(_ action: PrinterDoctorAction) {
        switch action {
        case .openBluetoothPrivacySettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                NSWorkspace.shared.open(url)
            }
        case .openBluetoothSettings:
            if let url = URL(string: "x-apple.systempreferences:com.apple.BluetoothSettings") {
                NSWorkspace.shared.open(url)
            }
        case .enableSimulator:
            m.simulate = true
        case .scanForPrinters:
            runAsync { await m.scan() }
        case .reconnect:
            runAsync { await m.connect() }
        case .connectSimulator:
            if !m.forceSimulator { m.simulate = true }
            runAsync { await m.connect() }
        case .refreshStatus, .recheckTape:
            runAsync { await m.recheckTape(bluetooth: .standardInformation) }
        case .switchSelectedTape(let kind):
            m.tapeKind = kind
            m.clearDiagnosticErrorIfHealthy()
        case .viewSupportedPrinters:
            showSupportedPrinters = true
        }
    }

    private func runAsync(_ work: @escaping @MainActor () async -> Void) {
        guard !runningAction else { return }
        runningAction = true
        Task { @MainActor in
            defer { runningAction = false }
            await work()
        }
    }

    private func exportBundle(now: Date) {
        let panel = NSSavePanel()
        panel.title = "Export Sanitised Support Bundle"
        panel.nameFieldStringValue = SupportBundle.defaultFilename
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try m.exportSupportBundle(to: url, now: now)
            copiedBundle = false
            exportFeedback = "Saved sanitised support bundle."
        } catch {
            exportFeedback = "Could not save support bundle."
        }
    }

    private func freshnessBadge(_ diagnosis: PrinterDoctorDiagnosis) -> String {
        switch diagnosis.telemetryFreshness {
        case .fresh:
            if let age = diagnosis.telemetryAgeSeconds {
                return "Fresh · \(TelemetryFreshness.formatAge(age)) ago"
            }
            return "Fresh"
        case .stale:
            if let age = diagnosis.telemetryAgeSeconds {
                return "Stale · \(TelemetryFreshness.formatAge(age)) ago"
            }
            return "Stale"
        case .unknown:
            return "Telemetry unknown"
        case .disconnected:
            return "Disconnected"
        }
    }

    private func freshnessColor(_ freshness: TelemetryFreshness) -> Color {
        switch freshness {
        case .fresh: return .secondary
        case .stale, .unknown: return .orange
        case .disconnected: return .secondary
        }
    }

    private func severityIcon(_ severity: PrinterDoctorSeverity) -> String {
        switch severity {
        case .ready: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .actionRequired: return "xmark.octagon.fill"
        }
    }

    private func severityColor(_ severity: PrinterDoctorSeverity) -> Color {
        switch severity {
        case .ready: return .green
        case .info: return .accentColor
        case .warning: return .orange
        case .actionRequired: return .red
        }
    }
}
#endif
