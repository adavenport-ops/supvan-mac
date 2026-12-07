// supvanprint:// links (#25), for Shortcuts ("Open URLs"), scripts and other
// apps. Every link opens a preview; none prints by itself, so a web page
// cannot spend tape by opening a link.
//
//   supvanprint://quick?text=Spare%20cables     Quick Label panel, filled in
//   supvanprint://quick?text=Router&icon=router  ...with an icon (CLI names)
//   supvanprint://designer?template=wifi-qr      designer with a starter or file
//   supvanprint://describe?text=spare%20keys     Describe a Label, with ideas drawn
//   supvanprint://setup                          Printer Setup
//   supvanprint://item/<id>                      A household catalogue record

import Foundation

public enum AppLink: Equatable, Sendable {
    case quick(text: String, icon: String?)
    case designer(template: String?)
    /// Describe a Label, with ideas already drawn for the text. Empty text opens the sheet alone.
    case describe(text: String)
    case setup
    /// A household catalogue label's QR. Carries the identifier text as scanned;
    /// the catalogue decides whether it is well formed, known, moved or removed.
    case item(String)
    case importProof(ProofReference, digest: String)

    public enum ProofReference: Equatable, Sendable {
        case id(UUID)
        case share(String)
    }

    public static let scheme = "supvanprint"

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme,
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name.lowercased(), $0.value ?? "") }) { a, _ in a }
        func value(_ k: String) -> String? { q[k].flatMap { $0.isEmpty ? nil : $0 } }
        switch (c.host ?? c.path).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/")) {
        case "quick":
            // Three lines and 200 characters at most, the panel's own limits.
            let text = String((value("text") ?? "").prefix(200))
            self = .quick(text: text.split(separator: "\n", omittingEmptySubsequences: false).prefix(3).joined(separator: "\n"),
                          icon: value("icon"))
        case "designer": self = .designer(template: value("template"))
        case "describe":
            // Describe a Label reads one description of up to 500 characters (LabelIdeas, suggest_label_ideas).
            self = .describe(text: String((value("text") ?? "").prefix(500)))
        case "import-ticket":
            guard c.user == nil, c.password == nil, c.port == nil, c.path.isEmpty, c.fragment == nil,
                  c.queryItems?.count == 2, q.count == 2, let digest = value("sha256"),
                  BridgeDigest.isValidLowercaseSHA256(digest) else { return nil }
            if let raw = value("id"), let id = UUID(uuidString: raw) {
                self = .importProof(.id(id), digest: digest)
            } else if let share = value("share"), share.utf8.count == 43,
                      share.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0)
                          || (48...57).contains($0) || $0 == 45 || $0 == 95 }) {
                self = .importProof(.share(share), digest: digest)
            } else { return nil }
        case "setup": self = .setup
        case "item":
            // One path segment and nothing else, so a link cannot smuggle extra state.
            let id = c.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard c.user == nil, c.password == nil, c.port == nil, c.queryItems == nil, c.fragment == nil,
                  !id.isEmpty, id.utf8.count <= 64, !id.contains("/") else { return nil }
            self = .item(id)
        default: return nil
        }
    }

    public var url: URL {
        var c = URLComponents()
        c.scheme = Self.scheme
        switch self {
        case .quick(let text, let icon):
            c.host = "quick"
            c.queryItems = [URLQueryItem(name: "text", value: text)] + (icon.map { [URLQueryItem(name: "icon", value: $0)] } ?? [])
        case .designer(let t):
            c.host = "designer"
            c.queryItems = t.map { [URLQueryItem(name: "template", value: $0)] }
        case .describe(let text):
            c.host = "describe"
            c.queryItems = text.isEmpty ? nil : [URLQueryItem(name: "text", value: text)]
        case .importProof(let reference, let digest):
            c.host = "import-ticket"
            let item: URLQueryItem
            switch reference {
            case .id(let id): item = URLQueryItem(name: "id", value: id.uuidString.lowercased())
            case .share(let token): item = URLQueryItem(name: "share", value: token)
            }
            c.queryItems = [item, URLQueryItem(name: "sha256", value: digest)]
        case .setup:
            c.host = "setup"
        case .item(let id):
            c.host = "item"
            c.path = "/" + id
        }
        return c.url!
    }
}
