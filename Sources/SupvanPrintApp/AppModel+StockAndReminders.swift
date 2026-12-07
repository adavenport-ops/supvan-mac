#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels

// Stock presets (#24) and expiry reminders (#21). Presets only choose density and
// the selected tape. The tape requirement checks and the per-roll usage ledger
// run exactly as before. Reminders are scheduled after a confirmed print through
// an injectable client, so tests never reach the real notification centre.

// MARK: Stock presets

extension AppModel {
    private var presetStore: StockPresetStore { StockPresetStore(directory: store.directory) }

    /// What the printer currently reports, or nil without a readable roll.
    var detectedStock: DetectedStock? {
        guard connected, !tapeNeedsRecheck, let tape else { return nil }
        return DetectedStock(tape)
    }

    var stockPresetMatch: StockMatch { stockPresets.match(detectedStock) }

    /// The preset in force, or nil once density has been changed by hand.
    var activeStockPreset: StockPreset? {
        guard let id = activeStockPresetID, let preset = stockPresets.preset(id: id),
              density == preset.density(within: profile.densityRange),
              preset.substrate == nil || proofSubstrate == preset.substrate else { return nil }
        return preset
    }

    func loadStockPresets() {
        guard persist else { return }
        do {
            stockPresets = try presetStore.load()
            stockPresetError = nil
        } catch {
            stockPresetError = "Could not read saved stock presets. \(error.localizedDescription)"
        }
    }

    private func commitStockPresets(_ change: (inout StockPresetBook) throws -> Void) -> Bool {
        do {
            if persist {
                stockPresets = try presetStore.update(change)
            } else {
                var book = stockPresets
                try change(&book)
                stockPresets = book
            }
            stockPresetError = nil
            return true
        } catch {
            stockPresetError = "\(error)"
            return false
        }
    }

    /// Save the current density and tape as a preset. A preset with an existing
    /// name is updated. `thisRoll` ties it to the loaded roll's chip ID; otherwise
    /// it matches any roll of the same size.
    @discardableResult
    func saveStockPreset(named name: String, thisRoll: Bool) -> Bool {
        guard !busy, !servicingPrinter else { return false }
        let stock = detectedStock
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = stockPresets.presets.first { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }
        let preset = StockPreset(id: existing?.id ?? UUID(), name: trimmed, kind: stock?.kind ?? tapeKind, density: density,
                                 rollTag: thisRoll ? stock?.tag : nil,
                                 widthMM: stock?.widthMM, lengthMM: stock.flatMap { $0.kind == .dieCut ? $0.lengthMM : nil },
                                 substrate: proofSubstrate)
        guard commitStockPresets({ try $0.save(preset) }) else { return false }
        activeStockPresetID = preset.id
        stockPresetNotice = "Saved “\(preset.name)”: \(preset.summary)."
        return true
    }

    func deleteStockPreset(_ id: UUID) {
        guard !busy else { return }
        _ = commitStockPresets { $0.remove(id: id) }
        if activeStockPresetID == id { activeStockPresetID = nil }
    }

    /// Manual choice from the menu or settings. Refuses a preset for the other
    /// stock kind when the printer has detected the loaded tape, so a mismatch
    /// is still reported by the usual tape checks rather than hidden.
    @discardableResult
    func applyStockPreset(_ id: UUID) -> Bool {
        guard !busy, !servicingPrinter, let preset = stockPresets.preset(id: id) else { return false }
        if let stock = detectedStock, stock.kind != preset.kind {
            stockPresetNotice = "“\(preset.name)” is for \(TapePreflight.name(of: preset.kind)) tape, but the printer detected \(TapePreflight.name(of: stock.kind)) tape."
            return false
        }
        use(preset)
        stockPresetNotice = "Using “\(preset.name)”: density \(density)."
        return true
    }

    private func use(_ preset: StockPreset) {
        if let substrate = preset.substrate { proofSubstrate = substrate }
        density = preset.density(within: profile.densityRange)
        if detectedStock == nil { tapeKind = preset.kind }
        activeStockPresetID = preset.id
    }

    /// Runs when the printer reports a different roll. Only an exact, unique
    /// match changes anything; otherwise the settings stay manual.
    func autoApplyStockPreset() {
        guard let stock = detectedStock else { return }
        guard lastPresetRoll != stock.identity else { return }
        // A roll swap during a job cannot change the job's density. Try again on the next read.
        guard !busy, !servicingPrinter else { return }
        lastPresetRoll = stock.identity
        switch stockPresets.match(stock) {
        case .exact(let preset):
            use(preset)
            stockPresetNotice = "Matched “\(preset.name)” for this roll. Density \(density)."
        case .ambiguous:
            activeStockPresetID = nil
            stockPresetNotice = "More than one preset matches this roll. Choose one, or keep the manual settings."
        case .none:
            activeStockPresetID = nil
            stockPresetNotice = stockPresets.presets.isEmpty ? nil : "No saved preset matches this roll. Settings are manual."
        }
    }
}

// MARK: Expiry reminders

extension AppModel {
    var reminderScheduler: ReminderScheduler {
        ReminderScheduler(store: ReminderLedgerStore(directory: store.directory), client: reminderClient)
    }

    func refreshReminders() {
        guard persist, let ledger = try? ReminderLedgerStore(directory: store.directory).load() else { return }
        if ledger != reminderLedger { reminderLedger = ledger }
    }

    /// Runs reminder changes one at a time, in the order requested.
    private func enqueueReminderWork(_ work: @escaping @MainActor () async -> Void) {
        let previous = reminderWork
        reminderWork = Task { @MainActor in
            await previous?.value
            await work()
        }
    }

    /// Called after a label's first confirmed print. Calling it again for the same
    /// label, as a reprint does, never adds a second notification.
    func scheduleReminder(_ request: ExpiryReminderRequest, history: ReminderHistoryTarget?) {
        guard persist else { return }
        let scheduler = reminderScheduler
        enqueueReminderWork { [weak self] in
            let outcome = await scheduler.schedule(request, history: history)
            self?.finishReminder(outcome)
        }
    }

    private func finishReminder(_ outcome: ReminderOutcome) {
        if let text = outcome.message { reminderNotice = text }
        refreshReminders()
    }

    func cancelReminder(id: String) {
        guard persist else { return }
        let scheduler = reminderScheduler
        enqueueReminderWork { [weak self] in
            await scheduler.cancel(id: id)
            self?.refreshReminders()
        }
    }

    /// Change the lead time of an existing reminder, or switch a cancelled one back on.
    func setReminderLead(id: String, daysBefore: Int) {
        guard persist else { return }
        let scheduler = reminderScheduler
        enqueueReminderWork { [weak self] in
            let outcome = await scheduler.reschedule(id: id, daysBefore: daysBefore)
            self?.finishReminder(outcome)
        }
    }

    /// Explicit request from History to set a reminder the label carries but has no record yet.
    func setReminder(for label: SavedLabel, history: ReminderHistoryTarget?) {
        guard let request = label.reminder else { return }
        scheduleReminder(request, history: history)
    }

    func reminderEntry(for label: SavedLabel) -> ReminderLedger.Entry? {
        label.reminder.flatMap { reminderLedger.entry(ExpiryReminder.identifier(title: $0.title, expiry: $0.expiry)) }
    }

    /// A notification click: show History with that label selected, or just History
    /// when the batch has aged out of the retained list.
    func openHistory(_ target: ReminderHistoryTarget?) {
        refreshHistory()
        showWorkspace(.history)
        guard let target, let batch = history.first(where: { $0.id == target.batch }),
              batch.labels.indices.contains(target.position) else { return }
        historyFocus = HistoryLabel.ID(batch: target.batch, position: target.position)
    }
}
#endif
