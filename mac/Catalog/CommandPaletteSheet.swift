import SwiftUI

enum CommandPaletteAction: Identifiable {
    case workspace(id: String, title: String, subtitle: String)
    case topic(term: String, isSaved: Bool, videoCount: Int)
    case creator(id: String, name: String, summary: String)
    case scrapeQuery(term: String)
    case batchRefresh

    var id: String {
        switch self {
        case .workspace(let id, _, _): "ws:\(id)"
        case .topic(let term, _, _): "topic:\(term.lowercased())"
        case .creator(let id, _, _): "creator:\(id)"
        case .scrapeQuery(let term): "scrape:\(term.lowercased())"
        case .batchRefresh: "action:batch-refresh"
        }
    }

    var title: String {
        switch self {
        case .workspace(_, let title, _): title
        case .topic(let term, _, _): term
        case .creator(_, let name, _): name
        case .scrapeQuery(let term): "Explore \"\(term)\" in Niche Explorer"
        case .batchRefresh: "Refresh All Niches & Tracked Creators"
        }
    }

    var kicker: String {
        switch self {
        case .workspace: "VIEW"
        case .topic(_, let isSaved, _): isSaved ? "NICHE" : "SEARCH TERM"
        case .creator: "CREATOR"
        case .scrapeQuery: "DISCOVER"
        case .batchRefresh: "ACTION"
        }
    }

    var detail: String {
        switch self {
        case .workspace(_, _, let subtitle): subtitle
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
    @FocusState private var searchFocused: Bool

    private var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var items: [CommandPaletteAction] {
        let workspaces: [CommandPaletteAction] = [
            .workspace(id: "niche-scorecard", title: "Compare Niches", subtitle: "Scorecard across TikTok, Shorts & Long-Form"),
            .workspace(id: "niche-explorer", title: "Niche Explorer", subtitle: "Scrape keywords, suggestions & top creators"),
            .workspace(id: "ad-explorer", title: "Ad Explorer", subtitle: "Swipe file, OCR deconstruction & VoC"),
            .workspace(id: "creator-pipeline", title: "Creator Pipeline", subtitle: "UGC outreach CRM across tracked creators"),
            .workspace(id: "hook-bank", title: "Hook & VoC Bank", subtitle: "Aggregated hooks, CTAs & buyer objections"),
            .workspace(id: "", title: "All Videos", subtitle: "Full media gallery"),
            .batchRefresh,
        ]

        let topicItems: [CommandPaletteAction] = allTerms.map { term in
            let q = term.lowercased()
            let count = library.videos.filter {
                $0.topic?.lowercased().contains(q) == true
                    || $0.title?.lowercased().contains(q) == true
                    || $0.hashtags.contains { $0.contains(q) }
            }.count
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
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                SwissKicker("⌘K")
                TextField("Jump to niche, creator, view, or search a new keyword…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .medium))
                    .focused($searchFocused)
                    .onSubmit {
                        if let first = items.first {
                            dismiss()
                            onSelect(first)
                        }
                    }
                Button("Esc") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            SwissHairline(strong: true)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(items) { item in
                        Button {
                            dismiss()
                            onSelect(item)
                        } label: {
                            HStack(spacing: 12) {
                                Text(item.kicker)
                                    .font(SwissFont.kicker)
                                    .foregroundStyle(item.kicker == "NICHE" || item.kicker == "DISCOVER" ? SwissColor.accent : SwissColor.inkTertiary)
                                    .frame(width: 82, alignment: .leading)
                                Text(item.title)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.detail)
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        SwissHairline()
                    }
                }
            }
        }
        .frame(minWidth: 520, idealWidth: 580, minHeight: 340, idealHeight: 420)
        .background(SwissColor.surface)
        .onAppear { searchFocused = true }
    }
}

enum FirecrawlHealthChecker {
    static func checkLocal(baseURL: String) async -> Bool {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: trimmed) else { return false }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 2.5
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                return (200...499).contains(http.statusCode)
            }
            return true
        } catch {
            return false
        }
    }
}
