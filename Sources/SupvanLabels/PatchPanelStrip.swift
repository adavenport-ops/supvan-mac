// Graduated patch-panel strip: one continuous label with a divider at every port
// pitch and a tick at every port centre, plus one named field per port, so the
// strip fills and prints like any other template (see FormStation).
//
// Geometry is exact integer arithmetic in dots (8 dots = 1 mm). The pitch is given
// in hundredths of a millimetre; divider i sits at
//     leadIn + (i * pitch * 8 + 50) / 100   (rounded half up from the origin)
// so every divider is within half a dot (0.0625 mm) of its true position and the
// error never accumulates along the strip. A pitch that is a whole number of dots
// (14.5 mm = 116 dots) lands exactly. Nothing here is calibrated against a printed
// strip: the printer's real feed accuracy over 150 to 300 mm is unverified.

import Foundation
import SupvanCore

public enum PatchPanelStrip {
    public struct Spec: Equatable, Sendable {
        public var ports: Int
        /// Centre-to-centre distance in hundredths of a millimetre (1450 = 14.5 mm).
        public var pitchHundredthsMM: Int
        /// Printable width across the tape in whole mm; the strip is this many mm tall.
        public var printableWidthMM: Int
        /// Blank tape before the first divider.
        public var leadInMM: Int
        public var font: FontFamily?

        public init(ports: Int, pitchHundredthsMM: Int, printableWidthMM: Int = 12, leadInMM: Int = 1, font: FontFamily? = nil) {
            self.ports = ports
            self.pitchHundredthsMM = pitchHundredthsMM
            self.printableWidthMM = printableWidthMM
            self.leadInMM = leadInMM
            self.font = font
        }
    }

    public static let portRange = 1...48
    public static let pitchRange = 500...6000
    public static let printableWidthRange = 3...12
    public static let leadInRange = 0...10
    /// Divider and tick widths, tick height, text inset and blank tail, in dots.
    public static let dividerDots = 2
    /// Rows left clear above the dividers: the E11 does not print the top 3 rows (ADR 0004).
    public static let topMarginDots = 3
    public static let tickDots = 6
    public static let insetDots = 3
    public static let tailDots = 8

    /// Where each mark falls, in label dots. Read from a spec or measured back from a template.
    public struct Geometry: Equatable, Sendable {
        /// ports + 1 columns: the first ink column of each divider.
        public let dividerColumns: [Int]
        /// Divider to divider, one per port.
        public let cellWidths: [Int]
        /// The centre column of each port tick.
        public let centreColumns: [Int]
        public let lengthMM: Int
        public let heightDots: Int
    }

    public struct Check: Equatable, Sendable {
        public let geometry: Geometry
        public let pitchDots: Double
        /// True when the pitch is a whole number of dots, so every divider is exactly on the grid.
        public let wholeDotPitch: Bool
        /// Largest distance of any divider or centre from its true position, in dots.
        public let maxPlacementErrorDots: Double
        public var maxPlacementErrorMM: Double { maxPlacementErrorDots / Double(dotsPerMM) }
    }

    // MARK: Entry

    /// "14.5" or "14,5" to hundredths; at most two decimals, positive.
    public static func parseMillimetres(_ text: String) -> Int? {
        let s = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty, parts[0].count <= 3,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= 2, parts.count == 1 || !fraction.isEmpty,
              let whole = Int(parts[0]), let frac = Int(fraction.padding(toLength: 2, withPad: "0", startingAt: 0)) else { return nil }
        return whole * 100 + frac
    }

    /// 1450 reads "14.5"; 1270 "12.7"; 1400 "14".
    public static func format(hundredths: Int) -> String {
        let whole = hundredths / 100, frac = hundredths % 100
        guard frac != 0 else { return "\(whole)" }
        return "\(whole)." + (frac % 10 == 0 ? "\(frac / 10)" : String(format: "%02d", frac))
    }

    public static func fieldName(port: Int, ports: Int) -> String {
        "port_" + String(format: "%0\(max(2, String(ports).count))d", port)
    }

    // MARK: Geometry

    private static func divider(_ i: Int, _ spec: Spec) -> Int {
        spec.leadInMM * dotsPerMM + (i * spec.pitchHundredthsMM * dotsPerMM + 50) / 100
    }

    private static func centre(_ i: Int, _ spec: Spec) -> Int {
        spec.leadInMM * dotsPerMM + ((2 * i + 1) * spec.pitchHundredthsMM * dotsPerMM + 100) / 200
    }

    private static func validate(_ spec: Spec) throws {
        guard portRange.contains(spec.ports) else { throw LabelError.template("Ports must be \(portRange.lowerBound) to \(portRange.upperBound).") }
        guard pitchRange.contains(spec.pitchHundredthsMM) else {
            throw LabelError.template("Port spacing must be \(format(hundredths: pitchRange.lowerBound)) to \(format(hundredths: pitchRange.upperBound)) mm.")
        }
        guard printableWidthRange.contains(spec.printableWidthMM) else {
            throw LabelError.template("Printable width must be \(printableWidthRange.lowerBound) to \(printableWidthRange.upperBound) mm (the head prints 96 dots, 12 mm).")
        }
        guard leadInRange.contains(spec.leadInMM) else { throw LabelError.template("Lead-in must be \(leadInRange.lowerBound) to \(leadInRange.upperBound) mm.") }
    }

    private static func lengthMM(_ spec: Spec) -> Int {
        (divider(spec.ports, spec) + dividerDots + tailDots + dotsPerMM - 1) / dotsPerMM
    }

    /// Most ports of this pitch that fit the longest label.
    public static func maximumPorts(pitchHundredthsMM: Int, leadInMM: Int = 1) -> Int {
        var n = portRange.upperBound
        while n > 1, lengthMM(Spec(ports: n, pitchHundredthsMM: pitchHundredthsMM, leadInMM: leadInMM)) > Template.maximumLengthMM { n -= 1 }
        return n
    }

    public static func check(_ spec: Spec) throws -> Check {
        try validate(spec)
        let length = lengthMM(spec)
        guard length <= Template.maximumLengthMM else {
            let most = maximumPorts(pitchHundredthsMM: spec.pitchHundredthsMM, leadInMM: spec.leadInMM)
            throw LabelError.template("\(spec.ports) ports at \(format(hundredths: spec.pitchHundredthsMM)) mm is \(length) mm; a label is at most \(Template.maximumLengthMM) mm. Use \(most) ports or fewer.")
        }
        let columns = (0...spec.ports).map { divider($0, spec) }
        let centres = (0..<spec.ports).map { centre($0, spec) }
        let origin = spec.leadInMM * dotsPerMM
        var worst = 0.0
        for i in 0...spec.ports {
            worst = max(worst, abs(Double(columns[i] - origin) - Double(i * spec.pitchHundredthsMM * dotsPerMM) / 100))
        }
        for i in 0..<spec.ports {
            worst = max(worst, abs(Double(centres[i] - origin) - Double((2 * i + 1) * spec.pitchHundredthsMM * dotsPerMM) / 200))
        }
        let geometry = Geometry(dividerColumns: columns, cellWidths: (0..<spec.ports).map { columns[$0 + 1] - columns[$0] },
                                centreColumns: centres, lengthMM: length, heightDots: spec.printableWidthMM * dotsPerMM)
        return Check(geometry: geometry, pitchDots: Double(spec.pitchHundredthsMM * dotsPerMM) / 100,
                     wholeDotPitch: (spec.pitchHundredthsMM * dotsPerMM) % 100 == 0, maxPlacementErrorDots: worst)
    }

    // MARK: Template

    public static func name(for spec: Spec) -> String {
        "Patch panel \(spec.ports) × \(format(hundredths: spec.pitchHundredthsMM)) mm"
    }

    /// An ordinary version-1 template: dividers, centre ticks, then one centred text field per port.
    /// `labels` pre-fill the ports as saved values; ports left blank keep their number as the example.
    public static func template(for spec: Spec, labels: [String] = []) throws -> Template {
        let check = try check(spec)
        let cleaned = labels.map(FormStation.clean)
        guard cleaned.count <= spec.ports else { throw LabelError.template("\(cleaned.count) labels for \(spec.ports) ports.") }
        let height = check.geometry.heightDots
        var elements: [Template.Element] = check.geometry.dividerColumns.map {
            .box(.init(x: $0, y: topMarginDots, w: dividerDots, h: height - topMarginDots, fill: true))
        }
        elements += check.geometry.centreColumns.map {
            .box(.init(x: $0 - dividerDots / 2, y: height - tickDots, w: dividerDots, h: tickDots, fill: true))
        }
        // One line per port: the box is about one line tall, so a long name shrinks instead of wrapping.
        let available = height - tickDots - 4
        let textHeight = min(available, 40)
        let textTop = 2 + (available - textHeight) / 2
        var sample: [String: String] = [:]
        var saved: [String: String] = [:]
        for port in 0..<spec.ports {
            let field = fieldName(port: port + 1, ports: spec.ports)
            let x = check.geometry.dividerColumns[port] + dividerDots + insetDots
            let width = check.geometry.cellWidths[port] - dividerDots - 2 * insetDots
            elements.append(.text(.init(x: x, y: textTop, w: width, h: textHeight, text: "{{\(field)}}", size: min(32, textHeight),
                                        weight: .bold, align: .center, valign: .middle, fit: true, font: spec.font)))
            sample[field] = String(port + 1)
            if port < cleaned.count, !cleaned[port].isEmpty { saved[field] = cleaned[port] }
        }
        var template = Template(
            name: name(for: spec), lengthMM: check.geometry.lengthMM, heightDots: height, elements: elements,
            summary: "\(spec.ports) ports, \(format(hundredths: spec.pitchHundredthsMM)) mm apart on \(spec.printableWidthMM) mm printable width; a divider at every pitch, a tick at every port centre",
            tape: "continuous", sample: sample)
        if !saved.isEmpty { template.savedValues = saved }
        return template
    }

    // MARK: Read back

    /// The dividers and ticks of a template made by `template(for:)`, as they will print.
    public static func measure(_ template: Template) -> Geometry? {
        var dividers: [Int] = []
        var centres: [Int] = []
        for case .box(let b) in template.elements where b.fill == true && b.rotation == nil {
            // Strips saved before the 2026-12-07 scan left 2 rows clear; they still read back.
            if b.w == dividerDots, b.y == topMarginDots || b.y == 2, b.h == template.heightDots - b.y { dividers.append(b.x) }
            else if b.w == dividerDots, b.h == tickDots, b.y == template.heightDots - tickDots { centres.append(b.x + dividerDots / 2) }
        }
        guard dividers.count >= 2 else { return nil }
        dividers.sort(); centres.sort()
        return Geometry(dividerColumns: dividers, cellWidths: zip(dividers.dropFirst(), dividers).map { $0 - $1 },
                        centreColumns: centres, lengthMM: template.lengthMM, heightDots: template.heightDots)
    }

    /// Differences between a template and the geometry its spec requires; empty means exact.
    public static func verify(_ template: Template, against spec: Spec) -> [String] {
        guard let expected = try? check(spec).geometry else { return ["The spacing, ports or width are out of range."] }
        guard let measured = measure(template) else { return ["The template has no dividers."] }
        var problems: [String] = []
        if measured.dividerColumns != expected.dividerColumns {
            let differing = zip(measured.dividerColumns, expected.dividerColumns).enumerated().first { $0.element.0 != $0.element.1 }
            problems.append(differing.map { "Divider \($0.offset + 1) is at column \($0.element.0), expected \($0.element.1)." }
                            ?? "Expected \(expected.dividerColumns.count) dividers, found \(measured.dividerColumns.count).")
        }
        if measured.centreColumns != expected.centreColumns { problems.append("Port centre ticks are not at the expected columns.") }
        if measured.lengthMM != expected.lengthMM { problems.append("Length is \(measured.lengthMM) mm, expected \(expected.lengthMM) mm.") }
        if measured.heightDots != expected.heightDots { problems.append("Height is \(measured.heightDots) dots, expected \(expected.heightDots).") }
        return problems
    }
}
