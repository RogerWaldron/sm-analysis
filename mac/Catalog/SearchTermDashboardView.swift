import SwiftUI

enum SavedNicheStore {
    private static let key = "SMAnalysis.savedNiches"

    static func load() -> Set<String> {
        let arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ niches: Set<String>) {
        UserDefaults.standard.set(Array(niches).sorted(), forKey: key)
    }
}

enum ArchivedTopicStore {
    private static let key = "SMAnalysis.archivedTopics"

    static func load() -> Set<String> {
        let arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ topics: Set<String>) {
        UserDefaults.standard.set(Array(topics).sorted(), forKey: key)
    }
}

enum YouTubeFormatTab: String, CaseIterable, Identifiable {
    case shorts = "Short-Form"
    case longForm = "Long-Form"
    case all = "All YouTube"

    var id: String { rawValue }
}

enum DashboardRecencyFilter: String, CaseIterable, Identifiable {
    case allTime = "All time"
    case last90Days = "90d"
    case last30Days = "30d"

    var id: String { rawValue }
    var maxAgeSeconds: Double? {
        switch self {
        case .allTime: nil
        case .last90Days: 90 * 86_400
        case .last30Days: 30 * 86_400
        }
    }
}

enum DashboardVideoSort: String, CaseIterable, Identifiable {
    case outlier = "Outlier"
    case viewsPerDay = "Views / Day"
    case punchAboveWeight = "Views ÷ Followers"
    case newest = "Newest"
    case totalViews = "Total Views"

    var id: String { rawValue }
}

struct SearchTermDashboardView: View {
    let term: String
    let isSavedNiche: Bool
    let isArchived: Bool
    let library: Library
    let onToggleSavedNiche: () -> Void
    let onArchive: () -> Void
    let onRestore: () -> Void
    let onDelete: () -> Void
    let onOpenNicheExplorer: (String, NichePlatformFilter) -> Void
    let onOpenAdExplorer: (String, NichePlatformFilter) -> Void
    let onSetTracking: (String, String, Bool, Bool) async throws -> Void
    let onResolveYouTubeCreators: ([Video], String) async throws -> Int
    let onFetchFollowers: (String, [String]) async throws -> Int

    @State private var platformFilter: NichePlatformFilter = .tiktok
    @State private var youtubeFormatTab: YouTubeFormatTab = .longForm
    @State private var recencyFilter: DashboardRecencyFilter = .allTime
    @State private var videoSort: DashboardVideoSort = .outlier
    @State private var generatedBrief: CreativeBrief?
    @State private var generatingBrief = false
    @State private var resolvingCreators = false
    @State private var fetchingFollowers = false
    @State private var showDeleteConfirm = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var normalizedTerm: String {
        term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matchesTerm(_ video: Video) -> Bool {
        let q = normalizedTerm
        guard !q.isEmpty else { return false }
        let inTopic = video.topic?.lowercased().contains(q) == true
        let inTitle = video.title?.lowercased().contains(q) == true
        let inTags = video.hashtags.contains { $0.contains(q) }
        return inTopic || inTitle || inTags
    }

    private var allTermVideos: [Video] {
        library.videos.filter(matchesTerm)
    }

    private var platformVideos: [Video] {
        allTermVideos.filter { $0.platform == platformFilter.platformKey }
    }

    private var youtubeShortVideos: [Video] {
        platformVideos.filter(\.isYouTubeShort)
    }

    private var youtubeLongVideos: [Video] {
        platformVideos.filter { !$0.isYouTubeShort }
    }

    private var formatScopedVideos: [Video] {
        guard platformFilter == .youtube else { return platformVideos }
        switch youtubeFormatTab {
        case .shorts: return youtubeShortVideos
        case .longForm: return youtubeLongVideos
        case .all: return platformVideos
        }
    }

    private var scopedVideos: [Video] {
        let base = formatScopedVideos
        guard let maxAge = recencyFilter.maxAgeSeconds else { return base }
        let cutoff = Date().timeIntervalSince1970 - maxAge
        return base.filter { video in
            guard let published = video.publishedAt else { return false }
            return published >= cutoff
        }
    }

    private var activeSliceLabel: String {
        guard platformFilter == .youtube else { return "TikTok" }
        switch youtubeFormatTab {
        case .shorts: return "YouTube Shorts"
        case .longForm: return "YouTube Long-Form"
        case .all: return "All YouTube"
        }
    }

    private var organicVideos: [Video] {
        scopedVideos.filter { !$0.isLikelyAd }
    }

    private var adVideos: [Video] {
        scopedVideos.filter(\.isLikelyAd)
    }

    private var outliers: [String: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: scopedVideos.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        })
    }

    private func effectiveViewsPerDay(for video: Video) -> Double? {
        if let vpd = video.viewsPerDay, vpd > 0 { return vpd }
        guard let views = video.views, views > 0, let published = video.publishedAt else { return nil }
        let ageDays = max(1.0, (Date().timeIntervalSince1970 - published) / 86_400.0)
        return Double(views) / ageDays
    }

    private func compactAgeText(for video: Video) -> String? {
        guard let published = video.publishedAt else { return nil }
        let days = max(0, Int((Date().timeIntervalSince1970 - published) / 86_400.0))
        if days < 1 { return "today" }
        if days < 30 { return "\(days)d" }
        if days < 365 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }

    private var sortAvailabilityNote: String? {
        switch videoSort {
        case .outlier:
            return outliers.isEmpty ? "No outliers detected yet (need ≥5 videos with metrics) — falling back to Total Views." : nil
        case .viewsPerDay:
            let count = scopedVideos.filter { effectiveViewsPerDay(for: $0) != nil }.count
            return count == 0
                ? "0 of \(scopedVideos.count) videos have publish timestamps or multi-day snapshots yet — Views / Day falls back to Total Views."
                : "Sorted by Views / Day (\(count) of \(scopedVideos.count) videos have velocity data)"
        case .punchAboveWeight:
            let count = scopedVideos.filter { library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle) != nil }.count
            return count == 0
                ? "No follower counts saved yet — click Fetch followers above to sort by Views ÷ Followers."
                : "Sorted by Views ÷ Followers (\(count) of \(scopedVideos.count) videos have follower data)"
        case .newest:
            let count = scopedVideos.filter { $0.publishedAt != nil }.count
            return count == 0
                ? "No publish timestamps recorded for these videos — showing most recently scraped first."
                : "Sorted by publish date (\(count) of \(scopedVideos.count) videos have publish dates)"
        case .totalViews:
            return "Sorted by Total Views"
        }
    }

    private var topBreakoutVideos: [Video] {
        let map = outliers
        let sorted: [Video]
        switch videoSort {
        case .outlier:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lMult = map[lhs.id]?.maxMultiplier ?? 0
                let rMult = map[rhs.id]?.maxMultiplier ?? 0
                if lMult != rMult { return lMult > rMult }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .viewsPerDay:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lVpd = effectiveViewsPerDay(for: lhs) ?? -1
                let rVpd = effectiveViewsPerDay(for: rhs) ?? -1
                if lVpd != rVpd { return lVpd > rVpd }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .punchAboveWeight:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.views, platform: lhs.platform, handle: lhs.handle)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.views, platform: rhs.platform, handle: rhs.handle)?.ratio ?? -1
                if lRatio != rRatio { return lRatio > rRatio }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .newest:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lDate = lhs.publishedAt ?? 0
                let rDate = rhs.publishedAt ?? 0
                if lDate != rDate { return lDate > rDate }
                if lhs.checkedAt != rhs.checkedAt { return lhs.checkedAt > rhs.checkedAt }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .totalViews:
            sorted = scopedVideos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        }
        return Array(sorted.prefix(8))
    }

    private var topWinningCreators: [DerivedTopicCreator] {
        let videos = scopedVideos
        guard !videos.isEmpty else { return [] }
        let postOutliers = outliers
        let grouped = Dictionary(grouping: videos) { $0.handle.lowercased() }

        let cohortItems: [OutlierMetricItem] = grouped.map { key, group in
            let views = group.compactMap(\.views)
            let likes = group.compactMap(\.likes)
            let comments = group.compactMap(\.comments)
            let shares = group.compactMap(\.shares)
            return OutlierMetricItem(
                id: key,
                views: views.isEmpty ? nil : views.reduce(0, +),
                likes: likes.isEmpty ? nil : likes.reduce(0, +),
                comments: comments.isEmpty ? nil : comments.reduce(0, +),
                shares: shares.isEmpty ? nil : shares.reduce(0, +)
            )
        }
        let creatorOutliers = CohortOutlierDetector.detect(in: cohortItems)

        let derived: [DerivedTopicCreator] = grouped.map { key, group in
            let handle = group.first?.handle ?? key
            let viewsList = group.compactMap(\.views)
            let matchingOutliers = group.compactMap { postOutliers[$0.id] }
            return DerivedTopicCreator(
                platform: platformFilter.platformKey,
                handle: handle,
                videoCount: group.count,
                sponsoredCount: group.filter(\.isLikelyAd).count,
                totalViews: viewsList.reduce(0, +),
                bestViews: viewsList.max(),
                outlierVideoCount: matchingOutliers.count,
                bestVideoOutlier: matchingOutliers.max { $0.maxMultiplier < $1.maxMultiplier },
                creatorOutlier: creatorOutliers[key]
            )
        }

        let sorted: [DerivedTopicCreator] = switch videoSort {
        case .punchAboveWeight:
            derived.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.bestViews, platform: lhs.platform, handle: lhs.handle)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.bestViews, platform: rhs.platform, handle: rhs.handle)?.ratio ?? -1
                if lRatio != rRatio { return lRatio > rRatio }
                return lhs.totalViews > rhs.totalViews
            }
        case .totalViews:
            derived.sorted { lhs, rhs in
                if lhs.totalViews != rhs.totalViews { return lhs.totalViews > rhs.totalViews }
                return lhs.videoCount > rhs.videoCount
            }
        default:
            derived.sorted { lhs, rhs in
                if lhs.bestOutlierMultiplier != rhs.bestOutlierMultiplier {
                    return lhs.bestOutlierMultiplier > rhs.bestOutlierMultiplier
                }
                if lhs.totalViews != rhs.totalViews { return lhs.totalViews > rhs.totalViews }
                return lhs.videoCount > rhs.videoCount
            }
        }
        return Array(sorted.prefix(10))
    }

    private var organicHashtags: [(tag: String, count: Int)] {
        let compactQuery = normalizedTerm
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
        var counts: [String: Int] = [:]
        for video in organicVideos {
            for tag in Set(video.hashtags) {
                if NichePost.adHashtags.contains(tag) || NichePost.genericHashtags.contains(tag) { continue }
                if !compactQuery.isEmpty && tag == compactQuery { continue }
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .map { (tag: $0.key, count: $0.value) }
    }

    private var savedSuggestions: [String] {
        let rows = library.nicheSuggestions.filter {
            $0.platform == platformFilter.platformKey && $0.query.caseInsensitiveCompare(term) == .orderedSame
        }
        return Array(NSOrderedSet(array: rows.map(\.suggestion))).compactMap { $0 as? String }
    }

    private var savedComments: [(handle: String, text: String, likes: Int?)] {
        scopedVideos.flatMap { video in
            (video.savedComments ?? []).map { (handle: video.handle, text: $0.text, likes: $0.likes) }
        }
        .sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
    }

    private var trackedCreatorCount: Int {
        let handles = Set(scopedVideos.map { $0.handle.lowercased() })
        return handles.filter {
            let state = library.trackingState(platform: platformFilter.platformKey, handle: $0)
            return state.content || state.ads
        }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    PlatformTrafficChartCard(
                        term: term,
                        allTermVideos: allTermVideos,
                        selectedPlatform: $platformFilter,
                        selectedYouTubeTab: $youtubeFormatTab,
                        onScrapePlatform: { targetPlatform in
                            onOpenNicheExplorer(term, targetPlatform)
                        }
                    )
                    if !platformVideos.isEmpty {
                        dashboardFilterBar
                    }
                    kpiRow
                    if scopedVideos.isEmpty && savedSuggestions.isEmpty {
                        ContentUnavailableView {
                            Label("No saved \(platformFilter.rawValue) research for \"\(term)\"", systemImage: "chart.bar.doc.horizontal")
                        } description: {
                            Text("Open Niche Explorer to scrape \(platformFilter.rawValue) for \"\(term)\", or switch platforms above.")
                        } actions: {
                            Button("Open in Niche Explorer", systemImage: "sparkles.rectangle.stack") {
                                onOpenNicheExplorer(term, platformFilter)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 32)
                    } else {
                        if !topBreakoutVideos.isEmpty {
                            topVideosCard
                        }
                        if scopedVideos.count >= 2 {
                            HookPatternBreakdownCard(
                                sliceLabel: activeSliceLabel,
                                videos: scopedVideos
                            )
                        }
                        if !topWinningCreators.isEmpty {
                            topCreatorsCard
                        }
                        if !adVideos.isEmpty {
                            adsHighlightCard
                        }
                        if !organicHashtags.isEmpty || !savedSuggestions.isEmpty {
                            tagsAndSuggestionsCard
                        }
                        if !savedComments.isEmpty {
                            vocCard
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: 1020, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .navigationTitle(term)
        .onAppear { selectBestPlatform() }
        .onChange(of: term) { _, _ in
            statusMessage = nil
            errorMessage = nil
            selectBestPlatform()
        }
        .sheet(item: $generatedBrief) { brief in
            CreativeBriefSheet(brief: brief)
        }
        .alert("Delete \"\(term)\"?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Dashboard & Media", role: .destructive) {
                onDelete()
            }
        } message: {
            Text("This permanently deletes all scraped suggestions, creators, videos, comments, and saved local media files for \"\(term)\". This cannot be undone.")
        }
    }

    private var headerBar: some View {
        let ttCount = allTermVideos.filter { $0.platform == "tiktok" }.count
        let ytCount = allTermVideos.filter { $0.platform == "youtube" }.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(isArchived ? "Archived Dashboard" : (isSavedNiche ? "Niche Dashboard" : "Research Dashboard")) · \(term)")
                        .font(.title2.bold())
                    Text("Best of what your \(platformFilter.rawValue) research revealed for this \(isSavedNiche ? "niche" : "search term")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                if !isArchived {
                    Button(
                        isSavedNiche ? "Kept as Niche" : "Keep as Niche",
                        systemImage: isSavedNiche ? "star.fill" : "star"
                    ) {
                        onToggleSavedNiche()
                    }
                    .buttonStyle(.bordered)
                    .tint(isSavedNiche ? .yellow : .accentColor)
                    .help(isSavedNiche ? "Click to move back to Search terms" : "Move from Search terms to the Niche section")

                    Button("Archive", systemImage: "archivebox") {
                        onArchive()
                    }
                    .buttonStyle(.bordered)
                    .help("Move this dashboard to Archive")
                } else {
                    Button("Restore", systemImage: "arrow.uturn.backward") {
                        onRestore()
                    }
                    .buttonStyle(.borderedProminent)
                    .help("Restore this dashboard back to Search terms")
                }

                Button("Delete", systemImage: "trash", role: .destructive) {
                    showDeleteConfirm = true
                }
                .buttonStyle(.bordered)
                .help("Permanently delete this dashboard and its saved media")
            }

            HStack(spacing: 10) {
                Text("Platform").font(.caption).foregroundStyle(.secondary)
                Picker("Platform", selection: $platformFilter) {
                    Text("TikTok (\(ttCount))").tag(NichePlatformFilter.tiktok)
                    Text("YouTube (\(ytCount))").tag(NichePlatformFilter.youtube)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Spacer()

                Button("Open in Niche Explorer", systemImage: "sparkles.rectangle.stack") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(.borderedProminent)

                Button("Open in Ad Explorer (\(adVideos.count))", systemImage: "megaphone") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(.bordered)

                if platformFilter == .youtube {
                    let longCount = platformVideos.filter { !$0.isYouTubeShort }.count
                    let shortCount = platformVideos.filter(\.isYouTubeShort).count
                    Menu {
                        Button("YouTube Long-Form Brief (\(longCount))") {
                            generateBrief(format: .longForm)
                        }
                        .disabled(longCount == 0)
                        Button("YouTube Shorts Brief (\(shortCount))") {
                            generateBrief(format: .shortForm)
                        }
                        .disabled(shortCount == 0)
                        Divider()
                        Button("Combined YouTube Brief (Shorts + Long-Form)") {
                            generateBrief(format: .mixed)
                        }
                        .disabled(platformVideos.isEmpty)
                    } label: {
                        Label("Generate Brief", systemImage: "doc.text.magnifyingglass")
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()
                    .disabled(platformVideos.isEmpty)
                } else {
                    Button("Generate Brief", systemImage: "doc.text.magnifyingglass") {
                        generateBrief(format: .shortForm)
                    }
                    .buttonStyle(.bordered)
                    .disabled(platformVideos.isEmpty)
                }
            }

            if statusMessage != nil || errorMessage != nil {
                HStack(spacing: 10) {
                    if let statusMessage {
                        Text(statusMessage).font(.caption).foregroundStyle(.green)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        }
        .padding(14)
    }

    private var unresolvedYouTubeVideos: [Video] {
        platformVideos.filter {
            let h = $0.handle.lowercased()
            return h == "youtube_shorts" || h == "youtube_creator"
        }
    }

    private var handlesMissingFollowers: [String] {
        let key = platformFilter.platformKey
        let uniqueHandles = Set(scopedVideos.map { $0.handle.lowercased() })
        return uniqueHandles.filter {
            $0 != "youtube_shorts" && $0 != "youtube_creator" && $0 != "unknown"
                && library.followerCount(platform: key, handle: $0) == nil
        }.sorted()
    }

    private var dashboardFilterBar: some View {
        let unresolved = platformFilter == .youtube ? unresolvedYouTubeVideos : []
        let missingFollowers = handlesMissingFollowers
        let datedCount = formatScopedVideos.filter { $0.publishedAt != nil }.count
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if platformFilter == .youtube {
                    Picker("YouTube Format", selection: $youtubeFormatTab) {
                        Text("Short-Form (\(youtubeShortVideos.count))").tag(YouTubeFormatTab.shorts)
                        Text("Long-Form (\(youtubeLongVideos.count))").tag(YouTubeFormatTab.longForm)
                        Text("All YouTube (\(platformVideos.count))").tag(YouTubeFormatTab.all)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 5) {
                    Text("Recency").font(.caption).foregroundStyle(.secondary)
                    Picker("Recency", selection: $recencyFilter) {
                        ForEach(DashboardRecencyFilter.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .controlSize(.small)
                    .fixedSize(horizontal: true, vertical: false)
                }

                HStack(spacing: 5) {
                    Text("Sort").font(.caption).foregroundStyle(.secondary)
                    Picker("Sort", selection: $videoSort) {
                        ForEach(DashboardVideoSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 132)
                }

                Spacer()

                if !missingFollowers.isEmpty {
                    Button {
                        fetchFollowers(missingFollowers)
                    } label: {
                        if fetchingFollowers {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Fetching…")
                            }
                        } else {
                            Label("Fetch followers (\(missingFollowers.count))", systemImage: "bolt.circle")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(fetchingFollowers || resolvingCreators)
                    .help("Fetch subscriber/follower counts to score Views ÷ Followers (Punching Above Weight)")
                }

                if !unresolved.isEmpty {
                    Button {
                        resolveCreators(unresolved)
                    } label: {
                        if resolvingCreators {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Resolving creators…")
                            }
                        } else {
                            Label("Resolve \(unresolved.count) creator\(unresolved.count == 1 ? "" : "s")", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(resolvingCreators)
                    .help("Look up the real YouTube @handles for Shorts saved as @youtube_shorts")
                }
            }

            if recencyFilter != .allTime && scopedVideos.isEmpty {
                Text("No videos with publish timestamps in the last \(recencyFilter.rawValue) (\(datedCount) of \(formatScopedVideos.count) have publish dates). Switch to All time or re-scrape.")
                    .font(.caption2)
                    .foregroundStyle(.orange)
            } else if platformFilter == .youtube {
                Text(youtubeFormatTab == .all
                    ? "Combined YouTube view — switch to Short-Form or Long-Form for separate medians & breakouts"
                    : "Peer median & breakout outliers computed strictly within \(activeSliceLabel)\(recencyFilter == .allTime ? "" : " (\(recencyFilter.rawValue))")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var kpiRow: some View {
        let views = scopedVideos.compactMap(\.views).sorted()
        let medianViews = views.isEmpty ? nil : views[views.count / 2]
        let topViews = views.last
        let rates = organicVideos.compactMap(\.likeRate).sorted()
        let medianRate = rates.isEmpty ? nil : rates[rates.count / 2]

        return HStack(spacing: 12) {
            kpiCard(
                title: platformFilter == .youtube ? "\(activeSliceLabel) Saved" : "Videos Saved",
                value: "\(scopedVideos.count)",
                subtitle: "\(organicVideos.count) organic · \(adVideos.count) ads",
                icon: "film.stack",
                tint: .blue
            )
            kpiCard(
                title: "Breakout Outliers",
                value: "\(outliers.count)",
                subtitle: outliers.isEmpty ? "Need ≥5 peers with metrics" : "≥1.8× \(activeSliceLabel) median",
                icon: "flame.fill",
                tint: .purple
            )
            kpiCard(
                title: "Top / Median Views",
                value: topViews.map { $0.formatted(.number.notation(.compactName)) } ?? "—",
                subtitle: medianViews.map { "Med \($0.formatted(.number.notation(.compactName)))\(medianRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))% like" } ?? "")" } ?? "No view counts yet",
                icon: "play.fill",
                tint: .orange
            )
            kpiCard(
                title: "Tracked Creators",
                value: "\(trackedCreatorCount)",
                subtitle: "of \(Set(scopedVideos.map { $0.handle.lowercased() }).count) in \(activeSliceLabel)",
                icon: "person.2.fill",
                tint: .green
            )
        }
    }

    private var topVideosCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    platformFilter == .youtube
                        ? "Best Performing & Breakout Videos · \(activeSliceLabel)"
                        : "Best Performing & Breakout Videos",
                    systemImage: "flame.fill"
                )
                .font(.headline)
                .foregroundStyle(.purple)
                Spacer()
                Button("Explore all \(scopedVideos.count) in Niche Explorer →") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if let note = sortAvailabilityNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(note.contains("0 of") || note.contains("No ") ? .orange : .secondary)
            }

            ForEach(Array(topBreakoutVideos.enumerated()), id: \.element.id) { idx, video in
                let outlier = outliers[video.id]
                let tracking = library.trackingState(platform: video.platform, handle: video.handle)
                HStack(alignment: .center, spacing: 10) {
                    Text("#\(idx + 1)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("@\(video.handle)").font(.callout.weight(.semibold))
                            if platformFilter == .youtube && youtubeFormatTab == .all {
                                pill(video.isYouTubeShort ? "Short" : "Long-Form", color: video.isYouTubeShort ? .pink : .red)
                            }
                            if let best = outlier?.best {
                                Label(best.badgeText, systemImage: "flame.fill")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.purple.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.purple)
                                    .help(outlier?.signals.map(\.detailText).joined(separator: "\n") ?? best.detailText)
                            }
                            if video.isLikelyAd {
                                pill("Sponsored / Ad", color: .orange)
                            }
                            if let paw = library.punchAboveWeight(views: video.views, platform: video.platform, handle: video.handle) {
                                if paw.ratio >= Library.punchAboveWeightThreshold {
                                    Label("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))× fol", systemImage: "bolt.fill")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.yellow.opacity(0.22), in: Capsule())
                                        .foregroundStyle(.orange)
                                        .help("Punching Above Weight: \((video.views ?? 0).formatted(.number.notation(.compactName))) views ÷ \(paw.followers.formatted(.number.notation(.compactName))) \(video.platform == "youtube" ? "subscribers" : "followers") = \(paw.ratio.formatted(.number.precision(.fractionLength(1))))×")
                                } else {
                                    pill("\(paw.followers.formatted(.number.notation(.compactName))) \(video.platform == "youtube" ? "subs" : "fol")", color: .secondary)
                                }
                            }
                            if let views = video.views {
                                pill("\(views.formatted(.number.notation(.compactName))) views", color: .secondary)
                            }
                            if let vpd = effectiveViewsPerDay(for: video) {
                                pill("\(Int(vpd.rounded()).formatted(.number.notation(.compactName)))/day", color: .teal)
                            }
                            if let age = compactAgeText(for: video) {
                                pill(age, color: .secondary)
                            }
                            if let rate = video.likeRate {
                                pill("\((rate * 100).formatted(.number.precision(.fractionLength(1))))% like", color: .green)
                            }
                        }
                        Text(video.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                        updateTracking(handle: video.handle, platform: video.platform, content: content, ads: ads)
                    }
                    let urlStr = video.platform == "youtube"
                        ? (video.isYouTubeShort ? "https://www.youtube.com/shorts/\(video.postId)" : "https://www.youtube.com/watch?v=\(video.postId)")
                        : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
                    if let url = URL(string: urlStr) {
                        Link("Open", destination: url).font(.caption)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var topCreatorsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(
                    platformFilter == .youtube
                        ? "Top Creators Winning This Topic · \(activeSliceLabel)"
                        : "Top Creators Winning This Topic",
                    systemImage: "person.2.fill"
                )
                .font(.headline)
                Spacer()
                Button("Compare with Platform Search in Niche Explorer →") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            ForEach(Array(topWinningCreators.enumerated()), id: \.element.id) { idx, creator in
                let tracking = library.trackingState(platform: creator.platform, handle: creator.handle)
                HStack(spacing: 10) {
                    Text("#\(idx + 1)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    Text("@\(creator.handle)").font(.callout.weight(.semibold))
                    if let fol = library.followerCount(platform: creator.platform, handle: creator.handle) {
                        pill("\(fol.formatted(.number.notation(.compactName))) \(creator.platform == "youtube" ? "subs" : "fol")", color: .secondary)
                    }
                    if let paw = library.punchAboveWeight(views: creator.bestViews, platform: creator.platform, handle: creator.handle),
                       paw.ratio >= Library.punchAboveWeightThreshold {
                        Label("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))× fol", systemImage: "bolt.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.yellow.opacity(0.22), in: Capsule())
                            .foregroundStyle(.orange)
                            .help("Punching Above Weight: best video \((creator.bestViews ?? 0).formatted(.number.notation(.compactName))) views ÷ \(paw.followers.formatted(.number.notation(.compactName))) \(creator.platform == "youtube" ? "subscribers" : "followers") = \(paw.ratio.formatted(.number.precision(.fractionLength(1))))×")
                    }
                    pill("\(creator.videoCount) video\(creator.videoCount == 1 ? "" : "s") · \(creator.totalViews.formatted(.number.notation(.compactName))) views", color: .secondary)
                    if let best = creator.bestOutlierSignal {
                        Label(best.badgeText, systemImage: "flame.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.purple.opacity(0.18), in: Capsule())
                            .foregroundStyle(.purple)
                            .help(creator.outlierDetailTooltip ?? best.detailText)
                    }
                    if creator.sponsoredCount > 0 {
                        pill("\(creator.sponsoredCount) sponsored", color: .orange)
                    }
                    Spacer()
                    let profileBase = creator.platform == "youtube" ? "https://www.youtube.com/@" : "https://www.tiktok.com/@"
                    if let url = URL(string: "\(profileBase)\(creator.handle)") {
                        Link("Profile", destination: url).font(.caption)
                    }
                    CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                        updateTracking(handle: creator.handle, platform: creator.platform, content: content, ads: ads)
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var adsHighlightCard: some View {
        let topAds = Array(adVideos.sorted { ($0.viewsPerDay ?? Double($0.views ?? -1)) > ($1.viewsPerDay ?? Double($1.views ?? -1)) }.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Top Ads & Sponsored Creatives (\(adVideos.count))", systemImage: "megaphone")
                    .font(.headline)
                    .foregroundStyle(.orange)
                Spacer()
                Button("Open in Ad Explorer →") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            ForEach(topAds) { ad in
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("@\(ad.handle)").font(.callout.weight(.semibold))
                            if let brand = ad.brand { pill(brand, color: .blue) }
                            if let format = ad.creativeFormat { pill(format, color: .secondary) }
                            if let hook = ad.hookType { pill(hook, color: .purple) }
                            if let velocity = ad.viewsPerDay {
                                pill("\(Int(velocity.rounded()).formatted(.number.notation(.compactName)))/day", color: .green)
                            }
                            if let days = ad.daysActive, days > 0 {
                                pill("\(days)d active", color: .secondary)
                            }
                        }
                        Text(ad.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    if let views = ad.views {
                        Text("\(views.formatted(.number.notation(.compactName))) views")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var tagsAndSuggestionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Organic Hashtags & Adjacent Searches", systemImage: "number")
                .font(.headline)

            if !organicHashtags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(organicHashtags, id: \.tag) { item in
                            Button {
                                onOpenNicheExplorer(item.tag, platformFilter)
                            } label: {
                                Text("#\(item.tag) · \(item.count)")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }

            if !savedSuggestions.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("Suggested:").font(.caption).foregroundStyle(.secondary)
                        ForEach(savedSuggestions.prefix(10), id: \.self) { sug in
                            Button {
                                onOpenNicheExplorer(sug, platformFilter)
                            } label: {
                                Label(sug, systemImage: "magnifyingglass").font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private var vocCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Voice-of-Customer Highlights (\(savedComments.count) comments)", systemImage: "text.bubble")
                    .font(.headline)
                Spacer()
                Button("Mine more in Ad Explorer →") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            ForEach(Array(savedComments.prefix(5).enumerated()), id: \.offset) { _, comment in
                HStack(alignment: .top, spacing: 6) {
                    Text("“\(comment.text)”").font(.caption)
                    Spacer()
                    Text("on @\(comment.handle)").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func kpiCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(tint)
            Text(value)
                .font(.title2.monospacedDigit().bold())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func pill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private func selectBestPlatform() {
        let ttCount = allTermVideos.filter { $0.platform == "tiktok" }.count
            + library.nicheSuggestions.filter { $0.platform == "tiktok" && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        let ytCount = allTermVideos.filter { $0.platform == "youtube" }.count
            + library.nicheSuggestions.filter { $0.platform == "youtube" && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        if ytCount > 0 && ttCount == 0 {
            platformFilter = .youtube
        } else if ttCount > 0 && ytCount == 0 {
            platformFilter = .tiktok
        }
    }

    private func fetchFollowers(_ handles: [String]) {
        guard !handles.isEmpty, !fetchingFollowers else { return }
        fetchingFollowers = true
        statusMessage = nil
        errorMessage = nil
        let platformKey = platformFilter.platformKey
        Task {
            defer { fetchingFollowers = false }
            do {
                let saved = try await onFetchFollowers(platformKey, handles)
                if saved > 0 {
                    statusMessage = "Saved follower/subscriber counts for \(saved) creator(s)."
                } else {
                    errorMessage = "Could not fetch follower counts for these creators right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resolveCreators(_ videos: [Video]) {
        guard !videos.isEmpty, !resolvingCreators else { return }
        resolvingCreators = true
        statusMessage = nil
        errorMessage = nil
        Task {
            defer { resolvingCreators = false }
            do {
                let updated = try await onResolveYouTubeCreators(videos, term)
                if updated > 0 {
                    statusMessage = "Resolved real YouTube creator handles for \(updated) video(s)."
                } else {
                    errorMessage = "Could not resolve creator handles from YouTube right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updateTracking(handle: String, platform: String, content: Bool, ads: Bool) {
        statusMessage = nil
        errorMessage = nil
        Task {
            do {
                try await onSetTracking(handle, platform, content, ads)
                let label: String = switch (content, ads) {
                case (true, true): "Content + Ads"
                case (true, false): "Content"
                case (false, true): "Ads"
                case (false, false): ""
                }
                statusMessage = label.isEmpty ? "Stopped tracking @\(handle)." : "Tracking @\(handle) for \(label)."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func rankedVideos(_ videos: [Video], outliers map: [String: PostOutlierSummary]) -> [Video] {
        videos.sorted { lhs, rhs in
            let lMult = map[lhs.id]?.maxMultiplier ?? 0
            let rMult = map[rhs.id]?.maxMultiplier ?? 0
            if lMult != rMult { return lMult > rMult }
            return (lhs.views ?? -1) > (rhs.views ?? -1)
        }
    }

    private func generateBrief(format: BriefFormat = .shortForm) {
        let map = outliers
        let source: [Video]
        let effectiveFormat: BriefFormat
        if platformFilter == .youtube {
            let longVideos = rankedVideos(platformVideos.filter { !$0.isYouTubeShort }, outliers: map)
            let shortVideos = rankedVideos(platformVideos.filter(\.isYouTubeShort), outliers: map)
            switch format {
            case .longForm:
                source = Array(longVideos.prefix(5))
                effectiveFormat = .longForm
            case .shortForm:
                source = Array(shortVideos.prefix(5))
                effectiveFormat = .shortForm
            case .mixed:
                source = Array(longVideos.prefix(3)) + Array(shortVideos.prefix(3))
                effectiveFormat = (!longVideos.isEmpty && !shortVideos.isEmpty) ? .mixed : (longVideos.isEmpty ? .shortForm : .longForm)
            }
        } else {
            source = topBreakoutVideos.isEmpty ? Array(allTermVideos.prefix(5)) : Array(topBreakoutVideos.prefix(5))
            effectiveFormat = .shortForm
        }
        guard !source.isEmpty else {
            errorMessage = "No matching \(format.rawValue) videos saved for \"\(term)\" yet."
            return
        }
        errorMessage = nil
        let refs = source.map { video in
            let url = video.platform == "youtube"
                ? (video.isYouTubeShort ? "https://www.youtube.com/shorts/\(video.postId)" : "https://www.youtube.com/watch?v=\(video.postId)")
                : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
            let formatTag: String? = video.creativeFormat ?? video.parsedDeconstruction?.creativeFormat ?? (
                video.platform == "youtube" ? (video.isYouTubeShort ? "YouTube Short" : "YouTube Long-Form") : nil
            )
            return BriefReferenceItem(
                id: video.id,
                platformLabel: video.platformLabel,
                handle: video.handle,
                title: video.name,
                url: url,
                views: video.views,
                likes: video.likes,
                hookType: video.hookType ?? video.parsedDeconstruction?.hookType,
                creativeFormat: formatTag,
                cta: video.ctaText ?? video.parsedDeconstruction?.cta,
                outlierNote: map[video.id]?.best?.badgeText,
                sampleComments: (video.savedComments ?? []).map(\.text)
            )
        }
        generatedBrief = CreativeBriefGenerator.instantBrief(
            topic: term,
            platform: platformFilter.rawValue,
            format: effectiveFormat,
            items: refs
        )
    }
}

struct ArchivedDashboardsView: View {
    let archivedTerms: [String]
    let library: Library
    let onOpen: (String) -> Void
    let onRestore: (String) -> Void
    let onDelete: (String) -> Void

    @State private var termPendingDelete: String?

    private func counts(for term: String) -> (tiktok: Int, youtube: Int) {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching = library.videos.filter { video in
            let inTopic = video.topic?.lowercased().contains(q) == true
            let inTitle = video.title?.lowercased().contains(q) == true
            let inTags = video.hashtags.contains { $0.contains(q) }
            return inTopic || inTitle || inTags
        }
        return (
            matching.filter { $0.platform == "tiktok" }.count,
            matching.filter { $0.platform == "youtube" }.count
        )
    }

    var body: some View {
        Group {
            if archivedTerms.isEmpty {
                ContentUnavailableView {
                    Label("No Archived Dashboards", systemImage: "archivebox")
                } description: {
                    Text("Click Archive on any Search Term or Niche Research Dashboard to move it here. You can restore or permanently delete archived dashboards at any time.")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Archived Research Dashboards")
                            .font(.title2.bold())
                        Text("Restore a dashboard to move it back under Search terms, or permanently delete it along with its saved media.")
                            .font(.callout)
                            .foregroundStyle(.secondary)

                        ForEach(archivedTerms, id: \.self) { term in
                            let stat = counts(for: term)
                            HStack(spacing: 12) {
                                Image(systemName: "archivebox.fill")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(term).font(.headline)
                                    Text("TikTok: \(stat.tiktok) video(s) · YouTube: \(stat.youtube) video(s)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("View") { onOpen(term) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                Button("Restore", systemImage: "arrow.uturn.backward") {
                                    onRestore(term)
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    termPendingDelete = term
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .frame(maxWidth: 840, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .navigationTitle("Archive")
        .alert(
            "Delete \"\(termPendingDelete ?? "")\"?",
            isPresented: Binding(get: { termPendingDelete != nil }, set: { if !$0 { termPendingDelete = nil } })
        ) {
            Button("Cancel", role: .cancel) { termPendingDelete = nil }
            Button("Delete Dashboard & Media", role: .destructive) {
                if let term = termPendingDelete {
                    termPendingDelete = nil
                    onDelete(term)
                }
            }
        } message: {
            Text("This permanently deletes all scraped suggestions, creators, videos, comments, and saved local media files for \"\(termPendingDelete ?? "")\". This cannot be undone.")
        }
    }
}
