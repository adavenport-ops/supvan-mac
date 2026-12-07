import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class StockPresetTests: XCTestCase {
    private let chipA = "AABBCCDDEEFF12"
    private let chipB = "11223344556677"

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func stock(_ kind: TapeKind = .continuous, tag: String? = nil, width: Int = 12, length: Int = 0) -> DetectedStock {
        DetectedStock(kind: kind, tag: tag, widthMM: width, lengthMM: length)
    }

    private func book(_ presets: StockPreset...) throws -> StockPresetBook {
        var book = StockPresetBook()
        for preset in presets { try book.save(preset) }
        return book
    }

    func testChipIDMatchesOnlyThatRollAndBeatsASizePreset() throws {
        let clear = StockPreset(name: "12 mm Clear Cable", kind: .continuous, density: 8, rollTag: chipA.lowercased())
        let size = StockPreset(name: "12 mm any", kind: .continuous, density: 5, widthMM: 12)
        let book = try book(clear, size)
        XCTAssertEqual(clear.rollTag, chipA, "Tags are normalised like the usage ledger's")
        XCTAssertEqual(book.match(stock(tag: chipA)), .exact(clear))
        // Another roll of the same size falls to the size preset, not the tagged one.
        XCTAssertEqual(book.match(stock(tag: chipB)), .exact(size))
        XCTAssertEqual(book.match(stock(tag: nil)), .exact(size))
    }

    func testSizeMatchIsExactOnKindWidthAndDieCutLength() throws {
        let die = StockPreset(name: "40x12 die-cut", kind: .dieCut, density: 6, widthMM: 12, lengthMM: 40)
        let cont = StockPreset(name: "15 mm white", kind: .continuous, density: 5, widthMM: 15)
        let book = try book(die, cont)
        XCTAssertEqual(book.match(stock(.dieCut, width: 12, length: 40)), .exact(die))
        XCTAssertEqual(book.match(stock(.dieCut, width: 12, length: 30)), .none, "Different label length")
        XCTAssertEqual(book.match(stock(.dieCut, width: 15, length: 40)), .none, "Different width")
        XCTAssertEqual(book.match(stock(.continuous, width: 15, length: 77)), .exact(cont), "Continuous ignores length")
        XCTAssertEqual(book.match(stock(.continuous, width: 12)), .none)
        XCTAssertEqual(book.match(stock(.dieCut, width: 15)), .none, "A continuous preset never claims die-cut stock")
    }

    func testAmbiguousAndUnidentifiableRollsFallBackToManual() throws {
        let one = StockPreset(name: "Soup tape A", kind: .continuous, density: 4, widthMM: 12)
        let two = StockPreset(name: "Soup tape B", kind: .continuous, density: 9, widthMM: 12)
        let manual = StockPreset(name: "Hand tuned", kind: .continuous, density: 7)
        let book = try book(one, two, manual)
        XCTAssertEqual(book.match(stock()), .ambiguous([one, two]))
        XCTAssertFalse(manual.matchesAutomatically)
        XCTAssertEqual(try self.book(manual).match(stock()), .none)
        XCTAssertEqual(book.match(nil), .none, "No readable roll, no guess")
        // An all-zero chip is not a roll identity.
        XCTAssertNil(stock(tag: "00000000000000").tag)
        XCTAssertNil(stock(tag: "FFFFFFFFFFFFFF").tag)
        XCTAssertNil(stock(tag: "short").tag)
    }

    func testValidationKeepsTheListUnambiguous() throws {
        var book = try self.book(StockPreset(name: "Clear", kind: .continuous, density: 8, rollTag: chipA))
        func fails(_ preset: StockPreset, _ expected: StockPresetError, line: UInt = #line) {
            var copy = book
            XCTAssertThrowsError(try copy.save(preset), line: line) { XCTAssertEqual($0 as? StockPresetError, expected, line: line) }
        }
        fails(StockPreset(name: "  ", kind: .continuous, density: 5), .emptyName)
        fails(StockPreset(name: String(repeating: "x", count: 41), kind: .continuous, density: 5), .nameTooLong)
        fails(StockPreset(name: "clear", kind: .continuous, density: 5), .duplicateName("Clear"))
        fails(StockPreset(name: "Other", kind: .continuous, density: 0), .densityOutOfRange)
        fails(StockPreset(name: "Other", kind: .continuous, density: 20), .densityOutOfRange)
        fails(StockPreset(name: "Other", kind: .continuous, density: 5, widthMM: 0), .dimensionOutOfRange)
        fails(StockPreset(name: "Other", kind: .continuous, density: 5, rollTag: chipA), .rollAlreadyClaimed("Clear"))
        // Saving the same preset again updates it in place.
        let existing = try XCTUnwrap(book.presets.first)
        var edited = existing
        edited.density = 9
        try book.save(edited)
        XCTAssertEqual(book.presets, [edited])
        book.remove(id: existing.id)
        XCTAssertTrue(book.presets.isEmpty)
    }

    func testDensityIsClampedToTheActiveProfile() {
        let preset = StockPreset(name: "Dark", kind: .continuous, density: 12)
        XCTAssertEqual(preset.density(within: ProtocolProfile.g15.densityRange), 7)
        XCTAssertEqual(preset.density(within: ProtocolProfile.eSeries.densityRange), 12)
        XCTAssertEqual(StockPreset(name: "Light", kind: .continuous, density: 1).density(within: 3...9), 3)
    }

    func testStorePersistsAcrossInstancesAndLeavesADamagedFileAlone() throws {
        let directory = try temporaryDirectory()
        let preset = StockPreset(name: "12 mm Clear Cable", kind: .continuous, density: 8, rollTag: chipA, widthMM: 12)
        try StockPresetStore(directory: directory).update { try $0.save(preset) }
        XCTAssertEqual(try StockPresetStore(directory: directory).load().presets, [preset])
        XCTAssertEqual(try StockPresetStore(directory: directory).load().match(stock(tag: chipA)), .exact(preset))
        XCTAssertEqual(try StockPresetStore(directory: try temporaryDirectory()).load(), StockPresetBook())

        let file = directory.appendingPathComponent("stock-presets.json")
        try Data("[broken".utf8).write(to: file)
        XCTAssertThrowsError(try StockPresetStore(directory: directory).update { try $0.save(preset) })
        XCTAssertEqual(try Data(contentsOf: file), Data("[broken".utf8))
    }

    func testPresetsNeverTouchTheRollUsageLedgerAndTwoRollsStayIsolated() throws {
        let directory = try temporaryDirectory()
        let printer = UUID()
        let clear = UsageRoll(kind: .continuous, tag: chipA), white = UsageRoll(kind: .continuous, tag: chipB)
        let usage = PrintUsageStore(directory: directory)
        try usage.update {
            $0.setRemaining(1000, for: clear, printer: printer)
            $0.setRemaining(2000, for: white, printer: printer)
        }
        let before = try Data(contentsOf: directory.appendingPathComponent("print-usage.json"))
        let presets = StockPresetStore(directory: directory)
        try presets.update {
            try $0.save(StockPreset(name: "Clear", kind: .continuous, density: 8, rollTag: chipA))
            try $0.save(StockPreset(name: "White", kind: .continuous, density: 5, rollTag: chipB))
        }
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("print-usage.json")), before)
        XCTAssertEqual(try presets.load().match(stock(tag: chipA)).presetName, "Clear")
        XCTAssertEqual(try presets.load().match(stock(tag: chipB)).presetName, "White")
        let after = try usage.update {
            $0.record(printer: printer, roll: clear, run: UUID(), completed: 3, lengthMM: 50)
        }
        XCTAssertEqual(after.remaining(for: clear, printer: printer), 850)
        XCTAssertEqual(after.remaining(for: white, printer: printer), 2000)
    }

    func testTapeInfoConvertsToADetectedStockWithTheUsageRollIdentity() {
        var frame = [UInt8](repeating: 0, count: 47)
        frame[7] = Cmd.returnMaterial
        for (index, byte) in stride(from: 0, to: 14, by: 2).map({ UInt8(chipA.dropFirst($0).prefix(2), radix: 16)! }).enumerated() {
            frame[22 + index] = byte
        }
        frame[29] = 0xAA
        frame[37] = 0x2C; frame[38] = 0x61 // serial 25004
        frame[39] = 1; frame[40] = 12; frame[41] = 40; frame[42] = 3
        let tape = TapeInfo.parse(frame)!
        let detected = DetectedStock(tape)
        XCTAssertEqual(detected.tag, chipA)
        XCTAssertEqual(detected.identity, "dieCut/\(chipA)/12x40")
        XCTAssertNotEqual(detected.identity, DetectedStock(kind: .dieCut, tag: chipB, widthMM: 12, lengthMM: 40).identity)
    }
}

private extension StockMatch {
    var presetName: String? { if case .exact(let preset) = self { return preset.name } else { return nil } }
}
