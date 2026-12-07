import Foundation
import XCTest
@testable import SupvanLabels

final class PersonalTemplateLibraryTests: XCTestCase {
    private func makeIsolatedLibrary() -> (PersonalTemplateLibrary, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("supvan-library-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: dir.path) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
        return (PersonalTemplateLibrary(directory: dir), dir)
    }

    private func sampleTemplate(name: String, field: String = "item") -> Template {
        Template(
            name: name,
            lengthMM: 50,
            elements: [
                .text(.init(x: 8, y: 12, w: 384, h: 40, text: "{{\(field)}}", size: 24, fit: true)),
                .text(.init(x: 8, y: 56, w: 384, h: 28, text: "", size: 16, dateField: .init(format: .isoDate, daysOffset: 3))),
            ],
            summary: "Custom household label",
            tape: "continuous",
            sample: [field: "Soup"]
        )
    }

    func testSaveSearchTagFilterAndNamespaceResolution() throws {
        let (library, _) = makeIsolatedLibrary()
        XCTAssertTrue(library.list().isEmpty)

        let savedLunch = try library.save(
            sampleTemplate(name: "Lunchbox — Nut Free", field: "child"),
            tags: ["kids", "Kitchen", "Allergy", "kitchen"],
            pinned: true
        )
        XCTAssertEqual(savedLunch.slug, "lunchbox-nut-free")
        XCTAssertEqual(savedLunch.id, "my:lunchbox-nut-free")
        XCTAssertEqual(savedLunch.tags, ["Kids", "Kitchen", "Allergy"])
        XCTAssertTrue(savedLunch.pinned)

        let savedCable = try library.save(
            sampleTemplate(name: "Desk USB-C", field: "port"),
            tags: ["Cables"],
            pinned: false
        )
        XCTAssertEqual(savedCable.slug, "desk-usb-c")

        let all = library.list()
        XCTAssertEqual(all.map(\.slug), ["lunchbox-nut-free", "desk-usb-c"], "pinned templates sort first")
        XCTAssertEqual(library.pinnedTemplates().map(\.slug), ["lunchbox-nut-free"])
        XCTAssertEqual(library.list(tag: "kitchen").map(\.slug), ["lunchbox-nut-free"])
        XCTAssertEqual(library.list(query: "nut free").map(\.slug), ["lunchbox-nut-free"])
        XCTAssertEqual(library.list(query: "my:desk").map(\.slug), ["desk-usb-c"])
        XCTAssertEqual(library.list(query: "port").map(\.slug), ["desk-usb-c"])

        let catalogAll = library.catalog()
        XCTAssertTrue(catalogAll.contains { $0.id == "my:lunchbox-nut-free" && $0.source == .personal })
        XCTAssertTrue(catalogAll.contains { $0.id == "wifi-qr" && $0.source == .starter })

        let personalOnly = library.catalog(source: .personal)
        XCTAssertEqual(personalOnly.map(\.id), ["my:lunchbox-nut-free", "my:desk-usb-c"])

        let starterMatches = library.catalog(query: "wifi", source: .starter)
        XCTAssertTrue(starterMatches.contains { $0.id == "wifi-qr" })

        let loadedPersonal = try Template.load("my:lunchbox-nut-free", library: library)
        XCTAssertEqual(loadedPersonal.name, "Lunchbox — Nut Free")
        let loadedStarter = try Template.load("wifi-qr", library: library)
        XCTAssertEqual(loadedStarter, StarterTemplates.named("wifi-qr"))
    }

    func testSafeRenamePreservesMetadataAndRejectsCollisions() throws {
        let (library, dir) = makeIsolatedLibrary()
        let first = try library.save(sampleTemplate(name: "Lunchbox — Nut Free"), tags: ["Kids", "Kitchen"], pinned: true)
        _ = try library.save(sampleTemplate(name: "Garage Bins"), tags: ["Workshop"], pinned: false)

        let renamed = try library.rename(slug: first.slug, to: "School Lunchbox")
        XCTAssertEqual(renamed.slug, "school-lunchbox")
        XCTAssertEqual(renamed.template.name, "School Lunchbox")
        XCTAssertEqual(renamed.tags, ["Kids", "Kitchen"])
        XCTAssertTrue(renamed.pinned)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("lunchbox-nut-free.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("school-lunchbox.json").path))

        // Renaming into an existing distinct slug must fail without overwriting or deleting either template.
        XCTAssertThrowsError(try library.rename(slug: "school-lunchbox", to: "Garage Bins"))
        XCTAssertEqual(try library.load(slug: "school-lunchbox").template.name, "School Lunchbox")
        XCTAssertEqual(try library.load(slug: "garage-bins").template.name, "Garage Bins")

        // Empty name must fail without mutating disk.
        XCTAssertThrowsError(try library.rename(slug: "school-lunchbox", to: "   "))
        XCTAssertEqual(try library.load(slug: "school-lunchbox").template.name, "School Lunchbox")
    }

    func testRejectsPathTraversalAndExternalSymlinks() throws {
        let (library, dir) = makeIsolatedLibrary()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        for bad in ["my:", "my:../secret", "my:/etc/passwd", "my:nested/slug", "my:.hidden", "my:-leading", "my:trailing-", "my:bad space"] {
            XCTAssertThrowsError(try library.resolve(bad), "Must reject \(bad)")
            XCTAssertThrowsError(try Template.load(bad, library: library), "Template.load must reject \(bad)")
        }

        // Plant a symlink pointing outside the library directory and verify both list() and load() reject it.
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-\(UUID().uuidString).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: outside) }
        try sampleTemplate(name: "Outside Secret").encoded().write(to: outside)
        let link = dir.appendingPathComponent("escape.json")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)

        XCTAssertTrue(library.list().isEmpty, "list() must ignore symlinks")
        XCTAssertThrowsError(try library.load(slug: "escape"), "load() must refuse symlinks")
    }

    func testSaveAsCopyGeneratesUniqueSlugWithoutOverwriting() throws {
        let (library, _) = makeIsolatedLibrary()
        let first = try library.save(sampleTemplate(name: "Spice Jar"), tags: ["Kitchen"], overwrite: false)
        let second = try library.save(sampleTemplate(name: "Spice Jar"), tags: ["Kitchen"], overwrite: false)
        XCTAssertEqual(first.slug, "spice-jar")
        XCTAssertEqual(second.slug, "spice-jar-2")
        XCTAssertEqual(library.list().count, 2)
    }
}
