import Foundation

extension CatalogTests {
    static func testScorecardRecordedFormats() throws {
        let short = trafficMembership(" Tea ", .youtubeShorts)
        let dropped = trafficMembership("Tea", .youtubeLong, status: "dropped")
        let work = trafficMembership("Tea", .youtubeLong, account: "Work")
        let other = trafficMembership("Coffee", .youtubeLong)
        for entries in [[short, dropped, work, other], [other, work, dropped, short]] {
            let post = try metricVideo("winner", ["platform": "youtube", "views": 100, "windowMemberships": entries])
            let peers = try (0..<3).map {
                try metricVideo("peer\($0)", ["platform": "youtube", "views": 10, "windowMemberships": [short]])
            }
            let posts = peers + [post]
            let rows = AnalyticsCore.scorecardRows(for: ["Tea", "Coffee"], videos: posts, savedNiches: [], scope: .anonymous)
            let tea = rows[0]
            try expectEqual(tea.ytShortsSlice.videoCount, 4)
            try expectEqual(tea.ytShortsSlice.outlierCount, 1)
            try expectEqual(tea.ytLongSlice.videoCount, 0)
            try expectEqual(tea.allSlice.videoCount, 4)
            try expectEqual(rows[1].ytLongSlice.maxViews, 100)
            let csv = ResearchExporter.scorecardCSV(rows: [tea], format: .ytShorts)
            try expect(csv.contains(",4,4,,10,,1,"), csv)
            let visit = tea.dashboardSelection(for: .ytShorts)
            let library = Library(videos: posts)
            try expectEqual(visit.dashboardTabs(for: tea.term, in: library).youtube, .shorts)
            try expectEqual(library.windowPartition(forTerm: tea.term, window: .youtubeShorts, scope: visit.scope).visibleTop50.count, 4)
            let workPost = try metricVideo("winner", ["platform": "youtube", "creativeFormat": "YouTube Short",
                                                       "views": 200, "windowMemberships": entries,
                                                       "sessionMode": "authenticated", "sessionLabel": "Work"])
            let account = AnalyticsCore.scorecardRows(for: ["Tea"], videos: peers + [workPost], savedNiches: [], scope: .account("Work"))
            try expectEqual(account.first?.ytLongSlice.videoCount, 1)
        }
        let long = trafficMembership("Tea", .youtubeLong)
        for (entries, expected) in [([short, long], RankingWindow.youtubeLong),
                                    ([trafficMembership("Tea", .youtubeShorts, status: "dropped")], .youtubeShorts)] {
            let post = try metricVideo("one", ["platform": "youtube", "windowMemberships": entries])
            let row = AnalyticsCore.scorecardRows(for: ["Tea"], videos: [post], savedNiches: [], scope: .anonymous)[0]
            try expectEqual(row.ytShortsSlice.videoCount, expected == .youtubeShorts ? 1 : 0)
            try expectEqual(row.ytShortsSlice.videoCount + row.ytLongSlice.videoCount, 1)
        }
    }

    static func testExactMedianReach() throws {
        let n = 1 << 53
        try expectEqual(AnalyticsCore.median([n + 1, n + 2]), Double(n + 2))
        try expectEqual(ViewMedian([0, -1])?.decimalText, "0")
        try expectEqual(ViewMedian([-1]), nil)
        try expectEqual(ViewMedian([Int.max, Int.max])?.decimalText, String(Int.max))
        try expectEqual(ViewMedian([n, n + 2]), ViewMedian([n + 1]))
        let posts = try [
            metricVideo("a", ["topic": "alpha", "views": n]),
            metricVideo("t", ["topic": "zulu", "views": n]),
            metricVideo("s", ["topic": "zulu", "platform": "youtube", "creativeFormat": "YouTube Short", "views": n + 1]),
            metricVideo("l", ["topic": "zulu", "platform": "youtube", "views": n]),
            metricVideo("m", ["topic": "zulu", "platform": "youtube", "views": n + 1])
        ]
        for order in [posts, Array(posts.reversed())] {
            let rows = AnalyticsCore.scorecardRows(for: ["empty", "alpha", "zulu"], videos: order, savedNiches: [], scope: .anonymous)
            try expectEqual(rows[2].bestChannelLabel(for: .all)?.name, "YT Shorts")
            try expectEqual(NicheScorecardRow.highestMedianReach(in: rows, format: .all)?.term, "zulu")
            try expectEqual(NicheScorecardRow.byMedianReach(rows, format: .all).map(\.term), ["zulu", "alpha", "empty"])
            let csv = ResearchExporter.scorecardCSV(rows: rows, format: .all)
            try expect(csv.contains(",9007199254740992,9007199254740993,9007199254740992.5,"), csv)
        }
    }

    static func testExactHookComparisons() throws {
        let n = 1 << 53
        func buckets(_ baseline: Int, _ leader: Int) throws -> [HookPatternBucket] {
            let videos = try [decodeVideo(platform: "tiktok", postId: "a", handle: "a", title: "Guide", views: baseline),
                              decodeVideo(platform: "tiktok", postId: "b", handle: "b", title: "Guide", views: baseline),
                              decodeVideo(platform: "tiktok", postId: "c", handle: "c", title: "Song", views: leader)]
            return HookPatternSample(videos: videos, label: "Tea").buckets(assignments: [:])
        }
        for offset in -1...1 {
            let close = try buckets(n, n + offset)
            let text = try require(HookPatternSample.takeaway(buckets: close, label: "Tea"))
            try expectEqual(text.contains("tie for"), offset == 0, text)
            if offset == 1 { try expectEqual(close.first?.pattern, .songChallenge) }
            let comparison = try buckets(4 * n, 5 * n + offset)
            let message = try require(HookPatternSample.takeaway(buckets: comparison, label: "Tea"))
            try expectEqual(message.contains("× the median"), offset >= 0, message)
            try expectEqual(try buckets(2 * n, 3 * n + offset).first?.isOutperformer, offset >= 0)
        }
        try expectEqual(try buckets(0, 1).first?.isOutperformer, false)
    }

    static func testOrderedHookSample() throws {
        // All 30 measured posts have median 14.5. The top 25 run from 29 to 5.
        let measured = try (0..<30).map { index in
            try metricVideo("v\(index)", ["views": index, "title": "Guide"])
        }
        let unknown = try metricVideo("missing", ["title": "Guide"])
        let shuffled = (0..<30).map { measured[($0 * 7) % 30] } + [unknown]
        for order in [shuffled, Array(shuffled.reversed())] {
            let sample = HookPatternSample(videos: order, label: "Tea")
            let all = try require(sample.buckets(assignments: [:]).first)
            try expectEqual(all.withViewsCount, 25)
            try expectEqual(all.medianViews, 17)
            try expectEqual(all.multiplierVsSlice, 17 / 14.5)
            let assignments = [measured[29].postKey.description: HookTitlePattern.songChallenge,
                               measured[10].postKey.description: .songChallenge]
            let split = sample.buckets(assignments: assignments)
            try expectEqual(split.map(\.medianViews), [19.5, 17])
            try expectEqual(split.first?.topVideo?.postId, "v29")
            try expectEqual(split.first?.multiplierVsSlice, 19.5 / 14.5)
        }
    }

    static func testQuantileDemand() throws {
        var reads: [Int] = []
        func position(_ count: Int, _ fraction: Double) -> Double? {
            reads = []
            return AnalyticsCore.quantile(count: count, fraction: fraction) {
                reads.append($0)
                return Double(reads.count)
            }
        }
        try expectEqual(position(Int.max, .nan), nil)
        try expectEqual(reads, [])
        try expectEqual(position(Int.max, .infinity), 1)
        try expectEqual(reads, [Int.max - 1])
        try expectEqual(position(Int.max, 0.5), 1)
        try expectEqual(reads, [Int.max / 2])
        try expectEqual(position(Int.max - 1, 0.5), 1.5)
        try expectEqual(reads, [Int.max / 2 - 1, Int.max / 2])
        try expectEqual(position(1, 0.3), 1)
        try expectEqual(reads, [0])
        try expectEqual(position(5, 0.375), 1.5)
        try expectEqual(reads, [1, 2])
        try expectEqual(AnalyticsCore.quantile(count: 2, fraction: .leastNonzeroMagnitude) { Double($0) }, .leastNonzeroMagnitude)
        try expectEqual(AnalyticsCore.quantile(count: 2, fraction: 0.5) {
            $0 == 0 ? -Double.greatestFiniteMagnitude : Double.greatestFiniteMagnitude
        }, 0)
    }

    static func testExactBreakoutOrdering() throws {
        let n = 1 << 53
        let now = Date(timeIntervalSince1970: 2_000)
        let peers = try (0..<6).map { index in
            try metricVideo("peer\(index)", ["views": 100, "comments": 1, "adOverride": true])
        }
        let a = try metricVideo("a", ["views": 101, "comments": n, "adOverride": true])
        let z = try metricVideo("z", ["views": 100, "comments": n + 1, "adOverride": true])
        for posts in [peers + [a, z], [z, a] + peers] {
            let signals = DashboardVideoSelection.outliers(in: posts)
            try expectEqual(signals.count, 2)
            let selection = DashboardVideoSelection(term: "Tea", window: .tiktok, sort: .outlier, recency: .allTime, favoritesOnly: false)
            let ranked = selection.topVideos(in: posts, outliers: signals, library: Library(), now: now)
            try expectEqual(ranked.first?.postId, "z")
            let ads = AdExplorerRows(videos: posts, platform: .tiktok, scope: .anonymous, topic: nil, sort: .outlierScore, now: now)
            try expectEqual(ads.visible.first?.postId, "z")
            try expectEqual(explorerRows(posts, sort: .outlierScore).first?.postId, "z")
            let creators = AnalyticsCore.deriveTopicCreators(from: posts.map(CreatorAggregationInput.init(video:)),
                                                            postOutliers: signals, fallbackPlatform: .tiktok)
            try expectEqual(creators.first?.handle.rawValue, "z")
        }
        let items = [OutlierMetricItem(id: 0, views: n + 1, likes: n, comments: nil, shares: nil)]
            + (1...3).map { OutlierMetricItem(id: $0, views: 1, likes: 1, comments: nil, shares: nil) }
        try expectEqual(CohortOutlierDetector.detect(in: items)[0]?.signals.map(\.metric), ["Views", "Likes"])
    }

    static func testMixedBreakoutLift() throws {
        func rate(_ likes: Int128, _ views: Int128) throws -> BreakoutRate {
            try require(BreakoutRate(likes: likes, views: views))
        }
        try expectEqual(BreakoutLift(count: 1, lower: 0, upper: 0), nil)
        try expectEqual(BreakoutLift(count: 1, lower: -1, upper: 1), nil)
        let three = try require(BreakoutLift(count: 3, lower: 0, upper: 2))
        let wide = Int128.max
        let equal = try require(BreakoutLift(count: wide - 1, lower: (wide - 1) / 3, upper: (wide - 1) / 3))
        try expectEqual(equal, three)
        // Mean of 1/6 and 1/2 is 1/3. Scale each term independently.
        let k = wide / 6
        let lower = try rate(k, 6 * k), upper = try rate(wide / 2, wide - 1)
        var lifts: [BreakoutLift] = []
        for delta: Int128 in [-1, 0, 1] {
            let lift = try require(BreakoutLift(rate: rate(wide - 1 + delta, wide - 1), lower: lower, upper: upper))
            try expectEqual(lift < three, delta < 0)
            try expectEqual(three < lift, delta > 0)
            try expectEqual(lift == three, delta == 0)
            lifts.append(lift)
        }
        try expectEqual(Array(lifts.reversed()).sorted(), lifts)
        var ties = 0
        func tie() -> Bool { ties += 1; return true }
        try expect(BreakoutLift.descending(lifts[2], three, tie: tie()), "A larger rate lift wins")
        try expect(!BreakoutLift.descending(nil, three, tie: tie()), "Missing evidence ranks last")
        try expectEqual(ties, 0)
        try expect(BreakoutLift.descending(lifts[1], three, tie: tie()), "Equivalent measurements use the caller's tie rule")
        try expectEqual(ties, 1)
        let almostOne = try require(BreakoutLift(count: wide - 1, lower: wide, upper: wide))
        let one = try require(BreakoutLift(count: wide, lower: wide, upper: wide))
        try expect(almostOne < one, "The sum of the middle peers exceeds signed Int128")
    }
}
