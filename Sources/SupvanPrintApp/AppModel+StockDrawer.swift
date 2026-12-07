#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels

// Tape drawer. The model never deducts tape. It moves a roll's balance between the
// shelf and the print ledger inside one locked transaction (StockDrawerLedger), and
// everything it shows about cost or shortage comes from numbers the owner entered.

/// Everything the add-roll form can supply. Optional parts stay nil unless entered.
struct DrawerRollDraft {
    var name = ""
    var kind: TapeKind = .continuous
    var widthMM: Int?
    var lengthMM: Int?
    var tag: String?
    var startingAmount: Int?
    var basis: BalanceBasis = .measured
    var purchase: RollPurchase?
    var presetID: UUID?
}

extension AppModel {
    private var drawerLedger: StockDrawerLedger { StockDrawerLedger(directory: store.directory) }

    /// The named roll recorded in the connected physical printer.
    var loadedDrawerRoll: DrawerRoll? { usagePrinter.flatMap { stockDrawer.loadedRoll(on: $0) } }

    func drawerBalance(of roll: DrawerRoll) -> Int? { stockDrawer.balance(of: roll, usage: printUsage) }

    func refreshStockDrawer() {
        guard persist else { return }
        do {
            let latest = try drawerLedger.drawer.load()
            if latest != stockDrawer { stockDrawer = latest }
            drawerError = nil
        } catch {
            drawerError = "Could not read the tape drawer. \(error.localizedDescription)"
        }
    }

    private func describe(_ error: Error) -> String {
        (error as? StockDrawerError).map { $0.description } ?? error.localizedDescription
    }

    /// One drawer change with the ledger. Returns nil, with `drawerError` set, if it could not be saved.
    @discardableResult
    private func drawerTransaction<T>(_ change: (inout StockDrawer, inout PrintUsage) throws -> T) -> T? {
        do {
            let value: T
            if persist {
                refreshPrintUsage() // settle any pending ledger edits first
                let result = try drawerLedger.transact(change)
                stockDrawer = result.drawer
                adoptUsage(result.usage)
                value = result.value
            } else {
                var drawer = stockDrawer
                var usage = printUsage
                value = try change(&drawer, &usage)
                stockDrawer = drawer
                adoptUsage(usage)
            }
            drawerError = nil
            return value
        } catch {
            drawerError = describe(error)
            return nil
        }
    }

    private var drawerBalanceEditable: Bool { !busy && !servicingPrinter }

    // MARK: Rolls

    @discardableResult
    func addDrawerRoll(_ draft: DrawerRollDraft) -> UUID? {
        let roll = DrawerRoll(name: draft.name, kind: draft.kind, tag: draft.tag, widthMM: draft.widthMM,
                              lengthMM: draft.kind == .dieCut ? draft.lengthMM : nil, createdAt: Date(),
                              presetID: draft.presetID, purchase: draft.purchase)
        guard drawerTransaction({ drawer, _ in
            try drawer.add(roll, startingAmount: draft.startingAmount, basis: draft.basis, at: Date())
        }) != nil else { return nil }
        drawerNotice = "Added “\(roll.name)”."
        return roll.id
    }

    @discardableResult
    func editDrawerRoll(_ id: UUID, name: String, widthMM: Int?, lengthMM: Int?, presetID: UUID?) -> Bool {
        drawerTransaction { drawer, _ in
            try drawer.edit(id, name: name, widthMM: widthMM, lengthMM: lengthMM, presetID: presetID, at: Date())
        } != nil
    }

    @discardableResult
    func setDrawerPurchase(_ purchase: RollPurchase?, for id: UUID) -> Bool {
        drawerTransaction { drawer, _ in try drawer.setPurchase(purchase, for: id, at: Date()) } != nil
    }

    @discardableResult
    func retireDrawerRoll(_ id: UUID) -> Bool {
        guard drawerBalanceEditable else { return false }
        return drawerTransaction { drawer, _ in try drawer.retire(id, at: Date()) } != nil
    }

    @discardableResult
    func restoreDrawerRoll(_ id: UUID) -> Bool {
        drawerTransaction { drawer, _ in try drawer.restore(id, at: Date()) } != nil
    }

    @discardableResult
    func addDrawerTest(_ test: MaterialTest, to id: UUID) -> Bool {
        drawerTransaction { drawer, _ in try drawer.addTest(test, to: id, at: Date()) } != nil
    }

    func removeDrawerTest(_ testID: UUID, from id: UUID) {
        drawerTransaction { drawer, _ in drawer.removeTest(testID, from: id) }
    }

    // MARK: Changing roll and correcting balances

    /// Put a roll in the connected printer, as the physical change the owner just made.
    @discardableResult
    func loadDrawerRoll(_ id: UUID) -> Bool {
        guard let printer = usagePrinter else {
            drawerNotice = "Connect your printer to load a roll."
            return false
        }
        return loadDrawerRoll(id, on: printer)
    }

    @discardableResult
    func loadDrawerRoll(_ id: UUID, on printer: UUID) -> Bool {
        guard drawerBalanceEditable else { return false }
        guard drawerTransaction({ drawer, usage in try drawer.load(id, on: printer, usage: &usage, at: Date()) }) != nil,
              let roll = stockDrawer.roll(id: id) else { return false }
        let balance = drawerBalance(of: roll)
        drawerNotice = "“\(roll.name)” is loaded. " + (balance.map { "Balance \($0.formatted()) \(roll.unit)." } ?? "No balance is recorded; enter what is left.")
        if let presetID = roll.presetID, stockPresets.preset(id: presetID) != nil { applyStockPreset(presetID) }
        return true
    }

    @discardableResult
    func unloadDrawerRoll(on printer: UUID? = nil) -> Bool {
        guard drawerBalanceEditable, let printer = printer ?? usagePrinter else { return false }
        return drawerTransaction { drawer, usage in drawer.unload(on: printer, usage: &usage, at: Date()) } != nil
    }

    @discardableResult
    func correctDrawerRoll(_ id: UUID, to amount: Int, basis: BalanceBasis) -> Bool {
        guard drawerBalanceEditable else { return false }
        return drawerTransaction { drawer, usage in try drawer.correct(id, to: amount, basis: basis, usage: &usage, at: Date()) } != nil
    }

    // MARK: What the printer reports

    /// Runs after every tape read. A chip that names exactly one drawer roll settles
    /// which roll is loaded. Everything else only produces warnings.
    func observeDrawerStock() {
        refreshStockDrawer() // another copy of the app may have added or loaded a roll
        // An empty drawer says nothing about the roll, so people who never use it see no prompts.
        guard let printer = usagePrinter, !stockDrawer.rolls.isEmpty else {
            drawerWarnings = []
            drawerUnknownChip = nil
            return
        }
        let detected = detectedStock
        let preview = stockDrawer.observe(printer: printer, detected: detected)
        drawerWarnings = preview.warnings
        drawerUnknownChip = preview.unknownChip
        guard preview.needsLoad, drawerBalanceEditable else { return } // try again on the next read
        guard let observation = drawerTransaction({ drawer, usage in
            try drawer.applyObservation(printer: printer, detected: detected, usage: &usage, at: Date())
        }) else { return }
        drawerWarnings = observation.warnings
        guard let id = observation.rollID, let roll = stockDrawer.roll(id: id) else { return }
        drawerNotice = "Recognised “\(roll.name)” by its chip."
        if let presetID = roll.presetID, stockPresets.preset(id: presetID) != nil { applyStockPreset(presetID) }
    }

    // MARK: Cost for the queue

    /// The pending batch's tape cost on the loaded named roll, only when its price and
    /// roll length were entered and nothing says the printer holds different stock.
    var queueTapeCost: DrawerJobCost? {
        guard !busy, let printer = usagePrinter, let roll = stockDrawer.loadedRoll(on: printer),
              roll.usageRoll == usageRoll, drawerWarnings.isEmpty else { return nil }
        let e = estimate
        guard e.labels > 0 else { return nil }
        return stockDrawer.jobCost(on: printer, units: roll.kind == .continuous ? e.tapeMM : e.labels)
    }
}
#endif
