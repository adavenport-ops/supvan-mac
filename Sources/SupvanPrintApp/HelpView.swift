#if os(macOS)
import AppKit
import SwiftUI

struct HelpView: View {
    let library: HelpLibrary
    var request: HelpRequest? = nil
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var selection = HelpLibrary.Destination("HELP.md")

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                searchField
                Divider()
                guideDirectory
            }
            .navigationSplitViewColumnWidth(min: 225, ideal: 270, max: 340)
        } detail: {
            articleView
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 690, minHeight: 470)
        .onChange(of: request, initial: true) { _, request in
            guard let request, let article = library.article(request.article) else { return }
            query = ""
            let section = request.anchor.flatMap { anchor in article.sections.first { $0.anchor == anchor }?.id }
            selection = .init(article.id, section: section ?? 0)
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                .keyboardShortcut("f")
                .accessibilityLabel("Focus guide search")
                .foregroundStyle(.secondary)
            TextField("Search all guides", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .accessibilityLabel("Clear search")
                .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .padding(8)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
        .padding(12)
        .onExitCommand {
            if searchFocused {
                query = ""
                searchFocused = false
            }
        }
    }

    private var guideDirectory: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    ForEach(library.groups) { group in
                        let articles = group.articles.compactMap(library.article)
                        if !articles.isEmpty {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(group.id)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.leading, 8)
                                ForEach(articles) { article in
                                    entry(article.title, destination: .init(article.id))
                                }
                            }
                        }
                    }
                } else {
                    let results = library.search(query)
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                    } else {
                        Text("\(results.count) matching sections")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(results) { match in
                            entry(match.section.heading ?? match.article.title,
                                  subtitle: match.section.heading == nil ? nil : match.article.title,
                                  excerpt: match.excerpt,
                                  destination: .init(match.article.id, section: match.section.id))
                        }
                    }
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var articleView: some View {
        if let article = library.article(selection.article) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(article.title)
                            .font(.largeTitle.bold())
                            .accessibilityAddTraits(.isHeader)
                        ForEach(article.sections) { section in
                            VStack(alignment: .leading, spacing: 10) {
                                if let heading = section.heading {
                                    Text(inline(heading))
                                        .font(.title2.weight(.semibold))
                                        .accessibilityAddTraits(.isHeader)
                                }
                                ForEach(Array(HelpBlock.parse(section.body).enumerated()), id: \.offset) { _, block in
                                    content(block, from: article.id)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(section.id == 0 ? -1 : section.id)
                        }
                    }
                    .textSelection(.enabled)
                    .padding(28)
                    .frame(maxWidth: 790, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    .id(0)
                }
                .id(article.id)
                .onChange(of: selection, initial: true) { _, destination in
                    scroll.scrollTo(destination.section, anchor: .top)
                }
                .environment(\.openURL, OpenURLAction { url in
                    if let target = library.destination(for: url, from: article.id) {
                        if target == selection { scroll.scrollTo(target.section, anchor: .top) }
                        else { selection = target }
                        return .handled
                    }
                    if let source = library.repositoryURL(for: url, from: article.id) {
                        return .systemAction(source)
                    }
                    return ["http", "https"].contains(url.scheme ?? "") ? .systemAction : .discarded
                })
            }
        } else {
            ContentUnavailableView("Help articles unavailable", systemImage: "book.closed",
                                   description: Text("Reinstall Supvan Print to restore the bundled guides."))
        }
    }

    private func entry(_ title: String, subtitle: String? = nil, excerpt: String? = nil,
                       destination: HelpLibrary.Destination) -> some View {
        let selected = selection == destination
        return Button {
            selection = destination
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).fontWeight(selected ? .semibold : .regular)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                if let excerpt, !excerpt.isEmpty {
                    Text(inline(excerpt, links: false))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .padding(.horizontal, 8)
            .background {
                if selected { RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.16)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func inline(_ markdown: String, links: Bool = true) -> AttributedString {
        var text = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        if !links {
            for range in text.runs.filter({ $0.link != nil }).map(\.range) { text[range].link = nil }
        }
        return text
    }

    @ViewBuilder
    private func content(_ block: HelpBlock, from article: String) -> some View {
        switch block {
        case .paragraph(let markdown):
            Text(inline(markdown)).lineSpacing(3)
        case .code(let code):
            ScrollView(.horizontal) {
                Text(code)
                    .font(.system(.callout, design: .monospaced))
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        case .image(let alt, let path):
            if let url = library.imageURL(path, from: article), let image = NSImage(contentsOf: url) {
                Image(nsImage: image).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .accessibilityLabel(alt)
            }
        case .table(let rows):
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 8) {
                ForEach(rows.indices, id: \.self) { index in
                    if index > 0 { Divider() }
                    GridRow {
                        ForEach(rows[index].indices, id: \.self) { column in
                            Text(inline(rows[index][column]))
                                .font(.callout)
                                .fontWeight(index == 0 ? .semibold : .regular)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}
#endif
