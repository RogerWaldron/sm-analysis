import Foundation

extension CatalogTests {
    static func testUnattributedScorecardViews() throws {
        func post(_ id: String, handle: String, views: Int) throws -> Video {
            try metricVideo(id, ["platform": "youtube", "creativeFormat": "YouTube Short", "topic": "tea",
                                 "creatorId": handle, "handle": handle, "views": views, "adOverride": true])
        }
        func row(_ videos: [Video]) throws -> NicheScorecardRow {
            try require(AnalyticsCore.scorecardRows(for: ["tea"], videos: videos, savedNiches: [], scope: .anonymous).first)
        }
        let alice = try post("a", handle: "Alice", views: 10)
        for handle in ["", "unknown", "youtube_shorts", "YouTube_Creator"] {
            let unknown = try post("b", handle: handle, views: 100)
            let alone = try row([unknown])
            try expectEqual(alone.allSlice.uniqueCreators, 0)
            let mixed = try row([alice, unknown])
            for slice in [mixed.ytShortsSlice, mixed.allSlice] {
                try expectEqual(slice.videoCount, 2)
                try expectEqual(slice.adCount, 2)
                try expectEqual(slice.medianViews, 55)
                try expectEqual(slice.uniqueCreators, 1)
                try expectEqual(slice.concentration, nil)
            }
            try expectEqual(NicheScorecardRow.mostOpen(in: [alone, mixed], format: .all)?.term, nil)
            let csv = ResearchExporter.scorecardCSV(rows: [mixed], format: .ytShorts)
            try expect(csv.hasSuffix(",100.0,,anonymous,"), csv)
            let leaders = AnalyticsCore.deriveTopicCreators(from: [unknown, alice].map(CreatorAggregationInput.init(video:)),
                postOutliers: [:], fallbackPlatform: .youtube)
            try expectEqual(leaders.map(\.handle.rawValue), ["Alice"])
            try expectEqual(try row([alice, post("b", handle: handle, views: 0)]).allSlice.topCreatorShare, 1)
        }
        let bob = try post("b", handle: "Bob", views: 100)
        let resolved = try row([alice, bob])
        try expectEqual(resolved.allSlice.concentration, try row([bob, alice]).allSlice.concentration)
        let scaled = try row([post("a", handle: "Alice", views: 20), post("b", handle: "Bob", views: 200)])
        try expectEqual(resolved.allSlice.topCreatorShare, scaled.allSlice.topCreatorShare)
        try expect(resolved.allSlice.concentration != scaled.allSlice.concentration, "The underlying view totals differ")
        try expectEqual(resolved.allSlice.uniqueCreators, 2)
        try expectEqual(resolved.allSlice.topCreatorShare, 100.0 / 110)
        let peers = try ["Ann", "Bob", "Cal"].map { try post($0, handle: $0, views: 10) }
        let unownedBreakout = try row(peers + [post("b", handle: "unknown", views: 100)])
        try expectEqual(unownedBreakout.ytShortsSlice.outlierCount, 1)
    }

    static func testScorecardConcentrationBoundaries() throws {
        func row(_ term: String, top: Int, total: Int) throws -> NicheScorecardRow {
            let rest = total - top
            let counts = [top, rest / 2, rest - rest / 2]
            let videos = try counts.enumerated().map { try metricVideo("v\($0.offset)", ["topic": term, "views": $0.element]) }
            return try require(AnalyticsCore.scorecardRows(for: [term], videos: videos, savedNiches: [], scope: .anonymous).first)
        }
        // At this scale a one-view difference disappears in the formatted fraction.
        let unit = 50_000_000_000_000_000
        let total = unit * 100
        let cases: [(Int, CreatorConcentration.Band)] = [
            (35 * unit - 1, .open), (35 * unit, .moderate), (35 * unit + 1, .moderate),
            (65 * unit - 1, .moderate), (65 * unit, .moderate), (65 * unit + 1, .dominated)
        ]
        for (count, expected) in cases {
            let candidate = try row("topic", top: count, total: total)
            try expectEqual(candidate.allSlice.concentration?.band, expected)
        }
        let moreOpen = try row("Zulu", top: 65 * unit, total: total)
        let lessOpen = try row("Alpha", top: 65 * unit + 1, total: total)
        for rows in [[moreOpen, lessOpen], [lessOpen, moreOpen]] {
            try expectEqual(NicheScorecardRow.mostOpen(in: rows, format: .all)?.term, "Zulu")
        }
    }

    static func testCreatorMeasuredCounts() throws {
        func post(_ id: String, _ owner: String, _ counts: [String: Int]) throws -> Video {
            var fields: [String: Any] = counts
            fields["handle"] = owner
            return try metricVideo(id, fields)
        }
        let peers = try ["one", "two", "three"].map { try post($0, $0, ["views": 100, "likes": 1, "comments": 1, "shares": 1]) }
        let alice = try [post("a", "alice", ["views": 100, "likes": 50, "comments": 40, "shares": 30]),
                         post("b", "alice", ["views": -99, "likes": -49, "comments": -39, "shares": -29]),
                         post("c", "alice", ["views": 100, "likes": -5])]
        let unknown = try post("d", "missing", ["views": -1])
        let zero = try post("e", "zero", ["views": 0])
        let leaders = AnalyticsCore.deriveTopicCreators(from: (peers + alice + [unknown, zero]).map(CreatorAggregationInput.init(video:)),
            postOutliers: [:], fallbackPlatform: .tiktok)
        let leader = try require(leaders.first { $0.handle.rawValue == "alice" })
        try expectEqual(leader.totalViews, 200)
        try expectEqual(leader.bestViews, 100)
        let signals = try require(leader.creatorOutlier).signals
        for (name, value) in [("Like rate", 0.5), ("Likes", 50), ("Shares", 30), ("Comments", 40)] {
            try expectEqual(signals.first { $0.metric == name }?.value, value)
        }
        try expectEqual(leaders.suffix(2).map(\.handle.rawValue), ["zero", "missing"])
        try expectEqual(leaders.suffix(2).map(\.totalViews), [0, nil])
        try expectEqual(leaders.last?.bestViews, nil)
    }

    static func testCreatorBreakoutOrder() throws {
        let a = try metricVideo("a", ["handle": "Alice"])
        let z = try metricVideo("z", ["handle": "alice"])
        func signal(_ name: String, _ lift: Int128) throws -> PostOutlierSummary {
            let evidence = try require(BreakoutLift(count: 10 * lift, lower: 10, upper: 10))
            return PostOutlierSummary(signals: [OutlierSignal(metric: name, lift: evidence, peerCount: 3, isRate: false)])
        }
        for posts in [[a, z], [z, a]] {
            for (lift, expected) in [(Int128(9), "Comments"), (10, "Comments"), (11, "Likes")] {
                let leaders = AnalyticsCore.deriveTopicCreators(from: posts.map(CreatorAggregationInput.init(video:)),
                    postOutliers: [a.postKey: try signal("Comments", 10), z.postKey: try signal("Likes", lift)], fallbackPlatform: .tiktok)
                let leader = try require(leaders.first)
                try expectEqual(leader.handle.rawValue, "Alice")
                try expectEqual(leader.outlierVideoCount, 2)
                try expectEqual(leader.bestOutlierSignal?.metric, expected)
                try expectEqual(leader.outlierDetailTooltip, leader.bestOutlierSignal?.detailText)
            }
        }
    }

    static func testExactCountBreakouts() throws {
        func breakout(_ candidate: Int128, peers: [Int128]) -> Bool {
            let entries = ([candidate] + peers).enumerated().map { index, count in
                OutlierMetricItem(id: index, totalViews: count, likes: nil, comments: nil, shares: nil, likeRate: nil)
            }
            return CohortOutlierDetector.detect(in: entries)[0] != nil
        }
        // Homogeneous peers put the deciding threshold at the inclusive 9/5 lift.
        // Peers [p, p, 3p] put the strict upper fence at 3.5p.
        for unit: Int128 in [10, 10_000_000_000_000_000, Int128.max / 100] {
            let p = 2 * unit
            for delta: Int128 in [-1, 0, 1] {
                try expectEqual(breakout(9 * unit + delta, peers: Array(repeating: 5 * unit, count: 3)), delta >= 0)
                for peers in [[p, p, 3 * p], [3 * p, p, p]] {
                    try expectEqual(breakout(7 * unit + delta, peers: peers), delta > 0)
                }
            }
        }
        let high = Int128.max / 10
        try expectEqual(breakout(9 * high - 1, peers: [5 * high, 5 * high, 5 * high]), false)
        try expectEqual(breakout(9 * high, peers: [5 * high, 5 * high, 5 * high]), true)

        // Independent oracle materializes the peers and interpolates their sorted values.
        for n in 3...8 {
            for stride in 0...3 {
                let peers = (0..<n).map { Int128(2 + ($0 / 2) * stride) }
                let sorted = peers.map(Double.init).sorted()
                func quantile(_ fraction: Double) -> Double {
                    let offset = Double(n - 1) * fraction
                    let lower = Int(offset)
                    let weight = offset - Double(lower)
                    return sorted[lower] * (1 - weight) + sorted[Int(ceil(offset))] * weight
                }
                let median = quantile(0.5), q1 = quantile(0.25), q3 = quantile(0.75)
                for candidate in 0...30 {
                    let value = Double(candidate)
                    let expected = 5 * value >= 9 * median && value > q3 + 1.5 * (q3 - q1)
                    try expectEqual(breakout(Int128(candidate), peers: peers), expected)
                }
            }
        }
        let unit = 10_000_000_000_000_000
        for delta in [-1, 0] {
            let counts = [5 * unit, 5 * unit, 5 * unit, 9 * unit + delta]
            let videos = try counts.enumerated().map { try metricVideo("v\($0.offset)", ["topic": "tea", "views": $0.element]) }
            let row = try require(AnalyticsCore.scorecardRows(for: ["tea"], videos: videos, savedNiches: [], scope: .anonymous).first)
            try expectEqual(row.tiktokSlice.outlierCount, delta == 0 ? 1 : 0)
            try expectEqual(row.allSlice.outlierCount, row.tiktokSlice.outlierCount)
            try expectEqual(row.allSlice.opportunityScore, delta == 0 ? 76 : 61)
        }
    }
}

extension CatalogTests {
    static func testExactRateBreakouts() throws {
        typealias Pair = (likes: Int128, views: Int128)
        try expectEqual(BreakoutRate(likes: 5, views: 100), BreakoutRate(likes: 10, views: 200))
        try expectEqual(BreakoutRate(likes: 1, views: 0), nil)
        try expectEqual(BreakoutRate(likes: -1, views: 100), nil)
        func breakout(_ candidate: Pair, _ peers: [Pair]) -> Bool {
            let items = ([candidate] + peers).enumerated().map { i, pair in
                OutlierMetricItem(id: i, totalViews: nil, likes: nil, comments: nil, shares: nil,
                                  likeRate: BreakoutRate(likes: pair.likes, views: pair.views))
            }
            return CohortOutlierDetector.detect(in: items)[0] != nil
        }

        for unit: Int128 in [1, 100_000_000_000_000_000, Int128.max / 301] {
            let same: [Pair] = [(5 * unit, 100 * unit), (10 * unit, 200 * unit), (15 * unit, 300 * unit)]
            let spread: [Pair] = [(2 * unit, 100 * unit), (4 * unit, 200 * unit), (18 * unit, 300 * unit)]
            for offset: Int128 in [-1, 0, 1] {
                try expectEqual(breakout((9 * unit + offset, 100 * unit), same), offset >= 0)
                try expectEqual(breakout((7 * unit + offset, 100 * unit), spread.reversed()), offset > 0)
            }
        }

        // Independent oracle. Scale small ratios to whole units of 1/60 before interpolating.
        let denominators = [3, 4, 5, 6, 10, 12]
        for size in 3...8 {
            for seed in 0..<6 {
                let pairs: [Pair] = (0..<size).map { i in
                    (Int128((i + seed) % 4), Int128(denominators[(2 * i + seed) % denominators.count]))
                }
                let sorted = pairs.map { Int($0.likes) * (60 / Int($0.views)) }.sorted()
                func quartile(_ fraction: Double) -> Double {
                    let index = Double(size - 1) * fraction
                    let a = Double(sorted[Int(index)]), b = Double(sorted[Int(ceil(index))])
                    return a + (b - a) * (index - floor(index))
                }
                let median = quartile(0.5), fence = 2.5 * quartile(0.75) - 1.5 * quartile(0.25)
                for numerator in 0...90 {
                    let x = Double(numerator)
                    let expected = median > 0 && 5 * x >= 9 * median && x > fence
                    try expectEqual(breakout((Int128(numerator), 60), pairs), expected,
                                    "size \(size), seed \(seed), numerator \(numerator)")
                }
            }
        }
    }

    static func testRateBreakoutConsumers() throws {
        // Vary the denominators without making any count a breakout on its own.
        let videos = try [(5, 100), (6, 120), (7, 140), (9, 100)].enumerated().map { i, pair in
            try metricVideo("maker\(i)", ["topic": "tea", "likes": pair.0, "views": pair.1])
        }
        for order in [videos, Array(videos.reversed())] {
            let feed = RisingFeedSnapshot(library: Library(videos: order), scope: .anonymous, lastSeenAt: 0,
                                          now: Date(timeIntervalSince1970: 1000))
            try expectEqual(feed.items.map(\.video.postId), ["maker3"])
            try expectEqual(feed.items.first?.kinds, [.breakout])
            let row = try require(AnalyticsCore.scorecardRows(for: ["tea"], videos: order, savedNiches: [], scope: .anonymous).first)
            try expectEqual(row.allSlice.outlierCount, 1)
        }

        // Two posts per creator push the paired denominator beyond Int.max.
        let wide = try [5, 5, 5, 9].enumerated().flatMap { i, likes in
            try (0..<2).map { j in
                try metricVideo("p\(i)-\(j)", ["handle": "maker\(i)", "views": 8_000_000_000_000_000_000,
                                               "likes": likes * 80_000_000_000_000_000])
            }
        }
        let creators = AnalyticsCore.deriveTopicCreators(from: wide.map { CreatorAggregationInput(video: $0) },
                                                         postOutliers: [:], fallbackPlatform: .tiktok)
        let leader = try require(creators.first { $0.handle.rawValue == "maker3" })
        try expectEqual(leader.creatorOutlier?.signals.contains { $0.metric == "Like rate" }, true)
    }
}
