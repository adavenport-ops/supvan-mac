import Foundation
import SupvanCore
import XCTest
@testable import SupvanLabels

final class FrameTests: XCTestCase {
    typealias Frame = Template.Element.Frame

    private func render(_ frame: Frame, lengthMM: Int, height: Int = 96) throws -> Bitmap {
        try Renderer.render(Template(name: "Frame", lengthMM: lengthMM, heightDots: height, elements: [.frame(frame)])).bitmap
    }

    private func ink(_ b: Bitmap) -> Set<Int> { Set(b.data.indices.filter { b.data[$0] != 0 }) }

    private func dump(_ b: Bitmap, columns: Range<Int>, rows: Range<Int>) -> String {
        rows.map { y in String(columns.map { b[$0, y] ? "#" : "." }) }.joined(separator: "\n")
    }

    func testEveryStyleIsMirrorSymmetricInsideItsRectangleAtEveryLength() throws {
        for style in Frame.Style.allCases {
            for lengthMM in [35, 55] {
                let template = Template(name: "F", lengthMM: lengthMM, elements: [])
                let frame = Frame.fitting(template, style: style, printable: ProtocolProfile.eSeries.edgeLoss)
                let b = try render(frame, lengthMM: lengthMM)
                XCTAssertGreaterThan(ink(b).count, 0, "\(style) at \(lengthMM) mm")
                for y in 0..<b.height {
                    for x in 0..<b.width {
                        let inside = x >= frame.x && x < frame.x + frame.w && y >= frame.y && y < frame.y + frame.h
                        if !inside { XCTAssertFalse(b[x, y], "\(style) inked outside its rectangle at \(x),\(y)") }
                        // Mirror about the frame's own centre.
                        let mx = 2 * frame.x + frame.w - 1 - x, my = 2 * frame.y + frame.h - 1 - y
                        if inside { XCTAssertEqual(b[x, y], b[mx, y], "\(style) \(lengthMM) mm left/right at \(x),\(y)") }
                        if inside { XCTAssertEqual(b[x, y], b[x, my], "\(style) \(lengthMM) mm top/bottom at \(x),\(y)") }
                    }
                }
            }
        }
    }

    func testSafeFrameLeavesTheUnprintableEdgesClearAt35And55mm() throws {
        for profile in ProtocolProfile.allCases {
            let loss = profile.edgeLoss
            for style in Frame.Style.allCases {
                for lengthMM in [35, 55] {
                    let template = Template(name: "F", lengthMM: lengthMM, elements: [])
                    let frame = Frame.fitting(template, style: style, printable: loss)
                    let b = try render(frame, lengthMM: lengthMM)
                    for y in 0..<b.height { for x in 0..<b.width where b[x, y] {
                        XCTAssertTrue(y >= loss.top && y < b.height - loss.bottom && x >= loss.left && x < b.width - loss.right,
                                      "\(profile) \(style) \(lengthMM) mm inked an unprintable dot at \(x),\(y)")
                    } }
                    let layout = LabelLayout(labelLengthMM: lengthMM, profile: profile)
                    XCTAssertEqual(layout.warnings(for: b), [], "\(profile) \(style) \(lengthMM) mm")
                    // What the head prints is the frame, dot for dot.
                    XCTAssertEqual(try layout.printedDots(for: b), b, "\(profile) \(style) \(lengthMM) mm")
                }
            }
        }
    }

    func testInteriorStaysBlankForTextAndLeavesRoomOnA96DotLabel() throws {
        for style in Frame.Style.allCases {
            let template = Template(name: "F", lengthMM: 50, elements: [])
            let frame = Frame.fitting(template, style: style, printable: ProtocolProfile.eSeries.edgeLoss)
            let b = try render(frame, lengthMM: 50)
            let inner = frame.interior
            XCTAssertGreaterThan(inner.h, 56, "\(style) should leave room for two lines of text: \(inner)")
            for y in inner.y..<inner.y + inner.h { for x in inner.x..<inner.x + inner.w {
                XCTAssertFalse(b[x, y], "\(style) inks inside its interior at \(x),\(y)")
            } }
        }
    }

    func testLengthChangeStretchesFollowingFramesToTheSameDotsAsAFreshFrame() throws {
        for style in Frame.Style.allCases {
            var template = Template(name: "Jar", lengthMM: 35, elements: [])
            template.elements = [.frame(Frame.fitting(template, style: style, printable: ProtocolProfile.eSeries.edgeLoss))]
            let note = Template.Element.text(.init(x: 20, y: 20, w: 100, h: 30, text: "Jam", size: 24))
            template.elements.append(note)

            template.lengthMM = 55
            var fresh = Template(name: "Jar", lengthMM: 55, elements: [])
            fresh.elements = [.frame(Frame.fitting(fresh, style: style, printable: ProtocolProfile.eSeries.edgeLoss)), note]
            XCTAssertEqual(template.elements, fresh.elements, "\(style) 35 → 55 mm")
            XCTAssertEqual(try Renderer.render(template).bitmap, try Renderer.render(fresh).bitmap)

            template.lengthMM = 35
            template.lengthMM = 35
            XCTAssertEqual(template.elements[0], .frame(Frame.fitting(Template(name: "", lengthMM: 35, elements: []), style: style,
                                                                       printable: ProtocolProfile.eSeries.edgeLoss)),
                           "\(style) shrinking back restores the original")
            XCTAssertEqual(template.elements[1], note, "other layers do not move")
        }
    }

    func testFramesThatDoNotFollowTheLabelAndOtherLayersKeepTheirGeometry() {
        var template = Template(name: "Fixed", lengthMM: 35, elements: [
            .frame(.init(x: 4, y: 4, w: 100, h: 60, style: .double)),
            .frame(.init(x: 4, y: 4, w: 100, h: 60, style: .double, followsLabel: false)),
            .box(.init(x: 0, y: 0, w: 280, h: 96)),
        ])
        let before = template.elements
        template.lengthMM = 80
        template.lengthMM = 20
        XCTAssertEqual(template.elements, before)
    }

    func testFollowingFrameNeverCollapsesAndRotatedFramesFollowTheirLabelAxis() {
        var template = Template(name: "Tiny", lengthMM: 40, elements: [
            .frame(.init(x: 4, y: 4, w: 100, h: 80, style: .rounded, followsLabel: true)),
            .frame(.init(x: 4, y: 4, w: 80, h: 100, style: .rounded, followsLabel: true, rotation: .clockwise)),
        ])
        template.lengthMM = 5
        guard case .frame(let flat) = template.elements[0], case .frame(let turned) = template.elements[1] else { return XCTFail("frames") }
        XCTAssertEqual(flat.w, Frame.minimumSide)
        XCTAssertEqual(turned.w, 80, "a quarter-turned frame lies across the label, so its width is the tape height")
        XCTAssertEqual(turned.h, Frame.minimumSide)
        template.heightDots = 64
        guard case .frame(let shorter) = template.elements[0] else { return XCTFail("frame") }
        XCTAssertEqual(shorter.h, 48)
    }

    func testFrameRoundTripsThroughTemplateJSONAndOldTemplatesStillLoad() throws {
        let frame = Frame(x: 1, y: 3, w: 278, h: 92, style: .flourish, thickness: 3, followsLabel: true)
        let template = Template(name: "Round trip", lengthMM: 35, elements: [
            .frame(frame), .text(.init(x: 20, y: 20, w: 100, h: 30, text: "{{name}}", size: 24)),
        ])
        let data = try template.encoded()
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(json.contains("\"type\" : \"frame\""))
        XCTAssertTrue(json.contains("\"style\" : \"flourish\""))
        let reopened = try Template.decode(data)
        XCTAssertEqual(reopened, template)
        XCTAssertEqual(reopened.fields, ["name"])
        XCTAssertEqual(try Renderer.render(reopened, record: ["name": "A"]).bitmap,
                       try Renderer.render(template, record: ["name": "A"]).bitmap)

        // Every shipped starter has no frame and decodes and renders as before.
        for starter in StarterTemplates.all {
            let copy = try Template.decode(starter.template.encoded())
            XCTAssertEqual(copy, starter.template)
            XCTAssertFalse(copy.elements.contains { if case .frame = $0 { return true } else { return false } })
        }
    }

    func testDecodeRejectsOutOfRangeFrames() throws {
        func template(_ element: String) -> Data {
            Data(#"{"version":1,"name":"x","lengthMM":40,"heightDots":96,"elements":[\#(element)]}"#.utf8)
        }
        XCTAssertNoThrow(try Template.decode(template(#"{"type":"frame","x":0,"y":0,"w":100,"h":50,"style":"dashed"}"#)))
        XCTAssertThrowsError(try Template.decode(template(#"{"type":"frame","x":0,"y":0,"w":0,"h":50,"style":"dashed"}"#)))
        XCTAssertThrowsError(try Template.decode(template(#"{"type":"frame","x":0,"y":0,"w":100,"h":5000,"style":"dashed"}"#)))
        XCTAssertThrowsError(try Template.decode(template(#"{"type":"frame","x":0,"y":0,"w":100,"h":50,"style":"dashed","thickness":0}"#)))
        XCTAssertThrowsError(try Template.decode(template(#"{"type":"frame","x":0,"y":0,"w":100,"h":50,"style":"zigzag"}"#)))
    }

    func testRotatedFrameDrawsTheTurnedShapeAndWarnsWhenItRunsOffTheLabel() throws {
        let upright = Frame(x: 8, y: 8, w: 80, h: 40, style: .notched)
        var turned = upright
        turned.rotation = .clockwise
        let a = try render(upright, lengthMM: 40)
        let b = try render(turned, lengthMM: 40)
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(ink(a).count, ink(b).count)
        let off = Template(name: "Off", lengthMM: 5, elements: [.frame(.init(x: 0, y: 0, w: 100, h: 40, style: .rounded))])
        XCTAssertEqual(try Renderer.render(off).warnings, ["Frame 1 runs off the label"])
    }

    func testFrameIsHitOnItsBorderSoLayersInsideStaySelectable() {
        var editor = TemplateEditor(Template(name: "Hit", lengthMM: 40, elements: []))
        editor.add(.text(.init(x: 20, y: 20, w: 100, h: 30, text: "Hi", size: 24)))
        editor.add(.frame(Frame.fitting(editor.template, style: .rounded, printable: ProtocolProfile.eSeries.edgeLoss)))
        XCTAssertEqual(editor.hit(x: 30, y: 30), 0, "text inside the frame is not blocked by it")
        XCTAssertEqual(editor.hit(x: 100, y: 3), 1, "the top rule selects the frame")
        XCTAssertEqual(editor.hit(x: 5, y: 60), 1, "the left rule selects the frame")
        XCTAssertNil(editor.hit(x: 200, y: 60))
    }

    func testAddAndLengthChangeAreSingleUndoSteps() {
        var editor = TemplateEditor(Template(name: "Undo", lengthMM: 35, elements: []))
        editor.add(.frame(Frame.fitting(editor.template, style: .double)))
        let added = editor.template
        editor.setTemplate { $0.lengthMM = 55 }
        XCTAssertNotEqual(editor.template.elements, added.elements)
        editor.undo()
        XCTAssertEqual(editor.template, added)
        editor.redo()
        XCTAssertEqual(editor.template.lengthMM, 55)
        guard case .frame(let f) = editor.template.elements[0] else { return XCTFail("frame") }
        XCTAssertEqual(f.w, 55 * 8 - 2)
    }

    /// Reviewable dots for a 32 x 20 frame, 2 dots thick.
    private static let smallGoldens: [Frame.Style: String] = [
        .rounded: """
        ...##########################...
        .##############################.
        .##..........................##.
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        .##..........................##.
        .##############################.
        ...##########################...
        """,
        .double: """
        ################################
        ################################
        ##............................##
        ##............................##
        ##..########################..##
        ##..########################..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..##....................##..##
        ##..########################..##
        ##..########################..##
        ##............................##
        ##............................##
        ################################
        ################################
        """,
        .notched: """
        ...##########################...
        ...##########################...
        ..##........................##..
        ####........................####
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ####........................####
        ..##........................##..
        ...##########################...
        ...##########################...
        """,
        .dashed: """
        ########....########....########
        ########....########....########
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ................................
        ................................
        ................................
        ................................
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ########....########....########
        ########....########....########
        """,
        .corners: """
        ########................########
        ########................########
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ................................
        ................................
        ................................
        ................................
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ##............................##
        ########................########
        ########................########
        """,
        .flourish: """
        ################################
        ########..##........##..########
        ##............................##
        ##............................##
        ##............................##
        ##.....#................#.....##
        ##....###..............###....##
        ##...#####............#####...##
        #.....###..............###.....#
        #......#................#......#
        #......#................#......#
        #.....###..............###.....#
        ##...#####............#####...##
        ##....###..............###....##
        ##.....#................#.....##
        ##............................##
        ##............................##
        ##............................##
        ########..##........##..########
        ################################
        """,
    ]

    /// Whole-label digests (one character per dot) of the safe-inset frame on the E11 profile.
    private static let labelDigests: [String: String] = [
        "rounded 35": "5951f3cdd1eeefa7b72f407401e939e89a653f9bc02e917365a17de573635146",
        "rounded 55": "839f8513064ff096394b286daff31471d9041271591c64bc08e60f81c4e8ea04",
        "double 35": "61efad2a8a36c24a9be9b8f5f535d3775a3700dc70f7788827fb54387cf4e59f",
        "double 55": "eda2e96997ec30a909d699e057e6914834c539f67a379332454db922352690f2",
        "notched 35": "3826eecd0b2c52349e77b5ebe9182bb78363777e86614636c3011b276ded0554",
        "notched 55": "0ee1d840ec2055e741ed52de1fe9e806316426fec108630401b55b3b76e37ffb",
        "dashed 35": "e0fdc5555cf6cf56aeb6ee7c639dafd4c039101b3e17791ee779ba7c05b18a5e",
        "dashed 55": "6e8f31b1e78beeab15ad996b36cbea756d804f9f69793f7f991cc27975e9aa90",
        "corners 35": "2d03e97b9095645dedba2137e47818e8562d9027eee3c7f911d7f4168be31958",
        "corners 55": "5343a5952d7ec1df33278443dc1d599f68b5e31aebdd603d6aa233456d876e68",
        "flourish 35": "9b3552a8111aa0ed72fd8bfda8b91294bb1a10947c456cc7190a80c22ecdf250",
        "flourish 55": "cce70f5577d3b33a147b7542d295fc8768e768f6d9806a85ae9a662cbed915ff",
    ]

    func testSmallFramesMatchTheReviewedDots() throws {
        for style in Frame.Style.allCases {
            let b = try render(Frame(x: 0, y: 0, w: 32, h: 20, style: style), lengthMM: 5, height: 20)
            XCTAssertEqual(dump(b, columns: 0..<32, rows: 0..<20), Self.smallGoldens[style], "\(style)")
        }
    }

    func testSafeInsetFramesMatchGoldenDigestsAt35And55mm() throws {
        for style in Frame.Style.allCases {
            for mm in [35, 55] {
                let template = Template(name: "F", lengthMM: mm, elements: [])
                let b = try render(Frame.fitting(template, style: style, printable: ProtocolProfile.eSeries.edgeLoss), lengthMM: mm)
                let digest = SHA256.hex(b.data.map { $0 == 0 ? UInt8(ascii: "0") : UInt8(ascii: "1") })
                XCTAssertEqual(digest, Self.labelDigests["\(style.rawValue) \(mm)"], "\(style) \(mm) mm")
            }
        }
    }
}
