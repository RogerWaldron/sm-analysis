import Foundation

enum AdTopics {
    private static func topics(of ad: Video) -> [String] {
        [ad.topic].compactMap { $0 } + ad.windowMemberships.filter { $0.status != .dropped }.map(\.term)
    }

    static func choices(in ads: [Video], including selected: String? = nil) -> [String] {
        (ads.flatMap(topics) + [selected].compactMap { $0 }).map(\.trimmingUnicodeWhitespace)
            .filter { !$0.isEmpty }.sorted().uniqued(by: AnalyticsCore.normalizedTerm)
    }

    static func ads(_ ads: [Video], matching selected: String?) -> [Video] {
        guard let selected else { return ads }
        let key = AnalyticsCore.normalizedTerm(selected)
        return ads.filter { matches($0, key: key) }
    }

    private static func matches(_ ad: Video, key: String) -> Bool {
        topics(of: ad).contains { AnalyticsCore.normalizedTerm($0) == key }
    }

    static func sourcePredicate(for topic: String?) -> (Video, SessionDataScope) -> Bool {
        let key = topic.map(AnalyticsCore.normalizedTerm)
        return { video, _ in video.isLikelyAd && (key.map { matches(video, key: $0) } ?? true) }
    }

    static func retainedTopic(_ topic: String?, on platform: Platform, in videos: [Video]) -> String? {
        guard let topic else { return nil }
        let matchesSource = sourcePredicate(for: topic)
        let exists = videos.contains { video in
            video.platform == platform && video.allObservedSessions.contains { session in
                let scope = SessionDataScope(session: session)
                return video.projected(in: scope).map { matchesSource($0, scope) } == true
            }
        }
        return exists ? topic : nil
    }
}

enum AdSort: String, CaseIterable, Identifiable {
    case views = "Views"
    case velocity = "Velocity (views/day)"
    case daysActive = "Days active"
    case outlierScore = "Outlier score"
    case likeRate = "Like rate"
    case likes = "Likes"
    case shares = "Shares"
    case newest = "Newest"

    var id: String { rawValue }

    fileprivate func ranked(_ ads: [Video], outliers: [PostKey: PostOutlierSummary], now: Date) -> [Video] {
        func descending<Value: Comparable>(_ value: (Video) -> Value) -> [Video] {
            ads.sorted { lhs, rhs in
                let left = value(lhs), right = value(rhs)
                return left == right ? Video.byViewsThenKey(lhs, rhs) : left > right
            }
        }
        switch self {
        case .views: return ads.sorted(by: Video.byViewsThenKey)
        case .velocity: return AnalyticsCore.rankedByVelocity(ads, now: now)
        case .daysActive: return descending { $0.daysActive ?? -1 }
        case .outlierScore:
            return ads.sorted {
                BreakoutLift.descending(outliers[$0.id]?.best?.lift, outliers[$1.id]?.best?.lift, tie: Video.byViewsThenKey($0, $1))
            }
        case .likeRate:
            return ads.sorted {
                AnalyticsCore.descending(BreakoutRate($0.metrics), BreakoutRate($1.metrics), tie: Video.byViewsThenKey($0, $1))
            }
        case .likes: return descending { $0.likes ?? -1 }
        case .shares: return descending { $0.shares ?? -1 }
        case .newest: return descending { $0.publishedAt ?? $0.checkedAt }
        }
    }
}

struct AdTagFilter {
    let choices: [String]
    let selection: String?
    private let selectedKey: String?

    init(_ values: [String?], selected: String?) {
        let choices = values.compactMap(CreativeDeconstruction.nonblank).sorted().uniqued(by: Self.key)
        self.choices = choices
        let requested = selected.flatMap(CreativeDeconstruction.nonblank).map(Self.key)
        selection = choices.first { Self.key($0) == requested }
        selectedKey = selection.map(Self.key)
    }

    private static func key(_ value: String) -> String {
        value.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    func matches(_ value: String?) -> Bool {
        selectedKey == nil || CreativeDeconstruction.nonblank(value).map(Self.key) == selectedKey
    }
}

struct AdExplorerRows {
    enum EmptyReason { case platform, source, filters, noOutliers }

    let platformCounts: [Platform: Int]
    let candidates: [Video]
    let topics: [String]
    let brands: AdTagFilter
    let formats: AdTagFilter
    let savedCount: Int
    let outliers: [PostKey: PostOutlierSummary]
    let visible: [Video]
    let eligibleDownloads: Set<PostKey>
    let emptyReason: EmptyReason?

    init(videos: [Video], platform: Platform, scope: SessionDataScope, topic: String?,
         brand: String? = nil, format: String? = nil, download: DownloadFilter = .all,
         outliersOnly: Bool = false, sort: AdSort = .views, now: Date,
         detect: ([OutlierMetricItem<PostKey>]) -> [PostKey: PostOutlierSummary] = CohortOutlierDetector.detect(in:)) {
        platformCounts = videos.reduce(into: [:]) { counts, video in
            if video.matchesInAnySession(\.isLikelyAd) { counts[video.platform, default: 0] += 1 }
        }
        candidates = videos.filter { $0.platform == platform }
        let ads = candidates.compactMap { $0.projected(in: scope) }.filter(\.isLikelyAd)
        topics = AdTopics.choices(in: ads, including: topic)
        let brands = AdTagFilter(ads.map(\.brand), selected: brand)
        let formats = AdTagFilter(ads.map(\.resolvedMarketingFormat), selected: format)
        self.brands = brands
        self.formats = formats
        savedCount = ads.count(where: \.downloaded)
        let cohort = AdTopics.ads(ads, matching: topic)
        let outliers = detect(cohort.map { OutlierMetricItem(id: $0.id, video: $0) })
        self.outliers = outliers
        let filtered = cohort.filter { video in
            (download == .all || video.downloaded == (download == .saved)) &&
                (!outliersOnly || outliers[video.id] != nil) &&
                brands.matches(video.brand) && formats.matches(video.resolvedMarketingFormat)
        }
        visible = sort.ranked(filtered, outliers: outliers, now: now)
        eligibleDownloads = Set(visible.lazy.filter { !$0.downloaded }.map(\.id))

        if !visible.isEmpty {
            emptyReason = nil
        } else if platformCounts[platform] == nil {
            emptyReason = .platform
        } else if ads.isEmpty && (topic == nil || AdTopics.retainedTopic(topic, on: platform, in: candidates) != nil) {
            emptyReason = .source
        } else if outliersOnly && !cohort.isEmpty && outliers.isEmpty {
            emptyReason = .noOutliers
        } else {
            emptyReason = .filters
        }
    }

    func selectedDownloads(_ chosen: Set<PostKey>) -> [Video] {
        guard !chosen.isEmpty else { return [] }
        return visible.filter { eligibleDownloads.contains($0.id) && chosen.contains($0.id) }
    }

    func briefSources(checked: [Video], inspected: Video?) -> [Video] {
        if !checked.isEmpty { return checked }
        if let inspected { return [inspected] }
        return Array(visible.prefix(5))
    }
}

/// The file picker edits only the TikTok fallback. Account-managed credentials have their own menu.
enum AdCookiePicker {
    static func label(for platform: Platform, fallbackPath: String, isReadable: (String) -> Bool) -> String? {
        guard platform == .tiktok else { return nil }
        guard !fallbackPath.isEmpty, isReadable(fallbackPath) else { return "Cookie File" }
        return URL(fileURLWithPath: fallbackPath).lastPathComponent
    }
}
