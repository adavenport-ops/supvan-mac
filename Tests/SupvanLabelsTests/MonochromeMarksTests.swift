import Foundation
import SupvanCore
import SupvanLabels
import XCTest

final class MonochromeMarksTests: XCTestCase {
    func testEveryMappedEmojiAndPresetResolvesToValidCatalogueIcon() throws {
        for preset in MonochromeMarks.ratingPresets {
            let (set, name) = try XCTUnwrap(Icons.find(preset.id), "Missing preset icon \(preset.id)")
            let bm = try XCTUnwrap(set.bitmap(name, atMost: 24))
            XCTAssertTrue(bm.ink.joined().contains(true), "Preset \(preset.id) rendered empty")
        }
        for (emoji, iconID) in MonochromeMarks.emojiToIcon {
            let (set, name) = try XCTUnwrap(Icons.find(iconID), "Missing icon \(iconID) for \(emoji)")
            let bm = try XCTUnwrap(set.bitmap(name, atMost: 24))
            XCTAssertTrue(bm.ink.joined().contains(true), "Mapped icon \(iconID) rendered empty")
        }
    }

    func testTranslateSupportedEmojiPreservesRepeatsAndHandlesVariationSelectors() {
        let withSelector = MonochromeMarks.translate("Chili oil 🌶️🌶️🌶️")
        let withoutSelector = MonochromeMarks.translate("Chili oil 🌶🌶🌶")
        XCTAssertEqual(withSelector.cleanedText, "Chili oil")
        XCTAssertEqual(withSelector.marks, ["home:chili-pepper", "home:chili-pepper", "home:chili-pepper"])
        XCTAssertTrue(withSelector.unsupportedGlyphs.isEmpty)
        XCTAssertTrue(withSelector.warnings.isEmpty)
        XCTAssertEqual(withSelector, withoutSelector)

        let assorted = MonochromeMarks.translate("⭐ ❤️ ❄️ ⚡ 🌱 🐶 ♻️")
        XCTAssertEqual(assorted.cleanedText, "")
        XCTAssertEqual(assorted.marks, ["star", "heart", "home:freezer-safe", "zap", "sprout", "dog", "recycle"])
        XCTAssertTrue(assorted.warnings.isEmpty)
    }

    func testUnsupportedGlyphsWarnInTranslationAndRenderer() throws {
        let mixed = MonochromeMarks.translate("Chili oil 🌶️🌶️🌶️ 🧰")
        XCTAssertEqual(mixed.cleanedText, "Chili oil 🧰")
        XCTAssertEqual(mixed.marks, ["home:chili-pepper", "home:chili-pepper", "home:chili-pepper"])
        XCTAssertEqual(mixed.unsupportedGlyphs, ["🧰"])
        XCTAssertEqual(mixed.warnings.count, 1)
        XCTAssertTrue(mixed.warnings[0].contains("🧰"))

        let template = Template(name: "Warning", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 300, h: 48, text: "Parts 🧰", size: 24, fit: true)),
        ])
        let rendered = try Renderer.render(template)
        XCTAssertTrue(rendered.warnings.contains { $0.contains("🧰") && $0.contains("?") }, "\(rendered.warnings)")

        let clean = Template(name: "Clean", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 8, w: 300, h: 48, text: "Café — 50 mm → OK ✓", size: 24, fit: true)),
        ])
        XCTAssertEqual(try Renderer.render(clean).warnings, [])
    }

    func testRepeatedRatingMarksPixelsUndoRedoAndJSONRoundTrip() throws {
        var editor = TemplateEditor(Template(name: "Spice", lengthMM: 40, elements: []))
        editor.insertMonochromeMarks(Array(repeating: "home:chili-pepper", count: 3), size: 24, spacing: 4, x: 8, y: 36)
        XCTAssertEqual(editor.template.elements.count, 3)
        XCTAssertEqual(editor.selectedIndices, IndexSet(integersIn: 0..<3))

        let rendered = try Renderer.render(editor.template)
        XCTAssertEqual(rendered.warnings, [])
        let (set, name) = try XCTUnwrap(Icons.find("home:chili-pepper"))
        let native = try XCTUnwrap(set.bitmap(name, atMost: 24))
        for index in 0..<3 {
            let originX = 8 + index * 28
            for y in 0..<24 {
                for x in 0..<24 {
                    XCTAssertEqual(rendered.bitmap[originX + x, 36 + y], native.ink[y][x])
                }
            }
            if index < 2 {
                // 4-dot gap between repeated marks remains clear.
                for y in 36..<60 {
                    for x in (originX + 24)..<(originX + 28) {
                        XCTAssertFalse(rendered.bitmap[x, y])
                    }
                }
            }
        }

        // JSON save/reopen roundtrip preserves every mark and rendered pixel.
        let decoded = try Template.decode(try editor.template.encoded())
        XCTAssertEqual(decoded, editor.template)
        XCTAssertEqual(try Renderer.render(decoded).bitmap, rendered.bitmap)

        // Single undo removes the whole rating group; redo restores it and its selection.
        editor.undo()
        XCTAssertTrue(editor.template.elements.isEmpty)
        XCTAssertTrue(editor.selectedIndices.isEmpty)
        editor.redo()
        XCTAssertEqual(editor.template.elements.count, 3)
        XCTAssertEqual(editor.selectedIndices, IndexSet(integersIn: 0..<3))
    }

    func testConvertEmojiInSelectedTextUpdatesPixelsAndSupportsUndoRedo() throws {
        let initial = Template(name: "Sauce", lengthMM: 50, elements: [
            .text(.init(x: 8, y: 20, w: 360, h: 48, text: "Chili oil 🌶️🌶️🌶️", size: 32, weight: .bold, fit: true)),
        ])
        var editor = TemplateEditor(initial)
        editor.select(0)

        // Before conversion, the renderer warns that emoji will print as ?.
        XCTAssertTrue(try Renderer.render(editor.template).warnings.contains { $0.contains("?") })

        let translation = try XCTUnwrap(editor.convertEmojiInSelectedText())
        XCTAssertEqual(translation.cleanedText, "Chili oil")
        XCTAssertEqual(translation.marks, ["home:chili-pepper", "home:chili-pepper", "home:chili-pepper"])
        XCTAssertTrue(translation.warnings.isEmpty)
        XCTAssertEqual(editor.template.elements.count, 4)
        XCTAssertEqual(editor.selectedIndices, IndexSet(integersIn: 1..<4))

        let rendered = try Renderer.render(editor.template)
        XCTAssertEqual(rendered.warnings, [])
        let (set, name) = try XCTUnwrap(Icons.find("home:chili-pepper"))
        for index in 1..<4 {
            guard case .icon(let icon) = editor.template.elements[index] else { return XCTFail("Expected icon layer") }
            let native = try XCTUnwrap(set.bitmap(name, atMost: icon.size))
            let off = (icon.size - native.size) / 2
            for y in 0..<native.size {
                for x in 0..<native.size {
                    XCTAssertEqual(rendered.bitmap[icon.x + off + x, icon.y + off + y], native.ink[y][x])
                }
            }
        }

        // Undo restores the original text layer and selection in one step.
        editor.undo()
        XCTAssertEqual(editor.template, initial)
        XCTAssertEqual(editor.selection, 0)
        editor.redo()
        XCTAssertEqual(editor.template.elements.count, 4)
        XCTAssertEqual(editor.selectedIndices, IndexSet(integersIn: 1..<4))

        // Emoji-only text layer converts in place into repeated icon layers.
        var emojiOnly = TemplateEditor(Template(name: "Stars", lengthMM: 40, elements: [
            .text(.init(x: 8, y: 24, w: 200, h: 32, text: "⭐⭐⭐", size: 24)),
        ]))
        emojiOnly.select(0)
        _ = emojiOnly.convertEmojiInSelectedText()
        XCTAssertEqual(emojiOnly.template.elements.count, 3)
        XCTAssertEqual(emojiOnly.selectedIndices, IndexSet(integersIn: 0..<3))
        XCTAssertEqual(try Renderer.render(emojiOnly.template).warnings, [])
        emojiOnly.undo()
        XCTAssertEqual(emojiOnly.template.elements.count, 1)
    }
}
