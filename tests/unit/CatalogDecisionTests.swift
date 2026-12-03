import Foundation

extension CatalogTests {
    static func testSharedViewMeasurements() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try require(TimeZone(secondsFromGMT: 0))
        let series: [String: Any] = [
            "sessionMode": "anonymous", "allAccounts": false, "firstObservedAt": 10, "observationCount": 4,
            "hashtags": [], "latestTotals": ["views": ["checkedAt": 86500, "value": 42]],
            "snapshots": [["checkedAt": 10, "views": 20], ["checkedAt": 86500, "views": 80], ["checkedAt": 172900, "likes": 9]]
        ]
        let shared = try metricVideo("shared", ["views": 999, "sessionMode": "authenticated", "sessionLabel": "Work", "scopedMetrics": [series]])
        let scoped = try require(shared.projected(in: .anonymous))
        let legacy = try metricVideo("legacy", ["checkedAt": 86500, "views": 42, "snapshots": [["checkedAt": 10, "views": 20]]])
        for post in [scoped, legacy] {
            let history = SnapshotViewHistory(video: post)
            try expectEqual(history.points.map(\.checkedAt), [10, 86500])
            try expectEqual(history.points.map(\.value), [20, 42])
            try expectEqual(history.netChange?.views, 22)
            let trend = TrafficChartSample(videos: [post], shortFormOnly: false, matchTopN: false).trend(calendar: utc)
            try expectEqual(trend.points.map(\.totalViews), [20, 42])
            try expectEqual(trend.points.map(\.videoCount), [1, 1])
        }
        let partial = try metricVideo("partial", ["latestTotals": ["views": ["checkedAt": 86500, "value": 0]],
                                                 "snapshots": [["checkedAt": 172900, "likes": 9]]])
        let point = try require(SnapshotViewHistory(video: partial).points.first)
        try expectEqual(point.checkedAt, 86500)
        try expectEqual(point.value, 0)
    }

    static func testTrafficExactTotals() throws {
        let n = 1 << 53
        let now = Date(timeIntervalSince1970: 2000)
        for published in [false, true] {
            for (counts, expected) in [([n, 1, 1], Double(n + 2)), ([Int.max, Int.max, 2], 0x1p64)] {
                for mixed in [false, true] {
                    let posts = try counts.enumerated().map { i, count -> Video in
                        var fields: [String: Any] = ["views": count, "adOverride": mixed && i == 2]
                        if published { fields["publishedAt"] = 100 }
                        return try metricVideo("p\(i)", fields)
                    }
                    for order in [posts, Array(posts.reversed())] {
                        let sample = TrafficChartSample(videos: order, shortFormOnly: false, matchTopN: false)
                        let summary = try require(sample.summaries(now: now).first)
                        try expectEqual(summary.totalViews, expected)
                        try expectEqual(summary.sponsoredViews, mixed ? Double(counts[2]) : 0)
                        let trend = sample.trend(calendar: Calendar(identifier: .gregorian))
                        try expectEqual(trend.usesPublishDate, published)
                        try expectEqual(trend.points.map(\.totalViews), [expected])
                        try expectEqual(trend.points.map(\.videoCount), [3])
                    }
                }
            }
        }
    }

    private static func trafficMembership(_ term: String, _ window: RankingWindow, status: String = "top50",
                                          account: String? = nil) -> [String: Any] {
        var fields: [String: Any] = ["term": term, "window": window.rawValue, "status": status,
                                     "currentRank": 4, "firstSeenAt": 10, "lastSeenAt": 20, "daysSeen": 2]
        if let account {
            fields["sessionMode"] = "authenticated"
            fields["sessionLabel"] = account
        }
        return fields
    }

    static func testDashboardTopicSnapshot() throws {
        let posts = try [
            metricVideo("tt", ["topic": "Tea"]),
            metricVideo("short", ["platform": "youtube", "windowMemberships": [trafficMembership("Tea", .youtubeShorts)]]),
            metricVideo("long", ["platform": "youtube", "topic": "Tea"]),
            metricVideo("private", ["topic": "Tea", "sessionMode": "authenticated", "sessionLabel": "Work"]),
            metricVideo("other", ["topic": "Coffee"])
        ]
        let now = Date(timeIntervalSince1970: 2000)
        let library = Library(videos: posts)
        for window in [RankingWindow.youtubeShorts, .youtubeLong, nil] {
            let selection = DashboardVideoSelection(term: "Tea", window: window, sort: .windowRank, recency: .allTime, favoritesOnly: false)
            let topic = DashboardTopic(selection: selection, library: library, scope: .anonymous, now: now)
            try expectEqual(topic.videos.map(\.postId), ["tt", "short", "long"])
            try expectEqual(topic.platformVideos.map(\.postId), ["short", "long"])
            try expectEqual(topic.combined.visibleTop50.map(\.postId), ["short", "long"])
            let export = DashboardCohort(selection: selection, library: library, scope: .anonymous, now: now)
            try expectEqual(topic.cohort.ranked.map(\.id), export.ranked.map(\.id))
            let brief = DashboardBriefCandidates(topic: topic)
            try expectEqual(brief.videos[.youtubeShorts]?.map(\.postId), ["short"])
            try expectEqual(brief.videos[.youtubeLong]?.map(\.postId), ["long"])
            try expectEqual(topic.emptyReason, nil)
        }
        let work = DashboardTopic(selection: reportSelection("Tea"), library: library, scope: .account("Work"), now: now)
        try expectEqual(work.videos.map(\.postId), ["private"])
        try expectEqual(work.cohort.ranked.map(\.postId), ["private"])
    }

    @MainActor static func testDashboardEmptyReasons() throws {
        let now = Date(timeIntervalSince1970: 100 * 86400)
        let posts = try [metricVideo("old", ["topic": "Tea", "publishedAt": 0]), metricVideo("unknown", ["topic": "Tea"])]
        func reason(_ selection: DashboardVideoSelection) -> DashboardTopic.EmptyReason? {
            DashboardTopic(selection: selection, library: Library(videos: posts), scope: .anonymous, now: now).emptyReason
        }
        try expectEqual(reason(reportSelection("Tea")), nil)
        try expectEqual(reason(reportSelection("Tea", favoritesOnly: true)), .noFavorites)
        try expectEqual(reason(reportSelection("Tea", recency: .last30Days)), .recency(dated: 1, total: 2))
        try expectEqual(reason(reportSelection("Coffee")), .noPlatformVideos)

        let long = try metricVideo("long", ["topic": "Tea", "platform": "youtube"])
        let short = DashboardVideoSelection(term: "Tea", window: .youtubeShorts, sort: .windowRank, recency: .allTime, favoritesOnly: false)
        let library = Library(videos: [long])
        try expectEqual(DashboardTopic(selection: short, library: library, scope: .anonymous, now: now).emptyReason, .noListedVideos)
        let entry = DashboardEntry(scope: .anonymous, platform: .youtube, youtube: .shorts)
        let labels = try dashboardLabels(term: "Tea", library: library, selection: entry).joined(separator: " ").lowercased()
        try expect(labels.contains("top 50") && !labels.contains("open in niche explorer"), labels)
        let suggestion = try JSONDecoder().decode(SavedNicheSuggestion.self, from: Data(
            #"{"platform":"tiktok","query":"Tea","suggestion":"Green Tea Recipes","position":1,"scrapedAt":10}"#.utf8))
        let empty = try dashboardLabels(term: "Tea", library: Library(nicheSuggestions: [suggestion]),
                                        selection: DashboardEntry(scope: .anonymous, platform: .tiktok)).joined(separator: " ").lowercased()
        try expect(empty.contains("open in niche explorer") && empty.contains("green tea recipes"), empty)
    }

    @MainActor static func testTrafficRecordedFormat() throws {
        let short = trafficMembership(" Tea ", .youtubeShorts)
        let long = trafficMembership("tea", .youtubeLong)
        let other = trafficMembership("Coffee", .youtubeLong)
        let dropped = trafficMembership("Tea", .youtubeLong, status: "dropped")
        let work = trafficMembership("Tea", .youtubeLong, account: "Work")
        for memberships in [[short, dropped, other, work], [work, other, dropped, short]] {
            let raw = try metricVideo("shared", ["platform": "youtube", "views": 40, "windowMemberships": memberships])
            let post = try require(raw.projected(in: .anonymous))
            try expectEqual(post.rankingWindow, .youtubeLong)
            let chart = PlatformTrafficChartCard(term: "Tea", allTermVideos: [post], selectedPlatform: .constant(.youtube),
                                                 selectedYouTubeTab: .constant(.shorts), onScrapePlatform: { _ in })
            try expectEqual(chart.sample.distributionPoints.map(\.series), ["YouTube Shorts"])
            let shorts = TrafficChartSample(videos: [post], term: "TEA", shortFormOnly: true, matchTopN: true)
            try expectEqual(shorts.distributionPoints.map(\.series), ["YouTube Shorts"])
            let coffee = TrafficChartSample(videos: [post], term: "coffee", shortFormOnly: false, matchTopN: false)
            try expectEqual(coffee.distributionPoints.map(\.series), ["YouTube Long-Form"])
        }
        for memberships in [[short, long], [long, short], []] {
            let ambiguous = try metricVideo("post", ["platform": "youtube", "views": 1, "windowMemberships": memberships])
            let sample = TrafficChartSample(videos: [ambiguous], term: "tea", shortFormOnly: false, matchTopN: false)
            try expectEqual(sample.distributionPoints.map(\.series), ["YouTube Long-Form"])
        }
    }
}

extension CatalogTests {
    private static func explorerRows(_ posts: [Video], sort: NicheLocalSort, library: Library = Library()) -> [NichePost] {
        let now = Date(timeIntervalSince1970: 2000)
        let rows = posts.map { NichePost.catalogResult($0, term: "Tea", window: .tiktok, scope: .anonymous) }
        let response = NicheSearchResponse(query: "Tea", posts: rows, totalIndexed: rows.count, fetchedAt: now)
        return NicheResultList(response: response, scope: .all, creator: nil, tag: nil, outliersOnly: false,
                               sort: sort, library: library, now: now).visible
    }

    static func testExactFollowerReach() throws {
        let n = 1 << 53
        try expectEqual(ViewsPerFollower(views: 5, followers: 1), ViewsPerFollower(views: 10, followers: 2))
        try expectEqual(ViewsPerFollower(views: 0, followers: 1)?.qualifies, false)
        for (views, followers): (Int?, Int?) in [(nil, 1), (-1, 1), (1, nil), (1, 0), (1, -1)] {
            try expectEqual(ViewsPerFollower(views: views, followers: followers), nil)
        }
        for offset in -1...1 {
            let reach = try require(ViewsPerFollower(views: 5 * n + offset, followers: n))
            try expectEqual(reach.qualifies, offset >= 0)
        }
        let nearOne = try require(ViewsPerFollower(views: Int.max - 1, followers: Int.max))
        let one = try require(ViewsPerFollower(views: Int.max, followers: Int.max))
        try expect(nearOne < one, "Adjacent full-width products must remain ordered")
        let creators = try [decodeCreator(id: "a", displayName: "Alpha", accounts: [("tiktok", "a", n)]),
                            decodeCreator(id: "b", displayName: "Beta", accounts: [("tiktok", "b", n / 2)])]
        let posts = try [metricVideo("a", ["topic": "Tea", "views": 5 * n - 1]),
                         metricVideo("b", ["topic": "Tea", "views": 5 * (n / 2)]),
                         metricVideo("missing", ["topic": "Tea", "views": Int.max])]
        for order in [posts, Array(posts.reversed())] {
            let library = Library(creators: creators, videos: order)
            let cohort = DashboardCohort(selection: reportSelection("Tea", sort: .punchAboveWeight), library: library,
                                          scope: .anonymous, now: Date(timeIntervalSince1970: 2000))
            let expected = ["b", "a", "missing"]
            try expectEqual(cohort.ranked.map(\.postId), expected)
            try expectEqual(cohort.topCreators(platform: .tiktok).map(\.handle.rawValue), expected)
            try expectEqual(explorerRows(order, sort: .punchAboveWeight, library: library).map(\.postId), expected)
            let pipeline = CreatorPipelineSnapshot(library: library, search: "", stage: nil)
            try expectEqual(pipeline.rows.map(\.id), ["b", "a"])
            try expectEqual(pipeline.rows.map { $0.bestReach?.qualifies }, [true, false])
            for creator in creators {
                let evidence = OutreachEvidence(creator: creator, library: library)
                let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence)
                try expectEqual(draft.message.contains("your audience size"), creator.id == "b")
            }
        }
    }

    static func testExplorerPublicationOrder() throws {
        let posts = try [metricVideo("unknown", ["views": 1000]), metricVideo("early", ["publishedAt": -1]),
                         metricVideo("epoch", ["publishedAt": 0]), metricVideo("recent", ["publishedAt": 1, "views": 10]),
                         metricVideo("tie", ["publishedAt": 1, "views": 10]), metricVideo("lead", ["publishedAt": 1, "views": 11])]
        try expectEqual(explorerRows(posts, sort: .newest).map(\.postId), ["lead", "recent", "tie", "epoch", "early", "unknown"])
        try expectEqual(explorerRows(posts.reversed(), sort: .newest).map(\.postId), ["lead", "tie", "recent", "epoch", "early", "unknown"])
    }

    static func testExactLikeDecisions() throws {
        let n = 1 << 53
        let now = Date(timeIntervalSince1970: 2000)
        for offset in -1...1 {
            let metrics = EngagementMetrics(views: 400 * n, likes: 2 * n + offset)
            for state in [AdOverrideState.auto, .organic, .ad] {
                let suspect = ContentClassifier.isSuspectLowEngagement(metrics: metrics, isConfirmedAd: false, adOverride: state)
                try expectEqual(suspect, state == .auto && offset < 0)
            }
            let post = try metricVideo("hit", ["views": 100 * n, "likes": 3 * n + offset])
            try expectEqual(explorerRows([post], sort: .likeRate).first?.isOrganicHit, offset >= 0)
        }
        let ads = try [metricVideo("a", ["views": 100 * n, "likes": 3 * n - 1, "adOverride": true]),
                       metricVideo("b", ["views": 100 * n, "likes": 3 * n, "adOverride": true]),
                       metricVideo("c", ["views": 100 * n, "likes": 3 * n + 1, "adOverride": true]),
                       metricVideo("zero", ["views": 1, "likes": 0, "adOverride": true]),
                       metricVideo("missing", ["views": 0, "likes": 4, "adOverride": true])]
        for order in [ads, Array(ads.reversed())] {
            let expected = ["c", "b", "a", "zero", "missing"]
            let explorer = explorerRows(order, sort: .likeRate)
            try expectEqual(explorer.map(\.postId), expected)
            try expect(!explorer.contains(where: \.isOrganicHit), "Ads cannot be organic hits")
            let rows = AdExplorerRows(videos: order, platform: .tiktok, scope: .anonymous, topic: nil, sort: .likeRate, now: now)
            try expectEqual(rows.visible.map(\.postId), expected)
        }
        let ties = try [metricVideo("small", ["views": 100, "likes": 3, "adOverride": true]),
                        metricVideo("large", ["views": 200, "likes": 6, "adOverride": true])]
        try expectEqual(explorerRows(ties, sort: .likeRate).map(\.postId), ["small", "large"])
        let rows = AdExplorerRows(videos: ties, platform: .tiktok, scope: .anonymous, topic: nil, sort: .likeRate, now: now)
        try expectEqual(rows.visible.map(\.postId), ["large", "small"])
    }
}
