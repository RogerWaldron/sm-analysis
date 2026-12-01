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
}

struct RisingFeedItem: Identifiable, Sendable {
    let video: Video
    let kinds: [RisingSignalKind]
    let deltaViews: Int?
    let deltaPercent: Double?
    let outlierMultiplier: Double?
    let viewsPerDay: Double?
    let isUnread: Bool

    var id: PostKey { video.postKey }
    var engagementRate: Double? { video.metrics.engagementRate }

    var engagementHelpText: String {
        guard let views = video.views, views > 0 else { return "Engagement rate unavailable (no views)" }
        let parts: [String] = [
            video.likes.map { "\($0.formatted()) likes" },
            video.comments.map { "\($0.formatted()) comments" },
            video.shares.map { "\($0.formatted()) shares" },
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

enum RisingFeedStore {
    private static let lastSeenKey = "SMAnalysis.risingFeedLastSeenAt"

    static func lastSeenAt(defaults: UserDefaults = .standard) -> Double {
        defaults.double(forKey: lastSeenKey)
    }

    static func markAllSeen(now: Date = Date(), defaults: UserDefaults = .standard) {
        defaults.set(now.timeIntervalSince1970, forKey: lastSeenKey)
    }
}

/// Pure derivation of accelerating videos, breakouts, and recently detected ads across the entire catalog.
enum RisingFeedBuilder {
    static func build(
        library: Library,
        lastSeenAt: Double,
        now: Date = Date()
    ) -> [RisingFeedItem] {
        guard !library.videos.isEmpty else { return [] }

        // Detect cohort outliers per (platform, normalizedTopic) so cross-platform metrics never mix.
        var outlierMap: [PostKey: PostOutlierSummary] = [:]
        let grouped = Dictionary(grouping: library.videos) { video in
            "\(video.platform.rawValue):\(AnalyticsCore.normalizedTerm(video.topic ?? "uncategorized"))"
        }
        for (_, cohort) in grouped {
            let detected = CohortOutlierDetector.detect(in: cohort.map {
                OutlierMetricItem(id: $0.postKey, video: $0)
            })
            for (key, summary) in detected {
                outlierMap[key] = summary
            }
        }

        let recentWindowSeconds: Double = 7 * 86_400
        let cutoff = now.timeIntervalSince1970 - recentWindowSeconds

        return library.videos.compactMap { video -> RisingFeedItem? in
            var kinds: [RisingSignalKind] = []
            let delta = video.viewsDelta.flatMap { $0 > 0 ? $0 : nil }
            if delta != nil {
                kinds.append(.momentum)
            }
            let mult = outlierMap[video.postKey]?.maxMultiplier
            if let mult, mult >= CohortOutlierDetector.minimumMultiplier {
                kinds.append(.breakout)
            }
            let adSince = video.adDisclosedAt ?? video.firstObservedAt ?? video.checkedAt
            let momentumUnread = delta != nil && (video.latestTotals?.views?.checkedAt ?? video.checkedAt) > lastSeenAt
            let breakoutUnread = outlierMap[video.postKey]?.signals.contains { signal in
                let measuredAt: Double? = switch signal.metric {
                case "Views": video.latestTotals?.views?.checkedAt
                case "Likes": video.latestTotals?.likes?.checkedAt
                case "Comments": video.latestTotals?.comments?.checkedAt
                case "Shares": video.latestTotals?.shares?.checkedAt
                default: video.checkedAt // The like rate uses one paired observation.
                }
                return (measuredAt ?? video.checkedAt) > lastSeenAt
            } ?? false
            if video.isLikelyAd && adSince >= cutoff {
                kinds.append(.newAd)
            }
            guard !kinds.isEmpty else { return nil }

            let isUnread = momentumUnread || breakoutUnread || (kinds.contains(.newAd) && adSince > lastSeenAt)
            return RisingFeedItem(
                video: video,
                kinds: kinds,
                deltaViews: delta,
                deltaPercent: video.viewsDeltaPercent,
                outlierMultiplier: mult,
                viewsPerDay: AnalyticsCore.effectiveViewsPerDay(for: video, now: now),
                isUnread: isUnread
            )
        }
        .sorted { lhs, rhs in
            if lhs.isUnread != rhs.isUnread { return lhs.isUnread }
            if lhs.primaryRankScore != rhs.primaryRankScore { return lhs.primaryRankScore > rhs.primaryRankScore }
            return lhs.video.checkedAt > rhs.video.checkedAt
        }
    }

    static func unreadCount(
        library: Library,
        lastSeenAt: Double,
        now: Date = Date()
    ) -> Int {
        build(library: library, lastSeenAt: lastSeenAt, now: now).filter(\.isUnread).count
    }
}

struct RisingFeedView: View {
    let library: Library
    let lastSeenAt: Double
    let onMarkAllSeen: () -> Void
    let onOpenVideo: (Video) -> Void
    let onOpenTopic: (String) -> Void
    let onBatchRefresh: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filter: RisingFeedFilter = .all
    @State private var dataScope: SessionDataScope = .anonymous

    private var scopedLibrary: Library {
        library.scoped(to: dataScope)
    }

    private var allItems: [RisingFeedItem] {
        RisingFeedBuilder.build(library: scopedLibrary, lastSeenAt: lastSeenAt)
    }

    private var filteredItems: [RisingFeedItem] {
        switch filter {
        case .all: allItems
        case .momentum: allItems.filter { $0.kinds.contains(.momentum) }
        case .breakouts: allItems.filter { $0.kinds.contains(.breakout) }
        case .ads: allItems.filter { $0.kinds.contains(.newAd) }
        }
    }

    var body: some View {
        let items = allItems
        let visible = filteredItems
        let unread = items.filter(\.isUnread).count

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
                        let count: Int = switch option {
                        case .all: items.count
                        case .momentum: items.filter { $0.kinds.contains(.momentum) }.count
                        case .breakouts: items.filter { $0.kinds.contains(.breakout) }.count
                        case .ads: items.filter { $0.kinds.contains(.newAd) }.count
                        }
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
                    Text("No rising videos or breakouts in this slice yet")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text("Run Refresh All across two snapshots to detect accelerating view deltas, newly detected ads, and ≥1.8× breakout outliers.")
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
                                label: "New Since Last Visit",
                                value: "\(unread)",
                                detail: lastSeenAt > 0 ? "Since \(checkDate(lastSeenAt))" : "First review",
                                emphasize: unread > 0
                            ),
                            SwissKPIItem(
                                label: "Accelerating (+Views)",
                                value: "\(items.filter { $0.kinds.contains(.momentum) }.count)",
                                detail: "Positive snapshot delta"
                            ),
                            SwissKPIItem(
                                label: "Breakout Outliers",
                                value: "\(items.filter { $0.kinds.contains(.breakout) }.count)",
                                detail: "≥1.8× niche cohort median"
                            ),
                            SwissKPIItem(
                                label: "Recent Ads (7d)",
                                value: "\(items.filter { $0.kinds.contains(.newAd) }.count)",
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

                                    Text(item.video.views.map { SwissNumber.compact($0) } ?? "—")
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
        .onAppear {
            dataScope = SessionDataScope.preferredScope(videos: library.videos, allowAllAccounts: true)
        }
    }
}
