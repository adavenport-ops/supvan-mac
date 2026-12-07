// Label templates: a versioned JSON layout of elements in printer dots, with
// {{field}} placeholders filled from a record (a CSV row, an MCP argument).
// Rendering produces a 1-bit Bitmap and sits entirely above the encoder: if a
// printer's wire bytes change, templates do not.
//
// Coordinates: x along the tape (0 = leading end), y across it (0 = top row of
// the 96-dot head). All values are whole dots; 8 dots = 1 mm on the E11.

import Foundation
import SupvanCore

public enum LabelError: Error, Equatable, CustomStringConvertible {
    case font(String)
    case barcode(String)
    case template(String)
    case missingFields([String])
    case csv(String)
    case xlsx(String)

    public var description: String {
        switch self {
        case .font(let m), .barcode(let m), .template(let m), .csv(let m), .xlsx(let m): return m
        case .missingFields(let f): return "Missing field\(f.count == 1 ? "" : "s"): \(f.joined(separator: ", "))"
        }
    }
}

public struct Template: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    public static let maximumLengthMM = 300

    public var version: Int
    public var name: String
    /// Label length along the tape, in mm (width = lengthMM * 8 dots).
    /// Changing it stretches or shrinks frames that follow the label.
    public var lengthMM: Int {
        didSet { followLabelSize(growingBy: (lengthMM - oldValue) * dotsPerMM, 0) }
    }
    /// Rows across the tape. 96 for 12 and 15 mm tape on the E11.
    public var heightDots: Int {
        didSet { followLabelSize(growingBy: 0, heightDots - oldValue) }
    }
    public var elements: [Element]
    /// One line on what the label is for. Optional.
    public var summary: String?
    /// Tape the layout is meant for: "continuous" or "die-cut".
    public var tape: String?
    /// Example values for every field, used for previews and the gallery. Optional.
    public var sample: [String: String]?
    /// Values explicitly saved in the designer for later designer and spreadsheet jobs.
    public var savedValues: [String: String]?

    public init(name: String, lengthMM: Int, heightDots: Int = 96, elements: [Element],
                summary: String? = nil, tape: String? = nil, sample: [String: String]? = nil) {
        version = Self.currentVersion; self.name = name; self.lengthMM = lengthMM; self.heightDots = heightDots; self.elements = elements
        self.summary = summary; self.tape = tape; self.sample = sample
    }

    public var tapeHint: TapeKind? {
        switch tape {
        case "continuous": return .continuous
        case "die-cut": return .dieCut
        default: return nil
        }
    }

    public var widthDots: Int { lengthMM * SupvanCore.dotsPerMM }

    public enum HAlign: String, Codable, Sendable { case left, center, right }
    public enum VAlign: String, Codable, Sendable { case top, middle, bottom }

    public enum Element: Codable, Equatable, Sendable {
        /// Text in a box. `size` is the font pixel size (largest available face
        /// at or below it); `fit: true` shrinks until every line fits the box.
        case text(Text)
        case box(Box)
        case line(Line)
        case barcode(Barcode)
        case qr(QR)
        case icon(Icon)
        case image(Image)
        /// Decorative border or corner ornaments (see Frames.swift).
        case frame(Frame)

        /// Clockwise rotation in whole quarter turns, stored as degrees in templates.
        public enum Rotation: Int, Codable, Sendable {
            case upright = 0
            case clockwise = 90
            case halfTurn = 180
            case counterclockwise = 270

            func turned(clockwise: Bool) -> Self {
                switch (self, clockwise) {
                case (.upright, true), (.halfTurn, false): return .clockwise
                case (.clockwise, true), (.counterclockwise, false): return .halfTurn
                case (.halfTurn, true), (.upright, false): return .counterclockwise
                case (.counterclockwise, true), (.clockwise, false): return .upright
                }
            }
        }

        public struct Text: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x: Int, y: Int, w: Int, h: Int
            public var text: String
            public var size: Int
            public var weight: FontWeight?
            /// Bundled typeface; absent means Inter ("sans"), so saved layouts keep their dots.
            public var font: FontFamily?
            public var align: HAlign?
            public var valign: VAlign?
            public var fit: Bool?
            /// Paper-coloured text on an inked box.
            public var invert: Bool?
            /// When present, use a formatted date in place of literal text.
            public var dateField: LabelDateField?
            public init(x: Int, y: Int, w: Int, h: Int, text: String, size: Int, weight: FontWeight? = nil,
                        align: HAlign? = nil, valign: VAlign? = nil, fit: Bool? = nil, invert: Bool? = nil,
                        rotation: Rotation? = nil, dateField: LabelDateField? = nil, font: FontFamily? = nil) {
                self.x = x; self.y = y; self.w = w; self.h = h; self.text = text; self.size = size
                self.font = font
                self.weight = weight; self.align = align; self.valign = valign; self.fit = fit; self.invert = invert
                self.rotation = rotation
                self.dateField = dateField
            }
        }
        public struct Box: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x: Int, y: Int, w: Int, h: Int
            public var thickness: Int?
            public var fill: Bool?
            public init(x: Int, y: Int, w: Int, h: Int, thickness: Int? = nil, fill: Bool? = nil, rotation: Rotation? = nil) {
                self.x = x; self.y = y; self.w = w; self.h = h; self.thickness = thickness; self.fill = fill
                self.rotation = rotation
            }
        }
        public struct Line: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x1: Int, y1: Int, x2: Int, y2: Int
            public var thickness: Int?
            public init(x1: Int, y1: Int, x2: Int, y2: Int, thickness: Int? = nil, rotation: Rotation? = nil) {
                self.x1 = x1; self.y1 = y1; self.x2 = x2; self.y2 = y2; self.thickness = thickness
                self.rotation = rotation
            }
        }
        public struct Barcode: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x: Int, y: Int, h: Int
            public var data: String
            /// "code128" (default). QR follows in a later release.
            public var symbology: String?
            /// Dots per narrow module (default 2, minimum 1).
            public var moduleDots: Int?
            /// Centre the symbol in this width instead of starting at x.
            public var w: Int?
            public init(x: Int, y: Int, h: Int, data: String, symbology: String? = nil, moduleDots: Int? = nil, w: Int? = nil, rotation: Rotation? = nil) {
                self.x = x; self.y = y; self.h = h; self.data = data; self.symbology = symbology; self.moduleDots = moduleDots; self.w = w
                self.rotation = rotation
            }
        }

        public struct QR: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x: Int, y: Int
            /// Square side in dots; modules are whole dots, as large as fit.
            public var size: Int
            public var data: String
            /// L, M (default), Q or H. Nayuki's encoder raises it when that costs no extra size.
            public var ecc: String?
            /// Reserve four clear modules on every side inside the layer's square.
            public var includesQuietZone: Bool?
            func moduleDots(for modules: Int) -> Int { size / (modules + (includesQuietZone == true ? 8 : 0)) }
            public init(x: Int, y: Int, size: Int, data: String, ecc: String? = nil, rotation: Rotation? = nil, includesQuietZone: Bool? = nil) {
                self.x = x; self.y = y; self.size = size; self.data = data; self.ecc = ecc
                self.includesQuietZone = includesQuietZone
                self.rotation = rotation
            }
        }

        public struct Icon: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public var x: Int, y: Int
            /// Square side in dots. Drawn at the largest stored size that fits, centred.
            public var size: Int
            /// "wifi" or "lucide:wifi"; may hold {{field}} placeholders.
            public var name: String
            /// White icon on a black square.
            public var invert: Bool?
            public init(x: Int, y: Int, size: Int, name: String, invert: Bool? = nil, rotation: Rotation? = nil) {
                self.x = x; self.y = y; self.size = size; self.name = name; self.invert = invert
                self.rotation = rotation
            }
        }

        public struct Image: Codable, Equatable, Sendable {
            public var rotation: Rotation?
            public static let maximumWidth = Template.maximumLengthMM * dotsPerMM
            public static let maximumHeight = headDots

            // Label coordinates have ample room for off-canvas positioning and safe bounds arithmetic.
            private var xPosition: Int32
            private var yPosition: Int32
            public var bitmap: PackedBitmap

            public var x: Int {
                get { Int(xPosition) }
                set { xPosition = Int32(clamping: newValue) }
            }
            public var y: Int {
                get { Int(yPosition) }
                set { yPosition = Int32(clamping: newValue) }
            }

            enum CodingKeys: String, CodingKey {
                case xPosition = "x", yPosition = "y", bitmap, rotation
            }

            public init(x: Int, y: Int, bitmap: PackedBitmap, rotation: Rotation? = nil) {
                xPosition = Int32(clamping: x)
                yPosition = Int32(clamping: y)
                self.bitmap = bitmap
                self.rotation = rotation
            }

            var hasValidDimensions: Bool {
                (1...Self.maximumWidth).contains(bitmap.width) && (1...Self.maximumHeight).contains(bitmap.height)
            }
        }

        public var rotation: Rotation {
            switch self {
            case .text(let value): return value.rotation ?? .upright
            case .box(let value): return value.rotation ?? .upright
            case .line(let value): return value.rotation ?? .upright
            case .barcode(let value): return value.rotation ?? .upright
            case .qr(let value): return value.rotation ?? .upright
            case .icon(let value): return value.rotation ?? .upright
            case .image(let value): return value.rotation ?? .upright
            case .frame(let value): return value.rotation ?? .upright
            }
        }

        public func withRotation(_ rotation: Rotation) -> Self {
            let stored: Rotation? = rotation == .upright ? nil : rotation
            switch self {
            case .text(var value): value.rotation = stored; return .text(value)
            case .box(var value): value.rotation = stored; return .box(value)
            case .line(var value): value.rotation = stored; return .line(value)
            case .barcode(var value): value.rotation = stored; return .barcode(value)
            case .qr(var value): value.rotation = stored; return .qr(value)
            case .icon(var value): value.rotation = stored; return .icon(value)
            case .image(var value): value.rotation = stored; return .image(value)
            case .frame(var value): value.rotation = stored; return .frame(value)
            }
        }

        enum Kind: String, Codable { case text, box, line, barcode, qr, icon, image, frame }
        enum K: String, CodingKey { case type }

        public init(from decoder: Decoder) throws {
            let kind = try decoder.container(keyedBy: K.self).decode(Kind.self, forKey: .type)
            switch kind {
            case .text:
                let text = try Text(from: decoder)
                try text.dateField?.validate()
                self = .text(text)
            case .box: self = .box(try Box(from: decoder))
            case .line: self = .line(try Line(from: decoder))
            case .barcode: self = .barcode(try Barcode(from: decoder))
            case .qr: self = .qr(try QR(from: decoder))
            case .icon: self = .icon(try Icon(from: decoder))
            case .image:
                let image = try Image(from: decoder)
                guard image.hasValidDimensions, image.bitmap.packedData != nil else {
                    throw LabelError.template("Invalid image bitmap (maximum \(Image.maximumWidth) × \(Image.maximumHeight) dots)")
                }
                self = .image(image)
            case .frame: self = .frame(try Frame(from: decoder))
            }
        }

        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: K.self)
            switch self {
            case .text(let v): try c.encode(Kind.text, forKey: .type); try v.encode(to: encoder)
            case .box(let v): try c.encode(Kind.box, forKey: .type); try v.encode(to: encoder)
            case .line(let v): try c.encode(Kind.line, forKey: .type); try v.encode(to: encoder)
            case .barcode(let v): try c.encode(Kind.barcode, forKey: .type); try v.encode(to: encoder)
            case .qr(let v): try c.encode(Kind.qr, forKey: .type); try v.encode(to: encoder)
            case .icon(let v): try c.encode(Kind.icon, forKey: .type); try v.encode(to: encoder)
            case .image(let v): try c.encode(Kind.image, forKey: .type); try v.encode(to: encoder)
            case .frame(let v): try c.encode(Kind.frame, forKey: .type); try v.encode(to: encoder)
            }
        }
    }

    // MARK: Loading

    public static func decode(_ data: Data) throws -> Template {
        let t: Template
        do { t = try JSONDecoder().decode(Template.self, from: data) }
        catch { throw LabelError.template("Not a valid template: \(error)") }
        guard t.version == currentVersion else { throw LabelError.template("Template version \(t.version) is not supported (expected \(currentVersion))") }
        guard (5...maximumLengthMM).contains(t.lengthMM) else { throw LabelError.template("lengthMM must be 5 to \(maximumLengthMM)") }
        guard (8...SupvanCore.headDots).contains(t.heightDots) else { throw LabelError.template("heightDots must be 8 to \(SupvanCore.headDots)") }
        if let tape = t.tape, !["continuous", "die-cut"].contains(tape) { throw LabelError.template("tape must be continuous or die-cut") }
        // Validate stored coordinates without requiring input for dynamic fields.
        for (index, element) in t.elements.enumerated() where !element.hasValidGeometry {
            throw LabelError.template("\(element.kindName) \(index + 1) geometry is out of range")
        }
        return t
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try e.encode(self)
    }

    /// Save entered designer values without promoting gallery examples into job data.
    public func updatingSavedValues(with values: [String: String]) -> Template {
        guard !values.isEmpty else { return self }
        var t = self
        t.savedValues = (savedValues ?? [:]).merging(values) { _, value in value }
        return t
    }

    // MARK: Fields

    /// Every {{field}} name used, in first-use order.
    public var fields: [String] {
        var seen: [String] = []
        for e in elements {
            let s: String
            switch e {
            case .text(let t) where t.dateField == nil: s = t.text
            case .barcode(let b): s = b.data
            case .qr(let q): s = q.data
            case .icon(let i): s = i.name
            default: continue
            }
            for f in Self.placeholders(in: s) where !seen.contains(f) { seen.append(f) }
        }
        return seen
    }

    @discardableResult
    private static func visitFields(in text: String, _ visit: (Substring, String) throws -> Void) rethrows -> Substring {
        var rest = Substring(text)
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            let key = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            try visit(rest[..<open.lowerBound], key)
            rest = rest[close.upperBound...]
        }
        return rest
    }

    static func placeholders(in s: String) -> [String] {
        var fields: [String] = []
        visitFields(in: s) { _, key in fields.append(key) }
        return fields
    }

    static func fill(_ s: String, _ record: [String: String]) -> String {
        var out = ""
        let tail = visitFields(in: s) { prefix, key in
            out += prefix
            out += record[key] ?? ""
        }
        return out + tail
    }

    /// Measure the UTF-8 size after field substitution, stopping at the limit
    /// without building the substituted string.
    public static func resolvedUTF8Count(of text: String, upTo limit: Int, fieldUTF8Count: (String) -> Int?) -> Int? {
        enum Limit: Error { case exceeded }
        var remaining = limit
        func charge(_ bytes: Int) throws {
            guard bytes >= 0, bytes <= remaining else { throw Limit.exceeded }
            remaining -= bytes
        }
        do {
            let tail = try visitFields(in: text) { prefix, key in
                try charge(prefix.utf8.count)
                guard let bytes = fieldUTF8Count(key) else { throw Limit.exceeded }
                try charge(bytes)
            }
            try charge(tail.utf8.count)
            return limit - remaining
        } catch {
            return nil
        }
    }

    /// Resolve placeholders and dates into literal layer content for this render.
    public func filled(with record: [String: String], dateContext: LabelDateContext = .init()) throws -> Template {
        let missing = fields.filter { record[$0] == nil }
        guard missing.isEmpty else { throw LabelError.missingFields(missing) }
        var t = self
        t.elements = try elements.map {
            switch $0 {
            case .text(var v):
                v.text = try v.dateField?.value(in: dateContext) ?? Self.fill(v.text, record)
                v.dateField = nil
                return .text(v)
            case .barcode(var v): v.data = Self.fill(v.data, record); return .barcode(v)
            case .qr(var v): v.data = Self.fill(v.data, record); return .qr(v)
            case .icon(var v): v.name = Self.fill(v.name, record); return .icon(v)
            default: return $0
            }
        }
        return t
    }
}
