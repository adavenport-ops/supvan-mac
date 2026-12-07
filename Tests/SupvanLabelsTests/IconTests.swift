import Foundation
import XCTest
@testable import SupvanLabels

final class IconTests: XCTestCase {
    func art(_ name: String, _ size: Int) throws -> String {
        let (set, n) = try XCTUnwrap(Icons.find(name))
        let bm = try XCTUnwrap(set.bitmap(n, atMost: size))
        XCTAssertEqual(bm.size, size)
        return bm.ink.map { String($0.map { $0 ? "#" : "." }) }.joined(separator: "\n")
    }

    func testHouseholdPictogramsRenderAtEveryCatalogueSize() throws {
        let set = try XCTUnwrap(Icons.sets.first { $0.id == "home" })
        let names = [
            "cable-bin", "chili-pepper", "dishwasher-top-rack", "freezer-bag",
            "freezer-safe", "hand-wash", "linen-stack", "microwave-safe",
            "moving-box", "no-tumble-dry", "nut-free", "pantry-jar", "parts-drawer",
            "plant-stake", "seed-packet", "wire-flag",
        ]
        XCTAssertEqual(Icons.search("", setID: "home").map(\.name), names)
        XCTAssertTrue(Icons.search("", setID: "brands", includeBrands: false).isEmpty)
        for size in [16, 24, 32, 48, 64, 88] {
            var patterns = Set<String>()
            for name in names {
                let bitmap = try XCTUnwrap(set.bitmap(name, atMost: size))
                XCTAssertEqual(bitmap.size, size)
                XCTAssertTrue(bitmap.ink.joined().contains(true))
                patterns.insert(try art("home:" + name, size))
            }
            XCTAssertEqual(patterns.count, names.count)
        }
    }

    func testHouseholdCareSymbolsHaveNoIsolatedSpursAndMatchCareSearch() throws {
        let careNames = [
            "chili-pepper", "dishwasher-top-rack", "freezer-safe",
            "hand-wash", "microwave-safe", "no-tumble-dry", "nut-free",
        ]
        let set = try XCTUnwrap(Icons.sets.first { $0.id == "home" })
        let careHits = Set(Icons.search("care", setID: "home").map(\.name))
        XCTAssertEqual(careHits, Set(careNames))
        XCTAssertTrue(Icons.search("allergy", setID: "home").contains { $0.name == "nut-free" })
        XCTAssertTrue(Icons.search("dishwasher", setID: "home").contains { $0.name == "dishwasher-top-rack" })
        XCTAssertTrue(Icons.search("dryer", setID: "home").contains { $0.name == "no-tumble-dry" })
        XCTAssertTrue(Icons.search("pepper", setID: "home").contains { $0.name == "chili-pepper" })

        for name in careNames {
            for size in [16, 24, 32] {
                let bm = try XCTUnwrap(set.bitmap(name, atMost: size))
                for y in 0..<bm.size {
                    for x in 0..<bm.size where bm.ink[y][x] {
                        let neighbours = [(-1, 0), (1, 0), (0, -1), (0, 1)].filter { dx, dy in
                            let nx = x + dx, ny = y + dy
                            return (0..<bm.size).contains(nx) && (0..<bm.size).contains(ny) && bm.ink[ny][nx]
                        }.count
                        XCTAssertGreaterThan(neighbours, 0, "home:\(name)@\(size) has an isolated 1-dot spur at (\(x),\(y))")
                    }
                }
            }
        }
    }

    func testSetLoads() throws {
        let lucide = try XCTUnwrap(Icons.sets.first { $0.id == "lucide" })
        XCTAssertGreaterThan(lucide.names.count, 2000)
        XCTAssertEqual(lucide.sizes, [16, 24, 32, 48, 64, 88])
        XCTAssertNotNil(Icons.find("Lucide:WiFi"))
        XCTAssertNil(Icons.find("no-such-icon"))
    }

    // Golden bitmaps: a change in the rasteriser or the source set shows up here.
    func testGoldenMinus() throws {
        XCTAssertEqual(try art("minus", 16), """
            ................
            ................
            ................
            ................
            ................
            ................
            ................
            ...##########...
            ...##########...
            ................
            ................
            ................
            ................
            ................
            ................
            ................
            """)
    }

    func testGoldenDigests() throws {
        // FNV-1a over the packed rows; regenerate with the test's failure message if the set is updated on purpose.
        func fnv(_ s: String) -> String {
            var h: UInt64 = 0xcbf29ce484222325
            for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
            return String(h, radix: 16)
        }
        let want = [
            "wifi@24": "9215a0841f600083", "guitar@48": "926568645aa19b9a",
            "triangle-alert@88": "980407df0bc22edf", "check@16": "633780dda4db20ea",
        ]
        for (name, size) in [("wifi", 24), ("guitar", 48), ("triangle-alert", 88), ("check", 16)] {
            let d = fnv(try art(name, size))
            XCTAssertEqual(d, want["\(name)@\(size)"], "\(name)@\(size)")
        }
    }

    func testStrokesAreAtLeastTwoDots() throws {
        // A horizontal stroke: every inked column of "minus" has at least 2 rows of ink at each size.
        let (set, n) = try XCTUnwrap(Icons.find("minus"))
        for s in set.sizes {
            let bm = try XCTUnwrap(set.bitmap(n, atMost: s))
            for x in 0..<s {
                let count = (0..<s).filter { bm.ink[$0][x] }.count
                XCTAssertTrue(count == 0 || count >= 2, "minus@\(s) column \(x) has a \(count)-dot stroke")
            }
        }
    }

    func testBrands() throws {
        let brands = try XCTUnwrap(Icons.sets.first { $0.id == "brands" })
        XCTAssertGreaterThan(brands.names.count, 3000)
        XCTAssertNotNil(Icons.find("brands:raspberrypi"))
        XCTAssertTrue(Icons.search("raspberry pi").prefix(3).contains { $0.set == "brands" && $0.name == "raspberrypi" })
        XCTAssertEqual(Icons.search("github").first { $0.set == "brands" }?.name, "github")
        let r = try Renderer.render(Template(name: "b", lengthMM: 12, elements: [.icon(.init(x: 4, y: 4, size: 88, name: "brands:github"))]))
        XCTAssertEqual(r.warnings, [])
    }

    func testSearch() {
        XCTAssertEqual(Icons.search("wifi").first?.name, "wifi")
        XCTAssertTrue(Icons.search("guitar").contains { $0.name == "guitar" })
        XCTAssertTrue(Icons.search("instrument").contains { $0.name == "guitar" }, "tags are searched")
        XCTAssertTrue(Icons.search("trash").prefix(3).contains { $0.name.hasPrefix("trash") })
        XCTAssertEqual(Icons.search("zzzz-nothing"), [])
        XCTAssertTrue(Icons.search("battery full").contains { $0.name == "battery-full" })
    }

    func testSearchIsFast() {
        _ = Icons.sets   // load and inflate first: this measures typing, not the one-time load
        let start = Date()
        for q in ["w", "wi", "wif", "wifi", "b", "ba", "bat", "batt", "battery", "g", "gu", "guitar"] { _ = Icons.search(q) }
        let perKeystroke = Date().timeIntervalSince(start) / 12
        XCTAssertLessThan(perKeystroke, 0.016, "issue #16 target: under 16 ms per keystroke")
    }

    func testIconElementRendersAndFills() throws {
        let t = Template(name: "i", lengthMM: 20, elements: [
            .icon(.init(x: 4, y: 4, size: 88, name: "{{icon}}")),
            .icon(.init(x: 100, y: 24, size: 48, name: "plug", invert: true)),
        ])
        XCTAssertEqual(t.fields, ["icon"])
        let r = try Renderer.render(t, record: ["icon": "zap"])
        XCTAssertEqual(r.warnings, [])
        XCTAssertTrue(r.bitmap.data.contains { $0 != 0 })
        XCTAssertThrowsError(try Renderer.render(t, record: ["icon": "wiif"])) { e in
            XCTAssertTrue("\(e)".contains("no icon named"), "\(e)")
        }
        let json = try t.encoded()
        XCTAssertEqual(try Template.decode(json), t)
    }
}
