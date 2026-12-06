import XCTest
@testable import SupvanCore

final class G15UnitTests: XCTestCase {
    // khromov test-e11.ts unit "margins".
    func testMargins() {
        let got = [G15Encoder.margins(lengthMM: 40, cols: 288, continuous: false),
                   G15Encoder.margins(lengthMM: 60, cols: 448, continuous: false),
                   G15Encoder.margins(lengthMM: 40, cols: 288, continuous: true),
                   G15Encoder.margins(lengthMM: 109, cols: 840, continuous: true),
                   G15Encoder.margins(lengthMM: 40, cols: 288, continuous: false, dpmm: 7.9),
                   G15Encoder.margins(lengthMM: 40, cols: 288, continuous: true, dpmm: 7.9),
                   G15Encoder.margins(lengthMM: 10, cols: 80, continuous: false)]
        let want = [(16, 16), (16, 16), (16, 16), (16, 16), (14, 14), (15, 15), (4, 4)]
        XCTAssertEqual(got.map { [$0.0, $0.1] }, want.map { [$0.0, $0.1] })
    }

    // khromov unit "buffer header of a 12 x 40 mm label".
    func testHeader40mm() throws {
        let g = try HeadRaster.place(Pages.framed(40, 0), inkRows: 88, endTrim: 16)
        let b = G15Encoder.buffers(g, density: 4, last: true, margins: (16, 16))
        XCTAssertEqual(b.count, 1)
        XCTAssertEqual(hex(Array(b[0][2..<14])), "0e5320010c00100010000000")
    }
}

final class ESeriesUnitTests: XCTestCase {
    // marco308 tests/test_protocol.py
    func testCommandFrame() {
        let f = Frames.command(Cmd.nextZippedBulk, 512, 3)
        XCTAssertEqual(Array(f[0..<8]), [0x7E, 0x5A, 0x0C, 0x00, 0x10, 0x01, 0xAA, 0x5C])
        XCTAssertEqual(Array(f[12..<16]), [0x00, 0x02, 0x03, 0x00])
        XCTAssertEqual(Int(f[8]) | Int(f[9]) << 8, f[10..<16].reduce(0) { $0 + Int($1) })
        XCTAssertEqual(Array(Frames.command(Cmd.checkDevice)[8..<10]), [1, 0])
    }

    func testBuffersSkipMarginsAndFlagPage() throws {
        let page = Bitmap(width: 320, height: 96) { x, y in (x * 7 + y * 3) % 5 == 0 }
        let g = try HeadRaster.place(page, inkRows: 96, endTrim: 0)
        let bufs = ESeriesEncoder.buffers(g, density: 4)
        XCTAssertEqual(bufs.count, 1)
        let b = bufs[0]
        XCTAssertEqual(b.count, 4000)
        XCTAssertEqual(b[2], 0x0E)
        XCTAssertEqual(b[3], 4 << 2)
        XCTAssertEqual(Int(b[4]) | Int(b[5]) << 8, 318)
        XCTAssertEqual(b[6], 12)
        XCTAssertEqual(b[12], 4)
        XCTAssertEqual(Array(b[14..<(14 + 318 * 12)]), Array(g.columnBytes[12..<(12 + 318 * 12)]))
    }

    func testLongLabelDensityOnlyOnFirst() throws {
        let g = HeadRaster(cols: 800, dots: [UInt8](repeating: 0, count: 96 * 800))
        let bufs = ESeriesEncoder.buffers(g, density: 6)
        XCTAssertEqual(bufs.map { $0[12] }, [6, 0, 0])
        XCTAssertEqual(bufs.map { $0[2] }, [0x02, 0x00, 0x0C])
    }

    func testFrameReaderReassembles() {
        let frame = Frames.command(Cmd.inquiryStatus)
        var r = FrameReader()
        XCTAssertEqual(r.push(Array("junk".utf8) + Array(frame[0..<5])), [])
        XCTAssertEqual(r.push(Array(frame[5...])), [frame])
    }
}

final class LZMATests: XCTestCase {
    func testHeaderMatchesFirmwareSettings() {
        let data = [UInt8]((0..<15).flatMap { _ in (0..<256).map { UInt8($0) } })
        let z = LZMA.compress(data)
        XCTAssertEqual(z[0], 0x5D)
        XCTAssertEqual(Array(z[1..<5]), [0x00, 0x20, 0x00, 0x00]) // 8192
        XCTAssertEqual(Array(z[5..<13]), [0x00, 0x0F, 0, 0, 0, 0, 0, 0]) // 3840
    }

    func testRoundTrip() throws {
        var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
        for size in [0, 1, 2, 5, 100, 4000, 12000] {
            for kind in 0..<3 {
                let data: [UInt8] = (0..<size).map { i in
                    rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    switch kind {
                    case 0: return UInt8(truncatingIfNeeded: rng >> 33)
                    case 1: return i % 97 < 3 ? 0xFF : 0
                    default: return UInt8(truncatingIfNeeded: (i / 12) % 7)
                    }
                }
                XCTAssertEqual(try LZMA.decompress(LZMA.compress(data)), data, "size \(size) kind \(kind)")
            }
        }
    }

    func testTestPatternEncodesAndDecodes() throws {
        let page = TestPattern.borderAndGrid(lengthMM: 50)
        XCTAssertEqual(page.width, 400)
        for profile in ProtocolProfile.allCases {
            let g = try HeadRaster.place(page, inkRows: profile.inkRows, endTrim: profile.endTrimDots)
            let bufs = profile == .g15
                ? G15Encoder.buffers(g, density: 5, last: true, margins: G15Encoder.margins(lengthMM: 50, cols: g.cols, continuous: true))
                : ESeriesEncoder.buffers(g, density: 5)
            for b in bufs { XCTAssertEqual(try LZMA.decompress(LZMA.compress(b)), b) }
        }
    }
}

final class LineupTests: XCTestCase {
    // khromov test-e11.ts unit "name routing", Bluetooth cases.
    func testNameRouting() {
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0138A2401010001"), Identification(family: .e11, model: "E11"))
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0184B2401010001")?.family, .e11)
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0227E2401010001")?.family, .e11)
        XCTAssertEqual(Lineup.identify(bluetoothName: "E11")?.family, .e11)
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0195A260420I470"), Identification(family: .e12, model: "E12"))
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0126E2507010001"), Identification(family: .t15, model: "E10"))
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0053B2408080014"), Identification(family: .e16, model: "E16"))
        XCTAssertEqual(Lineup.identify(bluetoothName: "T0148B2507018663"), Identification(family: .t5080, model: "T50M Pro"))
    }

    func testOnlyE11IsSupportedToday() {
        XCTAssertEqual(Family.allCases.filter { $0.support == .supported }, [.e11])
        XCTAssertEqual(Family.allCases.filter { $0.support == .experimental }, [.e12])
        XCTAssertEqual(Lineup.usbModel(productId: 0x2092)?.name, "G15 Pro")
    }
}
