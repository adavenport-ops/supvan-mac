// The golden E11 scenarios from khromov/supvan-katasymbol-printer-web-ui@fd7b53e
// scripts/test-e11.ts, run against a port of its emulator. Each digest in
// Fixtures/e11-golden.json is the SHA-256 of every byte the vendor app's own
// print code (G15Print, run by the upstream oracle harness) wrote for that
// scenario, so a match means this driver writes exactly what the app writes:
// frames, commands, buffers and LZMA streams.

import Foundation
import XCTest
@testable import SupvanCore

struct GoldenEntry: Decodable {
    let writes: Int
    let sha256: String
    let expect: [String: AnyCodable]
}

struct AnyCodable: Decodable, Equatable {
    let value: String
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let b = try? c.decode(Bool.self) { value = String(b) }
        else if let i = try? c.decode(Int.self) { value = String(i) }
        else if let a = try? c.decode([String].self) { value = a.joined(separator: "|") }
        else { value = "?" }
    }
}

enum Pages {
    static func page(_ lengthMM: Int, _ ink: (Int, Int) -> Bool) -> Bitmap {
        Bitmap(width: lengthMM * 8, height: 96, ink: ink)
    }

    static func framed(_ lengthMM: Int, _ from: Int) -> Bitmap {
        let w = lengthMM * 8
        return page(lengthMM) { x, y in
            x >= from && x < w - from && (y == 2 || y == 6 || y == 89 || x == from || x == w - from - 1 || (x + 2 * y) % 11 == 0)
        }
    }

    static func nearEnds(_ lengthMM: Int) -> Bitmap {
        let w = lengthMM * 8
        return page(lengthMM) { x, y in
            y >= 8 && y < 88 && ((x >= 16 && x < 24) || (x >= w - 24 && x < w - 16) || (x == w >> 1 && y == 48))
        }
    }

    /// Pseudo-random dots, reproducing JavaScript's double-precision LCG exactly.
    static func noise(_ lengthMM: Int, _ from: Int, _ seed: Int) -> Bitmap {
        var s = seed
        return page(lengthMM) { x, _ in
            let p = Double(s) * 1_103_515_245.0
            let q = p + 12345.0
            let m = q.truncatingRemainder(dividingBy: 4_294_967_296.0)
            s = Int(UInt64(m) & 0x7FFF_FFFF)
            return x >= from && (s & 0x100) != 0
        }
    }

    static func material(sn: Int, type: Int, height: Int, width: Int, gap: Int, code: [UInt8]? = nil) -> [UInt8] {
        var p = [UInt8](repeating: 0, count: 48)
        func at(_ i: Int, _ bytes: [UInt8]) { for (k, b) in bytes.enumerated() { p[i - 10 + k] = b } }
        at(22, [0x04, 0x9A, 0x3B, 0x12, 0xC4, 0x5E, 0x80])
        at(29, code ?? [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC, 0xDE, 0xF0])
        at(37, [UInt8(sn & 0xFF), UInt8(sn >> 8), UInt8(type), UInt8(height), UInt8(width), UInt8(gap)])
        at(43, [0x10, 0x27, 0, 0])
        at(51, [25, 9, 28, 10, 30, 0])
        return p
    }
}

enum Scenario {
    case print(name: String, lengthMM: Int, pages: [Bitmap], copies: Int = 1, density: Int, continuous: Bool = false,
               offsetX: Int = 0, offsetY: Int = 0, dpi: Int = 0, status: [UInt8]? = nil)
    case media(name: String, material: [UInt8])
    case state(name: String, extra: [UInt8], batteryMv: Int)

    var name: String {
        switch self {
        case .print(let n, _, _, _, _, _, _, _, _, _), .media(let n, _), .state(let n, _, _): return n
        }
    }
}

let scenarios: [Scenario] = {
    typealias P = Pages
    return [
        .print(name: "basic", lengthMM: 40, pages: [P.framed(40, 0)], density: 4),
        .print(name: "long-copies", lengthMM: 100, pages: [P.framed(100, 30)], copies: 2, density: 7),
        .print(name: "two-pages-copies", lengthMM: 30, pages: [P.framed(30, 0), P.noise(30, 5, 7)], copies: 2, density: 1),
        .print(name: "noise-multi-frame", lengthMM: 60, pages: [P.noise(60, 0, 42)], density: 5),
        .print(name: "continuous", lengthMM: 50, pages: [P.framed(50, 4)], density: 3, continuous: true),
        .print(name: "continuous-over-50", lengthMM: 51, pages: [P.framed(51, 4)], density: 3, continuous: true),
        .print(name: "ends-over-50", lengthMM: 60, pages: [P.nearEnds(60)], density: 4),
        .print(name: "ends-continuous-109", lengthMM: 109, pages: [P.nearEnds(109)], density: 4, continuous: true),
        .print(name: "two-full-buffers", lengthMM: 87, pages: [P.framed(87, 0)], density: 2),
        .print(name: "offsets", lengthMM: 30, pages: [P.framed(30, 8)], density: 4, offsetX: 5, offsetY: -4),
        .print(name: "dpi-7.9", lengthMM: 40, pages: [P.framed(40, 0)], density: 6, dpi: 790),
        .print(name: "dpi-7.9-continuous", lengthMM: 40, pages: [P.framed(40, 0)], density: 6, continuous: true, dpi: 790),
        .print(name: "blank", lengthMM: 22, pages: [P.page(22) { _, _ in false }], density: 4),
        .print(name: "cover-open", lengthMM: 30, pages: [P.framed(30, 2)], density: 4, status: [0, 0, 0x08, 0]),
        .print(name: "no-tape", lengthMM: 30, pages: [P.framed(30, 2)], density: 4, status: [0, 0, 0, 0x01]),
        .print(name: "low-battery", lengthMM: 30, pages: [P.framed(30, 2)], density: 4, status: [0x40, 0, 0, 0]),
        .print(name: "used-up", lengthMM: 30, pages: [P.framed(30, 2)], density: 4, status: [0x04, 0, 0, 0]),
        .print(name: "unrecognized", lengthMM: 30, pages: [P.framed(30, 2)], density: 4, status: [0x08, 0, 0, 0]),
        .media(name: "media-die-cut", material: P.material(sn: 25004, type: 1, height: 12, width: 40, gap: 3)),
        .media(name: "media-continuous", material: P.material(sn: 25001, type: 0, height: 16, width: 50, gap: 9)),
        .media(name: "media-custom-no-chip", material: P.material(sn: 21930, type: 129, height: 12, width: 30, gap: 2, code: [0, 0, 0, 0, 0, 0, 0, 0])),
        .state(name: "state-ok", extra: [0, 0, 0, 0], batteryMv: 4083),
        .state(name: "state-one-bar", extra: [0, 0, 0, 0], batteryMv: 3705),
        .state(name: "state-low-battery-flag", extra: [0x40, 0, 0, 0], batteryMv: 3650),
        .state(name: "state-cover", extra: [0, 0, 0x08, 0], batteryMv: 3951),
        .state(name: "state-no-tape", extra: [0, 0, 0, 0x01], batteryMv: 3900),
        .state(name: "state-read-error", extra: [0x02, 0, 0, 0], batteryMv: 3900),
        .state(name: "state-used-up-charging", extra: [0x04, 0, 0x10, 0], batteryMv: 3850),
        .state(name: "state-unrecognized", extra: [0x08, 0, 0, 0], batteryMv: 3990),
        .state(name: "state-ignored-bits", extra: [0x30, 0x08, 0, 0], batteryMv: 4000),
    ]
}()

final class GoldenE11Tests: XCTestCase {
    static let golden: [String: GoldenEntry] = {
        let url = Bundle.module.url(forResource: "e11-golden", withExtension: "json", subdirectory: "Fixtures")!
        return try! JSONDecoder().decode([String: GoldenEntry].self, from: Data(contentsOf: url))
    }()

    func testEveryFixtureHasAScenario() {
        XCTAssertEqual(Set(Self.golden.keys), Set(scenarios.map(\.name)))
    }

    func testGoldenScenarios() async throws {
        var failures: [String] = []
        for s in scenarios {
            do {
                try await run(s)
            } catch {
                failures.append("\(s.name): \(error)")
            }
        }
        XCTAssert(failures.isEmpty, failures.joined(separator: "\n"))
    }

    /// Negative control: the digest check must notice a one-bit change in the job.
    func testDigestCatchesADensityChange() async throws {
        let altered = Scenario.print(name: "basic", lengthMM: 40, pages: [Pages.framed(40, 0)], density: 5)
        do {
            try await run(altered)
            XCTFail("a different density produced the golden digest")
        } catch is Mismatch {}
    }

    struct Mismatch: Error, CustomStringConvertible { let description: String }

    private func run(_ s: Scenario) async throws {
        let g = try XCTUnwrap(Self.golden[s.name])
        let emu = SimulatedPrinter()
        let channel = FrameChannel(transport: emu, commandTimeoutMs: 4000, ackTimeoutMs: 300, sleep: { _ in })
        let driver = E11Driver(channel: channel, profile: .g15)
        var actual: [String: String] = [:]

        switch s {
        case let .print(_, lengthMM, pages, copies, density, continuous, offsetX, offsetY, dpi, status):
            emu.dpi = dpi
            if let status { emu.extra = status }
            let job = PrintJob(pages: pages, copies: copies, density: density, tape: continuous ? .continuous : .dieCut,
                               labelLengthMM: lengthMM, offsetX: offsetX, offsetY: offsetY)
            do {
                try await driver.print(job)
                actual["result"] = "RESULT true 0"
            } catch let e as E11Error {
                actual["error"] = e.description
            }
            if emu.printing { throw Mismatch(description: "printer still printing after the job") }
            if actual["result"] != nil { try checkPrinted(emu: emu, job: job) }
        case let .media(_, material):
            emu.material = material
            if let t = try await driver.readTape() {
                actual = ["labelId": String(t.labelId), "paperType": String(t.paperType), "widthMm": String(t.widthMM),
                          "lengthMm": String(t.lengthMM), "gap": String(t.gapMM), "uuid": t.uuid]
            }
        case let .state(_, extra, batteryMv):
            emu.extra = extra
            emu.batteryMv = batteryMv
            let st = try await driver.status()
            actual = ["errors": st.errors.joined(separator: "|"), "warnings": st.warnings.joined(separator: "|"),
                      "charging": String(st.charging), "batteryLevel": String(st.batteryLevel ?? -1)]
        }

        let digest = SHA256.hex(Array(emu.writes.map { hex($0) }.joined(separator: "\n").utf8))
        if emu.writes.count != g.writes || digest != g.sha256 {
            throw Mismatch(description: "writes differ from the recorded ones (\(emu.writes.count) writes, recorded \(g.writes))")
        }
        let want = g.expect.mapValues(\.value)
        if want != actual { throw Mismatch(description: "result \(actual), expected \(want)") }
    }

    /// Every dot of the design's middle 88 rows, between the blank ends, decoded from what the printer received.
    private func checkPrinted(emu: SimulatedPrinter, job: PrintJob) throws {
        let labels = Array(repeating: job.pages, count: job.copies).flatMap { $0 }
        var n = 0
        for (li, page) in labels.enumerated() {
            var printed: [[UInt8]] = []
            repeat {
                let b = emu.buffers[n]
                n += 1
                let cols = Int(b[4]) | Int(b[5]) << 8
                guard b[6] == 12, Int((b[3] & 0x3C) >> 2) == job.density, b[3] & 0x40 != 0 else {
                    throw Mismatch(description: "label \(li): buffer header \(hex(Array(b[2..<14])))")
                }
                for c in 0..<cols { printed.append(Array(b[(14 + c * 12)..<(26 + c * 12)])) }
                if b[2] & 0x04 != 0 { break }
            } while true
            guard printed.count == page.width - 32 else { throw Mismatch(description: "label \(li): \(printed.count) columns") }
            for x in 0..<printed.count {
                for y in 0..<96 {
                    let want: UInt8 = (y >= 4 && y < 92) ? page.data[y * page.width + x + 16] : 0
                    let got = (printed[x][y >> 3] >> (y & 7)) & 1
                    if want != got { throw Mismatch(description: "label \(li): dot \(x),\(y) is \(got)") }
                }
            }
        }
        if emu.buffers.last.map({ $0[2] & 0x08 == 0 }) ?? true { throw Mismatch(description: "last buffer lacks job end") }
    }
}
