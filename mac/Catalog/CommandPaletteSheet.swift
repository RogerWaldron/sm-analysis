import SwiftUI

enum CommandPaletteAction: Identifiable {
    case route(WorkspaceRoute, title: String, subtitle: String)
    case topic(term: String, isSaved: Bool, videoCount: Int)
    case creator(id: String, name: String, summary: String, handles: [CreatorHandle])
    case scrapeQuery(term: String)
    case batchRefresh

    enum ID: Hashable {
        case route(WorkspaceRoute)
        case topic(String)
        case creator(String)
        case discover(String)
        case batchRefresh
    }

    var id: ID {
        switch self {
        case .route(let route, _, _): .route(route)
        case .topic(let term, _, _): .topic(AnalyticsCore.normalizedTerm(term))
        case .creator(let id, _, _, _): .creator(id)
        case .scrapeQuery(let term): .discover(AnalyticsCore.normalizedTerm(term))
        case .batchRefresh: .batchRefresh
        }
    }

    var title: String {
        switch self {
        case .route(_, let title, _): title
        case .topic(let term, _, _): term
        case .creator(_, let name, _, _): name
        case .scrapeQuery(let term): "Explore \"\(term)\" in Niche Explorer"
        case .batchRefresh: "Refresh All Niches & Tracked Creators"
        }
    }

    var kicker: String {
        switch self {
        case .route: "VIEW"
        case .topic(_, let isSaved, _): isSaved ? "NICHE" : "SEARCH TERM"
        case .creator: "CREATOR"
        case .scrapeQuery: "DISCOVER"
        case .batchRefresh: "ACTION"
        }
    }

    var detail: String {
        switch self {
        case .route(_, _, let subtitle): subtitle
        case .topic(_, _, let count): "\(count) video\(count == 1 ? "" : "s")"
        case .creator(_, _, let summary, _): summary
        case .scrapeQuery: "TikTok + YouTube"
        case .batchRefresh: "Momentum snapshot"
        }
    }
}

struct CommandPaletteIndex {
    private let actions: [CommandPaletteAction]

    init(allTerms: [String], savedNiches: Set<String>, creators: [Creator], videoCount: (String) -> Int) {
        let workspaces: [CommandPaletteAction] = [
            .route(.risingFeed, title: "Rising Feed", subtitle: "View growth, breakouts & recent ads"),
            .route(.scorecard, title: "Compare Niches", subtitle: "Scorecard across TikTok, Shorts & Long-Form"),
            .route(.nicheExplorer, title: "Niche Explorer", subtitle: "Scrape keywords, suggestions & top creators"),
            .route(.adExplorer, title: "Ad Explorer", subtitle: "Swipe file, OCR deconstruction & VoC"),
            .route(.creatorPipeline, title: "Creator Pipeline", subtitle: "UGC outreach CRM across tracked creators"),
            .route(.hookBank, title: "Hook & Opportunity Bank", subtitle: "Aggregated hooks, opportunities & buyer objections"),
            .route(.videoCreator, title: "Video Creator", subtitle: "Generate HyperFrames teaser openers from discovered copy"),
            .route(.allVideos, title: "All Videos", subtitle: "Full media gallery"),
            .batchRefresh,
        ]

        let topicItems: [CommandPaletteAction] = allTerms.map { term in
            let q = AnalyticsCore.normalizedTerm(term)
            let count = videoCount(term)
            return .topic(term: term, isSaved: savedNiches.contains(q), videoCount: count)
        }

        let creatorItems: [CommandPaletteAction] = creators.filter(\.isTracked).map { creator in
            .creator(id: creator.id, name: creator.displayName, summary: "\(creator.platformSummary) · \(creator.effectiveOutreach.label)",
                     handles: creator.accounts.map(\.handle))
        }

        actions = workspaces + topicItems + creatorItems
    }

    func results(for query: String) -> CommandPaletteResults {
        let limit = 16
        let raw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = AnalyticsCore.normalizedTerm(raw)
        guard !key.isEmpty else { return CommandPaletteResults(items: Array(actions.prefix(limit))) }

        let handleKey = CreatorHandle(key).canonical
        var exact: [CommandPaletteAction] = []
        var partial: [CommandPaletteAction] = []
        for action in actions {
            let handles: [CreatorHandle]
            if case .creator(_, _, _, let linked) = action { handles = linked } else { handles = [] }
            let title = AnalyticsCore.normalizedTerm(action.title)
            if title == key || (!handleKey.isEmpty && handles.contains { $0.canonical == handleKey }) {
                exact.append(action)
                if exact.count == limit - 1 { break }
            } else if partial.count < limit - 1,
                      title.contains(key) || action.detail.lowercased().contains(key) || action.kicker.lowercased().contains(key)
                      || (!handleKey.isEmpty && handles.contains { $0.canonical.contains(handleKey) }) {
                partial.append(action)
            }
        }
        let matches = exact + partial.prefix(limit - 1 - exact.count)
        return CommandPaletteResults(items: matches + [.scrapeQuery(term: raw)])
    }
}

struct CommandPaletteResults {
    let items: [CommandPaletteAction]

    func selected(_ id: CommandPaletteAction.ID?) -> CommandPaletteAction? {
        items.first { $0.id == id } ?? items.first
    }

    func adjacent(to id: CommandPaletteAction.ID?, forward: Bool) -> CommandPaletteAction.ID? {
        guard !items.isEmpty else { return nil }
        let current = items.firstIndex { $0.id == id } ?? 0
        let offset = forward ? 1 : items.count - 1
        return items[(current + offset) % items.count].id
    }
}

struct CommandPaletteSheet: View {
    let index: CommandPaletteIndex
    let onSelect: (CommandPaletteAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedID: CommandPaletteAction.ID?
    @FocusState private var searchFocused: Bool

    private func updateQuery(_ value: String) {
        guard query != value else { return }
        query = value
        selectedID = nil
    }

    private func open(_ action: CommandPaletteAction) {
        dismiss()
        onSelect(action)
    }

    var body: some View {
        let results = index.results(for: query)
        let active = results.selected(selectedID)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SwissKicker("⌘K")
                TextField("Jump to niche, creator, view, or search a new keyword…", text: Binding(get: { query }, set: updateQuery))
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .focused($searchFocused)
                    .onSubmit {
                        if let active { open(active) }
                    }
                if !query.isEmpty {
                    Button {
                        updateQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(SwissColor.inkTertiary)
                    }
                    .buttonStyle(SwissIconButtonStyle())
                    .accessibilityLabel("Clear query")
                }
                Button("Esc") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            SwissHairline(strong: true)

            // Keyboard-initiated navigation uses zero animation (instantaneous response, Raycast-style).
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(results.items) { item in
                            let isActive = item.id == active?.id
                            Button {
                                open(item)
                            } label: {
                                HStack(spacing: 12) {
                                    Text(item.kicker)
                                        .font(SwissFont.kicker)
                                        .foregroundStyle(
                                            item.kicker == "NICHE" || item.kicker == "DISCOVER"
                                                ? SwissColor.accent
                                                : (isActive ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                                        )
                                        .frame(width: 82, alignment: .leading)
                                    Text(item.title)
                                        .font(SwissFont.bodyStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(item.detail)
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(isActive ? SwissColor.ink : SwissColor.inkSecondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                                .background(isActive ? SwissColor.surfaceMuted : Color.clear)
                                .overlay(alignment: .leading) {
                                    if isActive {
                                        Rectangle()
                                            .fill(SwissColor.accent)
                                            .frame(width: 2)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(item.id)
                            .onHover { hovering in
                                if hovering {
                                    selectedID = item.id
                                }
                            }
                            SwissHairline()
                        }
                    }
                }
                .onChange(of: active?.id) { _, id in
                    selectedID = id
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }

            SwissHairline()
            HStack(spacing: 14) {
                Text("↑↓ Navigate")
                Text("↵ Open")
                Text("Esc Close")
                Spacer()
                Text("\(results.items.count) result\(results.items.count == 1 ? "" : "s")")
            }
            .font(SwissFont.kicker.monospacedDigit())
            .foregroundStyle(SwissColor.inkTertiary)
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .background(SwissColor.canvas)
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 340, idealHeight: 420)
        .background(SwissColor.surface)
        .onAppear {
            searchFocused = true
        }
        .onKeyPress(.downArrow) {
            guard let next = results.adjacent(to: active?.id, forward: true) else { return .ignored }
            selectedID = next
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard let next = results.adjacent(to: active?.id, forward: false) else { return .ignored }
            selectedID = next
            return .handled
        }
    }
}

enum FirecrawlHealthChecker {
    static func checkLocal(
        baseURL: String,
        httpLoader: HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 2.5
        do {
            let (_, resp) = try await httpLoader(req)
            if let http = resp as? HTTPURLResponse {
                return (200...499).contains(http.statusCode)
            }
            return true
        } catch {
            return false
        }
    }
}
