import SwiftUI

enum CommandPaletteAction: Identifiable {
    case route(WorkspaceRoute, title: String, subtitle: String)
    case topic(term: String, isSaved: Bool, videoCount: Int)
    case creator(id: String, name: String, summary: String)
    case scrapeQuery(term: String)
    case batchRefresh

    var id: String {
        switch self {
        case .route(let r, _, _): "route:\(r.hashValue)"
        case .topic(let term, _, _): "topic:\(term.lowercased())"
        case .creator(let id, _, _): "creator:\(id)"
        case .scrapeQuery(let term): "scrape:\(term.lowercased())"
        case .batchRefresh: "action:batch-refresh"
        }
    }

    var title: String {
        switch self {
        case .route(_, let title, _): title
        case .topic(let term, _, _): term
        case .creator(_, let name, _): name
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
        case .creator(_, _, let summary): summary
        case .scrapeQuery: "TikTok + YouTube"
        case .batchRefresh: "Momentum snapshot"
        }
    }
}

struct CommandPaletteSheet: View {
    let allTerms: [String]
    let savedNiches: Set<String>
    let library: Library
    let onSelect: (CommandPaletteAction) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var items: [CommandPaletteAction] {
        let workspaces: [CommandPaletteAction] = [
            .route(.risingFeed, title: "Rising Feed", subtitle: "Accelerating videos, breakouts & recent ads"),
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
            let count = AnalyticsCore.videos(in: library, matchingTerm: term).count
            return .topic(term: term, isSaved: savedNiches.contains(q), videoCount: count)
        }

        let creatorItems: [CommandPaletteAction] = library.creators.filter(\.isTracked).map { creator in
            .creator(id: creator.id, name: creator.displayName, summary: "\(creator.platformSummary) · \(creator.effectiveOutreach.label)")
        }

        let combined = workspaces + topicItems + creatorItems
        guard !normalizedQuery.isEmpty else {
            return Array(combined.prefix(16))
        }

        var filtered = combined.filter { item in
            item.title.lowercased().contains(normalizedQuery)
                || item.detail.lowercased().contains(normalizedQuery)
                || item.kicker.lowercased().contains(normalizedQuery)
        }
        let cleanRaw = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanRaw.isEmpty {
            filtered.append(.scrapeQuery(term: cleanRaw))
        }
        return Array(filtered.prefix(16))
    }

    var body: some View {
        let currentItems = items
        let clampedIndex = currentItems.isEmpty ? 0 : min(max(0, selectedIndex), currentItems.count - 1)

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SwissKicker("⌘K")
                TextField("Jump to niche, creator, view, or search a new keyword…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .focused($searchFocused)
                    .onSubmit {
                        if currentItems.indices.contains(clampedIndex) {
                            let target = currentItems[clampedIndex]
                            dismiss()
                            onSelect(target)
                        }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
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
                        ForEach(Array(currentItems.enumerated()), id: \.element.id) { index, item in
                            let isActive = index == clampedIndex
                            Button {
                                dismiss()
                                onSelect(item)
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
                                    selectedIndex = index
                                }
                            }
                            SwissHairline()
                        }
                    }
                }
                .onChange(of: clampedIndex) { _, newIdx in
                    if currentItems.indices.contains(newIdx) {
                        proxy.scrollTo(currentItems[newIdx].id, anchor: .center)
                    }
                }
            }

            SwissHairline()
            HStack(spacing: 14) {
                Text("↑↓ Navigate")
                Text("↵ Open")
                Text("Esc Close")
                Spacer()
                Text("\(currentItems.count) result\(currentItems.count == 1 ? "" : "s")")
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
            selectedIndex = 0
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.downArrow) {
            guard !currentItems.isEmpty else { return .ignored }
            selectedIndex = (clampedIndex + 1) % currentItems.count
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !currentItems.isEmpty else { return .ignored }
            selectedIndex = (clampedIndex - 1 + currentItems.count) % currentItems.count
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
