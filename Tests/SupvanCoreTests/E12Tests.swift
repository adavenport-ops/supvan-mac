// Port of khromov/supvan-katasymbol-printer-web-ui@fd7b53e scripts/test-e12.ts.
// Buffer digests in Fixtures/e12-python.json come from supvan-e12, the Python
// driver tested on a real E12; status and material replies were captured from a
// real E12 (T0195A260420I470). Whole jobs run against SimulatedPrinter.

import Foundation
import XCTest
@testable import SupvanCore

private func bytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

/// test-e12.ts design(): a border, a diagonal and LCG noise. The LCG runs in
/// JavaScript doubles, `(s * 1103515245 + 12345) >>> 0`, so it is reproduced in
/// Double arithmetic (the product exceeds 2^53 and rounds).
func e12Design(_ lengthMM: Int, _ rows: Int, _ seed: UInt32) -> Bitmap {
    let width = lengthMM * 8
    var data = [UInt8](repeating: 0, count: width * rows)
    var s = seed
    for y in 0..<rows {
        for x in 0..<width {
            let q = Double(s) * 1_103_515_245.0 + 12345.0
            s = UInt32(q.truncatingRemainder(dividingBy: 4_294_967_296.0))
            let edge = x == 10 || x == width - 11 || y == 3 || y == rows - 4
            let diag = x - 20 == y || (x < 40 && y < 20)
            if edge || diag || (s >> 28) == 0 { data[y * width + x] = 1 }
        }
    }
    return Bitmap(width: width, height: rows, data: data)
}

final class E12Tests: XCTestCase {
    struct Golden: Decodable { let buffers: [String] }

    let designs: [(String, Bitmap, Int)] = [
        ("12 x 40 mm die-cut, density 4", e12Design(40, 96, 1), 4),
        ("12 mm x 100 mm, three buffers, density 7", e12Design(100, 96, 2), 7),
        ("9 mm tape centred on the head", e12Design(30, 72, 3), 4),
        ("15 mm tape cropped to the head", e12Design(30, 120, 4), 4),
    ]

    func testBuffersMatchSupvanE12() throws {
        let url = Bundle.module.url(forResource: "e12-python", withExtension: "json", subdirectory: "Fixtures")!
        let golden = try JSONDecoder().decode([Golden].self, from: Data(contentsOf: url))
        XCTAssertEqual(golden.count, designs.count)
        for (i, d) in designs.enumerated() {
            let got = try E12.buffers(E12.raster(d.1), density: d.2, mat: 1).map(SHA256.hex)
            XCTAssertEqual(got, golden[i].buffers, d.0)
        }
    }

    static let statusIdle = bytes("7e5a16001003551123010000000000000000000000002001f30f")
    static let material = bytes("7e5a380010035530780a0000000000000000000000001ddfccda1410809a959dd2e5975d8bac61010c280300000000460552031a040d10010c000003")

    func testStatusFromRealE12() throws {
        let s = try XCTUnwrap(E12.status(Self.statusIdle))
        XCTAssertTrue(s.errors.isEmpty && !s.printing && !s.busy && !s.bufferFull)
        XCTAssertEqual(s.batteryVolts, 4.083)
        XCTAssertEqual(s.batteryLevel, 4)
        var ribbon = Self.statusIdle; ribbon[14] = 0x20
        XCTAssertEqual(E12.status(ribbon)?.errors, [], "ribbon end is ignored")
        var cover = Self.statusIdle; cover[16] = 0x08
        XCTAssertEqual(E12.status(cover)?.errors.contains("Cover is open"), true)
    }

    func testMaterialFromRealE12() async throws {
        let emu = SimulatedPrinter(deviceName: "T0195A260420I470")
        emu.material = Array(Self.material[10...])
        let driver = E12Driver(channel: FrameChannel(transport: emu, sleep: { _ in }))
        let tape = try await driver.readTape()
        let m = try XCTUnwrap(tape)
        XCTAssertEqual(m.labelId, 25004)
        XCTAssertEqual(m.widthMM, 12)
        XCTAssertEqual(m.lengthMM, 40)
        XCTAssertEqual(m.paperType, 1)
        XCTAssertEqual(m.gapMM, 3)
    }

    func testDeviceNames() {
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0195A260420I470"), Identification(family: .e12, model: "E12"))
        XCTAssertEqual(Lineup.identify(bluetoothName: "G15")?.family, .e12)
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0138A123")?.family, .e11)
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0179G2507010001")?.family, .t15)
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0148B2507018663")?.family, .t5080)
        XCTAssertNotNil(Drivers.make(for: .e12, channel: FrameChannel(transport: SimulatedPrinter())))
    }

    func testChunking() throws {
        let many = try (0..<6).map { try E12.buffers(E12.raster(e12Design(40, 96, UInt32(10 + $0))), density: 4)[0] }
        let split = E12.chunk(many)
        XCTAssertTrue(split.streams.allSatisfy { $0.count <= 4096 })
        XCTAssertGreaterThanOrEqual(split.streams.count, 2)
        XCTAssertEqual(split.speed, 20)
        let one = E12.chunk(try E12.buffers(E12.raster(e12Design(40, 96, 1)), density: 4))
        XCTAssertEqual(one.streams.count, 1)
        XCTAssertTrue([10, 15, 20, 25, 40, 45, 55, 60].contains(one.speed))
    }

    func testWholeJobs() async throws {
        let pages = [e12Design(40, 96, 1), e12Design(100, 96, 2)]
        for copies in [1, 2] {
            let emu = SimulatedPrinter(deviceName: "T0195A260420I470")
            emu.bufferLength = 4096
            let driver = E12Driver(channel: FrameChannel(transport: emu, sleep: { _ in }))
            try await driver.print(PrintJob(pages: pages, copies: copies, density: 4, tape: .dieCut, labelLengthMM: 40))
            let one = try pages.flatMap { try E12.buffers(E12.raster($0), density: 4, mat: 1) }
            let expected = Array((0..<copies).map { _ in one }.joined())
            let received = emu.buffers.flatMap { raw in stride(from: 0, to: raw.count, by: 4096).map { Array(raw[$0..<($0 + 4096)]) } }
            let starts = emu.events.filter { $0.hasPrefix("cmd 13 ") }.count
            XCTAssertEqual(starts, 2 * copies, "one START per label")
            XCTAssertEqual(received.map(SHA256.hex), expected.map(SHA256.hex), "printer decodes every buffer")
        }
    }

    func testCoverOpenStopsBeforeStart() async throws {
        let emu = SimulatedPrinter(deviceName: "T0195A260420I470")
        emu.bufferLength = 4096
        emu.extra = [0, 0, 0x08, 0]
        let driver = E12Driver(channel: FrameChannel(transport: emu, sleep: { _ in }))
        do {
            try await driver.print(PrintJob(pages: [e12Design(40, 96, 1)], density: 4, tape: .dieCut, labelLengthMM: 40))
            XCTFail("expected an error")
        } catch {
            XCTAssertEqual("\(error)", "Cover is open")
        }
        XCTAssertFalse(emu.events.contains { $0.hasPrefix("cmd 13 ") })
    }
}
