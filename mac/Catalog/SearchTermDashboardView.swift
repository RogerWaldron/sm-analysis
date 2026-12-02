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

struct DashboardVideoSelection {
    let term: String
    let window: RankingWindow?
    let sort: DashboardVideoSort
    let recency: DashboardRecencyFilter
    let favoritesOnly: Bool

    func videos(in split: WindowPartition, now: Date) -> [Video] {
        split.listedVideos(favoritesOnly: favoritesOnly).filter {
            AnalyticsCore.isWithinRecency($0.publishedAt, maxAgeSeconds: recency.maxAgeSeconds, now: now)
        }
    }

    func topVideos(in videos: [Video], outliers map: [PostKey: PostOutlierSummary], library: Library, scope: SessionDataScope? = nil, now: Date) -> [Video] {
        let sorted: [Video]
        switch sort {
        case .windowRank:
            sorted = videos.sorted { lhs, rhs in
                let lw = window ?? lhs.resultWindow
                let rw = window ?? rhs.resultWindow
                let lRank = lhs.membership(forTerm: term, window: lw)?.currentRank
                let rRank = rhs.membership(forTerm: term, window: rw)?.currentRank
                switch (lRank, rRank) {
                case let (l?, r?): if l != r { return l < r }
                case (.some, .none): return true
                case (.none, .some): return false
                case (.none, .none): break
                }
                return Video.byViewsThenKey(lhs, rhs)
            }
        case .outlier:
            sorted = videos.sorted { lhs, rhs in
                let lMult = map[lhs.id]?.maxMultiplier ?? 0
                let rMult = map[rhs.id]?.maxMultiplier ?? 0
                if lMult != rMult { return lMult > rMult }
                return Video.byViewsThenKey(lhs, rhs)
            }
        case .rising:
            sorted = AnalyticsCore.rankedByMomentum(videos)
        case .viewsPerDay:
            sorted = AnalyticsCore.rankedByVelocity(videos, now: now)
        case .punchAboveWeight:
            sorted = videos.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.views, platform: lhs.platform, handle: lhs.handle, in: scope)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.views, platform: rhs.platform, handle: rhs.handle, in: scope)?.ratio ?? -1
                if lRatio != rRatio { return lRatio > rRatio }
                return Video.byViewsThenKey(lhs, rhs)
            }
        case .newest:
            sorted = videos.sorted { lhs, rhs in
                let lDate = lhs.publishedAt ?? 0
                let rDate = rhs.publishedAt ?? 0
                if lDate != rDate { return lDate > rDate }
                if lhs.checkedAt != rhs.checkedAt { return lhs.checkedAt > rhs.checkedAt }
                return Video.byViewsThenKey(lhs, rhs)
            }
        case .totalViews:
            sorted = videos.sorted(by: Video.byViewsThenKey)
        }
        return Array(sorted.prefix(RankingWindow.visibleLimit))
    }

    static func statsTargets(ranked: [Video], scopedVideos: [Video], library: Library, scope: SessionDataScope) -> (videos: [Video], incompleteCount: Int) {
        let limit = 24
        let candidates = (ranked + scopedVideos).uniqued(by: \.postKey).filter { !$0.isDroppedFavorite() }
        let incomplete = Array(candidates.lazy.filter { library.needsStats($0, in: scope) }.prefix(limit))
        let selected = Set(incomplete.map(\.postKey))
        let complete = ranked.uniqued(by: \.postKey).lazy.filter { !$0.isDroppedFavorite() && !selected.contains($0.postKey) }
        return (incomplete + complete.prefix(limit - incomplete.count), incomplete.count)
    }

    static func outliers(in videos: [Video]) -> [PostKey: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: videos.map {
            OutlierMetricItem(id: $0.postKey, video: $0)
        })
    }

    func organicHashtags(in videos: [Video]) -> [(tag: String, count: Int)] {
        ContentClassifier.organicTagCounts(in: videos.lazy.filter { !$0.isLikelyAd }.map(\.hashtags), query: term)
    }

    func researchReport(in split: WindowPartition, library: Library, platform: Platform, sliceLabel: String, scope: SessionDataScope? = nil, now: Date) -> String {
        let videos = videos(in: split, now: now)
        let outliers = Self.outliers(in: videos)
        let ranked = topVideos(in: videos, outliers: outliers, library: library, scope: scope, now: now)
        return ResearchExporter.nicheReportMarkdown(
            term: term, platform: platform, sliceLabel: sliceLabel, scopedVideos: videos,
            topVideos: ranked, outliers: outliers, hashtags: organicHashtags(in: videos),
            comments: ResearchExporter.customerQuotes(from: ranked)
        )
    }
}

struct DashboardCommentBatch {
    let videos: [Video]

    @MainActor func collect(
        localBaseURL: String, authHeader: String?,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader,
        save: (Video, [ScrapedCommentItem]) async throws -> Int
    ) async -> CommentMiner.BatchSaveReport {
        let results = await CommentMiner.scrapeCommentsForVideos(videos, localBaseURL: localBaseURL,
            authHeader: authHeader, httpLoader: httpLoader)
        return await CommentMiner.saveBatch(videos: videos, results: results, save: save)
    }
}

struct DashboardBriefCandidates {
    private let platform: Platform
    private let selection: DashboardVideoSelection
    private let library: Library
    private let scope: SessionDataScope
    private let now: Date
    let videos: [RankingWindow: [Video]]

    init(platform: Platform, selection: DashboardVideoSelection, library: Library, topicVideos: [Video], scope: SessionDataScope, now: Date) {
        self.platform = platform
        self.selection = selection
        self.library = library
        self.scope = scope
        self.now = now
        var byWindow: [RankingWindow: [Video]] = [:]
        for window in RankingWindow.allCases where window.platform == platform {
            let split = library.windowPartition(forTerm: selection.term, window: window, videos: topicVideos, scope: scope)
            byWindow[window] = selection.videos(in: split, now: now)
        }
        videos = byWindow
    }

    private struct RankedPost {
        let video: Video
        let outlier: PostOutlierSummary?

        var reference: BriefReferenceItem {
            BriefReferenceItem(video: video, outlierNote: outlier?.best?.badgeText)
        }
    }

    private func ranked(_ window: RankingWindow) -> [RankedPost] {
        let candidates = videos[window] ?? []
        let outliers = DashboardVideoSelection.outliers(in: candidates)
        let ordering = DashboardVideoSelection(term: selection.term, window: window,
            sort: platform == .youtube ? .outlier : selection.sort, recency: selection.recency, favoritesOnly: selection.favoritesOnly)
        return ordering.topVideos(in: candidates, outliers: outliers, library: library, scope: scope, now: now)
            .map { RankedPost(video: $0, outlier: outliers[$0.postKey]) }
    }

    private static func mixedSelection(long: [RankedPost], shorts: [RankedPost]) -> [RankedPost] {
        let perWindow = 3
        let shortKeys = Set(shorts.map(\.video.postKey))
        let distinctCount = shortKeys.union(long.map(\.video.postKey)).count
        let reserveShort = !shorts.isEmpty && distinctCount > 1
        let longCount = min(perWindow, long.count, distinctCount - (reserveShort ? 1 : 0))
        let shortCount = min(perWindow, shortKeys.count, distinctCount - longCount)

        // Take long-form posts in rank order while leaving enough distinct Shorts to fill their slots.
        var sharedAllowance = shortKeys.count - shortCount
        var selected: [RankedPost] = []
        for post in long {
            guard selected.count < longCount else { break }
            if shortKeys.contains(post.video.postKey) {
                guard sharedAllowance > 0 else { continue }
                sharedAllowance -= 1
            }
            selected.append(post)
        }
        let used = Set(selected.map(\.video.postKey))
        return selected + shorts.lazy.filter { !used.contains($0.video.postKey) }.prefix(shortCount)
    }

    func brief(format: BriefFormat) -> CreativeBrief? {
        let references: [RankedPost]
        let cohort: [RankedPost]
        if platform == .youtube && format == .mixed {
            let long = ranked(.youtubeLong)
            let shorts = ranked(.youtubeShorts)
            references = Self.mixedSelection(long: long, shorts: shorts)
            cohort = (long + shorts).uniqued(by: \.video.postKey)
        } else {
            let window: RankingWindow = platform == .tiktok ? .tiktok : (format == .longForm ? .youtubeLong : .youtubeShorts)
            cohort = ranked(window)
            references = Array(cohort.prefix(5))
        }
        guard !references.isEmpty else { return nil }
        let opportunities = CommentOpportunityAnalyzer.analyze(videos: cohort.map(\.video),
            customKeywords: library.customKeywords(forTerm: selection.term), selectedTopic: selection.term)
        return CreativeBriefGenerator.instantBrief(topic: selection.term, platform: platform.displayName,
            items: references.map(\.reference), opportunities: opportunities)
    }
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
    let batchDeconstruction: @MainActor (SessionDataScope) -> BatchDeconstructionDependencies
    let onDownloadVideo: (Video) async throws -> MediaDownloadReceipt
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    var onAddOpportunityKeyword: ((String, OpportunityCategory, String) async throws -> Void)? = nil
    var onRemoveOpportunityKeyword: ((String, OpportunityCategory, String) async throws -> Void)? = nil
    var onSyncStats: (([Video], String, SessionDataScope) async throws -> (videosUpdated: Int, followersUpdated: Int))? = nil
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
    @State private var inspectingPost: PostKey?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var dataScope: SessionDataScope = .anonymous

    private func matchesTopic(_ video: Video, in scope: SessionDataScope) -> Bool {
        video.matchesTerm(term, in: scope)
    }

    private var allTermVideos: [Video] {
        termVideos(in: dataScope)
    }

    private func termVideos(in scope: SessionDataScope) -> [Video] {
        library.videos.compactMap { $0.projected(in: scope) }
            .filter { $0.matchesTerm(term, in: scope) }
    }

    private var platformVideos: [Video] {
        allTermVideos.filter { $0.platform == platformFilter }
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

    private func partition(_ window: RankingWindow, videos: [Video]) -> WindowPartition {
        library.windowPartition(forTerm: term, window: window, videos: videos, scope: dataScope)
    }

    private var windowSplit: WindowPartition {
        windowSplit(for: platformFilter, window: activeRankingWindow, scope: dataScope)
    }

    private func windowSplit(for platform: Platform, window: RankingWindow?, scope: SessionDataScope) -> WindowPartition {
        let videos = termVideos(in: scope).filter { $0.platform == platform }
        func split(_ window: RankingWindow) -> WindowPartition {
            library.windowPartition(forTerm: term, window: window, videos: videos, scope: scope)
        }
        if let window { return split(window) }
        return split(.youtubeShorts).combined(with: split(.youtubeLong))
    }

    private var videoSelection: DashboardVideoSelection {
        DashboardVideoSelection(term: term, window: activeRankingWindow, sort: videoSort, recency: recencyFilter, favoritesOnly: favoritesOnly)
    }

    private var scopedVideos: [Video] {
        videoSelection.videos(in: windowSplit, now: Date())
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
        DashboardVideoSelection.outliers(in: scopedVideos)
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
            return outliers.isEmpty ? "No qualifying breakouts. Showing Total Views." : nil
        case .rising:
            let count = scopedVideos.filter { $0.viewsDelta != nil }.count
            return count == 0
                ? "No measured view changes yet — run Refresh All on another day to track +views momentum."
                : "Momentum delta available for \(count)/\(scopedVideos.count) videos."
        case .viewsPerDay:
            let now = Date()
            let count = scopedVideos.filter { effectiveViewsPerDay(for: $0, now: now) != nil }.count
            return count == 0
                ? "0/\(scopedVideos.count) videos have a daily rate — showing Total Views."
                : "Velocity data available for \(count)/\(scopedVideos.count) videos."
        case .punchAboveWeight:
            let count = scopedVideos.filter { library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle, in: dataScope) != nil }.count
            return count == 0
                ? "Views and a positive follower count are required for Views ÷ Followers."
                : "Follower ratio available for \(count)/\(scopedVideos.count) videos."
        case .newest:
            let count = scopedVideos.filter { $0.publishedAt != nil }.count
            return count == 0 ? "No publish dates recorded — ordered by scrape date." : nil
        case .totalViews:
            return nil
        }
    }

    private var topBreakoutVideos: [Video] {
        let now = Date()
        let selection = videoSelection
        let videos = selection.videos(in: windowSplit, now: now)
        return selection.topVideos(in: videos, outliers: DashboardVideoSelection.outliers(in: videos), library: library, scope: dataScope, now: now)
    }

    private var topWinningCreators: [DerivedTopicCreator] {
        let derived = AnalyticsCore.deriveTopicCreators(
            from: scopedVideos.map(CreatorAggregationInput.init(video:)),
            postOutliers: outliers,
            fallbackPlatform: platformFilter
        )

        let sorted: [DerivedTopicCreator] = switch videoSort {
        case .punchAboveWeight:
            derived.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.bestViews, platform: lhs.platform, handle: lhs.handle, in: dataScope)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.bestViews, platform: rhs.platform, handle: rhs.handle, in: dataScope)?.ratio ?? -1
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
        videoSelection.organicHashtags(in: scopedVideos)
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

    private var customKeywordsForTerm: [CustomOpportunityKeyword] {
        library.customKeywords(forTerm: term)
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
            ResearchSessionStore.resolveProfile(forPlatform: $0, term: term, fallbackToActive: true).profile?.name
        }
        VStack(alignment: .leading, spacing: 0) {
            DataSourceBanner(
                scope: $dataScope,
                videos: library.videos,
                assignedAccountNames: assignedNames,
                includeAllAccountsOption: true, matching: matchesTopic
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
                dataScope = SessionDataScope.preferredScope(term: term, videos: library.videos, allowAllAccounts: true, matching: matchesTopic)
            }
            .onChange(of: term) { _, newTerm in
                dataScope = SessionDataScope.preferredScope(term: newTerm, videos: library.videos, allowAllAccounts: true, matching: matchesTopic)
            }
            .onReceive(NotificationCenter.default.publisher(for: ResearchSessionStore.didChangeNotification)) { _ in
                dataScope = SessionDataScope.preferredScope(term: term, videos: library.videos, allowAllAccounts: true, matching: matchesTopic)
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
        .sheet(isPresented: Binding(
            get: { inspectingPost != nil },
            set: { if !$0 { inspectingPost = nil } }
        )) {
            if let inspectingPost, let video = library.video(inspectingPost, in: dataScope) {
                let listed = windowSplit
                let row = listed.visibleTop50.first { $0.postKey == inspectingPost } ?? listed.droppedFavorites.first { $0.postKey == inspectingPost }
                dashboardInspector(row ?? video)
            } else {
                Color.clear.onAppear { inspectingPost = nil }
            }
        }
        .alert("Delete \"\(term)\"?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Dashboard & Media", role: .destructive) {
                onDelete()
            }
        } message: {
            Text("This permanently deletes the suggestions and creator search results for \"\(term)\". Videos and their saved media are removed when used only by this topic.")
        }
    }

    private func dashboardInspector(_ video: Video) -> some View {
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
                    Button("Close") { inspectingPost = nil }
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
                VideoRankHistoryCard(video: video, selection: (term, activeRankingWindow ?? video.resultWindow))
                SwissHairline()
                VideoSnapshotTimelineCard(video: video)
                SwissHairline()
                VideoCreativeToolsSection(
                    video: video,
                    onDownloadVideo: onDownloadVideo,
                    onTagVideo: onTagVideo,
                    onReconcileLesson: onReconcileLesson,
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
                            let report = { [videoSelection, platformFilter, dataScope, activeSliceLabel, now = Date()] in
                                let split = windowSplit(for: platformFilter, window: videoSelection.window, scope: dataScope)
                                return videoSelection.researchReport(in: split, library: library, platform: platformFilter,
                                                                     sliceLabel: activeSliceLabel, scope: dataScope, now: now)
                            }
                            let slug = term.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
                            if let name = ResearchExporter.saveText(report, defaultFilename: "\(slug.isEmpty ? "niche" : slug)-report.md", fileType: .plainText) {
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
        let now = Date()
        let candidates = DashboardBriefCandidates(platform: platformFilter, selection: videoSelection, library: library,
                                                  topicVideos: platformVideos, scope: dataScope, now: now)
        if platformFilter == .youtube {
            let longCount = candidates.videos[.youtubeLong]?.count ?? 0
            let shortCount = candidates.videos[.youtubeShorts]?.count ?? 0
            Menu {
                Button("YouTube Long-Form Brief (\(longCount))") {
                    generateBrief(candidates, format: .longForm)
                }
                .disabled(longCount == 0)
                Button("YouTube Shorts Brief (\(shortCount))") {
                    generateBrief(candidates, format: .shortForm)
                }
                .disabled(shortCount == 0)
                Divider()
                Button("Combined YouTube Brief") {
                    generateBrief(candidates, format: .mixed)
                }
                .disabled(longCount == 0 && shortCount == 0)
            } label: {
                Text("Brief")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle((longCount == 0 && shortCount == 0) ? SwissColor.inkTertiary : SwissColor.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(longCount == 0 && shortCount == 0)
        } else {
            Button("Brief") {
                generateBrief(candidates, format: .shortForm)
            }
            .buttonStyle(SwissOutlineButtonStyle())
            .disabled(candidates.videos[.tiktok]?.isEmpty != false)
        }
    }

    private var unresolvedYouTubeVideos: [Video] {
        platformVideos.filter { $0.handle.isPlaceholder }
    }

    private var handlesMissingFollowers: [CreatorHandle] {
        let uniqueHandles = Set(scopedVideos.map(\.handle))
        return uniqueHandles.filter {
            !$0.isPlaceholder && library.followerCount(platform: platformFilter, handle: $0, in: dataScope) == nil
        }.sorted()
    }

    private var dashboardFilterBar: some View {
        let unresolved = platformFilter == .youtube ? unresolvedYouTubeVideos : []
        let missingFollowers = handlesMissingFollowers
        let videos = platformVideos
        let shorts = platformFilter == .youtube ? partition(.youtubeShorts, videos: videos) : .empty
        let long = platformFilter == .youtube ? partition(.youtubeLong, videos: videos) : .empty
        let combined = shorts.combined(with: long)
        let split: WindowPartition = switch activeRankingWindow {
        case .tiktok: partition(.tiktok, videos: videos)
        case .youtubeShorts: shorts
        case .youtubeLong: long
        case nil: combined
        }
        let candidates = split.listedVideos(favoritesOnly: favoritesOnly)
        let datedCount = candidates.filter { $0.publishedAt != nil }.count

        return VStack(alignment: .leading, spacing: 8) {
            SwissFlowLayout(horizontalSpacing: 14, verticalSpacing: 8) {
                if platformFilter == .youtube {
                    SwissUnderlineTabs(
                        items: [
                            SwissUnderlineTabItem(YouTubeFormatTab.longForm, label: "Long-Form", count: long.listedVideos(favoritesOnly: favoritesOnly).count),
                            SwissUnderlineTabItem(YouTubeFormatTab.shorts, label: "Shorts", count: shorts.listedVideos(favoritesOnly: favoritesOnly).count),
                            SwissUnderlineTabItem(YouTubeFormatTab.all, label: "All", count: combined.listedVideos(favoritesOnly: favoritesOnly).count),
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

                let favCount = split.listedVideos(favoritesOnly: true).count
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
                Text("No videos published within \(recencyFilter.rawValue) (\(datedCount)/\(candidates.count) have publish dates). Switch to All or re-scrape.")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.caution)
            }
        }
    }

    private var kpiRow: some View {
        let views = scopedVideos.compactMap(\.views)
        let medianViews = AnalyticsCore.median(views)
        let topViews = views.max()
        let medianRate = AnalyticsCore.median(organicVideos.compactMap(\.likeRate), includingZero: true)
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
                detail: outliers.isEmpty ? "Requires ≥\(CohortOutlierDetector.minimumCohortSize) measured posts per metric" : "≥\(CohortOutlierDetector.minimumMultiplier)× peer median",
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
        let now = Date()
        let selection = videoSelection
        let slice = selection.videos(in: split, now: now)
        let signals = DashboardVideoSelection.outliers(in: slice)
        let ranked = selection.topVideos(in: slice, outliers: signals, library: library, scope: dataScope, now: now)
        let windowSubtitle = split.hiddenTop100Count > 0
            ? "\(activeSliceLabel) · Top \(min(RankingWindow.visibleLimit, ranked.count)) · \(split.hiddenTop100Count) tracked in #51–100"
            : "\(activeSliceLabel) · Top \(min(RankingWindow.visibleLimit, ranked.count))"

        return VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "02",
                title: favoritesOnly ? "Favorited Videos" : "Top 50 Window",
                subtitle: windowSubtitle
            ) {
                HStack(spacing: 8) {
                    if onSyncStats != nil {
                        let batch = DashboardVideoSelection.statsTargets(ranked: ranked, scopedVideos: slice, library: library, scope: dataScope)
                        Button {
                            syncBreakoutStats(batch.videos)
                        } label: {
                            if syncingStats {
                                HStack(spacing: 5) {
                                    ProgressView().controlSize(.mini)
                                    Text("Syncing stats…")
                                }
                            } else {
                                Text(batch.incompleteCount > 0 ? "Sync Stats (\(batch.incompleteCount))" : "Sync Stats")
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        .disabled(batch.videos.isEmpty || syncingStats || deconstructionRunner.state.isRunning)
                        .help("Fetch exact views, likes, publish dates, velocity, and missing follower counts for Breakout & Top Videos")
                    }

                    if deconstructionRunner.state.isRunning {
                        Button("Stop Deconstruct") {
                            deconstructionRunner.cancel()
                        }
                        .buttonStyle(SwissOutlineButtonStyle(destructive: true, compact: true))
                    } else {
                        let pendingCount = ranked.filter { $0.deconstruction == nil }.prefix(5).count
                        Button(pendingCount > 0 ? "Deconstruct Top \(pendingCount)" : "Sync Lesson Files") {
                            runBatchDeconstructTop5()
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: pendingCount == 0, compact: true))
                        .disabled(scrapingTopComments)
                        .help("Download missing breakout videos and run 0–3s Vision OCR + Speech + AI hook deconstruction sequentially")
                    }

                    Button {
                        scrapeTopBreakoutComments(DashboardCommentBatch(videos: ranked))
                    } label: {
                        if scrapingTopComments {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Scraping comments…")
                            }
                        } else {
                            Text("Scrape Top Comments (\(ranked.count))")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(ranked.isEmpty || scrapingTopComments || deconstructionRunner.state.isRunning)
                    .help("Scrape comment sections ONLY for these Breakout & Top Videos to mine frustration, request, and mention opportunities")

                    Button("Explore all \(slice.count) →") {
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
                    .foregroundStyle(SwissColor.ink)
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

                ForEach(ranked) { video in
                    let outlier = signals[video.id]
                    let tracking = library.trackingState(platform: video.platform, handle: video.handle)
                    let paw = library.punchAboveWeight(views: video.views, platform: video.platform, handle: video.handle, in: dataScope)
                    let vpd = effectiveViewsPerDay(for: video)
                    let win = activeRankingWindow ?? video.resultWindow
                    let membership = video.membership(forTerm: term, window: win)
                    let seenDays = video.daysSeen(forTerm: term, window: win)

                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(RankingWindow.rankLabel(membership?.currentRank))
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
                                inspectingPost = video.postKey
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
                                    SwissTag(win == .youtubeShorts ? "SHORT" : "LONG")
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
                    let followers = library.followerCount(platform: creator.platform, handle: creator.handle, in: dataScope)
                    let paw = library.punchAboveWeight(views: creator.bestViews, platform: creator.platform, handle: creator.handle, in: dataScope)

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

                        Text(SwissNumber.compact(Double(creator.totalViews)))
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
        let now = Date()
        let topAds = AnalyticsCore.rankedByVelocity(adVideos, now: now).prefix(4)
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
                    let velocity = effectiveViewsPerDay(for: ad, now: now)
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
                            if let format = ad.marketingFormat { SwissTag(format) }
                            if let hook = ad.hookType { SwissTag(hook, tone: .accent) }
                            if ad.brand == nil && ad.marketingFormat == nil && ad.hookType == nil {
                                Text("Untagged").font(SwissFont.micro).foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 180, alignment: .leading)

                        Text(velocity.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(velocity != nil ? SwissColor.positive : SwissColor.inkTertiary)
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
        let ranked = topBreakoutVideos
        let report = CommentOpportunityAnalyzer.analyze(videos: ranked, customKeywords: customKeywordsForTerm, selectedTopic: term)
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
                        scrapeTopBreakoutComments(DashboardCommentBatch(videos: ranked))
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
                    .disabled(scrapingTopComments || ranked.isEmpty)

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
                Text("No comments collected yet for the \(ranked.count) Breakout & Top Video(s) above. Click Scrape Top Comments to extract frustration, request, and mention opportunities (ignoring short comments, emoji-only comments and internal keys).")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)
            } else {
                Text("\(report.processedCommentCount) comments processed · \(report.ignoredCommentCount) ignored (short, emoji-only or internal keys) · \(report.totalSignals) opportunity signal(s)")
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
                                            if let target = ranked.first(where: { $0.postKey == match.videoPostKey }) {
                                                inspectingPost = target.postKey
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

    private func scrapeTopBreakoutComments(_ batch: DashboardCommentBatch) {
        guard !batch.videos.isEmpty, !scrapingTopComments else { return }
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
            let report = await batch.collect(localBaseURL: baseURL, authHeader: authHeader, save: onSaveComments)
            let summary = report.summary(targetCount: batch.videos.count)
            if report.extractedComments > 0 { statusMessage = summary }
            if !report.failures.isEmpty {
                errorMessage = report.failures.joined(separator: "\n")
            } else if report.extractedComments == 0 {
                errorMessage = summary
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

    private func syncBreakoutStats(_ targets: [Video]) {
        guard let onSyncStats, !syncingStats else { return }
        guard !targets.isEmpty else { return }
        syncingStats = true
        statusMessage = nil
        errorMessage = nil
        let currentTerm = term
        let scope = dataScope
        Task {
            defer { syncingStats = false }
            do {
                let result = try await onSyncStats(targets, currentTerm, scope)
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
        deconstructionRunner.start(videos: topBreakoutVideos, limit: 5, dependencies: batchDeconstruction(dataScope))
    }

    private func generateBrief(_ candidates: DashboardBriefCandidates, format: BriefFormat) {
        guard let brief = candidates.brief(format: format) else {
            errorMessage = "No matching \(format.rawValue) videos saved for \"\(term)\" yet."
            return
        }
        errorMessage = nil
        generatedBrief = brief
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
            Text("This permanently deletes the suggestions and creator search results for \"\(termPendingDelete ?? "")\". Videos and their saved media are removed when used only by this topic.")
        }
    }
}
