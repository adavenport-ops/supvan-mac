import Foundation
import SupvanCore
import SupvanLabels
import XCTest

/// Offline. Every test uses a temporary directory or an in-memory value.
final class StockDrawerTests: XCTestCase {
    private let printerA = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
    private let printerB = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
    private let rollA = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private let rollB = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private let chipRoll = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000003")!
    private let chip = "AABBCCDDEEFF12"
    private let t0 = Date(timeIntervalSince1970: 1_796_000_000)

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    /// A workspace copied from the checked-in fixture: two printers, two untagged rolls, one chip roll.
    private func fixtureWorkspace() throws -> (directory: URL, ledger: StockDrawerLedger) {
        let directory = try temporaryDirectory()
        for (name, target) in [("two-printers-print-usage", "print-usage.json"), ("two-printers-stock-drawer", "stock-drawer.json")] {
            let source = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/stock-drawer"))
            try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent(target))
        }
        return (directory, StockDrawerLedger(directory: directory))
    }

    private func untagged(_ name: String, width: Int = 15, at date: Date? = nil) -> DrawerRoll {
        DrawerRoll(name: name, kind: .continuous, widthMM: width, createdAt: date ?? t0)
    }

    // MARK: Fixture and reporting

    func testInterruptedRollTransferCompletesBeforeNextPrintConfirmation() throws {
        let (directory, ledger) = try fixtureWorkspace()
        let usageFile = directory.appendingPathComponent("print-usage.json")
        let drawerFile = directory.appendingPathComponent("stock-drawer.json")
        let journal = directory.appendingPathComponent("stock-drawer-transfer.json")
        let before = try Data(contentsOf: usageFile)
        let printer = UUID()
        let roll = UsageRoll(kind: .continuous, tag: nil)
        try ledger.transact { _, usage in usage.setRemaining(1000, for: roll, printer: printer) }
        let after: [String: Any] = [
            "usage": try JSONSerialization.jsonObject(with: Data(contentsOf: usageFile)),
            "drawer": try JSONSerialization.jsonObject(with: Data(contentsOf: drawerFile))
        ]
        // The drawer reached disk; the process stopped before the usage file did.
        try JSONSerialization.data(withJSONObject: after).write(to: journal, options: .atomic)
        try before.write(to: usageFile, options: .atomic)
        let run = UUID()
        for _ in 0..<2 {
            try ledger.usage.update { $0.record(printer: printer, roll: roll, run: run, completed: 1, lengthMM: 45) }
        }
        let restored = try ledger.usage.load()
        XCTAssertEqual(restored.remaining(for: roll, printer: printer), 955)
        XCTAssertEqual(restored.confirmed(for: printer), 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    }

    func testFixtureDecodesAndReportsEachRollsBalanceFromWhereItLives() throws {
        let (_, ledger) = try fixtureWorkspace()
        let drawer = try ledger.drawer.load()
        let usage = try ledger.usage.load()
        XCTAssertEqual(drawer.activeRolls.map(\.name), ["Clear chip roll", "Studio white A", "Studio white B"])
        XCTAssertEqual(drawer.balance(of: try XCTUnwrap(drawer.roll(id: rollA)), usage: usage), 340, "loaded: the ledger slot")
        XCTAssertEqual(drawer.balance(of: try XCTUnwrap(drawer.roll(id: rollB)), usage: usage), 800, "shelf: the parked amount")
        XCTAssertEqual(drawer.balance(of: try XCTUnwrap(drawer.roll(id: chipRoll)), usage: usage), 1200,
                       "loaded on printer B: B's slot, not the stale slot on printer A")
        let reliability = drawer.reliability(of: try XCTUnwrap(drawer.roll(id: rollA)), usage: usage)
        XCTAssertEqual(reliability.usedSince, 60)
        XCTAssertEqual(reliability.summary(unit: "mm") { _ in "STAMP" }, "Measured STAMP · 60 mm of confirmed output since")
        let shelf = drawer.reliability(of: try XCTUnwrap(drawer.roll(id: rollB)), usage: usage)
        XCTAssertEqual(shelf.summary(unit: "mm") { _ in "STAMP" }, "Estimated STAMP · no confirmed output since · loaded 2 times since")
        XCTAssertEqual(drawer.roll(id: chipRoll)?.tests.first?.conditionsSummary, "Freezer · -18 °C · 72 h · on glass jar")
    }

    func testBalanceWithNoCorrectionOrNoAmountSaysSo() {
        let none = BalanceReliability(amount: nil, correction: nil, usedSince: nil, movesSince: 0)
        XCTAssertTrue(none.summary(unit: "mm") { _ in "" }.hasPrefix("No balance recorded"))
        let legacy = BalanceReliability(amount: 120, correction: nil, usedSince: nil, movesSince: 0)
        XCTAssertEqual(legacy.summary(unit: "mm") { _ in "" }, "120 mm, entered before the drawer. No correction recorded.")
    }

    func testRaisingABalanceAfterTheCorrectionDoesNotClaimNegativeUse() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        try drawer.add(untagged("Spare"), startingAmount: 100, basis: .counted, at: t0)
        let id = try XCTUnwrap(drawer.rolls.first?.id)
        try drawer.load(id, on: printerA, usage: &usage, at: t0)
        usage.setRemaining(500, for: UsageRoll(kind: .continuous, tag: nil), printer: printerA)
        XCTAssertNil(drawer.reliability(of: try XCTUnwrap(drawer.roll(id: id)), usage: usage).usedSince)
    }

    // MARK: Two untagged rolls of identical stock, one deduction path

    func testTwoIdenticalUntaggedRollsKeepSeparateBalancesAcrossSwapsAndPrints() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        try drawer.add(untagged("White A"), startingAmount: 500, basis: .measured, at: t0)
        try drawer.add(untagged("White B"), startingAmount: 300, basis: .measured, at: t0)
        let a = try XCTUnwrap(drawer.activeRolls.first { $0.name == "White A" })
        let b = try XCTUnwrap(drawer.activeRolls.first { $0.name == "White B" })
        let slot = a.usageRoll
        XCTAssertEqual(slot, b.usageRoll, "the printer cannot tell these rolls apart")

        try drawer.load(a.id, on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 500)
        usage.record(printer: printerA, roll: slot, run: UUID(), completed: 3, lengthMM: 50)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 350)

        try drawer.load(b.id, on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 300)
        XCTAssertEqual(drawer.roll(id: a.id)?.shelfAmount, 350)
        usage.record(printer: printerA, roll: slot, run: UUID(), completed: 1, lengthMM: 50)

        try drawer.load(a.id, on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 350)
        XCTAssertEqual(drawer.roll(id: b.id)?.shelfAmount, 250)
        XCTAssertNil(drawer.roll(id: a.id)?.shelfAmount, "a loaded roll's balance has one copy, in the ledger")
        XCTAssertEqual(usage.confirmed(for: printerA), 4)
    }

    func testRollChangesNeverReplayOrDuplicateDeductions() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        try drawer.add(untagged("White A"), startingAmount: 500, at: t0)
        try drawer.add(untagged("White B"), startingAmount: 500, at: t0)
        let ids = drawer.activeRolls.map(\.id)
        let slot = UsageRoll(kind: .continuous, tag: nil)
        let run = UUID()
        try drawer.load(ids[0], on: printerA, usage: &usage, at: t0)
        usage.record(printer: printerA, roll: slot, run: run, completed: 2, lengthMM: 40)
        let confirmedBefore = usage.confirmed(for: printerA)
        let combinedBefore = (drawer.balance(of: drawer.roll(id: ids[0])!, usage: usage) ?? 0)
            + (drawer.balance(of: drawer.roll(id: ids[1])!, usage: usage) ?? 0)

        try drawer.load(ids[1], on: printerA, usage: &usage, at: t0)
        try drawer.load(ids[0], on: printerA, usage: &usage, at: t0)
        let combinedAfter = (drawer.balance(of: drawer.roll(id: ids[0])!, usage: usage) ?? 0)
            + (drawer.balance(of: drawer.roll(id: ids[1])!, usage: usage) ?? 0)
        XCTAssertEqual(combinedAfter, combinedBefore, "swapping only moves numbers")
        XCTAssertEqual(usage.confirmed(for: printerA), confirmedBefore)

        // The same checkpoint arriving again after the swaps, then one more copy.
        for count in [2, 1, 2, 3] {
            usage.record(printer: printerA, roll: slot, run: run, completed: count, lengthMM: 40)
        }
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 500 - 3 * 40)
        XCTAssertEqual(usage.confirmed(for: printerA), 3)
        XCTAssertEqual(drawer.roll(id: ids[1])?.shelfAmount, 500, "the other roll was never charged")
    }

    func testFirstLoadAdoptsAnEstimateAlreadyInTheLedgerButLaterSwapsDoNot() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        let slot = UsageRoll(kind: .continuous, tag: nil)
        usage.setRemaining(275, for: slot, printer: printerA) // entered before the drawer existed
        try drawer.add(untagged("Old roll"), at: t0)
        try drawer.add(untagged("New roll"), at: t0)
        let old = drawer.activeRolls.first { $0.name == "Old roll" }!.id
        let new = drawer.activeRolls.first { $0.name == "New roll" }!.id
        try drawer.load(old, on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 275)
        XCTAssertTrue(drawer.events(for: old).contains { $0.kind == .loaded && $0.detail?.contains("already in the ledger") == true })
        try drawer.load(new, on: printerA, usage: &usage, at: t0)
        XCTAssertNil(usage.remaining(for: slot, printer: printerA), "a roll with no recorded balance must not inherit the last roll's")
        XCTAssertEqual(drawer.roll(id: old)?.shelfAmount, 275)
    }

    // MARK: Isolation between printers and between rolls

    func testChipRollMovedToAnotherPrinterBringsItsOwnBalanceNotAStaleSlot() throws {
        let (_, ledger) = try fixtureWorkspace()
        let result = try ledger.transact { drawer, usage in
            try drawer.load(chipRoll, on: printerA, usage: &usage, at: t0)
        }
        let slot = UsageRoll(kind: .continuous, tag: chip)
        XCTAssertEqual(result.usage.remaining(for: slot, printer: printerA), 1200, "printer B's balance, not the stale 2000 left on A")
        XCTAssertEqual(result.drawer.loadedRoll(on: printerA)?.id, chipRoll)
        XCTAssertNil(result.drawer.loadedRoll(on: printerB))
        // Printer A's previous untagged roll went to the shelf with its number and left no copy in the slot.
        XCTAssertEqual(result.drawer.roll(id: rollA)?.shelfAmount, 340)
        XCTAssertNil(result.usage.remaining(for: UsageRoll(kind: .continuous, tag: nil), printer: printerA))
        XCTAssertEqual(result.usage.confirmed(for: printerA), 12)
        XCTAssertEqual(result.usage.confirmed(for: printerB), 5)
    }

    func testChipRollReturningToItsLastPrinterKeepsTheLedgerNumberItEarned() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        let roll = DrawerRoll(name: "Chip", kind: .continuous, tag: chip, widthMM: 15, createdAt: t0)
        try drawer.add(roll, startingAmount: 1000, at: t0)
        let id = drawer.rolls[0].id
        let slot = roll.usageRoll
        try drawer.load(id, on: printerA, usage: &usage, at: t0)
        usage.record(printer: printerA, roll: slot, run: UUID(), completed: 2, lengthMM: 100)
        drawer.unload(on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(drawer.roll(id: id)?.shelfAmount, 800)
        XCTAssertNil(drawer.loadedRoll(on: printerA))
        try drawer.load(id, on: printerA, usage: &usage, at: t0)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 800)
    }

    func testLoadingARollRecordedElsewhereTakesItOutOfTheOtherPrinter() throws {
        let (_, ledger) = try fixtureWorkspace()
        let slotA = UsageRoll(kind: .continuous, tag: nil)
        let result = try ledger.transact { drawer, usage in
            try drawer.load(rollA, on: printerB, usage: &usage, at: t0)
        }
        XCTAssertNil(result.drawer.loadedRoll(on: printerA))
        XCTAssertEqual(result.drawer.loadedRoll(on: printerB)?.id, rollA)
        XCTAssertEqual(result.drawer.roll(id: chipRoll)?.shelfAmount, 1200, "B's chip roll was parked")
        XCTAssertEqual(result.usage.remaining(for: slotA, printer: printerB), 340)
        XCTAssertNil(result.usage.remaining(for: slotA, printer: printerA))
        XCTAssertEqual(result.drawer.holder(of: rollA), printerB)
    }

    func testCorrectionWritesWhereTheRollLivesAndResetsTheMoveCount() throws {
        let (_, ledger) = try fixtureWorkspace()
        let result = try ledger.transact { drawer, usage in
            try drawer.correct(rollA, to: 355, basis: .measured, usage: &usage, at: t0)
            try drawer.correct(rollB, to: 790, basis: .counted, usage: &usage, at: t0.addingTimeInterval(60))
        }
        XCTAssertEqual(result.usage.remaining(for: UsageRoll(kind: .continuous, tag: nil), printer: printerA), 355)
        XCTAssertEqual(result.drawer.roll(id: rollB)?.shelfAmount, 790)
        let loadedCorrection = try XCTUnwrap(result.drawer.roll(id: rollA)?.lastCorrection)
        XCTAssertEqual(loadedCorrection.previous, 340)
        XCTAssertEqual(loadedCorrection.printer, printerA)
        let shelfCorrection = try XCTUnwrap(result.drawer.roll(id: rollB)?.lastCorrection)
        XCTAssertEqual(shelfCorrection.previous, 800)
        XCTAssertNil(shelfCorrection.printer)
        XCTAssertEqual(result.drawer.roll(id: rollB)?.movedSinceCorrection, 0)
        XCTAssertThrowsError(try ledger.transact { drawer, usage in try drawer.correct(rollA, to: -1, basis: .measured, usage: &usage, at: t0) })
        XCTAssertEqual(try ledger.usage.load().remaining(for: UsageRoll(kind: .continuous, tag: nil), printer: printerA), 355,
                       "a refused correction writes nothing")
    }

    // MARK: Matching what the printer reports

    func testChipRecognisedLoadsTheRightRollAndUnknownChipOnlyWarns() throws {
        let (_, ledger) = try fixtureWorkspace()
        // Printer A reports the chip roll that the record places in printer B.
        let known = DetectedStock(kind: .continuous, tag: chip, widthMM: 15, lengthMM: 0)
        let preview = try ledger.drawer.load().observe(printer: printerA, detected: known)
        XCTAssertEqual(preview.rollID, chipRoll)
        XCTAssertTrue(preview.needsLoad)
        let applied = try ledger.transact { drawer, usage in
            try drawer.applyObservation(printer: printerA, detected: known, usage: &usage, at: t0)
        }
        XCTAssertFalse(applied.value.needsLoad)
        XCTAssertEqual(applied.drawer.loadedRoll(on: printerA)?.id, chipRoll)

        let stranger = DetectedStock(kind: .continuous, tag: "0123456789ABCD", widthMM: 15, lengthMM: 0)
        let observation = applied.drawer.observe(printer: printerA, detected: stranger)
        XCTAssertEqual(observation.unknownChip, "0123456789ABCD")
        XCTAssertFalse(observation.needsLoad)
        XCTAssertTrue(observation.warnings.first?.contains("not in the drawer") == true)
    }

    func testUntaggedReportNeverChangesTheRecordButFlagsRealMismatches() throws {
        let (_, ledger) = try fixtureWorkspace()
        let drawer = try ledger.drawer.load()
        let sameStock = DetectedStock(kind: .continuous, tag: nil, widthMM: 15, lengthMM: 0)
        XCTAssertEqual(drawer.observe(printer: printerA, detected: sameStock), StockDrawer.Observation())
        XCTAssertEqual(drawer.observe(printer: printerA, detected: nil).warnings, [])
        let narrower = DetectedStock(kind: .continuous, tag: nil, widthMM: 12, lengthMM: 0)
        XCTAssertEqual(drawer.observe(printer: printerA, detected: narrower).warnings,
                       ["“Studio white A” is saved as 15 mm wide, but the printer reports 12 mm."])
        let die = DetectedStock(kind: .dieCut, tag: nil, widthMM: 12, lengthMM: 40)
        XCTAssertTrue(drawer.observe(printer: printerA, detected: die).warnings[0].contains("die-cut tape"))
        // Printer B holds a chip roll but reports no chip.
        let chipless = drawer.observe(printer: printerB, detected: sameStock)
        XCTAssertTrue(chipless.warnings.first?.contains("no chip") == true)
        XCTAssertEqual(drawer.loadedRoll(on: printerB)?.id, chipRoll, "observing alone changes nothing")
    }

    // MARK: Cost and shortage come only from entered data

    func testJobCostNeedsBothPriceAndRollLength() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        try drawer.add(untagged("Plain"), startingAmount: 1000, at: t0)
        let id = drawer.rolls[0].id
        try drawer.load(id, on: printerA, usage: &usage, at: t0)
        XCTAssertNil(drawer.jobCost(on: printerA, units: 100), "no price entered")
        try drawer.setPurchase(RollPurchase(priceMinor: 699, currency: "gbp", rollAmount: nil), for: id, at: t0)
        XCTAssertNil(drawer.jobCost(on: printerA, units: 100), "price without a roll length gives no unit cost")
        try drawer.setPurchase(RollPurchase(priceMinor: 0, currency: "GBP", rollAmount: 8000), for: id, at: t0)
        XCTAssertNil(drawer.jobCost(on: printerA, units: 100), "a zero price is not a cost")
        try drawer.setPurchase(RollPurchase(priceMinor: 800, currency: "GBP", rollAmount: 8000), for: id, at: t0)
        let cost = try XCTUnwrap(drawer.jobCost(on: printerA, units: 550))
        XCTAssertEqual(cost.minorUnits, 55, accuracy: 1e-9)
        XCTAssertEqual(cost.currency, "GBP")
        XCTAssertEqual(cost.rollName, "Plain")
        XCTAssertNil(drawer.jobCost(on: printerB, units: 550), "another printer's loaded roll is not this one")
        try drawer.setPurchase(nil, for: id, at: t0)
        XCTAssertNil(drawer.jobCost(on: printerA, units: 550))
    }

    func testDieCutCostIsPerLabelAndShortageNeedsAKnownBalance() throws {
        var roll = DrawerRoll(name: "Tags", kind: .dieCut, widthMM: 12, lengthMM: 40, createdAt: t0,
                              purchase: RollPurchase(priceMinor: 1200, currency: "USD", rollAmount: 300))
        XCTAssertEqual(roll.purchase?.minorPerUnit ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(roll.unit, "labels")
        XCTAssertNil(roll.shortage(needed: 50, balance: nil), "an unknown balance is not a shortage")
        XCTAssertNil(roll.shortage(needed: 50, balance: 50))
        XCTAssertEqual(roll.shortage(needed: 50, balance: 42), 8)
        roll.purchase = nil
        XCTAssertNil(roll.purchase?.minorPerUnit)
    }

    func testMoneyParsingKeepsExactMinorUnits() {
        XCTAssertEqual(DrawerCurrency.minorUnits(from: "6.99", currency: "GBP"), 699)
        XCTAssertEqual(DrawerCurrency.minorUnits(from: "6,99", currency: "EUR"), 699)
        XCTAssertEqual(DrawerCurrency.minorUnits(from: "7", currency: "USD"), 700)
        XCTAssertEqual(DrawerCurrency.minorUnits(from: ".5", currency: "USD"), 50)
        XCTAssertEqual(DrawerCurrency.minorUnits(from: "700", currency: "JPY"), 700)
        XCTAssertNil(DrawerCurrency.minorUnits(from: "700.5", currency: "JPY"))
        XCTAssertEqual(DrawerCurrency.minorUnits(from: "1.250", currency: "KWD"), 1250)
        for bad in ["", "abc", "1.2.3", "1,2,3", "-4", "6.999", "£6.99", "1e3"] {
            XCTAssertNil(DrawerCurrency.minorUnits(from: bad, currency: "GBP"), bad)
        }
        XCTAssertEqual(DrawerCurrency.normalised(" gbp "), "GBP")
        XCTAssertNil(DrawerCurrency.normalised("pound"))
    }

    // MARK: Validation, retiring, tests

    func testNamesAndChipsAreUniqueAmongRollsInUse() throws {
        var drawer = StockDrawer()
        try drawer.add(DrawerRoll(name: "Chip", kind: .continuous, tag: chip, createdAt: t0), at: t0)
        XCTAssertThrowsError(try drawer.add(DrawerRoll(name: "chip", kind: .continuous, createdAt: t0), at: t0)) {
            XCTAssertEqual($0 as? StockDrawerError, .duplicateName("Chip"))
        }
        XCTAssertThrowsError(try drawer.add(DrawerRoll(name: "Other", kind: .continuous, tag: chip.lowercased(), createdAt: t0), at: t0)) {
            XCTAssertEqual($0 as? StockDrawerError, .duplicateChip("Chip"))
        }
        XCTAssertThrowsError(try drawer.add(DrawerRoll(name: " ", kind: .continuous, createdAt: t0), at: t0))
        XCTAssertThrowsError(try drawer.add(DrawerRoll(name: String(repeating: "x", count: 41), kind: .continuous, createdAt: t0), at: t0))
        XCTAssertThrowsError(try drawer.add(DrawerRoll(name: "Wide", kind: .continuous, widthMM: 300, createdAt: t0), at: t0))
        XCTAssertThrowsError(try drawer.add(untagged("Negative"), startingAmount: -5, at: t0))
        XCTAssertEqual(drawer.rolls.count, 1, "refused rolls leave no trace")
        XCTAssertEqual(drawer.events.count, 1)
        // A zero chip is not a chip.
        let zero = DrawerRoll(name: "Zero", kind: .continuous, tag: "00000000000000", createdAt: t0)
        XCTAssertNil(zero.tag)
    }

    func testRetiredRollsFreeTheirNameAndChipAndLoadedRollsCannotRetire() throws {
        var drawer = StockDrawer()
        var usage = PrintUsage()
        try drawer.add(DrawerRoll(name: "Chip", kind: .continuous, tag: chip, createdAt: t0), startingAmount: 10, at: t0)
        let id = drawer.rolls[0].id
        try drawer.load(id, on: printerA, usage: &usage, at: t0)
        XCTAssertThrowsError(try drawer.retire(id, at: t0)) { XCTAssertEqual($0 as? StockDrawerError, .rollInUse("Chip")) }
        drawer.unload(on: printerA, usage: &usage, at: t0)
        try drawer.retire(id, at: t0)
        XCTAssertTrue(drawer.activeRolls.isEmpty)
        XCTAssertThrowsError(try drawer.load(id, on: printerA, usage: &usage, at: t0)) { XCTAssertEqual($0 as? StockDrawerError, .rollRetired) }
        try drawer.add(DrawerRoll(name: "Chip", kind: .continuous, tag: chip, createdAt: t0), at: t0)
        XCTAssertThrowsError(try drawer.restore(id, at: t0), "the name and chip are in use again")
        XCTAssertEqual(drawer.retiredRolls.count, 1)
        XCTAssertEqual(drawer.observe(printer: printerA, detected: DetectedStock(kind: .continuous, tag: chip, widthMM: 15, lengthMM: 0)).rollID,
                       drawer.activeRolls[0].id, "a chip matches the roll in use, not the retired one")
    }

    func testMaterialTestRecordsConditionsAsEnteredAndRefusesEmptyOrImpossibleNotes() throws {
        var drawer = StockDrawer()
        try drawer.add(untagged("Tested"), at: t0)
        let id = drawer.rolls[0].id
        let test = MaterialTest(at: t0, environment: .moisture, temperatureC: 22, humidityPercent: 85, durationHours: 48,
                                surface: "  cardboard ", density: 6, result: .held, note: " Edges stayed flat. ")
        try drawer.addTest(test, to: id, at: t0)
        let saved = try XCTUnwrap(drawer.roll(id: id)?.tests.first)
        XCTAssertEqual(saved.note, "Edges stayed flat.")
        XCTAssertEqual(saved.conditionsSummary, "Moisture · 22 °C · 48 h · 85% humidity · on cardboard · density 6")
        XCTAssertTrue(drawer.events(for: id).contains { $0.kind == .tested })
        try drawer.addTest(test, to: id, at: t0)
        XCTAssertEqual(drawer.roll(id: id)?.tests.count, 1, "the same note is not added twice")
        XCTAssertThrowsError(try drawer.addTest(MaterialTest(at: t0, environment: .freezer), to: id, at: t0)) {
            XCTAssertEqual($0 as? StockDrawerError, .testNeedsDetail)
        }
        XCTAssertThrowsError(try drawer.addTest(MaterialTest(at: t0, environment: .freezer, humidityPercent: 140, note: "x"), to: id, at: t0))
        XCTAssertThrowsError(try drawer.addTest(MaterialTest(at: t0, environment: .freezer, note: String(repeating: "n", count: 501)), to: id, at: t0))
        XCTAssertEqual(MaterialTest(at: t0, environment: .other, result: .failed).conditionsSummary, "Other")
        drawer.removeTest(saved.id, from: id)
        XCTAssertTrue(drawer.roll(id: id)?.tests.isEmpty == true)
    }

    func testEditKeepsKindAndChipFixedAndLogsOnlyRealChanges() throws {
        var drawer = StockDrawer()
        try drawer.add(DrawerRoll(name: "Chip", kind: .continuous, tag: chip, widthMM: 15, createdAt: t0), at: t0)
        let id = drawer.rolls[0].id
        let preset = UUID()
        try drawer.edit(id, name: "Chip renamed", widthMM: 12, lengthMM: nil, presetID: preset, at: t0)
        XCTAssertEqual(drawer.roll(id: id)?.tag, chip)
        XCTAssertEqual(drawer.roll(id: id)?.kind, .continuous)
        XCTAssertEqual(drawer.roll(id: id)?.presetID, preset)
        let count = drawer.events.count
        try drawer.edit(id, name: "Chip renamed", widthMM: 12, lengthMM: nil, presetID: preset, at: t0)
        XCTAssertEqual(drawer.events.count, count)
        XCTAssertThrowsError(try drawer.edit(UUID(), name: "x", widthMM: nil, lengthMM: nil, presetID: nil, at: t0))
    }

    func testEventHistoryIsBounded() throws {
        var drawer = StockDrawer()
        try drawer.add(untagged("Busy"), at: t0)
        let id = drawer.rolls[0].id
        var usage = PrintUsage()
        for i in 0..<(StockDrawer.eventLimit + 50) { try drawer.correct(id, to: i, basis: .counted, usage: &usage, at: t0) }
        XCTAssertEqual(drawer.events.count, StockDrawer.eventLimit)
        XCTAssertEqual(drawer.events.last?.to, StockDrawer.eventLimit + 49)
    }

    // MARK: Storage

    func testStoreRoundTripsAndKeepsADamagedFileUntouched() throws {
        let directory = try temporaryDirectory()
        let store = StockDrawerStore(directory: directory)
        XCTAssertEqual(try store.load(), StockDrawer())
        try store.update { try $0.add(untagged("Saved"), startingAmount: 42, basis: .measured, at: t0) }
        let restored = try StockDrawerStore(directory: directory).load()
        XCTAssertEqual(restored.rolls.first?.shelfAmount, 42)
        XCTAssertEqual(restored.rolls.first?.lastCorrection?.at, t0)
        let file = directory.appendingPathComponent("stock-drawer.json")
        let bytes = Data("not json".utf8)
        try bytes.write(to: file)
        XCTAssertThrowsError(try store.update { _ in })
        XCTAssertThrowsError(try StockDrawerLedger(directory: directory).transact { _, _ in })
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("print-usage.json").path),
                       "a damaged drawer stops the transaction before the ledger is written")
    }

    func testSubSecondTimesSurviveTheFileSoSameSecondEventsKeepTheirOrder() throws {
        let directory = try temporaryDirectory()
        let ledger = StockDrawerLedger(directory: directory)
        let moment = Date(timeIntervalSince1970: 1_796_000_000.123)
        let (id, _, _) = try (ledger.transact { drawer, usage -> UUID in
            try drawer.add(untagged("Quick"), startingAmount: 50, at: moment)
            let id = drawer.rolls[0].id
            try drawer.load(id, on: printerA, usage: &usage, at: moment.addingTimeInterval(0.001))
            try drawer.correct(id, to: 40, basis: .measured, usage: &usage, at: moment.addingTimeInterval(0.002))
            return id
        })
        let reloaded = try ledger.drawer.load()
        XCTAssertEqual(reloaded.events(for: id).map(\.kind), [.corrected, .loaded, .added], "newest first, as recorded")
        XCTAssertEqual(reloaded.events(for: id).last?.at.timeIntervalSince1970 ?? 0, 1_796_000_000.123, accuracy: 0.0005)
        // A hand-written file with whole-second times, as the checked-in fixture has, still reads.
        XCTAssertEqual(try fixtureWorkspace().ledger.drawer.load().rolls.count, 3)
    }

    func testFailedTransactionWritesNeitherFile() throws {
        let (directory, ledger) = try fixtureWorkspace()
        let usageBefore = try Data(contentsOf: directory.appendingPathComponent("print-usage.json"))
        let drawerBefore = try Data(contentsOf: directory.appendingPathComponent("stock-drawer.json"))
        XCTAssertThrowsError(try ledger.transact { drawer, usage in
            try drawer.load(rollB, on: printerA, usage: &usage, at: t0)
            try drawer.correct(UUID(), to: 1, basis: .measured, usage: &usage, at: t0)
        })
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("print-usage.json")), usageBefore)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("stock-drawer.json")), drawerBefore)
    }

    // MARK: Two processes, two printers, one history

    func testConcurrentPrintersCorrectionsAndNotesKeepEveryRecord() async throws {
        let directory = try temporaryDirectory()
        let setup = StockDrawerLedger(directory: directory)
        let slot = UsageRoll(kind: .continuous, tag: nil)
        var shelfRoll = UUID()
        _ = try setup.transact { drawer, usage in
            try drawer.add(untagged("On A"), startingAmount: 1000, at: t0)
            try drawer.add(untagged("On B"), startingAmount: 1000, at: t0)
            try drawer.add(untagged("Shelf"), startingAmount: 1000, at: t0)
            let byName = Dictionary(uniqueKeysWithValues: drawer.rolls.map { ($0.name, $0.id) })
            try drawer.load(byName["On A"]!, on: printerA, usage: &usage, at: t0)
            try drawer.load(byName["On B"]!, on: printerB, usage: &usage, at: t0)
            shelfRoll = byName["Shelf"]!
        }
        let eventsBefore = try setup.drawer.load().events.count
        let (a, b, shelf) = (printerA, printerB, shelfRoll)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<10 {
                group.addTask { // device A: confirmed prints, ledger only
                    try PrintUsageStore(directory: directory).update {
                        $0.record(printer: a, roll: slot, run: UUID(), completed: 1, lengthMM: 50)
                    }
                }
                group.addTask { // device B
                    try PrintUsageStore(directory: directory).update {
                        $0.record(printer: b, roll: slot, run: UUID(), completed: 2, lengthMM: 20)
                    }
                }
                group.addTask { // the app: shelf corrections through both locks
                    _ = try StockDrawerLedger(directory: directory).transact { drawer, usage in
                        try drawer.correct(shelf, to: 900 + i, basis: .counted, usage: &usage, at: Date(timeIntervalSince1970: 1_796_000_000 + Double(i)))
                    }
                }
                group.addTask { // the drawer alone, in another process
                    try StockDrawerStore(directory: directory).update {
                        try $0.addTest(MaterialTest(at: Date(timeIntervalSince1970: 1_796_100_000 + Double(i)), environment: .freezer, note: "run \(i)"),
                                       to: shelf, at: Date(timeIntervalSince1970: 1_796_100_000 + Double(i)))
                    }
                }
            }
            try await group.waitForAll()
        }
        let usage = try setup.usage.load()
        let drawer = try setup.drawer.load()
        XCTAssertEqual(usage.confirmed(for: printerA), 10)
        XCTAssertEqual(usage.confirmed(for: printerB), 20)
        XCTAssertEqual(usage.remaining(for: slot, printer: printerA), 1000 - 10 * 50, "printer A's roll, charged once per confirmation")
        XCTAssertEqual(usage.remaining(for: slot, printer: printerB), 1000 - 20 * 20, "printer B's roll is separate")
        XCTAssertEqual(drawer.roll(id: shelf)?.tests.count, 10)
        XCTAssertEqual(Set(drawer.roll(id: shelf)?.tests.map(\.note) ?? []).count, 10)
        XCTAssertEqual(drawer.events.count - eventsBefore, 20, "ten corrections and ten notes, none lost")
        XCTAssertEqual(drawer.events(for: shelf).filter { $0.kind == .corrected }.count, 10)
        XCTAssertEqual(drawer.roll(id: shelf)?.lastCorrection?.previous != nil, true)
        XCTAssertEqual(drawer.loadedRoll(on: printerA)?.name, "On A")
        XCTAssertEqual(drawer.loadedRoll(on: printerB)?.name, "On B")
        XCTAssertEqual(Set(drawer.events.map(\.id)).count, drawer.events.count)
    }

    func testConcurrentRollChangesOnTwoPrintersNeverLoseOrCloneABalance() async throws {
        let directory = try temporaryDirectory()
        let setup = StockDrawerLedger(directory: directory)
        var ids = [UUID]()
        _ = try setup.transact { drawer, usage in
            for (name, amount) in [("One", 100), ("Two", 200), ("Three", 300), ("Four", 400)] {
                try drawer.add(untagged(name), startingAmount: amount, at: t0)
            }
            ids = drawer.rolls.map(\.id)
            try drawer.load(ids[0], on: printerA, usage: &usage, at: t0)
            try drawer.load(ids[1], on: printerB, usage: &usage, at: t0)
        }
        let (a, b, rolls) = (printerA, printerB, ids)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for round in 0..<6 {
                group.addTask {
                    _ = try StockDrawerLedger(directory: directory).transact { drawer, usage in
                        try drawer.load(rolls[round % 2 == 0 ? 2 : 0], on: a, usage: &usage, at: Date(timeIntervalSince1970: 1_796_000_000 + Double(round)))
                    }
                }
                group.addTask {
                    _ = try StockDrawerLedger(directory: directory).transact { drawer, usage in
                        try drawer.load(rolls[round % 2 == 0 ? 3 : 1], on: b, usage: &usage, at: Date(timeIntervalSince1970: 1_796_000_000 + Double(round)))
                    }
                }
            }
            try await group.waitForAll()
        }
        let drawer = try setup.drawer.load()
        let usage = try setup.usage.load()
        var seen = [Int]()
        for roll in drawer.rolls {
            let amount = try XCTUnwrap(drawer.balance(of: roll, usage: usage), "every roll keeps a balance")
            seen.append(amount)
        }
        XCTAssertEqual(seen.sorted(), [100, 200, 300, 400], "the four balances survive in four places, none cloned or dropped")
        XCTAssertEqual(Set(drawer.loaded.values).count, drawer.loaded.count, "no roll is in two printers")
        XCTAssertEqual(drawer.rolls.filter { drawer.holder(of: $0.id) == nil && $0.shelfAmount == nil }.count, 0)
    }
}
