// supvanprint:// links (#25), for Shortcuts ("Open URLs"), scripts and other
// apps. Every link opens a preview; none prints by itself, so a web page
// cannot spend tape by opening a link.
//
//   supvanprint://quick?text=Spare%20cables     Quick Label panel, filled in
//   supvanprint://quick?text=Router&icon=router  ...with an icon (CLI names)
//   supvanprint://designer?template=wifi-qr      designer with a starter or file
//   supvanprint://setup                          Printer Setup

import Foundation

public enum AppLink: Equatable, Sendable {
    case quick(text: String, icon: String?)
    case designer(template: String?)
    case setup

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
        case "setup": self = .setup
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
        case .setup:
            c.host = "setup"
        }
        return c.url!
    }
}
