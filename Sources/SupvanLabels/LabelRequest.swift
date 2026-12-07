// A label request: plain data asking for one label, never a command. The same
// type and the same validation serve the request folder, the Shortcuts actions
// and any later transport, so a request means the same thing wherever it came
// from. Parsing is strict: a bounded size, a version, known keys only, and
// every value checked before anything is drawn. Pure Foundation, tested on Linux.
//
//   {"version": 1, "id": "pantry-0042", "requester": "Sam",
//    "text": "Red lentils\nBest before 2027-03", "icon": "wheat", "copies": 2}
//
// A request cannot name a path, a URL to fetch or a template file. It asks for
// text, an optional icon from the bundled catalogue, an optional QR payload, a
// length and a number of copies. It starts nothing: a person reviews the proof
// and adds it to the queue (RequestInbox), and printing is a separate, later
// action in the queue.

import Foundation
import SupvanCore

public enum LabelRequestError: Error, Equatable, CustomStringConvertible {
    case tooLarge(bytes: Int, limit: Int)
    case notJSON
    case wrongShape(String)
    case unsupportedVersion(Int)
    case unknownKey(String)
    case invalid(field: String, reason: String)
    case notRenderable(String)

    public var description: String {
        switch self {
        case .tooLarge(let bytes, let limit): return "The request is \(bytes) bytes; the limit is \(limit)."
        case .notJSON: return "The file is not valid JSON, or is not finished being written."
        case .wrongShape(let detail): return "The request has the wrong shape: \(detail)"
        case .unsupportedVersion(let v): return "Request version \(v) is not supported; this app reads version \(LabelRequest.schemaVersion)."
        case .unknownKey(let key): return "“\(key)” is not a field a label request may have."
        case .invalid(let field, let reason): return "\(field): \(reason)"
        case .notRenderable(let detail): return "The label could not be drawn: \(detail)"
        }
    }
}

public struct LabelRequest: Equatable, Sendable, Codable {
    public static let schemaVersion = 1
    public static let fileExtension = "supvanrequest"
    /// Larger than any valid request by a wide margin; a bigger file is not one.
    public static let maxBytes = 16 * 1024
    public static let maxTextCharacters = QuickLabel.maxCharacters
    public static let maxLines = QuickLabel.maxLines
    public static let maxQRCharacters = 300
    public static let maxRequesterCharacters = 60
    public static let maxIDCharacters = 64
    public static let lengthRangeMM = 20...120
    public static let maxCopies = 50
    static let allowedKeys: Set<String> = ["version", "id", "requester", "text", "icon", "qr", "lengthMM", "copies"]

    /// The sender's own key. Repeating it never makes a second request. Letters, digits and `._-`.
    public var id: String?
    /// Who asked, for the reviewer's eyes only. It never changes the label or the identity of a request.
    public var requester: String?
    public var text: String
    /// An icon name as `e11print icons` lists it.
    public var icon: String?
    public var qr: String?
    /// Whole millimetres; nil sizes the label to its content.
    public var lengthMM: Int?
    public var copies: Int

    public init(id: String? = nil, requester: String? = nil, text: String, icon: String? = nil, qr: String? = nil,
                lengthMM: Int? = nil, copies: Int = 1) {
        self.id = id
        self.requester = requester
        self.text = text
        self.icon = icon
        self.qr = qr
        self.lengthMM = lengthMM
        self.copies = copies
    }

    // MARK: Wire format

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
        init(_ name: String) { stringValue = name }
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        for key in c.allKeys where !Self.allowedKeys.contains(key.stringValue) {
            throw LabelRequestError.unknownKey(String(key.stringValue.prefix(40)))
        }
        func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
            do { return try c.decodeIfPresent(type, forKey: Key(name)) }
            catch { throw LabelRequestError.invalid(field: name, reason: "has the wrong type.") }
        }
        guard let version = try read(Int.self, "version") else {
            throw LabelRequestError.invalid(field: "version", reason: "is required and must be \(Self.schemaVersion).")
        }
        guard version == Self.schemaVersion else { throw LabelRequestError.unsupportedVersion(version) }
        id = try read(String.self, "id")
        requester = try read(String.self, "requester")
        text = try read(String.self, "text") ?? ""
        icon = try read(String.self, "icon")
        qr = try read(String.self, "qr")
        lengthMM = try read(Int.self, "lengthMM")
        copies = try read(Int.self, "copies") ?? 1
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(Self.schemaVersion, forKey: Key("version"))
        try c.encodeIfPresent(id, forKey: Key("id"))
        try c.encodeIfPresent(requester, forKey: Key("requester"))
        try c.encode(text, forKey: Key("text"))
        try c.encodeIfPresent(icon, forKey: Key("icon"))
        try c.encodeIfPresent(qr, forKey: Key("qr"))
        try c.encodeIfPresent(lengthMM, forKey: Key("lengthMM"))
        try c.encode(copies, forKey: Key("copies"))
    }

    /// Bounded bytes in, a validated request out. Throws a reason a requester can act on.
    public static func parse(_ data: Data) throws -> LabelRequest {
        guard data.count <= maxBytes else { throw LabelRequestError.tooLarge(bytes: data.count, limit: maxBytes) }
        // Reject anything that is not a JSON object before the typed decode, so a bare string or array
        // gets a clear message rather than a decoder's.
        guard let object = try? JSONSerialization.jsonObject(with: data) else { throw LabelRequestError.notJSON }
        guard object is [String: Any] else { throw LabelRequestError.wrongShape("the top level must be an object.") }
        let decoded: LabelRequest
        do { decoded = try JSONDecoder().decode(LabelRequest.self, from: data) }
        catch let error as LabelRequestError { throw error }
        catch { throw LabelRequestError.notJSON }
        return try decoded.validated()
    }

    // MARK: Validation

    private static func hasControl(_ s: String, allowingNewline: Bool) -> Bool {
        s.unicodeScalars.contains { $0.value < 0x20 && !(allowingNewline && $0.value == 0x0A) || $0.value == 0x7F }
    }

    private static func isIDCharacter(_ u: UnicodeScalar) -> Bool {
        (u >= "a" && u <= "z") || (u >= "A" && u <= "Z") || (u >= "0" && u <= "9") || u == "." || u == "_" || u == "-"
    }

    /// The request with trimmed, normalised values, or the first thing wrong with it.
    public func validated() throws -> LabelRequest {
        var r = self
        let text = QuickLabel.normalizedText(r.text, maxLines: .max)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.hasControl(text, allowingNewline: true) else {
            throw LabelRequestError.invalid(field: "text", reason: "contains control characters.")
        }
        guard text.count <= Self.maxTextCharacters else {
            throw LabelRequestError.invalid(field: "text", reason: "is longer than \(Self.maxTextCharacters) characters.")
        }
        guard text.split(separator: "\n", omittingEmptySubsequences: false).count <= Self.maxLines else {
            throw LabelRequestError.invalid(field: "text", reason: "has more than \(Self.maxLines) lines.")
        }
        r.text = text

        if let raw = r.qr {
            let qr = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Self.hasControl(qr, allowingNewline: false) else {
                throw LabelRequestError.invalid(field: "qr", reason: "contains control characters.")
            }
            guard qr.count <= Self.maxQRCharacters else {
                throw LabelRequestError.invalid(field: "qr", reason: "is longer than \(Self.maxQRCharacters) characters.")
            }
            r.qr = qr.isEmpty ? nil : qr
        }
        guard !r.text.isEmpty || r.qr != nil else {
            throw LabelRequestError.invalid(field: "text", reason: "needs some text or a qr value.")
        }

        if let raw = r.icon {
            let icon = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if icon.isEmpty { r.icon = nil }
            else {
                guard icon.count <= 64, !Self.hasControl(icon, allowingNewline: false), Icons.find(icon) != nil else {
                    throw LabelRequestError.invalid(field: "icon", reason: "is not an icon in the bundled catalogue.")
                }
                r.icon = icon
            }
        }

        if let raw = r.id {
            let id = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if id.isEmpty { r.id = nil }
            else {
                guard id.count <= Self.maxIDCharacters, id.unicodeScalars.allSatisfy(Self.isIDCharacter),
                      id.unicodeScalars.first != "." else {
                    throw LabelRequestError.invalid(field: "id", reason: "is up to \(Self.maxIDCharacters) letters, digits, dots, dashes or underscores, and does not start with a dot.")
                }
                r.id = id
            }
        }

        if let raw = r.requester {
            let who = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Self.hasControl(who, allowingNewline: false), who.count <= Self.maxRequesterCharacters else {
                throw LabelRequestError.invalid(field: "requester", reason: "is up to \(Self.maxRequesterCharacters) characters of plain text.")
            }
            r.requester = who.isEmpty ? nil : who
        }

        if let mm = r.lengthMM {
            guard Self.lengthRangeMM.contains(mm) else {
                throw LabelRequestError.invalid(field: "lengthMM", reason: "is \(Self.lengthRangeMM.lowerBound) to \(Self.lengthRangeMM.upperBound).")
            }
        }
        guard (1...Self.maxCopies).contains(r.copies) else {
            throw LabelRequestError.invalid(field: "copies", reason: "is 1 to \(Self.maxCopies).")
        }
        return r
    }

    // MARK: Identity

    /// SHA-256 of what the label *is*: its text, icon, QR, length and copies. Not the id, and not
    /// who asked, so the same label sent twice is recognisably the same label.
    public var contentDigest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let parts: [String: String] = [
            "text": text, "icon": icon ?? "", "qr": qr ?? "",
            "lengthMM": lengthMM.map(String.init) ?? "auto", "copies": String(copies),
        ]
        let data = (try? encoder.encode(parts)) ?? Data()
        return BridgeDigest.sha256Hex(data)
    }

    /// A short line naming the label in lists and in the queue.
    public var summary: String {
        let line = text.replacingOccurrences(of: "\n", with: " / ")
        if !line.isEmpty { return String(line.prefix(60)) }
        return String((qr ?? "Label").prefix(60))
    }

    // MARK: Proof

    /// Draw the label exactly as the app's Quick Label does. Same dots, same warnings.
    public func render() throws -> LabelRequestProof {
        let request = try validated()
        let template = QuickLabel.template(request.text, lengthMM: request.lengthMM, minMM: Self.lengthRangeMM.lowerBound,
                                           maxMM: Self.lengthRangeMM.upperBound, icon: request.icon, qr: request.qr)
        let result: RenderResult
        do { result = try Renderer.render(template) } catch { throw LabelRequestError.notRenderable("\(error)") }
        let bitmap = result.bitmap
        guard bitmap.width == template.lengthMM * dotsPerMM, bitmap.height == headDots else {
            throw LabelRequestError.notRenderable("it did not render to a valid size.")
        }
        guard let packed = PackedBitmap(bitmap).decodedPackedBytes else {
            throw LabelRequestError.notRenderable("its dots could not be packed.")
        }
        return LabelRequestProof(name: request.summary, lengthMM: template.lengthMM, tape: template.tapeHint, bitmap: bitmap,
                                 warnings: result.warnings, digest: BridgeDigest.sha256Hex(packed))
    }
}

/// A rendered request: the dots a person is asked to approve.
public struct LabelRequestProof: Equatable, Sendable {
    public let name: String
    public let lengthMM: Int
    public let tape: TapeKind?
    public let bitmap: Bitmap
    public let warnings: [String]
    /// SHA-256 of the packed dots, the same digest the bridge uses for tickets.
    public let digest: String
}
