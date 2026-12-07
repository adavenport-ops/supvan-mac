#if os(macOS)
import Foundation
import SupvanCore
import SupvanLabels
import SupvanMac
@testable import SupvanPrintApp
import XCTest

/// Temporary store, isolated defaults, the simulated printer and no notification centre.
/// A made-up Bluetooth identity stands in for a physical printer so the ledger is exercised.
@MainActor
final class StockDrawerAppTests: XCTestCase {
    private let chipA = "AABBCCDDEEFF12"
    private let chipStranger = "0123456789ABCD"
    private let physical = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

    private struct Rig {
        let directory: URL
        let defaults: UserDefaults
        let store: QueueStore
    }

    private func rig() throws -> Rig {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = ThrowawayDefaults.suite("stock-drawer")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock {
            ThrowawayDefaults.remove(name)
            try? FileManager.default.removeItem(at: directory)
        }
        return Rig(directory: directory, defaults: defaults, store: QueueStore(directory: directory))
    }

    private func model(_ rig: Rig, physicalPrinter: Bool = true) -> AppModel {
        let model = AppModel(persist: true, log: FrameLogFile(url: rig.directory.appendingPathComponent("frames-\(UUID().uuidString).log")),
                             store: rig.store, printDefaults: rig.defaults, reminderClient: DisabledReminderClient())
        model.forceSimulator = true
        if physicalPrinter { model.usagePrinterForTesting = physical }
        return model
    }

    private func material(chip: String, width: Int = 12) -> [UInt8] {
        var payload = [UInt8](repeating: 0, count: 37)
        for index in 0..<7 { payload[12 + index] = UInt8(chip.dropFirst(index * 2).prefix(2), radix: 16)! }
        payload[19] = 0xAA
        payload[27] = 0x2C; payload[28] = 0x61
        payload[29] = 0
        payload[30] = UInt8(width)
        payload[32] = 3
        return payload
    }

    private func connect(_ model: AppModel, chip: String?, width: Int = 12) async {
        let printer = SimulatedPrinter()
        if let chip { printer.material = material(chip: chip, width: width) }
        await model.connect(simulator: printer)
    }

    private func add(_ model: AppModel, _ name: String, tag: String? = nil, width: Int? = 12, amount: Int? = nil,
                     purchase: RollPurchase? = nil, preset: UUID? = nil) throws -> UUID {
        var draft = DrawerRollDraft()
        draft.name = name
        draft.tag = tag
        draft.widthMM = width
        draft.startingAmount = amount
        draft.purchase = purchase
        draft.presetID = preset
        return try XCTUnwrap(model.addDrawerRoll(draft), model.drawerError ?? "")
    }

    // MARK: Entry point and recognition

    func testPrinterPageHostsTheDrawerAndRollsPersistAcrossARestart() async throws {
        let rig = try rig()
        let app = model(rig, physicalPrinter: false)
        let id = try add(app, "Studio white A", amount: 340)
        XCTAssertEqual(app.stockDrawer.activeRolls.map(\.name), ["Studio white A"])
        let reopened = model(rig, physicalPrinter: false)
        XCTAssertEqual(reopened.stockDrawer.roll(id: id)?.shelfAmount, 340)
        XCTAssertNil(reopened.drawerError)
        // The page that hosts it is the Printer page, reachable from the normal workspace picker.
        XCTAssertTrue(WorkspacePage.allCases.contains(.printer))
    }

    func testConnectingAChipRollLoadsItsNamedRecordAndAStrangerOnlyWarns() async throws {
        let rig = try rig()
        let app = model(rig)
        let known = try add(app, "Clear chip roll", tag: chipA, amount: 900)
        defer { app.disconnect() }
        await connect(app, chip: chipA)
        XCTAssertEqual(app.loadedDrawerRoll?.id, known)
        XCTAssertEqual(app.drawerNotice, "Recognised “Clear chip roll” by its chip.")
        XCTAssertEqual(app.drawerBalance(of: try XCTUnwrap(app.loadedDrawerRoll)), 900)
        XCTAssertTrue(app.drawerWarnings.isEmpty)

        app.disconnect()
        await connect(app, chip: chipStranger)
        XCTAssertEqual(app.drawerUnknownChip, chipStranger)
        XCTAssertEqual(app.loadedDrawerRoll?.id, known, "an unknown chip never changes the record")
        XCTAssertTrue(app.drawerWarnings.first?.contains("not in the drawer") == true)
    }

    func testMismatchedWidthIsReportedFromTheDataAndHidesTheCost() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        let id = try add(app, "Wide", width: 15, amount: 4000, purchase: RollPurchase(priceMinor: 800, currency: "GBP", rollAmount: 8000))
        await connect(app, chip: nil, width: 12)
        XCTAssertTrue(app.loadDrawerRoll(id))
        app.addTestPattern()
        let tape = app.estimate.tapeMM
        XCTAssertGreaterThan(tape, 0)
        // The simulated untagged roll reports no width, so the saved 15 mm cannot be contradicted.
        XCTAssertEqual(app.queueTapeCost?.minorUnits ?? -1, Double(tape) * 0.1, accuracy: 1e-9)
        XCTAssertEqual(app.queueTapeCost?.rollName, "Wide")
        await app.recheckTape()
        app.disconnect()
        await connect(app, chip: chipA, width: 12) // a chip the drawer has not seen: warnings now present
        XCTAssertFalse(app.drawerWarnings.isEmpty)
        XCTAssertNil(app.queueTapeCost, "cost is withheld when the printer disagrees with the record")
    }

    // MARK: One deduction path

    func testConfirmedPrintsAndCorrectionsShareOneLedgerWithNoDoubleDeduction() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        await connect(app, chip: nil)
        let id = try add(app, "Plain", amount: 500)
        XCTAssertTrue(app.loadDrawerRoll(id))
        let roll = try XCTUnwrap(app.usageRoll)
        let run = UUID()
        for count in [3, 3, 2, 3] {
            app.recordUsage(printer: physical, roll: roll, run: run, completed: count, lengthMM: 40)
        }
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: physical), 380)
        XCTAssertEqual(app.drawerBalance(of: try XCTUnwrap(app.stockDrawer.roll(id: id))), 380)
        XCTAssertEqual(app.printUsage.confirmed(for: physical), 3)

        app.setRollRemaining(350) // the existing "Set amount" control
        XCTAssertNil(app.usageError)
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: physical), 350)
        let correction = try XCTUnwrap(app.stockDrawer.roll(id: id)?.lastCorrection)
        XCTAssertEqual(correction.previous, 380)
        XCTAssertEqual(correction.amount, 350)
        XCTAssertEqual(correction.basis, .unstated)

        app.recordUsage(printer: physical, roll: roll, run: run, completed: 3, lengthMM: 40) // replayed checkpoint
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: physical), 350)
        XCTAssertEqual(try PrintUsageStore(directory: rig.directory).load(), app.printUsage)
        let used = app.stockDrawer.reliability(of: try XCTUnwrap(app.stockDrawer.roll(id: id)), usage: app.printUsage).usedSince
        XCTAssertEqual(used, 0)
    }

    func testRollChangeMovesBalancesWithoutTouchingConfirmedCounts() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        await connect(app, chip: nil)
        let one = try add(app, "White A", amount: 500)
        let two = try add(app, "White B", amount: 300)
        XCTAssertTrue(app.loadDrawerRoll(one))
        let roll = try XCTUnwrap(app.usageRoll)
        app.recordUsage(printer: physical, roll: roll, run: UUID(), completed: 2, lengthMM: 50)
        XCTAssertTrue(app.loadDrawerRoll(two))
        XCTAssertEqual(app.printUsage.remaining(for: roll, printer: physical), 300)
        XCTAssertEqual(app.stockDrawer.roll(id: one)?.shelfAmount, 400)
        XCTAssertEqual(app.printUsage.confirmed(for: physical), 2)
        XCTAssertEqual(app.loadedDrawerRoll?.name, "White B")
        XCTAssertTrue(app.unloadDrawerRoll())
        XCTAssertNil(app.loadedDrawerRoll)
        XCTAssertEqual(app.stockDrawer.roll(id: two)?.shelfAmount, 300)
        XCTAssertNil(app.printUsage.remaining(for: roll, printer: physical), "no copy of a shelf roll's balance stays in the ledger")
    }

    func testSimulatorOnlyAndBusyStatesNeverMoveABalance() async throws {
        let rig = try rig()
        let app = model(rig, physicalPrinter: false)
        defer { app.disconnect() }
        await connect(app, chip: nil)
        let id = try add(app, "Shelf", amount: 120)
        XCTAssertFalse(app.loadDrawerRoll(id), "a simulator has no physical roll")
        XCTAssertEqual(app.drawerNotice, "Connect your printer to load a roll.")
        XCTAssertNil(app.queueTapeCost)
        XCTAssertEqual(app.stockDrawer.roll(id: id)?.shelfAmount, 120)
        let dots = Bitmap(width: 80, height: 12) { $0 == $1 + 24 }
        let error = await app.printNow(dots, lengthMM: 35)
        XCTAssertNil(error)
        XCTAssertEqual(app.stockDrawer.roll(id: id)?.shelfAmount, 120)
        XCTAssertEqual(app.printUsage, PrintUsage())

        let physicalApp = model(rig)
        await connect(physicalApp, chip: nil)
        defer { physicalApp.disconnect() }
        physicalApp.busy = true
        XCTAssertFalse(physicalApp.loadDrawerRoll(id))
        XCTAssertFalse(physicalApp.correctDrawerRoll(id, to: 5, basis: .measured))
        physicalApp.busy = false
        XCTAssertEqual(physicalApp.stockDrawer.roll(id: id)?.shelfAmount, 120)
    }

    // MARK: Presets and cost

    func testPresetPinnedToARollAppliesOnLoadAndDeductsNothing() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        await connect(app, chip: nil)
        let preset = StockPreset(name: "Dense", kind: .continuous, density: 9, widthMM: 12)
        try app.stockPresets.save(preset)
        let id = try add(app, "Pinned", amount: 600, preset: preset.id)
        let before = app.printUsage
        XCTAssertTrue(app.loadDrawerRoll(id))
        XCTAssertEqual(app.density, 9)
        XCTAssertEqual(app.activeStockPreset?.id, preset.id)
        XCTAssertEqual(app.printUsage.total, before.total)
        XCTAssertEqual(app.printUsage.remaining(for: try XCTUnwrap(app.usageRoll), printer: physical), 600)
    }

    func testCostAndShortageAppearOnlyFromEnteredFigures() async throws {
        let rig = try rig()
        let app = model(rig)
        defer { app.disconnect() }
        await connect(app, chip: nil)
        let id = try add(app, "Plain", amount: 10)
        XCTAssertTrue(app.loadDrawerRoll(id))
        app.addTestPattern()
        XCTAssertNil(app.queueTapeCost, "no price entered")
        XCTAssertTrue(app.setDrawerPurchase(RollPurchase(priceMinor: 699, currency: "GBP", rollAmount: nil), for: id))
        XCTAssertNil(app.queueTapeCost, "a price alone gives no unit cost")
        XCTAssertTrue(app.setDrawerPurchase(RollPurchase(priceMinor: 800, currency: "GBP", rollAmount: 8000), for: id))
        let cost = try XCTUnwrap(app.queueTapeCost)
        XCTAssertEqual(cost.units, app.estimate.tapeMM)
        XCTAssertEqual(cost.currency, "GBP")
        // The balance the shortage compares against is the entered one, and a roll with none has no shortage.
        let record = try XCTUnwrap(app.stockDrawer.roll(id: id))
        XCTAssertEqual(record.shortage(needed: app.estimate.tapeMM, balance: app.drawerBalance(of: record)),
                       app.estimate.tapeMM > 10 ? app.estimate.tapeMM - 10 : nil)
        let blank = try add(app, "Blank")
        XCTAssertTrue(app.loadDrawerRoll(blank))
        let blankRecord = try XCTUnwrap(app.stockDrawer.roll(id: blank))
        XCTAssertNil(app.drawerBalance(of: blankRecord))
        XCTAssertNil(blankRecord.shortage(needed: 9_999, balance: app.drawerBalance(of: blankRecord)))
    }

    // MARK: Two app instances

    func testTwoAppInstancesMergeThroughTheLockedFileNotTheirStaleCopies() async throws {
        let rig = try rig()
        let first = model(rig, physicalPrinter: false)
        let second = model(rig, physicalPrinter: false)
        let id = try add(first, "Shared", amount: 100)
        XCTAssertNil(second.stockDrawer.roll(id: id), "the second instance has not looked yet")
        // A change from the stale instance still builds on what the first one wrote.
        XCTAssertTrue(second.addDrawerTest(MaterialTest(at: Date(), environment: .moisture, humidityPercent: 90, note: "Damp shed"), to: id))
        XCTAssertEqual(second.stockDrawer.roll(id: id)?.tests.count, 1)
        XCTAssertTrue(first.correctDrawerRoll(id, to: 80, basis: .counted))
        XCTAssertTrue(first.stockDrawer.roll(id: id)?.tests.count == 1, "the first instance sees the note once it writes")
        second.refreshStockDrawer()
        first.refreshStockDrawer()
        XCTAssertEqual(second.stockDrawer.roll(id: id)?.lastCorrection?.amount, 80)
        XCTAssertEqual(second.stockDrawer, first.stockDrawer)
        XCTAssertEqual(second.stockDrawer.events(for: id).count, 3)
    }

    func testADamagedDrawerFileIsReportedAndKeptAndTheLedgerStaysUsable() async throws {
        let rig = try rig()
        let file = rig.directory.appendingPathComponent("stock-drawer.json")
        let bytes = Data("{broken".utf8)
        try bytes.write(to: file)
        let app = model(rig)
        XCTAssertNotNil(app.drawerError)
        XCTAssertNil(app.addDrawerRoll({ var d = DrawerRollDraft(); d.name = "Nope"; return d }()))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertNil(app.usageError, "the print ledger is unaffected by a damaged drawer")
    }
}
#endif
