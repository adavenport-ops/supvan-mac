import Foundation

/// An object someone wants to organise and a starter they can fill immediately.
public struct ProjectSuggestion: Sendable, Identifiable {
    public let id: String
    public let title: String
    public let use: String
    public let iconID: String
    public var iconTitle: String { String(iconID.split(separator: ":").last ?? "").replacingOccurrences(of: "-", with: " ") }
    let terms: Set<String>

    public static let catalogue: [Self] = [
        .init(id: "wire-flag", title: "Wire flag", use: "Fold around a cord to read its name from either side.",
              iconID: "home:wire-flag", terms: ["wire","wires","cord","cords","lead","leads","cable","cables","charger","chargers","hdmi","ethernet","usb","desk"]),
        .init(id: "moving-box", title: "Moving box", use: "See which room a carton belongs in and what to unpack.",
              iconID: "home:moving-box", terms: ["move","moving","box","boxes","carton","cartons","packing","unpack"]),
        .init(id: "plant-marker", title: "Plant marker", use: "Put the plant name on its pot or stake.",
              iconID: "home:plant-stake", terms: ["garden","plant","plants","herb","herbs","seedling","seedlings","pot","pots","seeds"]),
        .init(id: "pantry-jar", title: "Pantry jar", use: "Identify dry goods and keep their dates on the jar.",
              iconID: "home:pantry-jar", terms: ["pantry","jar","jars","lentils","flour","spice","spices","kitchen"]),
        .init(id: "food-date", title: "Freezer portions", use: "Mark food and its dates before it goes in the freezer.",
              iconID: "home:freezer-bag", terms: ["freezer","food","frozen","leftover","leftovers","portion","portions","kitchen"]),
        .init(id: "bin-label", title: "Parts bin", use: "Find a part by bin, name or its scannable stock code.",
              iconID: "home:parts-drawer", terms: ["workshop","garage","parts","screws","nuts","bolts","bin","bins","drawer","drawers"])
    ]

    public static func matching(_ project: String) -> [Self] {
        let words = Set(project.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        guard !words.isEmpty else { return [] }
        return catalogue.enumerated().compactMap { index, item -> (Int, Int, Self)? in
            let score = words.intersection(item.terms).count
            return score > 0 ? (score, index, item) : nil
        }.sorted { a, b in a.0 == b.0 ? a.1 < b.1 : a.0 > b.0 }.prefix(3).map { $0.2 }
    }
}
