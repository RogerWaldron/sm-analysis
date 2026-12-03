import Foundation

/// One render shares the scoped topic and ranking windows. Export takes its own snapshot on demand.
struct DashboardTopic {
    let videos: [Video]
    let platformVideos: [Video]
    let windows: [RankingWindow: WindowPartition]
    let combined: WindowPartition
    let cohort: DashboardCohort

    init(selection: DashboardVideoSelection, library: Library, scope: SessionDataScope, now: Date) {
        videos = selection.topicVideos(in: library, scope: scope)
        let posts = videos.filter { $0.platform == selection.platform }
        platformVideos = posts
        let partitions = Dictionary(uniqueKeysWithValues: RankingWindow.allCases.filter {
            $0.platform == selection.platform
        }.map { window in
            (window, library.windowPartition(forTerm: selection.term, window: window, videos: posts, scope: scope))
        })
        windows = partitions
        combined = (partitions[.youtubeShorts] ?? .empty).combined(with: partitions[.youtubeLong] ?? .empty)
        let split = selection.window.map { partitions[$0] ?? .empty } ?? combined
        cohort = DashboardCohort(selection: selection, split: split, library: library, scope: scope, now: now)
    }

    enum EmptyReason: Equatable {
        case noPlatformVideos, noListedVideos, noFavorites
        case recency(dated: Int, total: Int)
    }

    var emptyReason: EmptyReason? {
        guard cohort.videos.isEmpty else { return nil }
        guard !platformVideos.isEmpty else { return .noPlatformVideos }
        let listed = cohort.split.listedVideos(favoritesOnly: cohort.selection.favoritesOnly)
        guard !listed.isEmpty else {
            return cohort.selection.favoritesOnly ? .noFavorites : .noListedVideos
        }
        return .recency(dated: listed.count { $0.publishedAt != nil }, total: listed.count)
    }
}

struct DashboardCohort {
    let selection: DashboardVideoSelection
    let library: Library
    let scope: SessionDataScope
    let now: Date
    let split: WindowPartition
    let videos: [Video]
    let outliers: [PostKey: PostOutlierSummary]
    let ranked: [Video]

    init(selection: DashboardVideoSelection, library: Library, scope: SessionDataScope, now: Date) {
        let posts = selection.topicVideos(in: library, scope: scope)
        func partition(_ window: RankingWindow) -> WindowPartition {
            library.windowPartition(forTerm: selection.term, window: window, videos: posts, scope: scope)
        }
        let split = selection.window.map(partition) ?? partition(.youtubeShorts).combined(with: partition(.youtubeLong))
        self.init(selection: selection, split: split, library: library, scope: scope, now: now)
    }

    init(selection: DashboardVideoSelection, split: WindowPartition, library: Library, scope: SessionDataScope, now: Date) {
        self.split = split
        self.selection = selection
        self.library = library
        self.scope = scope
        self.now = now
        videos = selection.videos(in: split, now: now)
        outliers = DashboardVideoSelection.outliers(in: videos)
        ranked = selection.topVideos(in: videos, outliers: outliers, library: library, scope: scope, now: now)
    }

    func topCreators(platform: Platform) -> [DerivedTopicCreator] {
        let derived = AnalyticsCore.deriveTopicCreators(
            from: videos.map(CreatorAggregationInput.init(video:)),
            postOutliers: outliers,
            fallbackPlatform: platform
        )

        let sorted: [DerivedTopicCreator] = switch selection.sort {
        case .punchAboveWeight:
            derived.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.bestViews, platform: lhs.platform, handle: lhs.handle, in: scope)
                let rRatio = library.punchAboveWeight(views: rhs.bestViews, platform: rhs.platform, handle: rhs.handle, in: scope)
                return AnalyticsCore.descending(lRatio, rRatio, tie: (lhs.totalViews ?? -1) > (rhs.totalViews ?? -1))
            }
        case .totalViews:
            derived.sorted { lhs, rhs in
                if lhs.totalViews != rhs.totalViews { return (lhs.totalViews ?? -1) > (rhs.totalViews ?? -1) }
                return lhs.videoCount > rhs.videoCount
            }
        default:
            derived
        }
        return Array(sorted.prefix(10))
    }

    var sortAvailabilityNote: String? {
        switch selection.sort {
        case .windowRank:
            return nil
        case .outlier:
            return outliers.isEmpty ? "No qualifying breakouts. Showing Total Views." : nil
        case .rising:
            let count = videos.filter { $0.viewsDelta != nil }.count
            return count == 0
                ? "No measured view changes yet — run Refresh All on another day to track +views momentum."
                : "Momentum delta available for \(count)/\(videos.count) videos."
        case .viewsPerDay:
            let count = videos.filter { AnalyticsCore.effectiveViewsPerDay(for: $0, now: now) != nil }.count
            return count == 0
                ? "0/\(videos.count) videos have a daily rate — showing Total Views."
                : "Velocity data available for \(count)/\(videos.count) videos."
        case .punchAboveWeight:
            let count = videos.filter { library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle, in: scope) != nil }.count
            return count == 0
                ? "Views and a positive follower count are required for Views ÷ Followers."
                : "Follower ratio available for \(count)/\(videos.count) videos."
        case .newest:
            let count = videos.filter { $0.publishedAt != nil }.count
            return count == 0 ? "No publish dates recorded — ordered by scrape date." : nil
        case .totalViews:
            return nil
        }
    }

    func researchReport() -> String {
        ResearchExporter.nicheReportMarkdown(
            selection: selection, scope: scope, now: now, platform: selection.platform, sliceLabel: selection.sliceLabel, scopedVideos: videos,
            topVideos: ranked, outliers: outliers, hashtags: selection.organicHashtags(in: videos),
            comments: ResearchExporter.customerQuotes(from: ranked)
        )
    }
}

struct DashboardCreatorCoverage {
    let total: Int
    let tracked: Int
    let missingFollowers: [CreatorHandle]

    init(videos: [Video], platform: Platform, library: Library, scope: SessionDataScope) {
        let handles = Set(videos.map(\.handle).filter { !$0.isPlaceholder })
        total = handles.count
        tracked = handles.count {
            let state = library.trackingState(platform: platform, handle: $0)
            return state.content || state.ads
        }
        missingFollowers = handles.filter {
            $0.canFetchFollowerCount && library.followerCount(platform: platform, handle: $0, in: scope) == nil
        }.sorted()
    }
}
