// Accessible large-print and QR-linked inventory helpers plus an opt-in legibility
// check. Builds ordinary Template v1 layouts so existing storage, preview, CLI and
// MCP flows work unchanged.

import Foundation
import SupvanCore

public enum AccessibleLabel {
    /// Minimum body text pixel size (~2 mm cap height at 203 dpi) for the opt-in legibility guard.
    public static let minimumLegibleTextSize = 16

    /// Compute the bitmap font size Renderer.drawText selects for a resolved text element.
    public static func resolvedTextSize(for element: Template.Element.Text) -> Int {
        let font = BitmapFont.named(element.font ?? .sans, element.weight ?? .bold)
        var face = font.face(atMost: element.size)
        guard element.fit == true else { return face.pixelSize }
        for candidate in font.faces.reversed() where candidate.pixelSize <= element.size {
            let lines = Renderer.wrap(element.text, face: candidate, width: element.w)
            face = candidate
            if lines.count * candidate.lineHeight <= element.h && lines.allSatisfy({ candidate.width(of: $0) <= element.w }) {
                break
            }
        }
        return face.pixelSize
    }

    /// Opt-in legibility guard: flags any non-empty text layer whose resolved font size
    /// falls below `minimumTextSize` px (default 16 px). Does not alter Renderer warnings.
    public static func legibilityWarnings(for template: Template,
                                          record: [String: String] = [:],
                                          dateContext: LabelDateContext = .init(),
                                          minimumTextSize: Int = minimumLegibleTextSize) throws -> [String] {
        let filled = try template.filled(with: record, dateContext: dateContext)
        var warnings: [String] = []
        for (index, element) in filled.elements.enumerated() {
            guard case .text(let text) = element else { continue }
            let trimmed = text.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let size = resolvedTextSize(for: text)
            if size < minimumTextSize {
                warnings.append("Text \(index + 1) (\"\(trimmed.prefix(24))\") renders at \(size) px, below the \(minimumTextSize) px legibility target")
            }
        }
        return warnings
    }

    /// Build a high-contrast accessible large-print label with optional inverted pill
    /// styling and optional QR-linked inventory payload + printed orientation bar.
    public static func largePrintTemplate(_ label: String,
                                          detail: String? = nil,
                                          qr: String? = nil,
                                          lengthMM: Int? = nil,
                                          minMM: Int = 40,
                                          maxMM: Int = 120,
                                          inverted: Bool = false) -> Template {
        let title = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDetail = !(trimmedDetail ?? "").isEmpty
        let trimmedQR = qr?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQR = !(trimmedQR ?? "").isEmpty

        let font = BitmapFont.bold
        let targetFace = font.face(atMost: hasDetail ? 48 : 64)
        let titleWidth = targetFace.width(of: title.isEmpty ? " " : title)
        let detailWidth = hasDetail ? BitmapFont.regular.face(atMost: 20).width(of: trimmedDetail ?? "") : 0
        let textWidth = max(titleWidth, detailWidth)

        if hasQR, let qrPayload = trimmedQR {
            // Printed orientation bar (x=4..13) + 86-dot QR including its quiet zone (x=22..107) + text starting at x=118.
            let textX = 118
            let rightPad = 12
            let needed = textX + textWidth + rightPad
            let mm = lengthMM ?? min(maxMM, max(max(minMM, 50), (needed + dotsPerMM - 1) / dotsPerMM))
            let width = mm * dotsPerMM
            let textW = max(16, width - textX - rightPad)

            var elements: [Template.Element] = [
                .box(.init(x: 4, y: 4, w: 10, h: 88, fill: true)),
                .qr(.init(x: 22, y: 5, size: 86, data: qrPayload, ecc: "L", includesQuietZone: true)),
            ]
            if hasDetail, let detailText = trimmedDetail {
                elements.append(.text(.init(x: textX, y: 4, w: textW, h: 60, text: title,
                                            size: 48, weight: .bold, align: .left, valign: .middle,
                                            fit: true, invert: inverted ? true : nil)))
                elements.append(.text(.init(x: textX, y: 66, w: textW, h: 26, text: detailText,
                                            size: 20, weight: .regular, align: .left, valign: .middle, fit: true)))
            } else {
                elements.append(.text(.init(x: textX, y: 8, w: textW, h: 82, text: title,
                                            size: 64, weight: .bold, align: .left, valign: .middle,
                                            fit: true, invert: inverted ? true : nil)))
            }
            return Template(name: "Large print, QR inventory",
                            lengthMM: mm,
                            elements: elements,
                            summary: "High-contrast large print with QR inventory link and printed orientation bar",
                            tape: "continuous")
        }

        let horizontalPad = inverted ? 16 : 32
        let needed = textWidth + horizontalPad
        let mm = lengthMM ?? min(maxMM, max(minMM, (needed + dotsPerMM - 1) / dotsPerMM))
        let width = mm * dotsPerMM

        var elements: [Template.Element] = []
        if inverted {
            elements.append(.text(.init(x: 6, y: 4, w: max(16, width - 12), h: 88, text: title,
                                        size: hasDetail ? 48 : 64, weight: .bold, align: .center, valign: .middle,
                                        fit: true, invert: true)))
        } else {
            elements.append(.box(.init(x: 4, y: 4, w: max(16, width - 8), h: 90, thickness: 3)))
            if hasDetail, let detailText = trimmedDetail {
                elements.append(.text(.init(x: 16, y: 6, w: max(16, width - 32), h: 58, text: title,
                                            size: 48, weight: .bold, align: .center, valign: .middle, fit: true)))
                elements.append(.text(.init(x: 16, y: 66, w: max(16, width - 32), h: 24, text: detailText,
                                            size: 20, weight: .regular, align: .center, valign: .middle, fit: true)))
            } else {
                elements.append(.text(.init(x: 16, y: 8, w: max(16, width - 32), h: 82, text: title,
                                            size: 64, weight: .bold, align: .center, valign: .middle, fit: true)))
            }
        }
        return Template(name: "Large print",
                        lengthMM: mm,
                        elements: elements,
                        summary: "Accessible large print label",
                        tape: "continuous")
    }
}
