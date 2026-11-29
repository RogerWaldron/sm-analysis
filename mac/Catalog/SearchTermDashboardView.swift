import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum SavedNicheStore {
    private static let key = "SMAnalysis.savedNiches"

    static func load(defaults: UserDefaults = .standard) -> Set<String> {
        let arr = defaults.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ niches: Set<String>, defaults: UserDefaults = .standard) {
        defaults.set(Array(niches).sorted(), forKey: key)
    }
}

enum ArchivedTopicStore {
    private static let key = "SMAnalysis.archivedTopics"

    static func load(defaults: UserDefaults = .standard) -> Set<String> {
        let arr = defaults.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ topics: Set<String>, defaults: UserDefaults = .standard) {
        defaults.set(Array(topics).sorted(), forKey: key)
    }
}

enum YouTubeFormatTab: String, CaseIterable, Identifiable {
    case shorts = "Short-Form"
    case longForm = "Long-Form"
    case all = "All YouTube"

    var id: String { rawValue }
}

enum DashboardRecencyFilter: String, CaseIterable, Identifiable {
    case allTime = "All"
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
    case windowRank = "Rank (#1–50)"
    case outlier = "Outlier"
    case rising = "Rising (+Views)"
    case viewsPerDay = "Views / Day"
    case punchAboveWeight = "Views ÷ Followers"
    case newest = "Newest"
    case totalViews = "Total Views"

    var id: String { rawValue }
}

struct SearchTermDashboardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let term: String
    let isSavedNiche: Bool
    let isArchived: Bool
    let library: Library
    let onToggleSavedNiche: () -> Void
    let onArchive: () -> Void
    let onRestore: () -> Void
    let onDelete: () -> Void
    let onOpenNicheExplorer: (String, Platform) -> Void
    let onOpenAdExplorer: (String, Platform) -> Void
    let onSetTracking: (CreatorHandle, Platform, Bool, Bool) async throws -> Void
    let onResolveYouTubeCreators: ([Video], String) async throws -> Int
    let onFetchFollowers: (Platform, [CreatorHandle]) async throws -> Int
    let onDownloadVideo: (Video) async throws -> String
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    var onAddOpportunityKeyword: ((String, OpportunityCategory, String) async throws -> Void)? = nil
    var onRemoveOpportunityKeyword: ((String, OpportunityCategory, String) async throws -> Void)? = nil
    var onSyncStats: (([Video], String) async throws -> (videosUpdated: Int, followersUpdated: Int))? = nil
    var onToggleFavorite: ((Video, Bool) async throws -> Void)? = nil

    @State private var platformFilter: Platform = .tiktok
    @State private var youtubeFormatTab: YouTubeFormatTab = .longForm
    @State private var recencyFilter: DashboardRecencyFilter = .allTime
    @State private var videoSort: DashboardVideoSort = .outlier
    @State private var favoritesOnly = false
    @State private var generatedBrief: CreativeBrief?
    @State private var generatingBrief = false
    @State private var resolvingCreators = false
    @State private var fetchingFollowers = false
    @State private var syncingStats = false
    @State private var scrapingTopComments = false
    @State private var deconstructionRunner = BatchDeconstructionRunner()
    @State private var selectedOpportunityTab: OpportunityCategory = .frustration
    @State private var selectedMentionEntity: String? = nil
    @State private var showCustomTriggers = false
    @State private var newTriggerCategory: OpportunityCategory = .frustration
    @State private var newTriggerPhrase = ""
    @State private var copiedOpportunityID: String? = nil
    @State private var overflowHovered = false
    @State private var showDeleteConfirm = false
    @State private var inspectingVideo: Video?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var dataScope: SessionDataScope = .anonymous

    private var normalizedTerm: String {
        AnalyticsCore.normalizedTerm(term)
    }

    private var rawTermVideos: [Video] {
        library.videos.filter { video in
            video.matchesInAnySession { AnalyticsCore.video($0, matchesTerm: term) }
        }
    }

    private var allTermVideos: [Video] {
        library.videos.compactMap { $0.projected(in: dataScope) }
            .filter { AnalyticsCore.video($0, matchesTerm: term) }
    }

    private var platformVideos: [Video] {
        allTermVideos.filter { $0.platform == platformFilter }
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

    private var activeRankingWindow: RankingWindow? {
        switch platformFilter {
        case .tiktok: .tiktok
        case .youtube:
            switch youtubeFormatTab {
            case .shorts: .youtubeShorts
            case .longForm: .youtubeLong
            case .all: nil
            }
        }
    }

    private var windowSplit: WindowPartition {
        let formatScoped = formatScopedVideos
        if let win = activeRankingWindow {
            return library.windowPartition(forTerm: term, window: win, videos: formatScoped, scope: dataScope)
        }
        let shorts = library.windowPartition(forTerm: term, window: .youtubeShorts, videos: formatScoped, scope: dataScope)
        let long = library.windowPartition(forTerm: term, window: .youtubeLong, videos: formatScoped, scope: dataScope)
        return WindowPartition(
            visibleTop50: Array((shorts.visibleTop50 + long.visibleTop50).uniqued(by: \.postKey).prefix(RankingWindow.visibleLimit)),
            hiddenTop100Count: shorts.hiddenTop100Count + long.hiddenTop100Count,
            droppedFavorites: (shorts.droppedFavorites + long.droppedFavorites).uniqued(by: \.postKey)
        )
    }

    private var scopedVideos: [Video] {
        let now = Date()
        let split = windowSplit
        let baseVideos: [Video] = if favoritesOnly {
            (split.visibleTop50 + split.droppedFavorites).filter(\.favorite).uniqued(by: \.postKey)
        } else {
            split.visibleTop50
        }
        return baseVideos.filter {
            AnalyticsCore.isWithinRecency($0.publishedAt, maxAgeSeconds: recencyFilter.maxAgeSeconds, now: now)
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

    private var outliers: [PostKey: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: scopedVideos.map {
            OutlierMetricItem(id: $0.postKey, metrics: $0.metrics)
        })
    }

    private func effectiveViewsPerDay(for video: Video, now: Date = Date()) -> Double? {
        AnalyticsCore.effectiveViewsPerDay(for: video, now: now)
    }

    private func compactAgeText(for video: Video, now: Date = Date()) -> String? {
        AnalyticsCore.compactAgeText(for: video.publishedAt, now: now)
    }

    private var sortAvailabilityNote: String? {
        switch videoSort {
        case .windowRank:
            return nil
        case .outlier:
            return outliers.isEmpty ? "Need ≥5 peers with metrics for outliers — showing Total Views." : nil
        case .rising:
            let count = scopedVideos.filter { ($0.viewsDelta ?? 0) > 0 }.count
            return count == 0
                ? "No multi-snapshot growth recorded yet — run Refresh All on another day to track +views momentum."
                : "Momentum delta available for \(count)/\(scopedVideos.count) videos."
        case .viewsPerDay:
            let count = scopedVideos.filter { effectiveViewsPerDay(for: $0) != nil }.count
            return count == 0
                ? "0/\(scopedVideos.count) videos have publish timestamps — falling back to Total Views."
                : "Velocity data available for \(count)/\(scopedVideos.count) videos."
        case .punchAboveWeight:
            let count = scopedVideos.filter { library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle) != nil }.count
            return count == 0
                ? "No follower counts saved — click Fetch followers to score Views ÷ Followers."
                : "Follower ratio available for \(count)/\(scopedVideos.count) videos."
        case .newest:
            let count = scopedVideos.filter { $0.publishedAt != nil }.count
            return count == 0 ? "No publish dates recorded — ordered by scrape date." : nil
        case .totalViews:
            return nil
        }
    }

    private var topBreakoutVideos: [Video] {
        let map = outliers
        let sorted: [Video]
        switch videoSort {
        case .windowRank:
            let targetWin = activeRankingWindow
            sorted = scopedVideos.sorted { lhs, rhs in
                let lw = targetWin ?? lhs.rankingWindow
                let rw = targetWin ?? rhs.rankingWindow
                let lRank = lhs.membership(forTerm: term, window: lw)?.currentRank
                let rRank = rhs.membership(forTerm: term, window: rw)?.currentRank
                switch (lRank, rRank) {
                case let (l?, r?): if l != r { return l < r }
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): break
                }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .outlier:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lMult = map[lhs.id]?.maxMultiplier ?? 0
                let rMult = map[rhs.id]?.maxMultiplier ?? 0
                if lMult != rMult { return lMult > rMult }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .rising:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lDelta = lhs.viewsDelta ?? -1
                let rDelta = rhs.viewsDelta ?? -1
                if lDelta != rDelta { return lDelta > rDelta }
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
        return Array(sorted.prefix(RankingWindow.visibleLimit))
    }

    private var topWinningCreators: [DerivedTopicCreator] {
        let derived = AnalyticsCore.deriveTopicCreators(
            from: scopedVideos.map {
                CreatorAggregationInput(
                    platform: $0.platform,
                    handle: $0.handle,
                    postKey: $0.postKey,
                    metrics: $0.metrics,
                    isLikelyAd: $0.isLikelyAd
                )
            },
            postOutliers: outliers,
            fallbackPlatform: platformFilter
        )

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
            derived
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
            $0.platform == platformFilter
                && $0.query.caseInsensitiveCompare(term) == .orderedSame
                && dataScope.matches($0.session)
        }
        let unique = rows.map(\.suggestion).uniqued()
        return unique.filter { SwissLanguageFilter.isEnglishSuggestion($0) }
    }

    private var savedComments: [(handle: CreatorHandle, text: String, likes: Int?)] {
        topBreakoutVideos.flatMap { video in
            video.usableComments.map { (handle: video.handle, text: $0.text, likes: $0.likes) }
        }
        .sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
    }

    private var customKeywordsForTerm: [CustomOpportunityKeyword] {
        library.customKeywords(forTerm: term)
    }

    private var opportunityReport: OpportunityAnalysisReport {
        CommentOpportunityAnalyzer.analyze(
            videos: topBreakoutVideos,
            customKeywords: customKeywordsForTerm
        )
    }

    private var trackedCreatorCount: Int {
        let handles = Set(scopedVideos.map(\.handle))
        return handles.filter {
            let state = library.trackingState(platform: platformFilter, handle: $0)
            return state.content || state.ads
        }.count
    }

    var body: some View {
        let assignedNames = Platform.allCases.compactMap {
            ResearchSessionStore.resolveProfile(forPlatform: $0, term: term, fallbackToActive: false).profile?.name
        }
        VStack(alignment: .leading, spacing: 0) {
            DataSourceBanner(
                scope: $dataScope,
                videos: rawTermVideos,
                assignedAccountNames: assignedNames,
                includeAllAccountsOption: true
            )
            SwissHairline()
            headerBar
            SwissHairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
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
                        VStack(alignment: .leading, spacing: 10) {
                            SwissKicker("NO DATA")
                            Text("No saved \(platformFilter.rawValue) research for \"\(term)\"")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(SwissColor.ink)
                            Text("Scrape \(platformFilter.rawValue) in Niche Explorer or switch platforms above.")
                                .font(SwissFont.body)
                                .foregroundStyle(SwissColor.inkSecondary)
                            Button("Open in Niche Explorer") {
                                onOpenNicheExplorer(term, platformFilter)
                            }
                            .buttonStyle(SwissPrimaryButtonStyle())
                            .padding(.top, 4)
                        }
                        .padding(.vertical, 28)
                    } else {
                        if !topBreakoutVideos.isEmpty {
                            topVideosSection
                        }
                        if scopedVideos.count >= 2 {
                            HookPatternBreakdownCard(
                                sliceLabel: activeSliceLabel,
                                videos: scopedVideos
                            )
                        }
                        if !topWinningCreators.isEmpty {
                            topCreatorsSection
                        }
                        if !adVideos.isEmpty {
                            adsHighlightSection
                        }
                        if !organicHashtags.isEmpty || !savedSuggestions.isEmpty {
                            tagsAndSuggestionsSection
                        }
                        if !topBreakoutVideos.isEmpty {
                            vocSection
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background(SwissColor.canvas)
            .onAppear {
                dataScope = SessionDataScope.preferredScope(term: term, videos: rawTermVideos, allowAllAccounts: true)
            }
            .onChange(of: term) { _, newTerm in
                dataScope = SessionDataScope.preferredScope(term: newTerm, videos: rawTermVideos, allowAllAccounts: true)
            }
            .onReceive(NotificationCenter.default.publisher(for: ResearchSessionStore.didChangeNotification)) { _ in
                dataScope = SessionDataScope.preferredScope(term: term, videos: rawTermVideos, allowAllAccounts: true)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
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
        .sheet(item: $inspectingVideo) { initialVideo in
            let video = library.videos.first(where: { $0.postKey == initialVideo.postKey }) ?? initialVideo
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            SwissKicker("\(video.platformLabel) · @\(video.handle)")
                            Text(video.name)
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(SwissColor.ink)
                        }
                        Spacer()
                        if let onToggleFavorite {
                            Button {
                                let nextFav = !video.favorite
                                Task {
                                    do {
                                        try await onToggleFavorite(video, nextFav)
                                    } catch {
                                        errorMessage = error.localizedDescription
                                    }
                                }
                            } label: {
                                Label(video.favorite ? "Favorited" : "Favorite", systemImage: video.favorite ? "star.fill" : "star")
                            }
                            .buttonStyle(SwissOutlineButtonStyle(active: video.favorite, compact: true))
                            .help(video.favorite ? "Keep permanently even if it drops out of Top 100" : "Favorite to preserve in DB if dropped from Top 100")
                        }
                        Button("Close") { inspectingVideo = nil }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                    SwissHairline(strong: true)
                    if video.downloaded, let path = video.moviePath {
                        InlineVideoPreview(moviePath: path)
                    }
                    SwissKPIStrip(items: [
                        SwissKPIItem(label: "Views", value: video.views.map { SwissNumber.compact($0) } ?? "—", detail: video.viewsDelta.flatMap { $0 > 0 ? "+\(SwissNumber.compact($0)) delta" : nil } ?? "Total"),
                        SwissKPIItem(label: "Likes", value: video.likes.map { SwissNumber.compact($0) } ?? "—", detail: video.likeRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))% rate" } ?? "—"),
                        SwissKPIItem(label: "Comments", value: video.comments.map { SwissNumber.compact($0) } ?? "—", detail: "\(video.usableComments.count) mined"),
                        SwissKPIItem(label: "Shares", value: video.shares.map { SwissNumber.compact($0) } ?? "—", detail: video.isLikelyAd ? "Ad / Sponsored" : "Organic"),
                        SwissKPIItem(
                            label: "Weighted Eng.",
                            value: video.metrics.weightedEngagementRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? "—",
                            detail: video.metrics.engagementRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))% std" } ?? "1×L 3×C 5×S"
                        ),
                    ])
                    VideoRankHistoryCard(video: video, term: term, window: activeRankingWindow ?? video.rankingWindow)
                    SwissHairline()
                    VideoSnapshotTimelineCard(video: video)
                    SwissHairline()
                    VideoCreativeToolsSection(
                        video: video,
                        onDownloadVideo: onDownloadVideo,
                        onTagVideo: onTagVideo,
                        onSaveComments: onSaveComments
                    )
                    if !video.hashtags.isEmpty {
                        SwissHairline()
                        Text(video.hashtags.map { "#\($0)" }.joined(separator: " "))
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
                .padding(22)
            }
            .frame(minWidth: 500, idealWidth: 580, minHeight: 420, idealHeight: 580)
            .background(SwissColor.surface)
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
        let ttCount = allTermVideos.filter { $0.platform == .tiktok }.count
        let ytCount = allTermVideos.filter { $0.platform == .youtube }.count
        let kickerText = isArchived ? "Archived Dashboard" : (isSavedNiche ? "Niche Dashboard" : "Research Dashboard")

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker(kickerText, color: isSavedNiche ? SwissColor.accent : SwissColor.inkSecondary)
                    Text(term)
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                }

                Spacer()

                HStack(spacing: 8) {
                    SessionAssignmentMenu(platform: .tiktok, target: .topic(term))
                    SessionAssignmentMenu(platform: .youtube, target: .topic(term))

                    if !isArchived {
                        Button {
                            onToggleSavedNiche()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSavedNiche ? "star.fill" : "star")
                                    .font(.system(size: 11))
                                Text(isSavedNiche ? "Kept" : "Keep Niche")
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: isSavedNiche))
                        .help(isSavedNiche ? "Move back to Search terms" : "Promote to Niche section")
                    } else {
                        Button("Restore") { onRestore() }
                            .buttonStyle(SwissPrimaryButtonStyle())
                    }

                    briefActionControl

                    Button("Explore") {
                        onOpenNicheExplorer(term, platformFilter)
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .help("Open \"\(term)\" in Niche Explorer")

                    Menu {
                        Button("Open in Ad Explorer (\(adVideos.count))") {
                            onOpenAdExplorer(term, platformFilter)
                        }
                        Button("Export Report (.md)…") {
                            let md = ResearchExporter.nicheReportMarkdown(
                                term: term,
                                platform: platformFilter,
                                sliceLabel: activeSliceLabel,
                                scopedVideos: scopedVideos,
                                topVideos: topBreakoutVideos,
                                outliers: outliers,
                                hashtags: organicHashtags,
                                comments: savedComments
                            )
                            let slug = term.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
                            if let name = ResearchExporter.saveText(md, defaultFilename: "\(slug.isEmpty ? "niche" : slug)-report.md", fileType: .plainText) {
                                statusMessage = "Exported \(name)."
                            }
                        }
                        if !isArchived {
                            Button("Archive Dashboard") { onArchive() }
                        }
                        Divider()
                        Button("Delete Dashboard & Media…", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 28, height: 26)
                            .background(overflowHovered ? SwissColor.surfaceMuted.opacity(0.65) : Color.clear, in: Rectangle())
                            .overlay {
                                Rectangle().strokeBorder(
                                    overflowHovered ? SwissColor.ink.opacity(0.45) : SwissColor.hairline,
                                    lineWidth: 1
                                )
                            }
                            .animation(SwissMotion.hover, value: overflowHovered)
                            .onHover { overflowHovered = $0 }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            HStack(alignment: .bottom, spacing: 16) {
                SwissUnderlineTabs(
                    items: [
                        SwissUnderlineTabItem(Platform.tiktok, label: "TikTok", count: ttCount),
                        SwissUnderlineTabItem(Platform.youtube, label: "YouTube", count: ytCount),
                    ],
                    selection: $platformFilter
                )

                Spacer()

                Group {
                    if let statusMessage {
                        Text(statusMessage)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.positive)
                            .padding(.bottom, 5)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    if let errorMessage {
                        Text(errorMessage)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.accent)
                            .padding(.bottom, 5)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                }
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: statusMessage)
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: errorMessage)
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .background(SwissColor.surface)
    }

    @ViewBuilder
    private var briefActionControl: some View {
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
                Button("Combined YouTube Brief") {
                    generateBrief(format: .mixed)
                }
                .disabled(platformVideos.isEmpty)
            } label: {
                Text("Brief")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(platformVideos.isEmpty ? SwissColor.inkTertiary : SwissColor.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(platformVideos.isEmpty)
        } else {
            Button("Brief") {
                generateBrief(format: .shortForm)
            }
            .buttonStyle(SwissOutlineButtonStyle())
            .disabled(platformVideos.isEmpty)
        }
    }

    private var unresolvedYouTubeVideos: [Video] {
        platformVideos.filter { $0.handle.isPlaceholder }
    }

    private var handlesMissingFollowers: [CreatorHandle] {
        let uniqueHandles = Set(scopedVideos.map(\.handle))
        return uniqueHandles.filter {
            !$0.isPlaceholder && library.followerCount(platform: platformFilter, handle: $0) == nil
        }.sorted()
    }

    private var dashboardFilterBar: some View {
        let unresolved = platformFilter == .youtube ? unresolvedYouTubeVideos : []
        let missingFollowers = handlesMissingFollowers
        let datedCount = formatScopedVideos.filter { $0.publishedAt != nil }.count

        return VStack(alignment: .leading, spacing: 8) {
            SwissFlowLayout(horizontalSpacing: 14, verticalSpacing: 8) {
                if platformFilter == .youtube {
                    SwissUnderlineTabs(
                        items: [
                            SwissUnderlineTabItem(YouTubeFormatTab.longForm, label: "Long-Form", count: youtubeLongVideos.count),
                            SwissUnderlineTabItem(YouTubeFormatTab.shorts, label: "Shorts", count: youtubeShortVideos.count),
                            SwissUnderlineTabItem(YouTubeFormatTab.all, label: "All", count: platformVideos.count),
                        ],
                        selection: $youtubeFormatTab,
                        compact: true
                    )
                }

                HStack(spacing: 6) {
                    SwissKicker("Window")
                    ForEach(DashboardRecencyFilter.allCases) { window in
                        Button(window.rawValue) { recencyFilter = window }
                            .buttonStyle(SwissOutlineButtonStyle(active: recencyFilter == window, compact: true))
                    }
                }

                let favCount = (windowSplit.visibleTop50 + windowSplit.droppedFavorites).filter(\.favorite).uniqued(by: \.postKey).count
                Button("Favorites (\(favCount))") {
                    favoritesOnly.toggle()
                }
                .buttonStyle(SwissOutlineButtonStyle(active: favoritesOnly, compact: true))
                .help("Show favorited videos (including dropped favorites kept frozen in DB)")

                HStack(spacing: 6) {
                    SwissKicker("Sort")
                    Picker("Sort", selection: $videoSort) {
                        ForEach(DashboardVideoSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 128)
                }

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
                            Text("Fetch followers (\(missingFollowers.count))")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(fetchingFollowers || resolvingCreators)
                    .help("Fetch subscriber/follower counts to score Views ÷ Followers")
                }

                if !unresolved.isEmpty {
                    Button {
                        resolveCreators(unresolved)
                    } label: {
                        if resolvingCreators {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Resolving…")
                            }
                        } else {
                            Text("Resolve \(unresolved.count) creator\(unresolved.count == 1 ? "" : "s")")
                        }
                    }
                    .buttonStyle(SwissPrimaryButtonStyle(useAccent: true, compact: true))
                    .disabled(resolvingCreators)
                }
            }

            if recencyFilter != .allTime && scopedVideos.isEmpty {
                Text("No videos published within \(recencyFilter.rawValue) (\(datedCount)/\(formatScopedVideos.count) have publish dates). Switch to All or re-scrape.")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.caution)
            }
        }
    }

    private var kpiRow: some View {
        let views = scopedVideos.compactMap(\.views)
        let medianViews = AnalyticsCore.median(views)
        let topViews = views.max()
        let medianRate = AnalyticsCore.median(organicVideos.compactMap(\.likeRate))
        let creatorTotal = Set(scopedVideos.map(\.handle)).count

        return SwissKPIStrip(items: [
            SwissKPIItem(
                label: platformFilter == .youtube ? "\(activeSliceLabel)" : "Videos Saved",
                value: "\(scopedVideos.count)",
                detail: "\(organicVideos.count) organic · \(adVideos.count) ads"
            ),
            SwissKPIItem(
                label: "Breakout Outliers",
                value: "\(outliers.count)",
                detail: outliers.isEmpty ? "Need ≥5 peers" : "≥1.8× slice median",
                emphasize: !outliers.isEmpty
            ),
            SwissKPIItem(
                label: "Top / Median Views",
                value: topViews.map { SwissNumber.compact($0) } ?? "—",
                detail: medianViews.map {
                    "Med \(SwissNumber.compact($0))\(medianRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))% like" } ?? "")"
                } ?? "No view counts"
            ),
            SwissKPIItem(
                label: "Tracked Creators",
                value: "\(trackedCreatorCount)",
                detail: "of \(creatorTotal) in \(activeSliceLabel)"
            ),
        ])
    }

    private var topVideosSection: some View {
        let split = windowSplit
        let windowSubtitle = split.hiddenTop100Count > 0
            ? "\(activeSliceLabel) · Top \(min(RankingWindow.visibleLimit, topBreakoutVideos.count)) · \(split.hiddenTop100Count) tracked in #51–100"
            : "\(activeSliceLabel) · Top \(min(RankingWindow.visibleLimit, topBreakoutVideos.count))"

        return VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "02",
                title: favoritesOnly ? "Favorited Videos" : "Top 50 Window",
                subtitle: windowSubtitle
            ) {
                HStack(spacing: 8) {
                    if onSyncStats != nil {
                        let missingCount = topBreakoutVideos.filter {
                            $0.likes == nil || $0.publishedAt == nil || $0.views == nil
                                || (!$0.handle.isPlaceholder && library.followerCount(platform: $0.platform, handle: $0.handle) == nil)
                        }.count
                        Button {
                            syncBreakoutStats()
                        } label: {
                            if syncingStats {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("Syncing stats…")
                                }
                            } else {
                                Text(missingCount > 0 ? "Sync Stats (\(missingCount))" : "Sync Stats")
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        .disabled(syncingStats || deconstructionRunner.state.isRunning)
                        .help("Fetch exact views, likes, publish dates, velocity, and missing follower counts for Breakout & Top Videos")
                    }

                    if deconstructionRunner.state.isRunning {
                        Button("Stop Deconstruct") {
                            deconstructionRunner.cancel()
                        }
                        .buttonStyle(SwissOutlineButtonStyle(destructive: true, compact: true))
                    } else {
                        let pendingCount = topBreakoutVideos.filter { $0.deconstruction == nil }.prefix(5).count
                        Button(pendingCount > 0 ? "Deconstruct Top \(pendingCount)" : "Top 5 Deconstructed") {
                            runBatchDeconstructTop5()
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: pendingCount == 0, compact: true))
                        .disabled(pendingCount == 0 || scrapingTopComments)
                        .help("Download missing breakout videos and run 0–3s Vision OCR + Speech + AI hook deconstruction sequentially")
                    }

                    Button {
                        scrapeTopBreakoutComments()
                    } label: {
                        if scrapingTopComments {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Scraping comments…")
                            }
                        } else {
                            Text("Scrape Top Comments (\(topBreakoutVideos.count))")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(scrapingTopComments || deconstructionRunner.state.isRunning)
                    .help("Scrape comment sections ONLY for these Breakout & Top Videos to mine frustration, request, and mention opportunities")

                    Button("Explore all \(scopedVideos.count) →") {
                        onOpenNicheExplorer(term, platformFilter)
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                    .font(SwissFont.microStrong)
                    .foregroundStyle(SwissColor.ink)
                }
            }

            switch deconstructionRunner.state {
            case .idle:
                EmptyView()
            case .running(let step, let total, let label, let completed, _):
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("Deconstructing \(step)/\(total): \(label)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("\(completed) done")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.positive)
                    }
                    ProgressView(value: Double(step), total: Double(max(1, total)))
                        .tint(SwissColor.ink)
                }
                .padding(.vertical, 4)
                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
            case .finished(_, _, _, let summary):
                Text(summary)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.positive)
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
            }

            if let note = sortAvailabilityNote {
                Text(note)
                    .font(SwissFont.micro)
                    .foregroundStyle(note.contains("0/") || note.contains("No ") ? SwissColor.caution : SwissColor.inkSecondary)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("#").frame(width: 44, alignment: .leading)
                    Text("VIDEO / CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("SEEN").frame(width: 44, alignment: .trailing)
                    Text("VIEWS").frame(width: 62, alignment: .trailing)
                    Text("VEL/D").frame(width: 60, alignment: .trailing)
                    Text("OUTLIER").frame(width: 68, alignment: .trailing)
                    Text("V÷FOL").frame(width: 54, alignment: .trailing)
                    Text("LIKE").frame(width: 48, alignment: .trailing)
                    Text("AGE").frame(width: 34, alignment: .trailing)
                    Text("").frame(width: 138, alignment: .trailing)
                }

                ForEach(Array(topBreakoutVideos.enumerated()), id: \.element.id) { idx, video in
                    let outlier = outliers[video.id]
                    let tracking = library.trackingState(platform: video.platform, handle: video.handle)
                    let paw = library.punchAboveWeight(views: video.views, platform: video.platform, handle: video.handle)
                    let vpd = effectiveViewsPerDay(for: video)
                    let win = activeRankingWindow ?? video.rankingWindow
                    let membership = video.membership(forTerm: term, window: win)
                    let seenDays = video.daysSeen(forTerm: term, window: win)

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(membership?.currentRank.map { String(format: "%02d", $0) } ?? String(format: "%02d", idx + 1))
                                .font(SwissFont.microTabular)
                                .foregroundStyle(membership?.status == .dropped ? SwissColor.caution : SwissColor.inkTertiary)
                            if let delta = membership?.rankDelta, delta != 0 {
                                Text(delta > 0 ? "↑\(delta)" : "↓\(abs(delta))")
                                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(delta > 0 ? SwissColor.positive : SwissColor.accent)
                            }
                        }
                        .frame(width: 44, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Button {
                                inspectingVideo = video
                            } label: {
                                Text(video.name)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .lineLimit(1)
                            }
                            .buttonStyle(SwissLinkButtonStyle())
                            HStack(spacing: 6) {
                                Text("@\(video.handle)")
                                    .font(SwissFont.micro)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                if video.favorite && membership?.status == .dropped {
                                    SwissTag("DROPPED · FROZEN", tone: .caution)
                                }
                                if platformFilter == .youtube && youtubeFormatTab == .all {
                                    SwissTag(video.isYouTubeShort ? "SHORT" : "LONG")
                                }
                                if video.isLikelyAd {
                                    SwissTag("AD", tone: .caution)
                                }
                                if let delta = video.viewsDelta, delta > 0 {
                                    let pct = video.viewsDeltaPercent.map { " +\(($0 * 100).formatted(.number.precision(.fractionLength(0))))%" } ?? ""
                                    SwissTag("+\(SwissNumber.compact(delta))\(pct)", tone: .positive)
                                }
                                if let paw, paw.ratio < Library.punchAboveWeightThreshold {
                                    Text("\(SwissNumber.compact(paw.followers)) \(video.platform.followerUnitShort)")
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.inkTertiary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text("\(seenDays)d")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(seenDays > 1 ? SwissColor.ink : SwissColor.inkTertiary)
                            .help("Seen for \(seenDays) day(s) — click title to view rank movement graph")
                            .frame(width: 44, alignment: .trailing)

                        Text(video.views.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 62, alignment: .trailing)

                        Text(vpd.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(vpd != nil ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                            .frame(width: 60, alignment: .trailing)

                        Group {
                            if let best = outlier?.best {
                                Text(best.badgeText)
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.accent)
                                    .help(outlier?.signals.map(\.detailText).joined(separator: "\n") ?? best.detailText)
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 68, alignment: .trailing)

                        Group {
                            if let paw, paw.ratio >= Library.punchAboveWeightThreshold {
                                Text("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))×")
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.caution)
                                    .help("Punching Above Weight: \((video.views ?? 0).formatted(.number.notation(.compactName))) views ÷ \(paw.followers.formatted(.number.notation(.compactName))) audience")
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 54, alignment: .trailing)

                        Text(video.likeRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 48, alignment: .trailing)

                        Text(compactAgeText(for: video) ?? "—")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 34, alignment: .trailing)

                        HStack(spacing: 8) {
                            if let onToggleFavorite {
                                Button {
                                    let nextFav = !video.favorite
                                    Task {
                                        do {
                                            try await onToggleFavorite(video, nextFav)
                                        } catch {
                                            errorMessage = error.localizedDescription
                                        }
                                    }
                                } label: {
                                    Image(systemName: video.favorite ? "star.fill" : "star")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(video.favorite ? SwissColor.accent : SwissColor.inkTertiary)
                                }
                                .buttonStyle(SwissIconButtonStyle())
                                .help(video.favorite ? "Unfavorite video" : "Favorite to keep in DB even if dropped from Top 100")
                            }
                            CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                                updateTracking(handle: video.handle, platform: video.platform, content: content, ads: ads)
                            }
                            if let url = AnalyticsCore.postURL(for: video) {
                                Link("↗", destination: url)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .help("Open video in browser")
                            }
                        }
                        .frame(width: 138, alignment: .trailing)
                    }
                    .padding(.vertical, 9)
                    .swissRowHover()
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: deconstructionRunner.state)
    }

    private var topCreatorsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "04",
                title: "Top Creators",
                subtitle: activeSliceLabel
            ) {
                Button("Compare platform search →") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(SwissLinkButtonStyle())
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("#").frame(width: 22, alignment: .leading)
                    Text("CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("AUDIENCE").frame(width: 72, alignment: .trailing)
                    Text("VIDEOS").frame(width: 52, alignment: .trailing)
                    Text("VIEWS").frame(width: 68, alignment: .trailing)
                    Text("SIGNAL").frame(width: 110, alignment: .trailing)
                    Text("").frame(width: 118, alignment: .trailing)
                }

                ForEach(Array(topWinningCreators.enumerated()), id: \.element.id) { idx, creator in
                    let tracking = library.trackingState(platform: creator.platform, handle: creator.handle)
                    let followers = library.followerCount(platform: creator.platform, handle: creator.handle)
                    let paw = library.punchAboveWeight(views: creator.bestViews, platform: creator.platform, handle: creator.handle)

                    HStack(spacing: 12) {
                        Text(String(format: "%02d", idx + 1))
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkTertiary)
                            .frame(width: 22, alignment: .leading)

                        HStack(spacing: 8) {
                            Text("@\(creator.handle)")
                                .font(SwissFont.bodyStrong)
                                .foregroundStyle(SwissColor.ink)
                                .lineLimit(1)
                            if creator.sponsoredCount > 0 {
                                SwissTag("\(creator.sponsoredCount) AD", tone: .caution)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(followers.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(followers != nil ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                            .frame(width: 72, alignment: .trailing)

                        Text("\(creator.videoCount)")
                            .font(SwissFont.tabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 52, alignment: .trailing)

                        Text(SwissNumber.compact(creator.totalViews))
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 68, alignment: .trailing)

                        HStack(spacing: 6) {
                            if let best = creator.bestOutlierSignal {
                                Text(best.badgeText)
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.accent)
                                    .help(creator.outlierDetailTooltip ?? best.detailText)
                            } else if let paw, paw.ratio >= Library.punchAboveWeightThreshold {
                                Text("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))× fol")
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.caution)
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 110, alignment: .trailing)

                        HStack(spacing: 8) {
                            CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                                updateTracking(handle: creator.handle, platform: creator.platform, content: content, ads: ads)
                            }
                            if let url = creator.platform.profileURL(handle: creator.handle) {
                                Link("↗", destination: url)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .help("Open creator profile")
                            }
                        }
                        .frame(width: 118, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                    .swissRowHover()
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var adsHighlightSection: some View {
        let topAds = Array(adVideos.sorted { ($0.viewsPerDay ?? Double($0.views ?? -1)) > ($1.viewsPerDay ?? Double($1.views ?? -1)) }.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "05",
                title: "Ads & Sponsored Creatives",
                subtitle: "\(adVideos.count) detected"
            ) {
                Button("Open Ad Explorer →") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(SwissLinkButtonStyle())
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("CREATIVE / CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("BRAND / FORMAT").frame(width: 180, alignment: .leading)
                    Text("VEL/D").frame(width: 72, alignment: .trailing)
                    Text("ACTIVE").frame(width: 56, alignment: .trailing)
                    Text("VIEWS").frame(width: 72, alignment: .trailing)
                }

                ForEach(topAds) { ad in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ad.name)
                                .font(SwissFont.bodyStrong)
                                .foregroundStyle(SwissColor.ink)
                                .lineLimit(1)
                            Text("@\(ad.handle)")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 5) {
                            if let brand = ad.brand { SwissTag(brand, tone: .ink) }
                            if let format = ad.creativeFormat { SwissTag(format) }
                            if let hook = ad.hookType { SwissTag(hook, tone: .accent) }
                            if ad.brand == nil && ad.creativeFormat == nil && ad.hookType == nil {
                                Text("Untagged").font(SwissFont.micro).foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 180, alignment: .leading)

                        Text(ad.viewsPerDay.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(ad.viewsPerDay != nil ? SwissColor.positive : SwissColor.inkTertiary)
                            .frame(width: 72, alignment: .trailing)

                        Text(ad.daysActive.flatMap { $0 > 0 ? "\($0)d" : nil } ?? "—")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 56, alignment: .trailing)

                        Text(ad.views.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                    .swissRowHover()
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tagsAndSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwissSectionHeader(
                index: "06",
                title: "Hashtags & Adjacent Searches"
            )

            if !organicHashtags.isEmpty {
                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(organicHashtags, id: \.tag) { item in
                        Button {
                            onOpenNicheExplorer(item.tag, platformFilter)
                        } label: {
                            HStack(spacing: 4) {
                                Text("#\(item.tag)")
                                Text("\(item.count)")
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                }
            }

            if !savedSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("Suggested Searches")
                    SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(savedSuggestions.prefix(15), id: \.self) { sug in
                            Button(sug) {
                                onOpenNicheExplorer(sug, platformFilter)
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var vocSection: some View {
        let report = opportunityReport
        let ignoredTotal = report.ignoredTooShortCount + report.ignoredEmojiOnlyCount
        let customKWs = customKeywordsForTerm
        let tabMatches = report.matches(for: selectedOpportunityTab)
        let activeMatches: [OpportunityCommentMatch] = selectedMentionEntity.map { entityID in
            tabMatches.filter { match in
                match.mentionedEntities.contains { $0.lowercased() == entityID }
            }
        } ?? tabMatches

        return VStack(alignment: .leading, spacing: 12) {
            SwissSectionHeader(
                index: "07",
                title: "Opportunity Signals",
                subtitle: "Breakout & Top Videos (\(report.sourceVideoCount))"
            ) {
                HStack(spacing: 10) {
                    if onAddOpportunityKeyword != nil {
                        Button("Custom Triggers (\(customKWs.count))") {
                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                showCustomTriggers.toggle()
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: showCustomTriggers, compact: true))
                    }

                    Button {
                        scrapeTopBreakoutComments()
                    } label: {
                        if scrapingTopComments {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Scraping…")
                            }
                        } else {
                            Text("Scrape Top Comments")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(scrapingTopComments || topBreakoutVideos.isEmpty)

                    Button("Ad Explorer →") {
                        onOpenAdExplorer(term, platformFilter)
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                    .font(SwissFont.microStrong)
                    .foregroundStyle(SwissColor.ink)
                }
            }

            if showCustomTriggers {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Picker("Category", selection: $newTriggerCategory) {
                            ForEach(OpportunityCategory.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .frame(width: 118)

                        SwissTextField(
                            placeholder: "Add niche trigger phrase (e.g. finger spelling, Lingvano)…",
                            text: $newTriggerPhrase,
                            font: SwissFont.micro,
                            onSubmit: { addCustomTrigger() }
                        )
                        .frame(maxWidth: 320)

                        Button("Add") { addCustomTrigger() }
                            .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                            .disabled(newTriggerPhrase.trimmingCharacters(in: .whitespacesAndNewlines).count < 2)
                    }

                    if !customKWs.isEmpty {
                        SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            ForEach(customKWs) { kw in
                                HStack(spacing: 5) {
                                    Text("\(kw.category.rawValue): \(kw.phrase)")
                                        .font(SwissFont.micro)
                                        .foregroundStyle(SwissColor.ink)
                                    Button {
                                        removeCustomTrigger(kw)
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 8, weight: .bold))
                                            .foregroundStyle(SwissColor.inkSecondary)
                                    }
                                    .buttonStyle(SwissIconButtonStyle())
                                    .accessibilityLabel("Remove \(kw.phrase)")
                                    .help("Remove custom trigger")
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(SwissColor.surface, in: Rectangle())
                                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                            }
                        }
                        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: customKWs.map(\.id))
                    }
                }
                .padding(10)
                .background(SwissColor.surfaceMuted.opacity(0.45), in: Rectangle())
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
            }

            if report.totalRawComments == 0 {
                Text("No comments collected yet for the \(topBreakoutVideos.count) Breakout & Top Video(s) above. Click Scrape Top Comments to extract frustration, request, and mention opportunities (ignoring <5 chars and emoji-only comments).")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)
            } else {
                Text("\(report.processedCommentCount) comments processed · \(ignoredTotal) ignored (<5 chars or emoji-only) · \(report.totalSignals) opportunity signal(s)")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkSecondary)

                if !report.mentionRollup.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            SwissKicker("Competitor & Product Mentions")
                            if selectedMentionEntity != nil {
                                Button("Clear entity filter") {
                                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                        selectedMentionEntity = nil
                                    }
                                }
                                .buttonStyle(SwissLinkButtonStyle())
                                .font(SwissFont.microStrong)
                                .foregroundStyle(SwissColor.accent)
                                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                            }
                        }
                        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: selectedMentionEntity)
                        SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                            ForEach(report.mentionRollup.prefix(12)) { entity in
                                let isSelected = selectedMentionEntity == entity.id
                                let pain = entity.frustrationCount > 0 ? " · \(entity.frustrationCount) pain" : ""
                                let req = entity.requestCount > 0 ? " · \(entity.requestCount) req" : ""
                                Button("\(entity.displayName) · \(entity.mentionCount)\(pain)\(req)") {
                                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                        selectedMentionEntity = isSelected ? nil : entity.id
                                    }
                                }
                                .buttonStyle(SwissOutlineButtonStyle(active: isSelected, compact: true))
                            }
                        }
                    }
                }

                SwissUnderlineTabs(
                    items: OpportunityCategory.allCases.map { category in
                        SwissUnderlineTabItem(category, label: category.rawValue, count: report.matches(for: category).count)
                    },
                    selection: $selectedOpportunityTab,
                    compact: true
                )

                if activeMatches.isEmpty {
                    let hint: String = switch selectedOpportunityTab {
                    case .frustration:
                        "No frustration phrases matched yet (e.g. \"doesn't work\", \"too expensive\", \"confusing\", \"struggling\")."
                    case .request:
                        "No request phrases matched yet (e.g. \"wish there was\", \"please add\", \"looking for\", \"need an app\")."
                    case .mention:
                        "No competitor/tool mentions matched yet (\"i use\", \"@\", \"website\", \"app\")."
                    }
                    Text(hint)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkTertiary)
                        .padding(.vertical, 4)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(activeMatches.prefix(30)) { match in
                            let barColor: Color = switch match.category {
                            case .frustration: SwissColor.accent
                            case .request: SwissColor.caution
                            case .mention: SwissColor.positive
                            }
                            let isCopied = copiedOpportunityID == match.id

                            HStack(alignment: .top, spacing: 12) {
                                Rectangle()
                                    .fill(barColor)
                                    .frame(width: 2)

                                VStack(alignment: .leading, spacing: 4) {
                                    Text("“\(match.commentText)”")
                                        .font(SwissFont.body)
                                        .foregroundStyle(SwissColor.ink)
                                        .textSelection(.enabled)

                                    HStack(spacing: 8) {
                                        SwissTag(match.matchedTrigger, tone: match.category == .frustration ? .accent : .neutral)
                                        Button {
                                            if let target = topBreakoutVideos.first(where: { $0.postKey == match.videoPostKey }) {
                                                inspectingVideo = target
                                            }
                                        } label: {
                                            Text("@\(match.videoHandle) · \(match.videoTitle)")
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                                .lineLimit(1)
                                        }
                                        .buttonStyle(SwissLinkButtonStyle())

                                        if let likes = match.likes, likes > 0 {
                                            Text("\(SwissNumber.compact(likes)) likes")
                                                .font(SwissFont.microTabular)
                                                .foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                }

                                Spacer()

                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(match.commentText, forType: .string)
                                    let id = match.id
                                    withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                        copiedOpportunityID = id
                                    }
                                    Task { @MainActor in
                                        try? await Task.sleep(for: .milliseconds(1600))
                                        if copiedOpportunityID == id {
                                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                                copiedOpportunityID = nil
                                            }
                                        }
                                    }
                                } label: {
                                    Text(isCopied ? "Copied" : "Copy")
                                        .frame(minWidth: 42)
                                        .contentTransition(.opacity)
                                }
                                .buttonStyle(SwissOutlineButtonStyle(active: isCopied, compact: true))
                            }
                            .padding(.vertical, 8)
                            .swissRowHover()
                            .fixedSize(horizontal: false, vertical: true)
                            SwissHairline()
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scrapeTopBreakoutComments() {
        let targets = topBreakoutVideos
        guard !targets.isEmpty, !scrapingTopComments else { return }
        scrapingTopComments = true
        statusMessage = nil
        errorMessage = nil
        let baseURL = FirecrawlKeyStore.loadLocalURL()
        let authHeader = ResearchSessionStore.resolveSession(
            forPlatform: platformFilter,
            term: term
        ).authHeader

        Task {
            defer { scrapingTopComments = false }
            let scrapedMap = await CommentMiner.scrapeCommentsForVideos(
                targets,
                localBaseURL: baseURL,
                authHeader: authHeader
            )
            var totalSaved = 0
            var videosSaved = 0
            var saveError: String?

            for video in targets {
                guard let items = scrapedMap[video.postKey], !items.isEmpty else { continue }
                do {
                    let saved = try await onSaveComments(video, items)
                    totalSaved += saved
                    videosSaved += 1
                } catch {
                    saveError = error.localizedDescription
                }
            }

            if totalSaved > 0 {
                statusMessage = "Scraped \(totalSaved) processable comment(s) across \(videosSaved)/\(targets.count) Breakout & Top Video(s)."
            } else if let saveError {
                errorMessage = saveError
            } else {
                errorMessage = "No processable comments extracted from top \(targets.count) video(s). Check Firecrawl Local or research session."
            }
        }
    }

    private func selectBestPlatform() {
        let ttCount = allTermVideos.filter { $0.platform == .tiktok }.count
            + library.nicheSuggestions.filter { $0.platform == .tiktok && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        let ytCount = allTermVideos.filter { $0.platform == .youtube }.count
            + library.nicheSuggestions.filter { $0.platform == .youtube && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        if ytCount > 0 && ttCount == 0 {
            platformFilter = .youtube
        } else if ttCount > 0 && ytCount == 0 {
            platformFilter = .tiktok
        }
    }

    private func fetchFollowers(_ handles: [CreatorHandle]) {
        guard !handles.isEmpty, !fetchingFollowers else { return }
        fetchingFollowers = true
        statusMessage = nil
        errorMessage = nil
        let targetPlatform = platformFilter
        Task {
            defer { fetchingFollowers = false }
            do {
                let saved = try await onFetchFollowers(targetPlatform, handles)
                if saved > 0 {
                    statusMessage = "Saved follower counts for \(saved) creator(s)."
                } else {
                    errorMessage = "Could not fetch follower counts right now."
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
                    statusMessage = "Resolved YouTube creator handles for \(updated) video(s)."
                } else {
                    errorMessage = "Could not resolve creator handles right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updateTracking(handle: CreatorHandle, platform: Platform, content: Bool, ads: Bool) {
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
                statusMessage = label.isEmpty ? "Stopped tracking @\(handle)." : "Tracking @\(handle) (\(label))."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func rankedVideos(_ videos: [Video], outliers map: [PostKey: PostOutlierSummary]) -> [Video] {
        videos.sorted { lhs, rhs in
            let lMult = map[lhs.postKey]?.maxMultiplier ?? 0
            let rMult = map[rhs.postKey]?.maxMultiplier ?? 0
            if lMult != rMult { return lMult > rMult }
            return (lhs.views ?? -1) > (rhs.views ?? -1)
        }
    }

    private func addCustomTrigger() {
        let phrase = newTriggerPhrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phrase.count >= 2, let onAddOpportunityKeyword else { return }
        let category = newTriggerCategory
        let currentTerm = term
        newTriggerPhrase = ""
        Task {
            do {
                try await onAddOpportunityKeyword(currentTerm, category, phrase)
                statusMessage = "Added \(category.rawValue.lowercased()) trigger \"\(phrase)\"."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func removeCustomTrigger(_ keyword: CustomOpportunityKeyword) {
        guard let onRemoveOpportunityKeyword else { return }
        Task {
            do {
                try await onRemoveOpportunityKeyword(keyword.term, keyword.category, keyword.phrase)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func syncBreakoutStats() {
        guard let onSyncStats, !syncingStats else { return }
        // Prioritize all visible Breakout & Top Videos plus any other slice videos missing likes/publish dates (up to 24).
        let incompleteOthers = scopedVideos.filter { v in
            !topBreakoutVideos.contains(where: { $0.postKey == v.postKey })
                && (v.likes == nil || v.publishedAt == nil || v.views == nil)
        }
        let targets = Array((topBreakoutVideos + incompleteOthers).prefix(24))
        guard !targets.isEmpty else { return }
        syncingStats = true
        statusMessage = nil
        errorMessage = nil
        let currentTerm = term
        Task {
            defer { syncingStats = false }
            do {
                let result = try await onSyncStats(targets, currentTerm)
                if result.videosUpdated > 0 || result.followersUpdated > 0 {
                    var parts: [String] = []
                    if result.videosUpdated > 0 {
                        parts.append("\(result.videosUpdated) video(s) updated with views/likes/dates")
                    }
                    if result.followersUpdated > 0 {
                        parts.append("\(result.followersUpdated) creator follower count(s) saved")
                    }
                    statusMessage = "Synced stats: \(parts.joined(separator: ", "))."
                } else {
                    errorMessage = "No additional stats could be extracted right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runBatchDeconstructTop5() {
        let targets = topBreakoutVideos
        let deps = BatchDeconstructionDependencies(
            downloadVideo: { video in
                try await onDownloadVideo(video)
            },
            latestVideo: { key in
                library.videos.first { $0.postKey == key }
            },
            deconstruct: { video in
                try await CreativeDeconstructor.deconstruct(video: video)
            },
            persistLesson: { video, decon in
                try? CreativeDeconstructor.persistIntoLessonJSON(for: video, deconstruction: decon)
            },
            tagVideo: { video, decon in
                try await onTagVideo(video, video.brand, decon.creativeFormat, decon.hookType, decon.cta, decon)
            }
        )
        deconstructionRunner.start(videos: targets, limit: 5, dependencies: deps)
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
            let url = AnalyticsCore.postURL(for: video)?.absoluteString ?? "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
            let formatTag: String? = video.creativeFormat ?? video.parsedDeconstruction?.creativeFormat ?? (
                video.platform == .youtube ? (video.isYouTubeShort ? "YouTube Short" : "YouTube Long-Form") : nil
            )
            return BriefReferenceItem(
                id: video.postKey.description,
                platformLabel: video.platformLabel,
                handle: video.handle.rawValue,
                title: video.name,
                url: url,
                views: video.views,
                likes: video.likes,
                hookType: video.hookType ?? video.parsedDeconstruction?.hookType,
                creativeFormat: formatTag,
                cta: video.ctaText ?? video.parsedDeconstruction?.cta,
                outlierNote: map[video.postKey]?.best?.badgeText,
                sampleComments: video.usableComments.map(\.text)
            )
        }
        generatedBrief = CreativeBriefGenerator.instantBrief(
            topic: term,
            platform: platformFilter.displayName,
            format: effectiveFormat,
            items: refs,
            opportunities: opportunityReport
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
        let matching = AnalyticsCore.videos(in: library, matchingTerm: term)
        return (
            matching.filter { $0.platform == .tiktok }.count,
            matching.filter { $0.platform == .youtube }.count
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SwissKicker("SYSTEM")
                Text("Archive")
                    .font(SwissFont.displayTitle)
                    .tracking(-0.5)
                    .foregroundStyle(SwissColor.ink)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwissColor.surface)

            SwissHairline()

            if archivedTerms.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SwissKicker("EMPTY")
                    Text("No archived dashboards")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text("Archived search terms and niches appear here and can be restored at any time.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        SwissTableHeaderRow {
                            Text("TOPIC").frame(maxWidth: .infinity, alignment: .leading)
                            Text("TIKTOK").frame(width: 72, alignment: .trailing)
                            Text("YOUTUBE").frame(width: 72, alignment: .trailing)
                            Text("").frame(width: 210, alignment: .trailing)
                        }

                        ForEach(archivedTerms, id: \.self) { term in
                            let stat = counts(for: term)
                            HStack(spacing: 12) {
                                Text(term)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(stat.tiktok)")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .frame(width: 72, alignment: .trailing)
                                Text("\(stat.youtube)")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .frame(width: 72, alignment: .trailing)
                                HStack(spacing: 6) {
                                    Button("View") { onOpen(term) }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    Button("Restore") { onRestore(term) }
                                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                                    Button("Delete") { termPendingDelete = term }
                                        .buttonStyle(SwissOutlineButtonStyle(destructive: true, compact: true))
                                }
                                .frame(width: 210, alignment: .trailing)
                            }
                            .padding(.vertical, 10)
                            SwissHairline()
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(SwissColor.canvas)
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
