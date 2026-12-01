import SwiftUI

enum RisingSignalKind: String, CaseIterable, Identifiable, Sendable {
    case momentum = "Rising +Views"
    case breakout = "Breakout Outlier"
    case newAd = "New Ad"

    var id: String { rawValue }
}

enum RisingFeedFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All Signals"
    case momentum = "Rising +Views"
    case breakouts = "Breakouts"
    case ads = "Ads"

    var id: String { rawValue }

    func includes(_ item: RisingFeedItem) -> Bool {
        switch self {
        case .all: true
        case .momentum: item.kinds.contains(.momentum)
        case .breakouts: item.kinds.contains(.breakout)
        case .ads: item.kinds.contains(.newAd)
        }
    }
}

struct RisingFeedItem: Identifiable, Sendable {
    let video: Video
    let kinds: [RisingSignalKind]
    let deltaViews: Int?
    let deltaPercent: Double?
    let outlierMultiplier: Double?
    let viewsPerDay: Double?
    let isUnread: Bool

    let views: Int?
    let engagement: EngagementMetrics

    var id: PostKey { video.postKey }
    var engagementRate: Double? { engagement.engagementRate }

    var engagementHelpText: String {
        guard let views = engagement.views, views > 0 else { return "Engagement rate unavailable (no positive view count in this observation)" }
        let parts: [String] = [
            engagement.likes.map { "\($0.formatted()) likes" },
            engagement.comments.map { "\($0.formatted()) comments" },
            engagement.shares.map { "\($0.formatted()) shares" },
        ].compactMap { $0 }
        guard !parts.isEmpty else { return "Engagement rate unavailable (no likes, comments, or shares)" }
        return "(\(parts.joined(separator: " + "))) ÷ \(views.formatted()) views"
    }

    var primaryRankScore: Double {
        let deltaScore = Double(deltaViews ?? 0)
        let multBoost = (outlierMultiplier ?? 0) * 10_000.0
        let velocityScore = viewsPerDay ?? 0
        return deltaScore + multBoost + velocityScore
    }
}

struct RisingFeedReadState {
    private let legacyCutoff: Double
    private var cutoffs: [String: Double]
    private static let key = "SMAnalysis.risingFeedReadCutoffs"

    init(defaults: UserDefaults = .standard) {
        legacyCutoff = defaults.double(forKey: "SMAnalysis.risingFeedLastSeenAt")
        cutoffs = defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:]
    }

    private func key(for scope: SessionDataScope) -> String {
        switch scope {
        case .anonymous: "anonymous"
        case .allAccounts: "allAccounts"
        case .account(let name): "account:" + SessionDataScope.accountKey(name)
        }
    }

    func lastSeenAt(in scope: SessionDataScope) -> Double {
        max(legacyCutoff, cutoffs[key(for: scope)] ?? 0)
    }

    @MainActor mutating func markAllSeen(in scope: SessionDataScope, through now: Date, defaults: UserDefaults = .standard) {
        self = Self(defaults: defaults)
        cutoffs[key(for: scope)] = max(lastSeenAt(in: scope), now.timeIntervalSince1970)
        defaults.set(cutoffs, forKey: Self.key)
    }
}

private struct RisingFeedEvidence {
    let video: Video
    let counts: LatestTotals
    let paired: EngagementMetrics

    init(video: Video, now: Date) {
        self.video = video
        let instant = now.timeIntervalSince1970
        func measured(_ count: Int?) -> Int? {
            count.flatMap { $0 >= 0 && video.checkedAt <= instant ? $0 : nil }
        }
        paired = EngagementMetrics(views: measured(video.metrics.views), likes: measured(video.metrics.likes),
                                   comments: measured(video.metrics.comments), shares: measured(video.metrics.shares))
        func dated(_ total: DatedCount?, fallback: Int?) -> DatedCount? {
            if let total, total.checkedAt <= instant, total.value >= 0 { return total }
            return fallback.map { DatedCount(value: $0, checkedAt: video.checkedAt) }
        }
        counts = LatestTotals(views: dated(video.latestTotals?.views, fallback: paired.views),
                              likes: dated(video.latestTotals?.likes, fallback: paired.likes),
                              comments: dated(video.latestTotals?.comments, fallback: paired.comments),
                              shares: dated(video.latestTotals?.shares, fallback: paired.shares))
    }

    var outlierMetrics: OutlierMetricItem<PostKey> {
        OutlierMetricItem(id: video.postKey, totalViews: counts.views.map { Int128($0.value) },
                          likes: counts.likes.map { Int128($0.value) }, comments: counts.comments.map { Int128($0.value) },
                          shares: counts.shares.map { Int128($0.value) }, likeRate: paired.likeRate)
    }

    func measuredAt(_ signal: OutlierSignal) -> Double? {
        switch signal.metric {
        case "Views": counts.views?.checkedAt
        case "Likes": counts.likes?.checkedAt
        case "Comments": counts.comments?.checkedAt
        case "Shares": counts.shares?.checkedAt
        case "Like rate": video.checkedAt
        default: nil
        }
    }

    private func growth(asOf now: Date) -> (views: Int, percent: Double?, measuredAt: Double)? {
        let measuredAt = video.latestTotals?.views?.checkedAt ?? video.checkedAt
        guard let momentum = video.momentum, momentum.previousViews >= 0,
              measuredAt <= now.timeIntervalSince1970,
              momentum.previousViewsAt.map({ $0 <= measuredAt }) ?? true else { return nil }
        let gain: Int
        if let current = video.views {
            guard current > momentum.previousViews else { return nil }
            gain = current - momentum.previousViews
        } else {
            // Older payloads can carry the observation delta without its current total.
            guard momentum.viewsDelta > 0 else { return nil }
            gain = momentum.viewsDelta
        }
        let percent = momentum.previousViews > 0 ? Double(gain) / Double(momentum.previousViews) : nil
        return (gain, percent, measuredAt)
    }

    func item(outlier: PostOutlierSummary?, lastSeenAt: Double, now: Date) -> RisingFeedItem? {
        var kinds: [RisingSignalKind] = []
        var unread = false
        let growth = growth(asOf: now)
        if let growth {
            kinds.append(.momentum)
            unread = growth.measuredAt > lastSeenAt
        }
        if let outlier {
            kinds.append(.breakout)
            unread = unread || outlier.signals.contains { measuredAt($0).map { $0 > lastSeenAt } == true }
        }
        let since = video.adDisclosedAt ?? video.firstObservedAt ?? video.checkedAt
        if video.isLikelyAd && AnalyticsCore.isWithinRecency(since, maxAgeSeconds: 7 * 86_400, now: now) {
            kinds.append(.newAd)
            unread = unread || since > lastSeenAt
        }
        guard !kinds.isEmpty else { return nil }
        let velocity: Double?
        if let published = video.publishedAt, let views = counts.views {
            velocity = AnalyticsCore.viewsPerDay(views: views.value, publishedAt: published, now: now)
        } else if video.checkedAt <= now.timeIntervalSince1970 && video.views == counts.views?.value {
            velocity = AnalyticsCore.effectiveViewsPerDay(for: video, now: now)
        } else {
            velocity = nil
        }
        return RisingFeedItem(video: video, kinds: kinds, deltaViews: growth?.views, deltaPercent: growth?.percent,
                              outlierMultiplier: outlier?.maxMultiplier, viewsPerDay: velocity,
                              isUnread: unread, views: counts.views?.value, engagement: paired)
    }
}

struct RisingFeedSnapshot {
    let scope: SessionDataScope
    let lastSeenAt: Double
    let evaluatedAt: Date
    let items: [RisingFeedItem]
    let unreadCount: Int
    private let counts: [RisingFeedFilter: Int]

    private struct Cohort: Hashable {
        let platform: Platform
        let topic: String
    }

    init(library: Library, scope: SessionDataScope, lastSeenAt: Double, now: Date) {
        self.scope = scope
        self.lastSeenAt = lastSeenAt
        evaluatedAt = now
        let evidence = library.videos.compactMap { $0.projected(in: scope).map { RisingFeedEvidence(video: $0, now: now) } }
        let cohorts = Dictionary(grouping: evidence) {
            Cohort(platform: $0.video.platform, topic: AnalyticsCore.normalizedTerm($0.video.topic ?? ""))
        }
        let ranked = cohorts.values.flatMap { members in
            let outliers = CohortOutlierDetector.detect(in: members.map(\.outlierMetrics))
            return members.compactMap { $0.item(outlier: outliers[$0.video.postKey], lastSeenAt: lastSeenAt, now: now) }
        }.sorted { lhs, rhs in
            if lhs.isUnread != rhs.isUnread { return lhs.isUnread }
            if lhs.primaryRankScore != rhs.primaryRankScore { return lhs.primaryRankScore > rhs.primaryRankScore }
            if lhs.video.checkedAt != rhs.video.checkedAt { return lhs.video.checkedAt > rhs.video.checkedAt }
            return lhs.id.description < rhs.id.description
        }
        items = ranked
        unreadCount = ranked.count(where: \.isUnread)
        counts = Dictionary(uniqueKeysWithValues: RisingFeedFilter.allCases.map { ($0, ranked.count(where: $0.includes)) })
    }

    func count(for filter: RisingFeedFilter) -> Int { counts[filter] ?? 0 }

    func rows(for filter: RisingFeedFilter) -> [RisingFeedItem] {
        filter == .all ? items : items.filter(filter.includes)
    }
}

struct RisingFeedView: View {
    let library: Library
    let feed: RisingFeedSnapshot
    @Binding var dataScope: SessionDataScope
    let onMarkAllSeen: () -> Void
    let onOpenVideo: (Video) -> Void
    let onOpenTopic: (String) -> Void
    let onBatchRefresh: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: RisingFeedFilter = .all

    var body: some View {
        let visible = feed.rows(for: filter)
        let unread = feed.unreadCount

        VStack(alignment: .leading, spacing: 0) {
            DataSourceBanner(scope: $dataScope, videos: library.videos, includeAllAccountsOption: true)
            SwissHairline()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        SwissKicker("MOMENTUM & ALERTS")
                        Text("Rising Feed")
                            .font(SwissFont.displayTitle)
                            .tracking(-0.5)
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    if unread > 0 {
                        Button("Mark all read (\(unread))") {
                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                onMarkAllSeen()
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                    Button("Refresh All") {
                        onBatchRefresh()
                    }
                    .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                }
                .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: unread > 0)

                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(RisingFeedFilter.allCases) { option in
                        let count = feed.count(for: option)
                        Button("\(option.rawValue) (\(count))") {
                            withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                filter = option
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: filter == option, compact: true))
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .background(SwissColor.surface)

            SwissHairline()

            if visible.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SwissKicker("QUIET FEED")
                    Text("No matching signals in this feed")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text("View growth needs two view counts. A recent ad can appear on its first observation. Breakouts need at least four posts with the same measured metric in one platform and topic.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                    Button("Run Refresh All") { onBatchRefresh() }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .padding(.top, 4)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        SwissKPIStrip(items: [
                            SwissKPIItem(
                                label: "Unread Videos",
                                value: "\(unread)",
                                detail: feed.lastSeenAt > 0 ? "Since \(checkDate(feed.lastSeenAt))" : "First review",
                                emphasize: unread > 0
                            ),
                            SwissKPIItem(
                                label: "View Growth (+Views)",
                                value: "\(feed.count(for: .momentum))",
                                detail: "Positive snapshot delta"
                            ),
                            SwissKPIItem(
                                label: "Breakout Outliers",
                                value: "\(feed.count(for: .breakouts))",
                                detail: "≥1.8× niche cohort median"
                            ),
                            SwissKPIItem(
                                label: "Recent Ads (7d)",
                                value: "\(feed.count(for: .ads))",
                                detail: "Detected sponsored creatives"
                            ),
                        ])

                        VStack(spacing: 0) {
                            SwissTableHeaderRow {
                                Text("VIDEO / SIGNALS").frame(maxWidth: .infinity, alignment: .leading)
                                Text("TOPIC").frame(width: 112, alignment: .leading)
                                Text("DELTA").frame(width: 94, alignment: .trailing)
                                Text("OUTLIER").frame(width: 64, alignment: .trailing)
                                Text("ENGAGEMENT").frame(width: 82, alignment: .trailing)
                                Text("VIEWS").frame(width: 66, alignment: .trailing)
                                Text("").frame(width: 68, alignment: .trailing)
                            }

                            ForEach(visible.prefix(60)) { item in
                                HStack(spacing: 12) {
                                    HStack(alignment: .top, spacing: 8) {
                                        Rectangle()
                                            .fill(item.isUnread ? SwissColor.accent : Color.clear)
                                            .frame(width: 5, height: 5)
                                            .padding(.top, 5)
                                            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: item.isUnread)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Button {
                                                onOpenVideo(item.video)
                                            } label: {
                                                Text(item.video.name)
                                                    .font(SwissFont.bodyStrong)
                                                    .foregroundStyle(SwissColor.ink)
                                                    .lineLimit(1)
                                            }
                                            .buttonStyle(SwissLinkButtonStyle())
                                            HStack(spacing: 6) {
                                                Text("@\(item.video.handle)")
                                                    .font(SwissFont.micro)
                                                    .foregroundStyle(SwissColor.inkSecondary)
                                                SwissTag(item.video.platform.shortBadge)
                                                ForEach(item.kinds) { kind in
                                                    SwissTag(
                                                        kind.rawValue,
                                                        tone: kind == .breakout ? .accent : (kind == .momentum ? .positive : .caution)
                                                    )
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)

                                    Group {
                                        if let topic = item.video.topic, !topic.isEmpty {
                                            Button(topic) { onOpenTopic(topic) }
                                                .buttonStyle(SwissLinkButtonStyle())
                                                .font(SwissFont.microStrong)
                                                .foregroundStyle(SwissColor.ink)
                                                .lineLimit(1)
                                        } else {
                                            Text("—").font(SwissFont.micro).foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                    .frame(width: 112, alignment: .leading)

                                    Group {
                                        if let delta = item.deltaViews {
                                            let pct = item.deltaPercent.map { " +\(($0 * 100).formatted(.number.precision(.fractionLength(0))))%" } ?? ""
                                            Text("+\(SwissNumber.compact(delta))\(pct)")
                                                .font(SwissFont.microTabular)
                                                .foregroundStyle(SwissColor.positive)
                                        } else {
                                            Text("—").font(SwissFont.microTabular).foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                    .frame(width: 94, alignment: .trailing)

                                    Group {
                                        if let mult = item.outlierMultiplier {
                                            Text("\(mult.formatted(.number.precision(.fractionLength(1))))×")
                                                .font(SwissFont.tabularStrong)
                                                .foregroundStyle(SwissColor.accent)
                                        } else {
                                            Text("—").font(SwissFont.tabular).foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                    .frame(width: 64, alignment: .trailing)

                                    Group {
                                        if let rate = item.engagementRate {
                                            Text("\((rate * 100).formatted(.number.precision(.fractionLength(1))))%")
                                                .font(SwissFont.tabularStrong)
                                                .foregroundStyle(rate >= 0.05 ? SwissColor.positive : SwissColor.ink)
                                        } else {
                                            Text("—").font(SwissFont.tabular).foregroundStyle(SwissColor.inkTertiary)
                                        }
                                    }
                                    .frame(width: 82, alignment: .trailing)
                                    .help(item.engagementHelpText)

                                    Text(item.views.map { SwissNumber.compact($0) } ?? "—")
                                        .font(SwissFont.tabularStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .frame(width: 66, alignment: .trailing)

                                    Button("Inspect") { onOpenVideo(item.video) }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                        .frame(width: 68, alignment: .trailing)
                                }
                                .padding(.vertical, 9)
                                .swissRowHover()
                                SwissHairline()
                            }
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
        .navigationTitle("Rising Feed")
    }
}
