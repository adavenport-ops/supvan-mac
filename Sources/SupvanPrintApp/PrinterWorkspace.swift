#if os(macOS)
import SupvanCore
import SwiftUI
import AppKit

struct PrinterWorkspace: View {
    @EnvironmentObject var m: AppModel
    @State private var copiedConfig = false
    @State private var showDefaults = false
    @State private var showBridge = false
    @State private var showHandover = false
    @State private var showFamilyGuide = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PrinterBar()
                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    PrinterDoctorView(showSupportedPrinters: $showFamilyGuide)
                    BridgeApprovalsSection()
                    RollUsageView()
                    StockDrawerSection()
                StockPresetsSection()
                ScanBackPrinterSection()
                if m.connected { PrinterDetailsView(m: m) }
                Divider()
                DisclosureGroup("Print defaults on this Mac", isExpanded: $showDefaults) {
                    VStack(alignment: .leading, spacing: 12) {
                        PrintSettingsForm()
                        Picker("Print profile", selection: Binding(get: { m.profile }, set: { m.profile = $0 })) {
                            Text("E-series (default)").tag(ProtocolProfile.eSeries)
                            Text("G15").tag(ProtocolProfile.g15)
                        }
                        .disabled(m.busy || m.servicingPrinter)
                        Text("E-series prints all 96 rows. G15 enables alignment, prints the middle 88 rows and trims 2 mm at each end.")
                            .font(.caption).foregroundStyle(.secondary)
                        if m.profile == .g15 { AlignmentControls() }
                    }
                    .frame(maxWidth: 400, alignment: .leading)
                    .padding(.vertical, 8)
                }
                Divider()
                DisclosureGroup("Local Bridge (Remote Proof Approvals)", isExpanded: $showBridge) {
                    LocalBridgeSettingsSection()
                }
                Divider()
                DisclosureGroup("Bluetooth Handover & Cached Telemetry", isExpanded: $showHandover) {
                    LocalHandoverSection()
                }
                DisclosureGroup("Expiry reminders") { ExpiryRemindersSection() }
                Divider()
                DisclosureGroup("Connect an MCP client") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Use your AI tools to describe and preview a label. Confirm the staged job to print. When Supvan Print is idle, it automatically yields Bluetooth to local supvan-mcp requests and restores afterwards.")
                        if let url = Bundle.main.url(forAuxiliaryExecutable: "supvan-mcp") {
                            Text(url.path).font(.caption.monospaced()).textSelection(.enabled)
                            Button(copiedConfig ? "Configuration copied" : "Copy MCP configuration") {
                                let config = ["mcpServers": ["supvan": ["command": url.path]]]
                                if let data = try? JSONEncoder().encode(config) {
                                    NSPasteboard.general.clearContents()
                                    copiedConfig = NSPasteboard.general.setString(String(decoding: data, as: UTF8.self), forType: .string)
                                }
                            }
                        } else { Text("Install the bundled app to get the MCP server.").foregroundStyle(.secondary) }
                    }.padding(.vertical, 8)
                }
                Divider()
                DisclosureGroup("Supported printers", isExpanded: $showFamilyGuide) {
                    FamilyGuide()
                        .padding(.top, 8)
                }
                .id("supported-printers")
            }
            .frame(maxWidth: 850, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
            }
            .onChange(of: showFamilyGuide) { _, expanded in
                if expanded {
                    withAnimation { proxy.scrollTo("supported-printers", anchor: .top) }
                }
            }
        }
    }
}

private struct AlignmentControls: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.alignmentTarget != nil {
                let current = model.alignment
                HStack {
                    Toggle("Apply print alignment", isOn: Binding(
                        get: { current.enabled },
                        set: { model.alignment = PrinterAlignment(enabled: $0, horizontal: current.horizontal, vertical: current.vertical) }
                    ))
                    if current != PrinterAlignment() {
                        Button("Reset alignment") { model.alignment = PrinterAlignment() }
                    }
                }
                if current.enabled {
                    Stepper("Horizontal: \(current.horizontal * E11Driver.offsetScale) dots",
                            value: Binding(get: { current.horizontal },
                                           set: { model.alignment = PrinterAlignment(enabled: true, horizontal: $0, vertical: current.vertical) }),
                            in: PrinterAlignment.steps)
                    Stepper("Vertical: \(current.vertical * E11Driver.offsetScale) dots",
                            value: Binding(get: { current.vertical },
                                           set: { model.alignment = PrinterAlignment(enabled: true, horizontal: current.horizontal, vertical: $0) }),
                            in: PrinterAlignment.steps)
                    Text(model.simulatedConnection
                         ? "Saved for the simulator. Each step moves the image by two dots."
                         : "Saved for this printer. Each step moves the image by two dots.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Connect your printer to set G15 print alignment.").foregroundStyle(.secondary)
            }
        }
        .disabled(model.busy || model.servicingPrinter)
        .monospacedDigit()
    }
}

private struct FamilyGuide: View {
    @EnvironmentObject private var app: AppModel
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Find a model or Bluetooth name", text: $search)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Find a printer model or Bluetooth name")
            if matches.isEmpty {
                Text("No matching printer in the catalogue.").foregroundStyle(.secondary)
            }
            ForEach(matches, id: \.self) { family in
                VStack(alignment: .leading, spacing: 2) {
                    Text(family.displayName).fontWeight(.medium)
                    Text(support(family)).foregroundStyle(.secondary)
                    Text(family.transports.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    Button("Help for this family", systemImage: "book") { app.showPrinterHelp(family: family) }
                        .buttonStyle(.link)
                        .accessibilityLabel("Help for " + family.displayName)
                }
                .accessibilityElement(children: .contain)
            }
        }
    }

    private var matches: [Family] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return Family.allCases }
        let bluetooth = Lineup.identify(bluetoothName: query.uppercased())?.family
        return Family.allCases.filter { family in
            family == bluetooth || family.displayName.localizedCaseInsensitiveContains(query)
                || Lineup.bluetoothPrefixes.contains {
                    $0.family == family && ($0.model.localizedCaseInsensitiveContains(query) || $0.prefix.localizedCaseInsensitiveContains(query))
                }
                || Lineup.usbModels.contains { $0.family == family && $0.name.localizedCaseInsensitiveContains(query) }
        }
    }

    private func support(_ family: Family) -> String {
        switch family.support {
        case .supported: "Prints from this app. Verified on an E11 with continuous tape."
        case .experimental: "Experimental driver verified against reference data. Mac app support needs a hardware trial."
        case .referenceAvailable: "A reference driver exists. Printing from this app is pending."
        case .unknown: "The Bluetooth name is recognised. The print protocol still needs a reference."
        }
    }
}
#endif
