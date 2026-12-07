import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class StampLibraryTests: XCTestCase {
    private func key(width: Int = 32, height: Int = 32) -> Bitmap {
        // An asymmetric 32 x 32 key outline: bow, shaft, two teeth.
        Bitmap(width: width, height: height) { x, y in
            let bow = (x - 8) * (x - 8) + (y - 16) * (y - 16)
            return (bow >= 20 && bow <= 36) || (y == 16 && x >= 12 && x < 30) || (x == 26 && y > 16 && y < 22) || (x == 29 && y > 16 && y < 20)
        }
    }

    private func tempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testSaveNamesStampsWithUniqueSlugsAndReplacesWhenAsked() throws {
        var library = StampLibrary()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let a = try library.save(name: "  Greenhouse Key! ", bitmap: key(), now: t0)
        XCTAssertEqual(a.slug, "greenhouse-key"); XCTAssertEqual(a.name, "Greenhouse Key!")
        let b = try library.save(name: "greenhouse KEY", bitmap: key(), now: t0)
        XCTAssertEqual(b.slug, "greenhouse-key-2")
        XCTAssertEqual(try library.save(name: "???", bitmap: key(), now: t0).slug, "stamp")
        XCTAssertEqual(library.stamps.count, 3)

        var edited = key(); edited.data[0] = 1
        let t1 = t0.addingTimeInterval(60)
        let updated = try library.save(name: "Shed Key", bitmap: edited, replacing: "greenhouse-key", now: t1)
        XCTAssertEqual(updated.slug, "greenhouse-key", "editing keeps the stamp's id")
        XCTAssertEqual(updated.created, t0); XCTAssertEqual(updated.modified, t1)
        XCTAssertEqual(library.stamps.count, 3)
        XCTAssertEqual(library.recentFirst.first?.slug, "greenhouse-key")
        library.remove(slug: "greenhouse-key-2")
        XCTAssertNil(library.stamp(slug: "greenhouse-key-2"))
    }

    func testSaveRejectsBlankMissingNameAndOutOfRangeDots() {
        var library = StampLibrary()
        XCTAssertThrowsError(try library.save(name: "Empty", bitmap: Bitmap(width: 16, height: 16, data: [UInt8](repeating: 0, count: 256))))
        XCTAssertThrowsError(try library.save(name: "   ", bitmap: key()))
        XCTAssertThrowsError(try library.save(name: "Big", bitmap: Bitmap(width: 89, height: 16, data: [UInt8](repeating: 1, count: 89 * 16))))
        XCTAssertThrowsError(try library.save(name: "Small", bitmap: Bitmap(width: 8, height: 8, data: [UInt8](repeating: 1, count: 64))))
        XCTAssertTrue(library.stamps.isEmpty)
    }

    func testLibraryRoundTripsThroughFileWithDotsIntact() throws {
        let dir = try tempDirectory()
        let store = StampStore(url: dir.appendingPathComponent("nested/stamps.json"))
        XCTAssertTrue(store.load().library.stamps.isEmpty)
        XCTAssertNil(store.load().movedAside)
        var library = StampLibrary()
        let saved = try library.save(name: "Greenhouse Key", bitmap: key())
        try store.save(library)
        let loaded = store.load()
        XCTAssertNil(loaded.movedAside)
        XCTAssertEqual(loaded.library.stamps.count, 1)
        XCTAssertEqual(loaded.library.stamp(slug: "greenhouse-key")?.dots, key())
        XCTAssertEqual(loaded.library.stamps[0].slug, saved.slug)
        XCTAssertEqual(loaded.library.stamps[0].created.timeIntervalSince1970, saved.created.timeIntervalSince1970, accuracy: 1)
    }

    func testDamagedFileIsMovedAsideNotOverwritten() throws {
        let dir = try tempDirectory()
        let url = dir.appendingPathComponent("stamps.json")
        try Data("{not json".utf8).write(to: url)
        let store = StampStore(url: url)
        let loaded = store.load()
        XCTAssertTrue(loaded.library.stamps.isEmpty)
        let aside = try XCTUnwrap(loaded.movedAside)
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{not json")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        var library = StampLibrary()
        try library.save(name: "New", bitmap: key())
        try store.save(library)
        XCTAssertEqual(store.load().library.stamps.count, 1)
        XCTAssertEqual(try String(contentsOf: aside, encoding: .utf8), "{not json", "saving does not touch the quarantined file")
        // A second damaged file does not clobber the first quarantine.
        try Data("also bad".utf8).write(to: url)
        XCTAssertNotEqual(store.load().movedAside, aside)
    }

    func testDecodeRejectsInvalidLibraries() throws {
        var library = StampLibrary()
        try library.save(name: "Key", bitmap: key())
        let good = try library.encoded()
        XCTAssertNoThrow(try StampLibrary.decode(good))
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: good) as? [String: Any])
        json["version"] = 9
        XCTAssertThrowsError(try StampLibrary.decode(JSONSerialization.data(withJSONObject: json)))
        json["version"] = 1
        var stamps = try XCTUnwrap(json["stamps"] as? [[String: Any]])
        var broken = stamps[0]
        var bitmap = try XCTUnwrap(broken["bitmap"] as? [String: Any])
        bitmap["bits"] = "AAAA"
        broken["bitmap"] = bitmap
        json["stamps"] = [broken]
        XCTAssertThrowsError(try StampLibrary.decode(JSONSerialization.data(withJSONObject: json)), "bad packed dots")
        stamps.append(stamps[0])
        json["stamps"] = stamps
        XCTAssertThrowsError(try StampLibrary.decode(JSONSerialization.data(withJSONObject: json)), "duplicate id")
    }

    /// The stamp drawn in the editor is the stamp saved, reopened, inserted, saved in a template and printed.
    func testStampPrintsDotForDotAt35And55mmAfterSaveReopenAndReuse() throws {
        for (side, lengthMM) in [(32, 35), (32, 55), (88, 35), (88, 55), (16, 35)] {
            let drawn = key(width: side, height: side)
            var editor = try XCTUnwrap(StampEditor(Bitmap(width: side, height: side, data: [UInt8](repeating: 0, count: side * side))))
            for y in 0..<side { for x in 0..<side where drawn[x, y] { editor.beginStroke(.pencil, at: x, y); editor.endStroke() } }
            XCTAssertEqual(editor.bitmap, drawn)

            // Save, write, read back, then insert the reopened stamp into a label.
            let dir = try tempDirectory()
            let store = StampStore(url: dir.appendingPathComponent("stamps.json"))
            var library = StampLibrary()
            try library.save(name: "Key \(side)", bitmap: editor.bitmap)
            try store.save(library)
            let stamp = try XCTUnwrap(store.load().library.stamp(slug: "key-\(side)"))
            let (x0, y0) = (24, 4)
            var template = Template(name: "Spare keys", lengthMM: lengthMM, elements: [stamp.element(x: x0, y: y0)])

            // The label file carries the dots itself: reopening it needs no library.
            template = try Template.decode(template.encoded())
            let rendered = try Renderer.render(template)
            XCTAssertEqual(rendered.warnings, [])
            let page = rendered.bitmap
            XCTAssertEqual(page.width, lengthMM * 8)
            for y in 0..<page.height { for x in 0..<page.width {
                let expected = x >= x0 && y >= y0 && x < x0 + side && y < y0 + side && drawn[x - x0, y - y0]
                XCTAssertEqual(page[x, y], expected, "\(side) dots at \(lengthMM) mm, dot \(x),\(y)")
            } }

            // What the head prints: the same dots, nothing lost, on both profiles.
            for profile in ProtocolProfile.allCases {
                let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
                XCTAssertEqual(layout.warnings(for: page), [], "\(profile)")
                XCTAssertEqual(try layout.printedDots(for: page), page, "\(profile) \(side)/\(lengthMM)")
            }

            // Deleting the stamp, or editing it, leaves the label untouched.
            library.remove(slug: stamp.slug)
            XCTAssertEqual(try Renderer.render(template).bitmap, page)
        }
    }

    func testSamePersonalStampCanBeReusedOnSeveralLabelsAndMovedLikeAnyImage() throws {
        var library = StampLibrary()
        let stamp = try library.save(name: "Key", bitmap: key())
        var editor = TemplateEditor(Template(name: "Tags", lengthMM: 35, elements: []))
        editor.add(stamp.element(x: 8, y: 4))
        editor.add(stamp.element(x: 120, y: 4))
        XCTAssertEqual(editor.hit(x: 20, y: 20), 0)
        XCTAssertEqual(editor.template.elements.count, 2)
        editor.selection = 1
        editor.nudge(dx: 5, dy: 0)
        XCTAssertEqual(editor.template.elements[1].bounds, DotRect(x: 125, y: 4, w: 32, h: 32))
        editor.undo(); editor.undo(); editor.undo()
        XCTAssertTrue(editor.template.elements.isEmpty)
    }
}
