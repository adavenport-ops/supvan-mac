import Foundation
import SupvanCore

// Label intent layer. Describe a Label, photo suggestions and the MCP read a request into one
// `LabelIntent`, then recipes turn it into a few `LabelIdea`s. Every idea is a `DescriptionDraft`
// rendered through the same path as a typed draft, so an idea is only ever a previewed proposal:
// nothing here stages or prints. Quoted text still goes through `DescriptionDraft.interpreting`
// and is copied byte for byte.

/// Signals read on device from a photo: printed text, object classes and decoded codes.
public struct LabelIdeaHints: Equatable, Sendable {
    /// Text lines, most prominent first.
    public var recognisedText: [String]
    /// Object classes, most confident first, for example "jar" or "cable".
    public var objects: [String]
    /// Decoded barcode or QR payloads.
    public var codes: [String]

    public init(recognisedText: [String] = [], objects: [String] = [], codes: [String] = []) {
        self.recognisedText = recognisedText
        self.objects = objects
        self.codes = codes
    }

    public var isEmpty: Bool { recognisedText.isEmpty && objects.isEmpty && codes.isEmpty }
}

/// A language model's proposal. Plain values; `LabelIdeas` checks each one before it is shown.
public struct LabelIdeaProposal: Equatable, Sendable {
    public var title: String
    public var subtitle: String
    public var iconKeyword: String
    public var dateWord: String
    public var daysOffset: Int?

    public init(title: String, subtitle: String = "", iconKeyword: String = "", dateWord: String = "", daysOffset: Int? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.iconKeyword = iconKeyword
        self.dateWord = dateWord
        self.daysOffset = daysOffset
    }
}

/// What a label is for, read from loose words or a photo.
public struct LabelIntent: Equatable, Sendable {
    /// A `LabelCategory` id, or "general".
    public var kind = "general"
    public var subject = ""
    public var note = ""
    public var place = ""
    public var icon: String?
    public var explicitIcon = false
    /// The event the date records, for example "Opened" or "Frozen".
    public var dateWord = ""
    public var daysOffset: Int?
    public var wantsDate = false
    /// A serial, asset or stock code found in the request.
    public var code = ""
    public var qr = ""
    public var allergen = ""
    public var allergenIcon: String?
    public var framed = false
    public var centred = false
    public var largePrint = false
    public var fromPhoto = false

    public init() {}
}

/// A family of everyday labels with a pictogram, a short name and an optional dated event.
public struct LabelCategory: Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let icon: String
    public let dateWord: String
    public let useByDays: Int?
    let terms: Set<String>
}

public struct LabelIdea: Equatable, Sendable, Identifiable {
    public enum Source: String, Equatable, Sendable {
        case description
        case photo
        case onDevice = "on-device"
        case quoted
    }

    public let id: String
    public let name: String
    public let reason: String
    public let source: Source
    public let draft: DescriptionDraft
    public let template: Template
    public let preview: Bitmap
    public let warnings: [String]
    /// Printed height of a capital letter in the title, in millimetres.
    public let titleCapHeightMM: Double?

    /// The title prints below comfortable reading size on this label.
    public var isSmall: Bool { titleCapHeightMM.map { $0 < LabelIdeas.comfortableCapHeightMM } ?? false }
}

/// A loose request that shows what the idea engine does, offered as a one-tap example.
public struct LabelIdeaExample: Equatable, Sendable, Identifiable {
    public let name: String
    public let prompt: String
    public var id: String { name }
}

public enum LabelIdeas {
    public static let examples: [LabelIdeaExample] = [
        .init(name: "Spice jar", prompt: "smoked paprika, opened today"),
        .init(name: "Leftovers", prompt: "chicken soup, use within 3 days"),
        .init(name: "Keys", prompt: "spare keys for the shed"),
        .init(name: "Laptop", prompt: "laptop, serial C02XK1ABJG5H"),
    ]

    /// Cap height below which a title is hard to read at arm's length.
    public static let comfortableCapHeightMM = 2.0
    public static let titleLimit = 40
    public static let subtitleLimit = 32

    // MARK: Categories

    public static let categories: [LabelCategory] = [
        .init(id: "spice", name: "Spices", icon: "home:pantry-jar", dateWord: "Opened", useByDays: nil,
              terms: ["spice", "spices", "paprika", "cumin", "oregano", "cinnamon", "turmeric", "nutmeg", "cardamom",
                      "coriander", "curry", "saffron", "thyme", "rosemary", "sage", "cloves", "chilli", "chili",
                      "flakes", "seasoning", "rub", "peppercorns", "allspice", "fennel", "mustard", "garlic"]),
        .init(id: "pantry", name: "Pantry", icon: "home:pantry-jar", dateWord: "Opened", useByDays: nil,
              terms: ["pantry", "flour", "sugar", "rice", "lentils", "beans", "pasta", "oats", "cereal", "coffee",
                      "tea", "quinoa", "jar", "jars", "grain", "grains", "nuts", "honey", "cocoa", "cornflour",
                      "polenta", "couscous", "chickpeas", "noodles", "crackers", "snacks", "yeast", "salt"]),
        .init(id: "freezer", name: "Freezer", icon: "home:freezer-bag", dateWord: "Frozen", useByDays: 90,
              terms: ["freezer", "frozen", "soup", "stew", "stock", "broth", "portion", "portions", "mince", "steak",
                      "brisket", "ribs", "chicken", "pork", "beef", "lamb", "sausages", "burgers", "ice", "berries"]),
        .init(id: "fridge", name: "Fridge", icon: "refrigerator", dateWord: "Opened", useByDays: 5,
              terms: ["fridge", "milk", "cheese", "butter", "yoghurt", "yogurt", "cream", "eggs", "dressing",
                      "marinade", "pesto", "hummus", "juice", "sauce", "jam", "mayo", "ketchup"]),
        .init(id: "leftovers", name: "Leftovers", icon: "home:microwave-safe", dateWord: "Made", useByDays: 3,
              terms: ["leftovers", "leftover", "lunch", "dinner", "meal", "meals", "prep", "lasagne", "lasagna",
                      "casserole", "roast", "lunchbox", "lunchboxes"]),
        .init(id: "medicine", name: "Medicine", icon: "pill", dateWord: "Opened", useByDays: nil,
              terms: ["medicine", "medicines", "medication", "pills", "pill", "tablets", "vitamins", "vitamin",
                      "ibuprofen", "paracetamol", "aspirin", "antihistamine", "drops", "inhaler", "syrup", "plasters",
                      "bandages"]),
        .init(id: "plant", name: "Garden", icon: "home:plant-stake", dateWord: "Sown", useByDays: nil,
              terms: ["plant", "plants", "seedling", "seedlings", "herb", "herbs", "tomato", "tomatoes", "basil",
                      "lettuce", "kale", "pot", "pots", "garden", "bulb", "bulbs", "succulent", "cactus", "orchid"]),
        .init(id: "seeds", name: "Seeds", icon: "home:seed-packet", dateWord: "", useByDays: nil,
              terms: ["seed", "seeds", "packet", "packets", "variety"]),
        .init(id: "cable", name: "Cable", icon: "cable", dateWord: "", useByDays: nil,
              terms: ["cable", "cables", "cord", "cords", "charger", "chargers", "usb", "hdmi", "ethernet", "lightning",
                      "adapter", "adaptor", "lead", "leads", "displayport", "thunderbolt", "psu", "xlr", "jack"]),
        .init(id: "batteries", name: "Batteries", icon: "battery", dateWord: "", useByDays: nil,
              terms: ["battery", "batteries", "aa", "aaa", "cr2032", "9v"]),
        .init(id: "asset", name: "Asset", icon: "laptop", dateWord: "", useByDays: nil,
              terms: ["laptop", "macbook", "ipad", "iphone", "phone", "tablet", "monitor", "serial", "asset", "device",
                      "computer", "router", "printer", "dock", "keyboard", "mouse", "headset", "projector"]),
        .init(id: "parts", name: "Parts", icon: "home:parts-drawer", dateWord: "", useByDays: nil,
              terms: ["screw", "screws", "nut", "bolt", "bolts", "washer", "washers", "nail", "nails", "fuse", "fuses",
                      "rivet", "rivets", "bits", "spring", "springs", "bearing", "bearings", "hardware", "fixings",
                      "fittings", "m2", "m3", "m4", "m5", "m6", "m8", "resistor", "resistors", "capacitor",
                      "capacitors", "connector", "connectors", "parts"]),
        .init(id: "workshop", name: "Workshop", icon: "wrench", dateWord: "", useByDays: nil,
              terms: ["tools", "tool", "drill", "wrench", "spanner", "sockets", "screwdriver", "screwdrivers", "hammer",
                      "saw", "blades", "sandpaper", "glue", "paint", "brushes", "oil", "lube", "workshop", "garage"]),
        .init(id: "linen", name: "Linen", icon: "home:linen-stack", dateWord: "", useByDays: nil,
              terms: ["towel", "towels", "sheet", "sheets", "linen", "pillowcase", "pillowcases", "duvet", "blanket",
                      "blankets", "bedding"]),
        .init(id: "moving", name: "Moving", icon: "home:moving-box", dateWord: "", useByDays: nil,
              terms: ["moving", "packing", "unpack", "carton", "cartons"]),
        .init(id: "storage", name: "Storage", icon: "package", dateWord: "", useByDays: nil,
              terms: ["box", "boxes", "bin", "bins", "tote", "crate", "storage", "container", "contents",
                      "decorations", "christmas", "holiday", "supplies", "kit", "spares"]),
        .init(id: "keys", name: "Keys", icon: "key", dateWord: "", useByDays: nil,
              terms: ["key", "keys", "keyring", "fob"]),
        .init(id: "documents", name: "Documents", icon: "file-text", dateWord: "", useByDays: nil,
              terms: ["documents", "papers", "receipts", "tax", "manuals", "warranty", "warranties", "paperwork",
                      "files", "folder"]),
        .init(id: "pets", name: "Pets", icon: "paw-print", dateWord: "", useByDays: nil,
              terms: ["cat", "dog", "pet", "pets", "treats", "kibble", "litter"]),
        .init(id: "cleaning", name: "Cleaning", icon: "spray-can", dateWord: "", useByDays: nil,
              terms: ["cleaner", "cleaning", "bleach", "detergent", "soap", "sponges", "polish", "disinfectant"]),
    ]

    // MARK: Reading a request

    /// Read loose words, and optionally a photo's signals, into one intent. Never throws: an
    /// unrecognised request still yields its words as the subject.
    public static func read(_ description: String, hints: LabelIdeaHints = .init()) -> LabelIntent {
        var intent = LabelIntent()
        var text = " " + description.replacingOccurrences(of: "\n", with: ", ") + " "
        for mark in ["\"", "“", "”"] { text = text.replacingOccurrences(of: mark, with: " ") }

        if let hit = find(#"(?:https?://|www\.)[^\s,;]+"#, in: text) {
            intent.qr = hit.groups[0].trimmingCharacters(in: CharacterSet(charactersIn: ".)"))
            remove(hit, from: &text)
        }
        if let hit = find(#"\b(?:serial(?:\s+number)?|s/n|asset(?:\s+(?:tag|id|number))?|sku|part\s+number|stock\s+code)\s*(?:no\.?|#|:)?\s*([A-Za-z0-9][A-Za-z0-9._/-]{2,31})"#, in: text),
           hit.groups[1].contains(where: \.isNumber) {
            intent.code = hit.groups[1]
            remove(hit, from: &text)
        }
        var wantsQR = false
        if let hit = find(#"\b(?:with\s+|and\s+|plus\s+)?(?:an?\s+)?qr(?:\s+code)?(?:\s+(?:for|to|linking\s+to|with|of)\s+([^\s,;]+))?"#, in: text) {
            let token = hit.groups[1]
            if token.contains(":") || token.contains("/") || token.contains(where: \.isNumber) {
                if intent.qr.isEmpty { intent.qr = token }
            }
            wantsQR = true
            remove(hit, from: &text)
        }

        let counts: [String: Int] = ["a": 1, "an": 1, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6,
                                     "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12, "fourteen": 14, "thirty": 30]
        if let hit = find(#"\b(?:use\s+(?:it\s+)?(?:by|within)|eat\s+(?:by|within)|best\s+before|expires?(?:\s+in)?|good\s+for|keeps?\s+for|lasts?|discard\s+after|within)\s+(?:in\s+|after\s+)?(\d{1,3}|an?|one|two|three|four|five|six|seven|eight|nine|ten|twelve|fourteen|thirty)\s+(days?|weeks?|months?)\b"#, in: text) {
            let n = Int(hit.groups[1]) ?? counts[hit.groups[1].lowercased()] ?? 1
            let unit = hit.groups[2].lowercased()
            let days = unit.hasPrefix("week") ? n * 7 : unit.hasPrefix("month") ? n * 30 : n
            intent.daysOffset = min(max(days, 0), 3660)
            intent.wantsDate = true
            remove(hit, from: &text)
        }
        let events = "opened|made|cooked|baked|brewed|bottled|packed|frozen|prepped|prepared|sown|planted|bought|started|refilled|filled|decanted|changed|serviced|replaced|checked"
        let eventToday = #"\b("# + events + #")\s+(?:on\s+)?(?:today|tonight|this\s+(?:morning|afternoon|evening))\b"#
        let eventClause = #"(?:^|[,;(]|\band\b|\bjust\b)\s*("# + events + #")\s*(?=$|[,;)]|\band\b)"#
        if let hit = find(eventToday, in: text) ?? find(eventClause, in: text) {
            let word = hit.groups[1].lowercased()
            switch word {
            case "prepped", "prepared", "cooked": intent.dateWord = "Made"
            default: intent.dateWord = word.prefix(1).uppercased() + word.dropFirst()
            }
            intent.wantsDate = true
            remove(hit, from: &text)
        }
        if let hit = find(#"\b(?:(?:with|add|include|and)\s+)?(?:(?:today['’]?s?|the|a)\s+)?dated?\b|\btoday\b"#, in: text) {
            intent.wantsDate = true
            remove(hit, from: &text)
        }

        if let hit = find(#"\b(?:with\s+)?(?:an?\s+|the\s+)?(?:border|frame)\b|\b(?:framed|bordered)\b"#, in: text) {
            intent.framed = true
            remove(hit, from: &text)
        }
        if let hit = find(#"\bcent(?:re|er)d?\b"#, in: text) {
            intent.centred = true
            remove(hit, from: &text)
        }
        if let hit = find(#"\b(?:in\s+)?(?:large|big|bold)\s+(?:print|text|letters)\b|\bhigh[ -]contrast\b"#, in: text) {
            intent.largePrint = true
            remove(hit, from: &text)
        }
        if let hit = find(#"\b(nut|peanut|gluten|dairy|egg|soy|sesame)[- ]free\b|\bno\s+(nuts|peanuts|gluten|dairy|eggs)\b"#, in: text) {
            let raw = (hit.groups[1].isEmpty ? hit.groups[2] : hit.groups[1]).lowercased()
            let base = raw.hasPrefix("peanut") ? "peanut" : raw.hasPrefix("nut") ? "nut" : raw.hasPrefix("egg") ? "egg" : raw
            intent.allergen = base.prefix(1).uppercased() + base.dropFirst() + " free"
            switch base {
            case "nut", "peanut": intent.allergenIcon = "home:nut-free"
            case "gluten": intent.allergenIcon = "wheat-off"
            case "dairy": intent.allergenIcon = "milk-off"
            case "egg": intent.allergenIcon = "egg-off"
            default: intent.allergenIcon = nil
            }
            remove(hit, from: &text)
        }
        if let hit = find(#"\b(?:with\s+|and\s+)?(?:an?\s+|the\s+)?([a-z0-9-]+)\s+(?:icon|pictogram|symbol)\b"#, in: text),
           let icon = resolveIcon(hit.groups[1]) {
            intent.icon = icon
            intent.explicitIcon = true
            remove(hit, from: &text)
        }

        let containers = "shelf|shelves|drawer|cupboard|cabinet|closet|wardrobe|room|garage|shed|attic|loft|basement|cellar|pantry|kitchen|bathroom|bedroom|office|desk|rack|fridge|freezer|car|van|truck|studio|workshop|hallway|hall|bin|box|crate|tote|cubby|bay|locker|trailer|bench"
        let placed = #"\b(?:in|on|at|inside|under|behind|above|below|by|for)\s+(?:the\s+|my\s+|our\s+|a\s+)?((?:[a-z0-9'’-]+\s+){0,2}(?:"# + containers + #")(?:\s+(?:\d{1,3}|[a-z])\b)?)"#
        let numbered = #"\b((?:shelf|drawer|bin|box|crate|tote|rack|bay|slot|cubby|locker|room|aisle)\s+(?:\d{1,3}|[a-z])\b)"#
        if let hit = find(placed, in: text) ?? find(numbered, in: text) {
            intent.place = sentenceCase(hit.groups[1])
            remove(hit, from: &text)
        }

        let clauses = text.components(separatedBy: CharacterSet(charactersIn: ",;()"))
            .flatMap { $0.components(separatedBy: " - ") }
            .map(cleanClause)
            .filter { !$0.isEmpty }
        if let first = clauses.first {
            intent.subject = clip(sentenceCase(stripLeadIn(first)), titleLimit)
        }
        if clauses.count > 1, clauses[1].count <= subtitleLimit {
            intent.note = sentenceCase(clauses[1])
        }
        if intent.subject.isEmpty, !intent.place.isEmpty {
            intent.subject = intent.place
            intent.place = ""
        }

        let names = hints.recognisedText.filter(isLikelyName)
        if intent.subject.isEmpty, let line = names.first {
            intent.subject = clip(sentenceCase(line), titleLimit)
            intent.fromPhoto = true
            if intent.note.isEmpty, let second = names.dropFirst().first, second.count <= subtitleLimit {
                intent.note = sentenceCase(second)
            }
        }
        if intent.subject.isEmpty, let object = hints.objects.first {
            intent.subject = clip(sentenceCase(object.replacingOccurrences(of: "_", with: " ")), titleLimit)
            intent.fromPhoto = true
        }
        if intent.qr.isEmpty, let link = hints.codes.first(where: { $0.lowercased().hasPrefix("http") }) {
            intent.qr = link
        }
        if intent.qr.isEmpty, wantsQR, !intent.code.isEmpty {
            intent.qr = intent.code
        }

        let subjectWords = words(intent.subject)
        let pool = subjectWords + words(intent.note) + words(intent.place) + hints.objects.flatMap(words)
        var best: (LabelCategory, Int)?
        for category in categories {
            var score = 0
            for (index, word) in pool.enumerated()
                where category.terms.contains(word) || category.terms.contains(singular(word)) {
                score += index < subjectWords.count ? 3 : 1
            }
            if score > 0, score > (best?.1 ?? 0) { best = (category, score) }
        }
        if let category = best?.0 { intent.kind = category.id }
        if !intent.code.isEmpty, best == nil { intent.kind = "asset" }

        if intent.icon == nil {
            for word in subjectWords.reversed() {
                if let icon = lookupIcon(word) { intent.icon = icon; break }
            }
        }
        if intent.icon == nil, let category = best?.0, Icons.find(category.icon) != nil {
            intent.icon = category.icon
        }
        if let category = best?.0, !intent.explicitIcon, Icons.find(category.icon) != nil,
           ["spice", "pantry", "freezer", "leftovers", "plant", "seeds", "linen", "moving", "parts"].contains(category.id) {
            // Household pictograms read better than a generic noun match for these families.
            intent.icon = category.icon
        }
        return intent
    }

    // MARK: Ideas

    /// Read a request and propose up to `limit` ideas that fit `original`'s label size.
    /// Model proposals come first; quoted text keeps the verbatim interpreter.
    public static func suggest(_ description: String,
                               hints: LabelIdeaHints = .init(),
                               proposals: [LabelIdeaProposal] = [],
                               on original: Template,
                               profile: ProtocolProfile = .eSeries,
                               dateContext: LabelDateContext = .init(),
                               limit: Int = 5) -> [LabelIdea] {
        let intent = read(description, hints: hints)
        var candidates: [Candidate] = []
        let quoted = description.contains("\"") || description.contains("“")
        if quoted, let literal = try? DescriptionDraft.interpreting(description) {
            candidates.append(Candidate(id: "as-written", name: "As written", source: .quoted, draft: literal))
        }
        for (index, proposal) in proposals.prefix(3).enumerated() {
            if let draft = draft(from: proposal, intent: intent) {
                candidates.append(Candidate(id: "model-\(index + 1)", name: "Suggested", source: .onDevice, draft: draft))
            }
        }
        candidates += recipes(for: intent)
        return finish(candidates, intent: intent, on: original, profile: profile, dateContext: dateContext, limit: limit)
    }

    /// Ideas for an intent that has already been read.
    public static func ideas(for intent: LabelIntent,
                             on original: Template,
                             profile: ProtocolProfile = .eSeries,
                             dateContext: LabelDateContext = .init(),
                             limit: Int = 5) -> [LabelIdea] {
        finish(recipes(for: intent), intent: intent, on: original, profile: profile, dateContext: dateContext, limit: limit)
    }

    struct Candidate {
        let id: String
        let name: String
        let source: LabelIdea.Source
        let draft: DescriptionDraft
    }

    static func recipes(for intent: LabelIntent) -> [Candidate] {
        let title = intent.subject
        guard !title.isEmpty || !intent.qr.isEmpty else { return [] }
        let source: LabelIdea.Source = intent.fromPhoto ? .photo : .description
        let category = categories.first { $0.id == intent.kind }
        let style = DraftStyle(framed: intent.framed, centred: intent.centred)
        let explicitDate = intent.wantsDate || intent.daysOffset != nil || !intent.dateWord.isEmpty
        let dateWord = !intent.dateWord.isEmpty ? intent.dateWord
            : intent.daysOffset != nil ? "Use by" : (category?.dateWord ?? "")
        let secondary = !intent.place.isEmpty ? intent.place : intent.note
        var categoryName = category?.name ?? ""
        if let category, words(title).contains(where: { category.terms.contains($0) && singular($0) == singular(category.name.lowercased()) }) {
            categoryName = ""
        }
        var out: [Candidate] = []

        var everyday = DescriptionDraft(title: title, subtitle: "", qr: intent.qr, icon: intent.icon, style: style)
        if explicitDate {
            everyday.dateField = LabelDateField(format: .isoDate, daysOffset: intent.daysOffset ?? 0)
            everyday.subtitle = dateWord.isEmpty ? secondary : dateWord
        } else {
            everyday.subtitle = secondary.isEmpty ? categoryName : secondary
        }
        out.append(Candidate(id: "everyday", name: explicitDate ? "Dated" : "Everyday", source: source, draft: everyday))

        if !intent.allergen.isEmpty {
            var flag = everyday
            flag.subtitle = intent.allergen
            flag.icon = intent.allergenIcon ?? intent.icon
            flag.dateField = nil
            out.append(Candidate(id: "allergen", name: "Allergen flag", source: source, draft: flag))
        }
        if !intent.code.isEmpty {
            var tag = DescriptionDraft(title: title.isEmpty ? intent.code : title, subtitle: intent.code,
                                       qr: intent.qr.isEmpty ? intent.code : intent.qr, icon: intent.icon, style: style)
            if tag.title == tag.subtitle { tag.subtitle = "" }
            out.append(Candidate(id: "code", name: intent.kind == "parts" ? "Stock code" : "Asset tag", source: source, draft: tag))
        }
        if !explicitDate, let category, !category.dateWord.isEmpty {
            var dated = everyday
            dated.subtitle = category.dateWord
            dated.dateField = LabelDateField(format: .isoDate, daysOffset: 0)
            out.append(Candidate(id: "dated", name: "\(category.dateWord) date", source: source, draft: dated))
        }
        if intent.daysOffset == nil, let category, let days = category.useByDays {
            var useBy = everyday
            useBy.subtitle = "Use by"
            useBy.dateField = LabelDateField(format: .isoDate, daysOffset: days)
            out.append(Candidate(id: "use-by", name: "Use-by date", source: source, draft: useBy))
        }
        if !intent.place.isEmpty, everyday.subtitle != intent.place {
            var placed = everyday
            placed.subtitle = intent.place
            placed.dateField = nil
            out.append(Candidate(id: "place", name: "Where it lives", source: source, draft: placed))
        }
        if !title.isEmpty, let icon = intent.icon {
            let pair = DescriptionDraft(title: title, icon: icon, style: style)
            out.append(Candidate(id: "icon", name: "Icon and name", source: source, draft: pair))
        }
        if !title.isEmpty {
            let large = DescriptionDraft(title: title, style: DraftStyle(framed: false, centred: true))
            let candidate = Candidate(id: "large", name: "Large print", source: source, draft: large)
            if intent.largePrint { out.insert(candidate, at: 0) } else { out.append(candidate) }
        }
        if let short = shortened(title) {
            let draft = DescriptionDraft(title: short, icon: intent.icon, style: DraftStyle(framed: false, centred: intent.icon == nil))
            out.append(Candidate(id: "short", name: "Shorter title", source: source, draft: draft))
        }
        return out
    }

    static func finish(_ candidates: [Candidate], intent: LabelIntent, on original: Template, profile: ProtocolProfile,
                       dateContext: LabelDateContext, limit: Int) -> [LabelIdea] {
        var seen: [DescriptionDraft] = []
        var ideas: [LabelIdea] = []
        for candidate in candidates where !seen.contains(candidate.draft) {
            seen.append(candidate.draft)
            guard let template = try? candidate.draft.template(on: original, profile: profile, dateContext: dateContext),
                  let rendered = try? Renderer.render(template, dateContext: dateContext) else { continue }
            var capMM: Double?
            for (index, element) in template.elements.enumerated() {
                guard case .text(let text) = element, text.dateField == nil, !text.text.isEmpty else { continue }
                capMM = DesignVariants.measureText(text, layerIndex: index, role: "title").capHeightMM
                break
            }
            ideas.append(LabelIdea(id: candidate.id, name: candidate.name, reason: reason(for: candidate.draft),
                                   source: candidate.source, draft: candidate.draft, template: template,
                                   preview: rendered.bitmap, warnings: rendered.warnings, titleCapHeightMM: capMM))
        }
        // Clean, readable ideas first; small or clipped ones stay available further down.
        func rank(_ idea: LabelIdea) -> Int {
            if !idea.warnings.isEmpty { return 2 }
            return idea.isSmall ? 1 : 0
        }
        let ranked = ideas.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            return ra == rb ? a.offset < b.offset : ra < rb
        }.map(\.element)
        return Array(ranked.prefix(max(0, limit)))
    }

    static func draft(from proposal: LabelIdeaProposal, intent: LabelIntent) -> DescriptionDraft? {
        let title = clip(proposal.title.trimmingCharacters(in: .whitespacesAndNewlines), titleLimit)
        guard !title.isEmpty else { return nil }
        var draft = DescriptionDraft(title: title,
                                     subtitle: clip(proposal.subtitle.trimmingCharacters(in: .whitespacesAndNewlines), subtitleLimit),
                                     qr: intent.qr)
        let keyword = proposal.iconKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.icon = (keyword.isEmpty ? nil : resolveIcon(keyword)) ?? intent.icon
        let word = clip(proposal.dateWord.trimmingCharacters(in: .whitespacesAndNewlines), 16)
        if !word.isEmpty || proposal.daysOffset != nil {
            draft.dateField = LabelDateField(format: .isoDate, daysOffset: min(max(proposal.daysOffset ?? 0, 0), 3660))
            if !word.isEmpty { draft.subtitle = word }
        }
        return draft
    }

    /// One line on what an idea contains, for its card.
    public static func reason(for draft: DescriptionDraft) -> String {
        var parts: [String] = []
        if let icon = draft.icon {
            let name = String(icon.split(separator: ":").last ?? "").replacingOccurrences(of: "-", with: " ")
            parts.append("\(name) icon")
        }
        if !draft.subtitle.isEmpty { parts.append("“\(draft.subtitle)” below") }
        if let date = draft.dateField {
            parts.append(date.daysOffset == 0 ? "today’s date" : "date in \(date.daysOffset) days")
        }
        if !draft.qr.isEmpty { parts.append("QR code") }
        if draft.style.framed { parts.append("border") }
        guard !parts.isEmpty else { return draft.style.centred ? "Title only, as large as the tape allows" : "Title only" }
        let joined = parts.joined(separator: ", ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    // MARK: Fitting

    /// A shorter title for narrow tape: filler dropped, common words abbreviated, at most two words.
    /// Nil when nothing would change.
    public static func shortened(_ title: String) -> String? {
        let filler: Set<String> = ["spare", "assorted", "various", "misc", "miscellaneous", "old", "extra", "the", "of",
                                   "for", "my", "our", "a", "an"]
        let abbreviations: [String: String] = [
            "and": "&", "number": "No.", "christmas": "Xmas", "decorations": "decs", "documents": "docs",
            "batteries": "batts", "accessories": "accs", "medicine": "meds", "medicines": "meds",
            "vegetables": "veg", "temperature": "temp", "extension": "ext", "screwdrivers": "drivers",
        ]
        let original = title.split(separator: " ").map(String.init)
        guard original.count > 1 else { return nil }
        var kept = original.filter { !filler.contains($0.lowercased()) }
        kept = kept.map { abbreviations[$0.lowercased()] ?? $0 }
        if kept.count > 2 { kept = Array(kept.prefix(2)) }
        guard !kept.isEmpty else { return nil }
        var joined = kept.joined(separator: " ")
        if let first = original.first?.first, first.isUppercase {
            joined = joined.prefix(1).uppercased() + joined.dropFirst()
        }
        return joined == title ? nil : joined
    }

    // MARK: Icons

    /// Resolve a keyword or catalogue name to a household or Lucide icon. Brand marks are never chosen.
    public static func resolveIcon(_ keyword: String) -> String? {
        let name = keyword.lowercased().trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: " ", with: "-")
        guard !name.isEmpty else { return nil }
        if let (set, canonical) = Icons.find(name), set.id != "brands" {
            return set.id == "home" ? "home:" + canonical : canonical
        }
        for word in words(keyword).reversed() {
            if let icon = lookupIcon(word) { return icon }
        }
        return nil
    }

    static func lookupIcon(_ word: String) -> String? {
        let stop: Set<String> = ["the", "and", "for", "with", "spare", "old", "new", "misc", "stuff", "things",
                                 "assorted", "various", "small", "large", "big", "little", "extra", "my", "our", "label"]
        for candidate in [word.lowercased(), singular(word.lowercased())] {
            guard candidate.count >= 3, !stop.contains(candidate) else { continue }
            if let (set, name) = Icons.find(candidate), set.id != "brands" {
                return set.id == "home" ? "home:" + name : name
            }
            // Only a whole word of an icon's name counts: "not" must never become "notebook".
            if let match = Icons.search(candidate, limit: 1, includeBrands: false).first,
               match.name.split(separator: "-").contains(Substring(candidate)) {
                return match.identifier
            }
        }
        return nil
    }

    // MARK: Text helpers

    struct Hit {
        let range: Range<String.Index>
        let groups: [String]
    }

    static func find(_ pattern: String, in text: String) -> Hit? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: whole),
              let range = Range(match.range, in: text) else { return nil }
        var groups: [String] = []
        for index in 0..<match.numberOfRanges {
            if let part = Range(match.range(at: index), in: text) {
                groups.append(String(text[part]))
            } else {
                groups.append("")
            }
        }
        return Hit(range: range, groups: groups)
    }

    static func remove(_ hit: Hit, from text: inout String) {
        text.replaceSubrange(hit.range, with: " ")
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    static func singular(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.count > 4, word.hasSuffix("xes") || word.hasSuffix("ches") || word.hasSuffix("shes") || word.hasSuffix("oes") {
            return String(word.dropLast(2))
        }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us") { return String(word.dropLast()) }
        return word
    }

    static let acronyms: Set<String> = ["usb", "usb-c", "hdmi", "xlr", "ssd", "hdd", "led", "tv", "aa", "aaa", "sd",
                                        "psu", "nas", "ups", "diy", "pc", "id", "sku"]

    /// Sentence case for shouted text, a capital first letter otherwise, and known acronyms in capitals.
    public static func sentenceCase(_ text: String) -> String {
        let trimmed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !trimmed.isEmpty else { return trimmed }
        let letters = trimmed.filter(\.isLetter)
        let shouting = letters.count > 3 && letters.allSatisfy(\.isUppercase)
        let body = shouting ? trimmed.lowercased() : trimmed
        let tokens = body.split(separator: " ").map { token -> String in
            let core = token.lowercased().trimmingCharacters(in: .punctuationCharacters)
            return acronyms.contains(core) ? token.uppercased() : String(token)
        }
        let joined = tokens.joined(separator: " ")
        return joined.prefix(1).uppercased() + joined.dropFirst()
    }

    static func cleanClause(_ clause: String) -> String {
        var text = clause.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let hit = find(#"^(?:and|with|plus|then|the|my|our|a|an|please)\s+"#, in: text) {
            text.removeSubrange(hit.range)
        }
        while let hit = find(#"\s+(?:and|with|for|the|a|an|on|in|label|please)$"#, in: text) {
            text.removeSubrange(hit.range)
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " .!?:"))
        let empty: Set<String> = ["label", "labels", "please", "thanks", "a label", "tag", "sticker", "with", "and"]
        return empty.contains(text.lowercased()) ? "" : text
    }

    static func stripLeadIn(_ clause: String) -> String {
        let leadIn = #"^\s*(?:(?:please|can\s+you|could\s+you)\s+)?(?:(?:make|create|print|design|i\s+need|i\s+want|need|want|give\s+me)\s+(?:me\s+)?)?(?:(?:an?|the|some)\s+)?(?:(?:(?:small|little|tiny|big|large|new|quick)\s+)?(?:labels?|tags?|stickers?)\s*)?(?:(?:for|on|reading|saying|that\s+says|called|named|titled|of)\s+)?(?:(?:the|my|our|a|an|some)\s+)?"#
        guard let hit = find(leadIn, in: clause), !hit.range.isEmpty else { return clause }
        let rest = String(clause[hit.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? clause : rest
    }

    static func isLikelyName(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (2...32).contains(trimmed.count) else { return false }
        let letters = trimmed.filter(\.isLetter).count
        guard Double(letters) >= Double(trimmed.count) * 0.6 else { return false }
        return find(#"^(?:net|wt|weight|ingredients|nutrition|best|exp|lot|www|http|made\s+in|product\s+of|serving|calories|\d)"#, in: trimmed) == nil
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        guard text.count > limit else { return text }
        let head = String(text.prefix(limit))
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit / 2 {
            return String(head[..<space])
        }
        return head
    }
}
