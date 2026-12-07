#if os(macOS)
import Foundation

struct HelpLibrary {
    struct Article: Identifiable {
        let id: String
        let title: String
        let sections: [Section]

        init(id: String, markdown: String) {
            self.id = id
            let lines = markdown.components(separatedBy: .newlines)
            title = lines.first(where: { $0.hasPrefix("# ") }).map { String($0.dropFirst(2)) } ?? id
            var result: [Section] = []
            var heading: String?
            var body: [String] = []
            var fence: String?
            func appendSection() {
                result.append(.init(id: result.count, heading: heading, body: body.joined(separator: "\n")))
            }
            for line in lines {
                if let marker = Self.fenceMarker(line) {
                    if fence == nil { fence = marker }
                    else if fence == marker { fence = nil }
                }
                if fence == nil, line.hasPrefix("## ") || line.hasPrefix("### ") || line.hasPrefix("#### ") {
                    appendSection()
                    heading = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                    body = []
                } else if !(fence == nil && line == "# " + title && result.isEmpty && body.isEmpty) {
                    body.append(line)
                }
            }
            appendSection()
            sections = result
        }

        static func fenceMarker(_ line: String) -> String? {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return ["```", "~~~"].first(where: { trimmed.hasPrefix($0) })
        }
    }

    struct Section: Identifiable {
        let id: Int
        let heading: String?
        let body: String

        var anchor: String? {
            heading?.lowercased().replacingOccurrences(of: "[^\\p{L}\\p{N}_ -]", with: "", options: .regularExpression)
                .replacingOccurrences(of: " ", with: "-")
        }
    }

    struct Group: Identifiable {
        let id: String
        let articles: [String]
    }

    struct Match: Identifiable {
        let article: Article
        let section: Section
        let excerpt: String
        let rank: Int

        var id: String { "\(article.id)#\(section.id)" }
    }

    struct Destination: Equatable {
        let article: String
        let section: Int

        init(_ article: String, section: Int = 0) {
            self.article = article
            self.section = section
        }
    }

    static let directory = [
        Group(id: "Get started", articles: ["HELP.md", "QUICK-LABEL.md", "PRINTER-SUPPORT.md", "PRINTER-CAPABILITIES.md"]),
        Group(id: "Create labels", articles: ["DESIGNER.md", "TEMPLATES.md", "ICONS.md", "ARTWORK.md", "CAPTURE-IMPORT.md"]),
        Group(id: "Projects and batches", articles: ["HOUSEHOLD.md", "PHONE-PROJECT.md", "MOBILE-CAPTURE.md",
                                                      "SPREADSHEET-JOBS.md", "FORM-STATION.md", "JOB-SHEET.md"]),
        Group(id: "Printing and maintenance", articles: ["STOCK-DRAWER.md", "LIBRARY-BACKUP.md", "HARDWARE-TEST.md"]),
        Group(id: "Integrations", articles: ["INTEGRATIONS.md", "LABEL-REQUESTS.md", "MCP.md", "PREVIEW-SERVICE.md"]),
        Group(id: "Product and development", articles: ["PRODUCT-SPEC.md", "DESIGN-SYSTEM.md", "PRODUCT-ROADMAP.md",
                                                        "PLATFORM-ARCHITECTURE.md", "MOBILE-PLAN.md", "FEATURE-PARITY.md", "PRINTER-RESEARCH.md", "ADDING-A-PRINTER.md",
                                                        "BRIDGE-AND-HANDOVER.md"]),
    ]

    static let bundled: HelpLibrary = {
        let resources = Bundle.main.resourceURL?.appendingPathComponent("Help", isDirectory: true)
        if let resources, FileManager.default.fileExists(atPath: resources.path) { return HelpLibrary(root: resources) }
        #if DEBUG
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return HelpLibrary(root: source.appendingPathComponent("docs", isDirectory: true))
        #else
        return HelpLibrary(root: resources)
        #endif
    }()

    let articles: [Article]
    let groups: [Group]
    private let root: URL?

    init(root: URL?) {
        let root = root?.resolvingSymlinksInPath()
        self.root = root
        var articles: [Article] = []
        if let root, let paths = FileManager.default.enumerator(atPath: root.path) {
            for case let path as String in paths where path != "index.md" && (path as NSString).pathExtension == "md" {
                let url = root.appendingPathComponent(path)
                guard let markdown = try? String(contentsOf: url, encoding: .utf8) else { continue }
                articles.append(Article(id: path, markdown: markdown))
            }
        }
        self.articles = articles.sorted {
            let order = $0.title.localizedStandardCompare($1.title)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
        let known = Set(Self.directory.flatMap(\.articles))
        let additional = self.articles.map(\.id).filter { !known.contains($0) && !$0.hasPrefix("adr/") }
        let decisions = self.articles.map(\.id).filter { $0.hasPrefix("adr/") }.sorted()
        groups = Self.directory + [.init(id: "Additional guides", articles: additional),
                                   .init(id: "Architecture decisions", articles: decisions)]
    }

    func article(_ id: String) -> Article? { articles.first { $0.id == id } }

    func search(_ query: String) -> [Match] {
        let terms = Self.words(query)
        guard !terms.isEmpty else { return [] }
        var matches: [Match] = []
        for article in articles {
            let titleWords = Self.words(article.title)
            for section in article.sections {
                let headingWords = Self.words(section.heading ?? "")
                let bodyWords = Self.words(section.body)
                var allWords = titleWords
                allWords.append(contentsOf: headingWords)
                allWords.append(contentsOf: bodyWords)
                guard Self.hits(terms, in: allWords) == terms.count else { continue }

                let titleHits = Self.hits(terms, in: titleWords)
                let headingHits = Self.hits(terms, in: headingWords)
                let bodyHits = Self.hits(terms, in: bodyWords)
                // A title-only result should appear once, as the article overview.
                guard section.id == 0 || headingHits + bodyHits > 0 else { continue }

                var excerpt = ""
                var bestScore = 0
                for line in section.body.components(separatedBy: .newlines) {
                    let score = Self.hits(terms, in: Self.words(line))
                    if score > bestScore {
                        excerpt = line
                        bestScore = score
                    }
                }
                let rank = titleHits * 8 + headingHits * 12 + bodyHits * 2
                matches.append(Match(article: article, section: section, excerpt: excerpt, rank: rank))
            }
        }
        return matches.sorted { $0.rank == $1.rank ? $0.id < $1.id : $0.rank > $1.rank }
    }

    private static func hits(_ terms: [String], in words: [String]) -> Int {
        var count = 0
        for term in terms where words.contains(where: { $0.hasPrefix(term) }) { count += 1 }
        return count
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .replacingOccurrences(of: "wi-fi", with: "wifi")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    private func localPath(_ relative: String, from article: String) -> URL? {
        guard let root, !relative.hasPrefix("/") else { return nil }
        let base = root.appendingPathComponent(article).deletingLastPathComponent()
        let file = base.appendingPathComponent(relative).standardizedFileURL.resolvingSymlinksInPath()
        return file.path.hasPrefix(root.path + "/") ? file : nil
    }

    func destination(for url: URL, from article: String) -> Destination? {
        guard url.scheme == nil, let root, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let id: String
        if parts.path.isEmpty {
            id = article
        } else {
            guard let file = localPath(parts.path, from: article) else { return nil }
            id = String(file.path.dropFirst(root.path.count + 1))
        }
        guard let entry = self.article(id) else { return nil }
        let section = parts.fragment.flatMap { fragment in entry.sections.first { $0.anchor == fragment }?.id }
        return Destination(id, section: section ?? 0)
    }

    /// Technical links can point at public source files outside the help bundle.
    func repositoryURL(for url: URL, from article: String) -> URL? {
        guard url.scheme == nil, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              !parts.path.isEmpty, !parts.path.hasPrefix("/") else { return nil }
        let revision = Bundle.main.object(forInfoDictionaryKey: "SupvanGitCommit") as? String ?? "main"
        let prefix = "https://github.com/adavenport-ops/supvan-mac/blob/" + revision + "/"
        guard let source = URL(string: prefix + "docs/" + article),
              let resolved = URL(string: url.relativeString, relativeTo: source)?.absoluteURL,
              resolved.absoluteString.hasPrefix(prefix) else { return nil }
        return resolved
    }

    func imageURL(_ path: String, from article: String) -> URL? {
        guard let file = localPath(path, from: article),
              ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()),
              FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }
}

enum HelpBlock: Equatable {
    case paragraph(String)
    case code(String)
    case image(alt: String, path: String)
    case table([[String]])

    static func parse(_ body: String) -> [Self] {
        var result: [Self] = []
        var lines: [String] = []
        var fence: String?
        func flush() {
            guard !lines.isEmpty else { return }
            if fence != nil {
                result.append(.code(lines.joined(separator: "\n")))
            } else if lines.count > 1, lines.allSatisfy({ $0.hasPrefix("|") && $0.hasSuffix("|") }),
                      lines[1].allSatisfy({ " |-:".contains($0) }), lines[1].contains("-") {
                let cells = ([lines[0]] + lines.dropFirst(2)).map { row in
                    row.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                }
                result.append(.table(cells))
            } else {
                result.append(.paragraph(lines.map { line in
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") { return "• " + trimmed.dropFirst(2) }
                    return line
                }.joined(separator: "\n")))
            }
            lines = []
        }
        for line in body.components(separatedBy: "\n") {
            if let marker = HelpLibrary.Article.fenceMarker(line) {
                if fence == nil { flush(); fence = marker; continue }
                if fence == marker { flush(); fence = nil; continue }
            }
            if fence == nil {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { flush(); continue }
                if trimmed.hasPrefix("!["), trimmed.hasSuffix(")"), let split = trimmed.range(of: "](") {
                    flush()
                    result.append(.image(alt: String(trimmed.dropFirst(2)[..<split.lowerBound]),
                                         path: String(trimmed[split.upperBound...].dropLast())))
                    continue
                }
            }
            lines.append(line)
        }
        flush()
        return result
    }
}
#endif
