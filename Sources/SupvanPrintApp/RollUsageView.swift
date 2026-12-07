#if os(macOS)
import SupvanCore
import SupvanLabels
import SupvanLabels
import SwiftUI

struct RollUsageView: View {
    @EnvironmentObject private var model: AppModel
    @State private var amount = ""
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Print usage").font(.headline)
                Button { model.refreshPrintUsage() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Refresh print usage")
                .help("Reload the counts shared by this app, e11print and the MCP print server")
            }
            if model.usageError == nil || model.printUsage != PrintUsage() {
                if let printer = model.usagePrinter {
                    let confirmed = model.printUsage.confirmed(for: printer)
                    Text("\(confirmed) \(confirmed == 1 ? "label" : "labels") confirmed on this printer since tracking began")
                } else {
                    let total = model.printUsage.total
                    Text("\(total) \(total == 1 ? "label" : "labels") confirmed across printers since tracking began")
                }
                Text("Includes Supvan Print, e11print and the MCP print server on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem = model.usageError {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if model.printUsage.total == 0, !model.history.isEmpty {
                let saved = model.history.reduce(0) { $0 + $1.count }
                Text("The app’s saved print history contains \(saved) \(saved == 1 ? "label" : "labels") across its retained batches.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let printer = model.usagePrinter, let roll = model.usageRoll {
                let remaining = model.printUsage.remaining(for: roll, printer: printer)
                if let remaining {
                    HStack {
                        Text(summary(for: roll, remaining: remaining)).fontWeight(.medium)
                        if !editing {
                            Button("Adjust") { editing = true; amount = String(remaining) }
                                .disabled(model.busy || model.servicingPrinter)
                        }
                    }
                }
                if remaining == nil || editing {
                    HStack {
                        TextField(roll.kind == .dieCut ? "Labels left" : "Tape left", text: $amount)
                            .frame(width: 92)
                            .accessibilityLabel(roll.kind == .dieCut ? "Remaining labels" : "Remaining millimetres")
                            .onSubmit { save() }
                        Text(roll.kind == .dieCut ? "labels" : "mm")
                        Button("Set amount") { save() }.disabled(validAmount == nil)
                        if editing { Button("Cancel") { editing = false; amount = "" } }
                    }
                    .disabled(model.busy || model.servicingPrinter)
                }
                if let remaining, roll.kind == .continuous {
                    let length = model.pending.first.map { model.layout(for: $0).labelLengthMM } ?? model.labelLengthMM
                    if length > 0 {
                        Text("About \(remaining / length) more at \(length) mm each.").foregroundStyle(.secondary)
                    }
                }
                if let named = model.loadedDrawerRoll, named.usageRoll == roll {
                    Text("Roll: \(named.name)").font(.caption).foregroundStyle(.secondary)
                }
                Text(roll.tag == nil
                     ? "Enter what’s left whenever you change untagged rolls, or name each roll in the tape drawer below so it keeps its own balance. Adjust for jams, feeds and prints made elsewhere."
                     : "Estimate from your starting amount and confirmed prints. Adjust for jams, feeds and prints made elsewhere.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.simulatedConnection ? "Simulator jobs use no tape."
                     : model.usagePrinter == nil ? "Connect your printer to track the loaded roll."
                     : "Recheck the tape to see this roll’s estimate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { model.refreshPrintUsage() }
        .onChange(of: model.usagePrinter) { _, _ in resetEditor() }
        .onChange(of: model.usageRoll) { _, _ in resetEditor() }
    }

    private var validAmount: Int? {
        guard let value = Int(amount.trimmingCharacters(in: .whitespaces)), value >= 0 else { return nil }
        return value
    }

    private func summary(for roll: UsageRoll, remaining: Int) -> String {
        let unit = roll.kind == .continuous ? "mm" : (remaining == 1 ? "label" : "labels")
        return "Estimated \(remaining.formatted()) \(unit) left"
    }

    private func save() {
        guard let value = validAmount, !model.busy, !model.servicingPrinter else { return }
        model.setRollRemaining(value)
        if model.usageError == nil { resetEditor() }
    }

    private func resetEditor() { editing = false; amount = "" }
}
#endif
