import Foundation

enum WorkspaceRoute: Hashable, Sendable {
    case allVideos
    case risingFeed
    case nicheExplorer
    case adExplorer
    case creatorPipeline
    case hookBank
    case videoCreator
    case scorecard
    case archive
    case help
    case analyticsHelp
    case topic(String)
    case playlist(String)
    case creator(String)
}

struct WorkspaceNavigation {
    enum TopicAction { case archive, restore, delete }

    struct Request {
        let action: TopicAction
        let term: String
        fileprivate let visitID: UUID
        fileprivate let id = UUID()
    }

    private(set) var route: WorkspaceRoute = .allVideos
    private(set) var dashboardEntry: DashboardEntry?
    private(set) var galleryScope: SessionDataScope?

    func galleryLibrary(in library: Library) -> Library {
        galleryScope.map { library.scoped(to: $0) } ?? library
    }
    var nicheQuery = ""
    var adTopic: String?
    private(set) var visitID = UUID()
    private var pending: UUID?

    mutating func visit(_ destination: WorkspaceRoute, explorerTopic: String? = nil, dashboard: DashboardEntry? = nil,
                        galleryScope: SessionDataScope? = nil) {
        visitID = UUID()
        cancelPendingNavigation()
        route = destination
        dashboardEntry = nil
        self.galleryScope = destination == .allVideos ? galleryScope : nil
        switch destination {
        case .topic: dashboardEntry = dashboard
        case .adExplorer: adTopic = explorerTopic
        case .nicheExplorer: nicheQuery = explorerTopic ?? ""
        default: break
        }
    }

    mutating func cancelPendingNavigation() { pending = nil }

    mutating func begin(_ action: TopicAction, term: String) -> Request {
        let request = Request(action: action, term: term, visitID: visitID)
        pending = request.id
        return request
    }

    mutating func finish(_ request: Request) -> WorkspaceRoute? {
        guard visitID == request.visitID else { return nil }
        let key = AnalyticsCore.normalizedTerm(request.term)
        func matches(_ term: String?) -> Bool {
            term.map(AnalyticsCore.normalizedTerm) == key
        }

        if case .delete = request.action {
            if matches(nicheQuery) { nicheQuery = "" }
            if matches(adTopic) { adTopic = nil }
        }
        guard pending == request.id else { return nil }
        pending = nil
        switch request.action {
        case .restore:
            return .topic(request.term)
        case .archive:
            if case .topic(let term) = route, matches(term) { return .archive }
        case .delete:
            if case .topic(let term) = route, matches(term) { return .allVideos }
        }
        return nil
    }
}

enum AdOverrideState: String, Sendable {
    case auto
    case ad
    case organic
}

enum TopicWorkspaceState: String, Sendable {
    case active
    case saved
    case archived
}

enum ScorecardFormatFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case tiktok = "TikTok"
    case ytShorts = "YT Shorts"
    case ytLong = "YT Long-Form"

    var id: String { rawValue }
}

struct DashboardEntry: Hashable, Sendable {
    let scope: SessionDataScope
    let platform: Platform?
    let youtube: YouTubeFormatTab

    init(scope: SessionDataScope, platform: Platform?, youtube: YouTubeFormatTab = .all) {
        self.scope = scope
        self.platform = platform
        self.youtube = youtube
    }

    func dashboardTabs(for term: String, in library: Library) -> (platform: Platform, youtube: YouTubeFormatTab) {
        (platform ?? library.dashboardPlatform(for: term, scope: scope, retaining: .tiktok), youtube)
    }
}

struct CreatorConcentration: Equatable, Sendable {
    enum Band { case open, moderate, dominated }

    let handle: String
    private let views: Int128
    private let totalViews: Int128

    static func measured(in videos: [Video]) -> Self? {
        var byCreator: [String: (handle: String, views: Int128)] = [:]
        var total: Int128 = 0
        for post in videos {
            guard let views = post.views, views > 0 else { continue }
            guard !post.handle.isPlaceholder else { return nil }
            var creator = byCreator[post.creatorId] ?? (post.handle.rawValue, 0)
            creator.handle = min(creator.handle, post.handle.rawValue)
            creator.views += Int128(views)
            byCreator[post.creatorId] = creator
            total += Int128(views)
        }
        let leader = byCreator.max { lhs, rhs in
            if lhs.value.views != rhs.value.views { return lhs.value.views < rhs.value.views }
            return lhs.key > rhs.key
        }
        return leader.map { Self(handle: $0.value.handle, views: $0.value.views, totalViews: total) }
    }

    var share: Double { Double(views) / Double(totalViews) }

    var band: Band {
        let scaled = views.multipliedFullWidth(by: 20)
        if scaled < totalViews.multipliedFullWidth(by: 7) { return .open }
        if scaled <= totalViews.multipliedFullWidth(by: 13) { return .moderate }
        return .dominated
    }

    func hasLowerShare(than other: Self) -> Bool {
        views.multipliedFullWidth(by: other.totalViews) < other.views.multipliedFullWidth(by: totalViews)
    }
}

struct FormatSliceMetrics: Equatable, Sendable {
    let videoCount: Int
    let outlierCount: Int
    let adCount: Int
    let adPercent: Double?
    let concentration: CreatorConcentration?
    var topCreatorHandle: String? { concentration?.handle }
    var topCreatorShare: Double? { concentration?.share }
    let uniqueCreators: Int
    let reach: ViewMedian?
    var medianViews: Double? { reach?.value }
    let maxViews: Int?
    let opportunityScore: Int

    func hasHigherAdShare(than other: Self) -> Bool {
        let lhs = adPercent ?? -1
        let rhs = other.adPercent ?? -1
        return lhs != rhs ? lhs > rhs : adCount > other.adCount
    }
}

struct NicheScorecardRow: Identifiable, Sendable {
    let term: String
    let scope: SessionDataScope
    let isKeptNiche: Bool
    let tiktokSlice: FormatSliceMetrics
    let ytShortsSlice: FormatSliceMetrics
    let ytLongSlice: FormatSliceMetrics
    let allSlice: FormatSliceMetrics

    var id: String { AnalyticsCore.normalizedTerm(term) }

    func dashboardSelection(for format: ScorecardFormatFilter) -> DashboardEntry {
        switch format {
        case .all: DashboardEntry(scope: scope, platform: nil)
        case .tiktok: DashboardEntry(scope: scope, platform: .tiktok)
        case .ytShorts: DashboardEntry(scope: scope, platform: .youtube, youtube: .shorts)
        case .ytLong: DashboardEntry(scope: scope, platform: .youtube, youtube: .longForm)
        }
    }

    func metrics(for format: ScorecardFormatFilter) -> FormatSliceMetrics {
        switch format {
        case .all: allSlice
        case .tiktok: tiktokSlice
        case .ytShorts: ytShortsSlice
        case .ytLong: ytLongSlice
        }
    }

    func bestChannelLabel(for format: ScorecardFormatFilter) -> (name: String, reach: ViewMedian)? {
        let channels: [ScorecardFormatFilter] = format == .all ? [.tiktok, .ytShorts, .ytLong] : [format]
        return channels.compactMap { channel in
            metrics(for: channel).reach.map { (name: channel.rawValue, reach: $0) }
        }.max { $0.reach < $1.reach }
    }

    static func byMedianReach(_ rows: [Self], format: ScorecardFormatFilter) -> [Self] {
        rows.sorted { AnalyticsCore.descending($0.metrics(for: format).reach, $1.metrics(for: format).reach, tie: false) }
    }

    static func highestMedianReach(in rows: [Self], format: ScorecardFormatFilter) -> (term: String, channel: String, median: Double)? {
        let winner = rows.lazy.compactMap { row in
            row.bestChannelLabel(for: format).map { (term: row.term, channel: $0.name, reach: $0.reach) }
        }.min {
            if $0.reach != $1.reach { return $0.reach > $1.reach }
            return AnalyticsCore.normalizedTerm($0.term) < AnalyticsCore.normalizedTerm($1.term)
        }
        return winner.map { ($0.term, $0.channel, $0.reach.value) }
    }

    static func mostOpen(in rows: [Self], format: ScorecardFormatFilter) -> Self? {
        rows.lazy.compactMap { row in
            row.metrics(for: format).concentration.map { (row: row, concentration: $0) }
        }.min {
            if $0.concentration.hasLowerShare(than: $1.concentration) { return true }
            if $1.concentration.hasLowerShare(than: $0.concentration) { return false }
            return $0.row.id < $1.row.id
        }?.row
    }

    static func highestCommercialIntent(in rows: [Self], format: ScorecardFormatFilter) -> Self? {
        rows.lazy.filter { $0.metrics(for: format).adCount > 0 }.min { lhs, rhs in
            let a = lhs.metrics(for: format), b = rhs.metrics(for: format)
            if a.adPercent != b.adPercent || a.adCount != b.adCount { return a.hasHigherAdShare(than: b) }
            return lhs.id < rhs.id
        }
    }
}

struct DerivedTopicCreator: Identifiable, Sendable {
    let platform: Platform
    let handle: CreatorHandle
    let videoCount: Int
    let sponsoredCount: Int
    let totalViews: Int128?
    let bestViews: Int?
    let outlierVideoCount: Int
    let bestVideoOutlier: PostOutlierSummary?
    let creatorOutlier: PostOutlierSummary?

    var id: AccountKey { AccountKey(platform: platform, handle: handle) }
    var bestOutlierSignal: OutlierSignal? {
        guard let post = bestVideoOutlier?.best else { return creatorOutlier?.best }
        guard let creator = creatorOutlier?.best else { return post }
        return creator.lift > post.lift ? creator : post
    }
    var bestOutlierMultiplier: Double {
        bestOutlierSignal?.multiplier ?? 0
    }
    var outlierDetailTooltip: String? {
        let lines = (bestVideoOutlier?.signals ?? []).map(\.detailText)
            + (creatorOutlier?.signals ?? []).map { "Creator total: \($0.detailText)" }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

struct CreatorAggregationInput: Sendable {
    let platform: Platform
    let handle: CreatorHandle
    let postKey: PostKey
    let counts: EngagementMetrics
    let pairedMetrics: EngagementMetrics
    let isLikelyAd: Bool

    init(platform: Platform, handle: CreatorHandle, postKey: PostKey, metrics: EngagementMetrics,
         isLikelyAd: Bool, latestCounts: EngagementMetrics? = nil) {
        self.platform = platform
        self.handle = handle
        self.postKey = postKey
        self.counts = latestCounts ?? metrics
        self.pairedMetrics = metrics
        self.isLikelyAd = isLikelyAd
    }

    init(video: Video) {
        self.init(platform: video.platform, handle: video.handle, postKey: video.postKey,
                  metrics: video.metrics, isLikelyAd: video.isLikelyAd,
                  latestCounts: EngagementMetrics(views: video.views, likes: video.likes,
                                                  comments: video.comments, shares: video.shares))
    }
}

/// Pure, referentially transparent analytics functions.
/// Every time-dependent calculation accepts `now: Date` explicitly rather than reading global clock state.
enum AnalyticsCore {
    static func normalizedTerm(_ raw: String) -> String {
        raw.trimmingUnicodeWhitespace.lowercased().precomposedStringWithCanonicalMapping
    }

    /// Scale the decimal digits before rounding. Converting to Double first can move a half tie.
    static func parseCompactCount(_ raw: String, includingZero: Bool = false, requireExact: Bool = false) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = text.wholeMatch(of: /([0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.([0-9]+))?\s*([kmb])?/) else { return nil }
        guard requireExact || match.2 == nil || match.3 != nil else { return nil }
        let scale = switch match.3 {
        case "k": 3
        case "m": 6
        case "b": 9
        default: 0
        }
        let fraction = match.2 ?? ""
        let retained = fraction.prefix(scale)
        let remainder = fraction.dropFirst(scale)
        if requireExact && remainder.contains(where: { $0 != "0" }) { return nil }
        let whole = match.1.replacingOccurrences(of: ",", with: "")
        let digits = whole + retained + String(repeating: "0", count: scale - retained.count)
        guard let count = Int(digits) else { return nil }
        if let next = remainder.first, next >= "5" {
            return count < Int.max ? count + 1 : nil
        }
        return includingZero || count > 0 ? count : nil
    }

    static func videoViewCount(in text: String, acceptsBareCount: Bool = false) -> Int? {
        let lower = text.lowercased()
        let token: String
        if let match = lower.firstMatch(of: /(?:^|[^\w.,+−\-])([0-9][0-9.,]*\s*[kmb]?)\s+views?\b/) {
            token = String(match.1)
        } else if acceptsBareCount {
            token = lower.trimmingCharacters(in: .whitespacesAndNewlines)
        } else { return nil }
        return parseCompactCount(token, includingZero: true)
    }

    static func computeFormatSlice(
        videos: [Video],
        outlierCount: Int,
        medianOverride: ViewMedian? = nil
    ) -> FormatSliceMetrics {
        let adCount = videos.filter(\.isLikelyAd).count
        let adPercent = videos.isEmpty ? nil : Double(adCount) / Double(videos.count)

        let concentration = CreatorConcentration.measured(in: videos)
        let measuredViews = videos.compactMap(\.views)
        let med = medianOverride ?? ViewMedian(measuredViews)
        let bestMed = med?.value ?? 0
        let reachScore = bestMed > 0 ? min(45.0, max(0.0, (log10(bestMed) - 2.0) * 11.25)) : 0.0
        let opennessScore = concentration.map { (1 - $0.share) * 25 } ?? 10
        let breakoutRate = videos.isEmpty ? 0.0 : Double(outlierCount) / Double(videos.count)
        let breakoutScore = min(15.0, breakoutRate * 60.0)
        let commercialScore = min(15.0, (adPercent ?? 0) * 75.0)
        let score = videos.isEmpty ? 0 : Int((reachScore + opennessScore + breakoutScore + commercialScore).rounded())

        return FormatSliceMetrics(
            videoCount: videos.count,
            outlierCount: outlierCount,
            adCount: adCount,
            adPercent: adPercent,
            concentration: concentration,
            uniqueCreators: Set(videos.lazy.filter { !$0.handle.isPlaceholder }.map(\.creatorId)).count,
            reach: med,
            maxViews: measuredViews.max(),
            opportunityScore: score
        )
    }

    static func scorecardRows(for terms: [String], videos: [Video], savedNiches: Set<String>, scope: SessionDataScope) -> [NicheScorecardRow] {
        guard !terms.isEmpty else { return [] }
        let scopedVideos = videos.compactMap { $0.projected(in: scope) }
        return terms.map { buildScorecardRow(for: $0, scopedVideos: scopedVideos, savedNiches: savedNiches, scope: scope) }
    }

    private static func buildScorecardRow(
        for term: String,
        scopedVideos: [Video],
        savedNiches: Set<String>,
        scope: SessionDataScope
    ) -> NicheScorecardRow {
        let q = normalizedTerm(term)
        let videos = scopedVideos.filter { $0.matchesTerm(term, in: scope) }
        let groups = Dictionary(grouping: videos) { $0.summaryWindow(normalizedTerm: q) }
        func slice(_ window: RankingWindow) -> FormatSliceMetrics {
            let posts = groups[window, default: []]
            let outliers = CohortOutlierDetector.detect(in: posts.map { OutlierMetricItem(id: $0.postKey, video: $0) })
            return computeFormatSlice(videos: posts, outlierCount: outliers.count)
        }
        let ttSlice = slice(.tiktok), ytShortSlice = slice(.youtubeShorts), ytLongSlice = slice(.youtubeLong)
        let bestAllMed = [ttSlice.reach, ytShortSlice.reach, ytLongSlice.reach].compactMap { $0 }.max()
        let allSlice = computeFormatSlice(
            videos: videos,
            outlierCount: ttSlice.outlierCount + ytShortSlice.outlierCount + ytLongSlice.outlierCount,
            medianOverride: bestAllMed
        )

        return NicheScorecardRow(
            term: term,
            scope: scope,
            isKeptNiche: savedNiches.contains(q),
            tiktokSlice: ttSlice,
            ytShortsSlice: ytShortSlice,
            ytLongSlice: ytLongSlice,
            allSlice: allSlice
        )
    }

    static func deriveTopicCreators(
        from items: [CreatorAggregationInput],
        postOutliers: [PostKey: PostOutlierSummary],
        fallbackPlatform: Platform
    ) -> [DerivedTopicCreator] {
        guard !items.isEmpty else { return [] }
        let grouped = Dictionary(grouping: items.filter { !$0.handle.isPlaceholder }, by: \.handle)

        let totals = grouped.mapValues { group in
            func sum(_ metric: KeyPath<EngagementMetrics, Int?>) -> Int128? {
                let counts = group.compactMap { $0.counts[keyPath: metric] }.filter { $0 >= 0 }
                return counts.isEmpty ? nil : counts.reduce(Int128.zero) { $0 + Int128($1) }
            }
            var pairedViews: Int128 = 0, pairedLikes: Int128 = 0
            for item in group {
                guard let views = item.pairedMetrics.views, views > 0, let likes = item.pairedMetrics.likes, likes >= 0 else { continue }
                pairedViews += Int128(views)
                pairedLikes += Int128(likes)
            }
            let rate = BreakoutRate(likes: pairedLikes, views: pairedViews)
            return (views: sum(\.views), likes: sum(\.likes), comments: sum(\.comments), shares: sum(\.shares), likeRate: rate)
        }
        let cohortItems = totals.map { handle, counts in
            OutlierMetricItem(id: handle, totalViews: counts.views, likes: counts.likes,
                              comments: counts.comments, shares: counts.shares, likeRate: counts.likeRate)
        }
        let creatorOutliers = CohortOutlierDetector.detect(in: cohortItems)

        let derived: [DerivedTopicCreator] = grouped.map { handle, group in
            let displayHandle = group.map(\.handle).min { $0.rawValue < $1.rawValue } ?? handle
            let platform = group.first?.platform ?? fallbackPlatform
            let viewsList = group.compactMap(\.counts.views).filter { $0 >= 0 }
            let matchingOutliers = group.compactMap { item in
                postOutliers[item.postKey].map { (key: item.postKey, summary: $0) }
            }
            let bestPost = matchingOutliers.min {
                BreakoutLift.descending($0.summary.best?.lift, $1.summary.best?.lift,
                    tie: ($0.key.platform.rawValue, $0.key.postId) < ($1.key.platform.rawValue, $1.key.postId))
            }
            return DerivedTopicCreator(
                platform: platform,
                handle: displayHandle,
                videoCount: group.count,
                sponsoredCount: group.filter(\.isLikelyAd).count,
                totalViews: totals[handle]?.views,
                bestViews: viewsList.max(),
                outlierVideoCount: matchingOutliers.count,
                bestVideoOutlier: bestPost?.summary,
                creatorOutlier: creatorOutliers[handle]
            )
        }

        func breaksTie(_ lhs: DerivedTopicCreator, _ rhs: DerivedTopicCreator) -> Bool {
            if lhs.totalViews != rhs.totalViews {
                return (lhs.totalViews ?? -1) > (rhs.totalViews ?? -1)
            }
            if lhs.videoCount != rhs.videoCount {
                return lhs.videoCount > rhs.videoCount
            }
            return lhs.handle < rhs.handle
        }
        return derived.sorted {
            BreakoutLift.descending($0.bestOutlierSignal?.lift, $1.bestOutlierSignal?.lift, tie: breaksTie($0, $1))
        }
    }

    /// Linearly interpolate finite measurements. Clamp outside [0, 1]. NaN has no position.
    static func quantile(count: Int, fraction: Double, valueAt: (Int) -> Double) -> Double? {
        guard count > 0, !fraction.isNaN else { return nil }
        if count == 1 || fraction <= 0 { return valueAt(0) }
        if fraction >= 1 { return valueAt(count - 1) }

        // Multiply the integer span by the 53-bit significand before rounding.
        // Swift's nonmasking right shift yields zero for shifts beyond the word width.
        let bits = Double.significandBitCount
        let shift = bits - fraction.exponent
        let significand = UInt128(fraction.significand * Double(UInt64(1) << bits))
        let position = UInt128(count - 1) * significand
        let index = position >> shift
        let remainder = position - (index << shift)
        let lower = valueAt(Int(index))
        guard remainder != 0 else { return lower }
        let upper = valueAt(Int(index) + 1)
        let weight = Double(sign: .plus, exponent: -shift, significand: Double(remainder))
        if lower.sign != upper.sign { return lower * (1 - weight) + upper * weight }
        return lower + (upper - lower) * weight
    }

    static func median(_ values: [Double], includingZero: Bool = false) -> Double? {
        let sorted = values.filter { $0 > 0 || (includingZero && $0 == 0) }.sorted()
        return quantile(count: sorted.count, fraction: 0.5) { sorted[$0] }
    }

    static func median(_ values: [Int]) -> Double? {
        ViewMedian(values)?.value
    }

    static func video(_ video: Video, matchesTerm term: String, includeHandle: Bool = false) -> Bool {
        let q = normalizedTerm(term)
        guard !q.isEmpty else { return false }
        let inTopic = video.topic?.lowercased().contains(q) == true
        let inTitle = video.title?.lowercased().contains(q) == true
        let inTags = video.hashtags.contains { normalizedTerm($0).contains(q) }
        let inHandle = includeHandle && video.handle.canonical.contains(q)
        return video.windowMemberships.contains { normalizedTerm($0.term) == q } || inTopic || inTitle || inTags || inHandle
    }

    static func videos(in library: Library, matchingTerm term: String, includeHandle: Bool = false) -> [Video] {
        library.videos.filter { post in
            post.matchesInAnySession { video($0, matchesTerm: term, includeHandle: includeHandle) }
        }
    }

    static func viewsPerDay(views: Int?, publishedAt: Double, now: Date) -> Double? {
        let age = now.timeIntervalSince1970 - publishedAt
        guard let views, views >= 0, age >= 0 else { return nil }
        return Double(views) / max(1, age / 86_400)
    }

    static func effectiveViewsPerDay(for video: Video, now: Date) -> Double? {
        if let published = video.publishedAt, video.views != nil {
            return viewsPerDay(views: video.views, publishedAt: published, now: now)
        }
        return video.viewsPerDay.flatMap { $0 >= 0 ? $0 : nil }
    }

    /// Known values rank highest first, followed by missing values. Each list owns its tie rule.
    static func descending<T: Comparable>(_ lhs: T?, _ rhs: T?, tie: @autoclosure () -> Bool) -> Bool {
        switch (lhs, rhs) {
        case let (l?, r?) where l != r: l > r
        case (.some, .none): true
        case (.none, .some): false
        default: tie()
        }
    }

    static func rankedByVelocity(_ videos: [Video], now: Date) -> [Video] {
        videos.sorted { lhs, rhs in
            let left = effectiveViewsPerDay(for: lhs, now: now) ?? -1
            let right = effectiveViewsPerDay(for: rhs, now: now) ?? -1
            if left != right { return left > right }
            return Video.byViewsThenKey(lhs, rhs)
        }
    }

    static func rankedByMomentum(_ videos: [Video]) -> [Video] {
        videos.sorted { lhs, rhs in
            switch (lhs.viewsDelta, rhs.viewsDelta) {
            case let (left?, right?) where left != right: return left > right
            case (.some, .none): return true
            case (.none, .some): return false
            default: return Video.byViewsThenKey(lhs, rhs)
            }
        }
    }

    static func compactAgeText(for publishedAt: Double?, now: Date) -> String? {
        guard let publishedAt else { return nil }
        let age = now.timeIntervalSince1970 - publishedAt
        guard age >= 0, let days = Int(exactly: (age / 86_400).rounded(.down)) else { return nil }
        if days < 1 { return "0d" }
        if days < 30 { return "\(days)d" }
        if days < 365 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }

    static func isWithinRecency(_ publishedAt: Double?, maxAgeSeconds: Double?, now: Date) -> Bool {
        guard let maxAgeSeconds else { return true }
        guard let publishedAt else { return false }
        let age = now.timeIntervalSince1970 - publishedAt
        return age >= 0 && age <= maxAgeSeconds
    }

    static func postURL(for video: Video) -> URL? {
        video.platform.postURL(postId: video.postId, handle: video.handle, isShort: video.isYouTubeShort)
    }

    static func profileURL(platform: Platform, handle: CreatorHandle) -> URL? {
        platform.profileURL(handle: handle)
    }
}
