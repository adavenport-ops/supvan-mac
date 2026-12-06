#if os(macOS)
import SupvanCore
import SupvanLabels
import SupvanMac
import SwiftUI

struct PrinterDetailsView: View {
    @ObservedObject var m: AppModel

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if m.connected {
                    identity
                    if let status = m.status { statusSection(status) }
                    else { row("Printer status", "Not reported") }
                    stockSection
                    if let details = m.bluetoothDetails { bluetoothSection(details) }
                    rawReplies
                } else {
                    Text(m.connecting ? "Connecting to the printer…" : "Connect your printer to see its status, loaded tape and Bluetooth details.")
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        } label: {
            HStack {
                Label("Printer details", systemImage: "printer")
                Spacer()
                if m.connected {
                    Button {
                        Task { await m.recheckTape(bluetooth: .standardInformation) }
                    } label: {
                        Label(m.recheckingTape ? "Refreshing…" : "Refresh", systemImage: "arrow.clockwise")
                    }
                    .controlSize(.small)
                    .disabled(m.busy || m.servicingPrinter)
                    .help("Read printer status, tape and Bluetooth information")
                }
            }
        }
    }

    private func row(_ name: String, _ value: String) -> some View {
        LabeledContent {
            Text(verbatim: value).textSelection(.enabled).multilineTextAlignment(.trailing)
        } label: {
            Text(verbatim: name)
        }
        .accessibilityElement(children: .combine)
    }

    private var identity: some View {
        VStack(alignment: .leading, spacing: 4) {
            row(m.simulatedConnection ? "Simulator" : "Connected printer", m.printerName ?? "Unnamed printer")
            row("Device name", m.model ?? "Not reported")
            row("Firmware", m.firmware.map(String.init) ?? "Not reported")
            if let status = m.status {
                row("Battery", Self.batteryDescription(status))
            }
            if let date = m.statusReadAt {
                row("Status read", Self.dateFormatter.string(from: date))
            }
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss z"
        return formatter
    }()

    static func batteryDescription(_ status: PrinterStatus) -> String {
        var values: [String] = []
        if let volts = status.batteryVolts { values.append(String(format: "%.2f V", volts)) }
        if let bars = status.batteryLevel { values.append("\(bars) of 4 bars") }
        if status.charging { values.append("Charging") }
        return values.isEmpty ? "Not reported" : values.joined(separator: " · ")
    }

    private func statusSection(_ s: PrinterStatus) -> some View {
        DisclosureGroup("Printer status") {
            VStack(spacing: 4) {
                row("Printing", s.printing ? "Yes" : "No")
                row("Busy", s.busy ? "Yes" : "No")
                row("Buffer full", s.bufferFull ? "Yes" : "No")
                row("Job page counter", "\(s.pagesPrinted)")
                row("Cover", s.coverOpen ? "Open" : "Closed")
                row("Charging", s.charging ? "Yes" : "No")
                row("Low battery flag", s.lowBatteryFlag ? "Raised" : "Clear")
                row("No tape flag", s.noTape ? "Raised" : "Clear")
                row("Tape exhausted flag", s.tapeUsedUp ? "Raised" : "Clear")
                row("Tape read error", s.tapeReadError ? "Raised" : "Clear")
                row("Unrecognised tape flag", s.tapeNotRecognised ? "Raised" : "Clear")
                row("Head temperature flag (unverified)", s.headTooHot ? "Raised" : "Clear")
            }
        }
    }

    @ViewBuilder private var stockSection: some View {
        if let tape = m.tape {
            DisclosureGroup("Loaded tape · \(tape.widthMM) mm \(TapePreflight.name(of: tape.kind))") {
                VStack(spacing: 4) {
                    row("Label length", "\(tape.lengthMM) mm")
                    row("Gap", "\(tape.gapMM) mm")
                    row("Label ID", "\(tape.labelId)")
                    row("Chip identifier", tape.uuid)
                    row("Material code", tape.materialCode ?? "Not reported")
                    row("Material type code", "\(tape.rawType)")
                    row("Remaining field (units unknown)", tape.remaining.map(String.init) ?? "Not reported")
                }
            }
        } else {
            row("Loaded tape", m.tapeNeedsRecheck ? "Recheck after loading the roll" : "Stock details not reported")
        }
    }

    private func bluetoothSection(_ details: BluetoothDetails) -> some View {
        DisclosureGroup("Bluetooth connection") {
            VStack(alignment: .leading, spacing: 6) {
                row("Mac peripheral ID", details.identifier.uuidString)
                fields(details.link)
                Button("Read All Available Values") { Task { await m.recheckTape(bluetooth: .allReadable) } }
                    .disabled(m.busy || m.servicingPrinter)
                    .help("Read additional characteristics and their descriptors. The active print channels stay reserved.")
                if !details.advertisement.isEmpty {
                    DisclosureGroup("Advertisement at last scan") { fields(details.advertisement) }
                }
                if m.inspectedBluetooth {
                    ForEach(Array(details.services.enumerated()), id: \.offset) { _, service in
                        DisclosureGroup("Service \(service.uuid)") {
                            if service.characteristics.isEmpty {
                                Text("No characteristics reported").foregroundStyle(.secondary)
                            } else {
                                ForEach(Array(service.characteristics.enumerated()), id: \.offset) { _, c in
                                    VStack(alignment: .leading, spacing: 3) {
                                        row(c.name, c.value)
                                        if !c.descriptors.isEmpty {
                                            DisclosureGroup("Descriptors") { fields(c.descriptors) }
                                        }
                                        if let issue = c.descriptorIssue {
                                            Text(verbatim: issue).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    ForEach(Array(details.inspectionNotes.enumerated()), id: \.offset) { _, note in
                        Text(verbatim: note).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Choose Refresh to inspect the services and characteristics on this printer.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func fields(_ values: [BluetoothField]) -> some View {
        VStack(spacing: 4) {
            ForEach(Array(values.enumerated()), id: \.offset) { _, field in row(field.name, field.value) }
        }
    }

    private var rawReplies: some View {
        DisclosureGroup("Protocol details") {
            VStack(alignment: .leading, spacing: 6) {
                row("Print profile", m.profile.formName)
                if let pitch = Replies.reportedDotsPerMM(m.protocolReplies[Cmd.readDPI]) {
                    row("Reported dot pitch", String(format: "%.2f dots/mm", pitch))
                } else {
                    row("Reported dot pitch", "Not reported")
                }
                Text("Latest complete reply for each command on this connection.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(m.protocolReplies.keys.sorted(), id: \.self) { command in
                    if let bytes = m.protocolReplies[command] {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Cmd.name(command)).font(.caption.weight(.semibold))
                            Text(hex(bytes, separator: " ")).font(.caption.monospaced())
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}
#endif
