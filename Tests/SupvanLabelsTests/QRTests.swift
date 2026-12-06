// Golden vectors from Project Nayuki's QR Code generator, Python edition
// (python/qrcodegen.py @ 9a217d4): version, mask and the SHA-256 of the module
// grid as row-major "0"/"1" text.

import Foundation
import XCTest
@testable import SupvanCore
@testable import SupvanLabels

final class QRTests: XCTestCase {
    struct Vector { let text: String; let ecc: QRCode.Ecc; let eccOut: String; let version: Int; let mask: Int; let size: Int; let sha: String }

    static let vectors: [Vector] = [
        .init(text: "Hello, world!", ecc: .medium, eccOut: "M", version: 1, mask: 2, size: 21, sha: "9ec093e9c8e6ca1bb4c4a28edde04d1b1c96221e49a45ee3e26f278397d05d72"),
        .init(text: "314159265358979323846264338327950288419716939937510", ecc: .medium, eccOut: "M", version: 2, mask: 3, size: 25, sha: "4f44ab78caf0ea11f11dadc0f5434cc73e833043a3e9261df39195fb004d7ab1"),
        .init(text: "HTTPS://EXAMPLE.COM/A-0042", ecc: .medium, eccOut: "M", version: 2, mask: 7, size: 25, sha: "1aa2892767bf0968f0a5de44dc11c41c5f0ee1b524d1e4d5a80fb997fdb1fb70"),
        .init(text: "WIFI:T:WPA;S:Garage;P:correct horse battery;;", ecc: .medium, eccOut: "M", version: 4, mask: 2, size: 33, sha: "38cab93b29ea70ad358cd91fdb18e36e01d48c90f757dc717caaaed43e3527b9"),
        .init(text: "Ünïcödé label → 12 mm", ecc: .low, eccOut: "L", version: 2, mask: 2, size: 25, sha: "e65cd2b24c0f03dd0cc344c4ea09bb11c94195ba4d56168ce72d607068357f23"),
        .init(text: String(repeating: "x", count: 300), ecc: .high, eccOut: "H", version: 18, mask: 0, size: 89, sha: "6f382ac00f628529d1918e8832cc484d42f17ec95f9944c83f8de6958f7ce08f"),
    ]

    func testMatchesNayukiReference() throws {
        for v in Self.vectors {
            let q = try QRCode.encode(text: v.text, ecc: v.ecc)
            XCTAssertEqual(q.version, v.version, v.text)
            XCTAssertEqual(q.mask, v.mask, v.text)
            XCTAssertEqual(q.size, v.size, v.text)
            var bits = ""
            for y in 0..<q.size { for x in 0..<q.size { bits += q.module(x, y) ? "1" : "0" } }
            XCTAssertEqual(SHA256.hex(Array(bits.utf8)), v.sha, v.text)
        }
    }

    func testTemplateElement() throws {
        let t = Template(name: "wifi", lengthMM: 40, elements: [
            .qr(.init(x: 0, y: 0, size: 96, data: "WIFI:T:WPA;S:{{ssid}};P:{{pass}};;")),
            .text(.init(x: 104, y: 0, w: 216, h: 96, text: "{{ssid}}", size: 32, fit: true)),
        ])
        XCTAssertEqual(t.fields, ["ssid", "pass"])
        let r = try Renderer.render(t, record: ["ssid": "Garage", "pass": "correct horse battery"])
        XCTAssertEqual(r.warnings, [])
        let q = try QRCode.encode(text: "WIFI:T:WPA;S:Garage;P:correct horse battery;;")
        let m = 96 / q.size, off = (96 - m * q.size) / 2
        for y in 0..<q.size { for x in 0..<q.size { XCTAssertEqual(r.bitmap[off + x * m, off + y * m], q.module(x, y)) } }
        XCTAssertEqual(try Template.decode(try t.encoded()), t)
        XCTAssertThrowsError(try Renderer.render(Template(name: "t", lengthMM: 10, elements: [.qr(.init(x: 0, y: 0, size: 10, data: "too small"))])))
    }
}
