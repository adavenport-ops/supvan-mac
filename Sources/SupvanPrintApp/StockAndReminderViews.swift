#if os(macOS)
import SupvanCore
import SupvanLabels
import SwiftUI

/// Off / Chimes / Spoken. Shown wherever print settings appear.
struct PrintCuePicker: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        Picker("Sound cues", selection: Binding(get: { m.cueMode }, set: { m.cueMode = $0 })) {
            ForEach(PrintCueMode.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .help(m.cueMode.detail)
        Text(m.cueMode.detail).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// One-click choice of a saved preset. Choosing "Manual" keeps the current settings.
struct StockPresetPicker: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        if !m.stockPresets.presets.isEmpty {
            Picker("Stock preset", selection: Binding<UUID?>(
                get: { m.activeStockPreset?.id },
                set: { if let id = $0 { m.applyStockPreset(id) } else { m.activeStockPresetID = nil } })) {
                Text("Manual").tag(UUID?.none)
                ForEach(m.stockPresets.presets) { Text($0.name).tag(UUID?.some($0.id)) }
            }
        }
    }
}

struct StockPresetsSection: View {
    @EnvironmentObject var m: AppModel
    @State private var name = ""
    @State private var thisRoll = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stock presets").font(.headline)
            Text("Save the density and stock for a roll. The app uses a preset only when the printer reports exactly that roll or stock size; otherwise your settings stay manual.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            status
            ForEach(m.stockPresets.presets) { preset in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(preset.name).fontWeight(m.activeStockPreset?.id == preset.id ? .semibold : .regular)
                            if m.activeStockPreset?.id == preset.id { Image(systemName: "checkmark").accessibilityLabel("In use") }
                        }
                        Text(preset.summary).font(.caption).foregroundStyle(.secondary)
                        if !preset.matchesAutomatically {
                            Text("Manual only. Save it with the roll loaded to match it automatically.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Button("Use") { m.applyStockPreset(preset.id) }
                    Button { m.deleteStockPreset(preset.id) } label: { Image(systemName: "trash") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete preset \(preset.name)")
                }
                .disabled(m.busy || m.servicingPrinter)
            }
            HStack {
                TextField("Preset name", text: $name)
                    .frame(maxWidth: 200)
                    .accessibilityLabel("Preset name")
                    .onSubmit(save)
                Button(existing == nil ? "Save Current Settings" : "Update “\(existing?.name ?? "")”", action: save)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Picker("Tape appearance", selection: $m.proofSubstrate) {
                ForEach(PaperSubstrate.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .help("Saved with this preset and used when previewing a label on this stock.")
            if m.detectedStock?.tag != nil {
                Toggle("Only this roll (chip ID)", isOn: $thisRoll)
                    .help("Off matches any roll of the same size")
            }
            if let error = m.stockPresetError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
        .disabled(m.busy || m.servicingPrinter)
    }

    private var existing: StockPreset? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        return m.stockPresets.presets.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
    }

    @ViewBuilder
    private var status: some View {
        if let notice = m.stockPresetNotice {
            Text(notice).font(.callout)
        } else if m.connected, m.detectedStock == nil {
            Text("The printer has not reported the loaded roll, so settings stay manual. Recheck the tape to try again.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func save() {
        if m.saveStockPreset(named: name, thisRoll: thisRoll && m.detectedStock?.tag != nil) { name = "" }
    }
}

/// Scheduled reminders, with the lead time and a way to cancel each.
struct ExpiryRemindersSection: View {
    @EnvironmentObject var m: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Label expiry reminders are notifications on this Mac, set when a label with a reminder prints. Printing the same label again does not add another.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let notice = m.reminderNotice { Text(notice).font(.callout) }
            let entries = m.reminderLedger.scheduled
            if entries.isEmpty {
                Text("No reminders scheduled.").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title).lineLimit(1)
                        Text("Expires \(entry.expiry) · reminds \(entry.fire)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Stepper("\(entry.daysBefore) d before", value: Binding(
                        get: { entry.daysBefore },
                        set: { m.setReminderLead(id: entry.id, daysBefore: $0) }), in: LabelDateField.allowedReminderLeads)
                        .fixedSize().monospacedDigit()
                        .accessibilityLabel("Days before expiry for \(entry.title)")
                    Button("Cancel") { m.cancelReminder(id: entry.id) }
                }
            }
        }
        .padding(.vertical, 8)
        .onAppear { m.refreshReminders() }
    }
}

/// The reminder state of the selected History label, with the actions that apply.
struct HistoryReminderRow: View {
    @EnvironmentObject var m: AppModel
    let label: SavedLabel
    let target: ReminderHistoryTarget

    var body: some View {
        if let request = label.reminder {
            let entry = m.reminderEntry(for: label)
            HStack {
                Image(systemName: "bell").accessibilityHidden(true)
                Text(summary(request, entry)).font(.callout).foregroundStyle(.secondary)
                Spacer()
                if entry?.state == .scheduled {
                    Button("Cancel Reminder") { m.cancelReminder(id: entry?.id ?? "") }
                } else if let entry {
                    Button("Remind Again") { m.setReminderLead(id: entry.id, daysBefore: request.daysBefore) }
                } else {
                    Button("Set Reminder") { m.setReminder(for: label, history: target) }
                }
            }
            .onAppear { m.refreshReminders() }
        }
    }

    private func summary(_ request: ExpiryReminderRequest, _ entry: ReminderLedger.Entry?) -> String {
        switch entry?.state {
        case .scheduled: return "Reminder \(entry?.fire ?? "") for \(request.expiry)"
        case .cancelled: return "Reminder cancelled. Label expires \(request.expiry)"
        case nil: return "No reminder is set. Label expires \(request.expiry)"
        }
    }
}

struct StockPresetMenu: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        if !app.stockPresets.presets.isEmpty {
            Menu("Stock Preset") {
                ForEach(app.stockPresets.presets) { preset in
                    Button {
                        app.applyStockPreset(preset.id)
                    } label: {
                        Text(app.activeStockPreset?.id == preset.id ? "✓ \(preset.name)" : preset.name)
                    }
                }
                Divider()
                Button("Manual Settings") { app.activeStockPresetID = nil }
            }
            .disabled(app.busy || app.servicingPrinter)
        }
    }
}
#endif
