import Foundation

extension CatalogTests {
    static func reportSelection(_ term: String, sort: DashboardVideoSort = .totalViews, recency: DashboardRecencyFilter = .allTime,
                                favoritesOnly: Bool = false) -> DashboardVideoSelection {
        DashboardVideoSelection(term: term, window: .tiktok, sort: sort, recency: recency, favoritesOnly: favoritesOnly)
    }

    static func testDashboardReportContext() throws {
        let time = Date(timeIntervalSince1970: 86400.25)
        let names = ["Anonymous", "A|B\n#C"]
        let accounts = try names.enumerated().map { index, name in
            try metricVideo("account\(index)", ["views": 200 + index, "favorite": true, "publishedAt": 0, "topic": "Tea",
                                                "sessionMode": "authenticated", "sessionLabel": name])
        }
        let publicPost = try metricVideo("public", ["views": 100, "favorite": true, "publishedAt": 0, "topic": "Tea"])
        let library = Library(videos: accounts + [publicPost])
        let selections: [(SessionDataScope, String, [String])] = [
            (.anonymous, "Anonymous (Logged-Out)", ["public"]),
            (.allAccounts, "All Logged-In Accounts (Excludes Anonymous)", ["account1", "account0"]),
            (.account(names[0]), "Anonymous (Account)", ["account0"]),
            (.account(names[1]), "A&#124;B \\#C (Account)", ["account1"])
        ]
        for (scope, source, ids) in selections {
            let selection = reportSelection("Tea", sort: .newest, recency: .last90Days, favoritesOnly: true)
            let cohort = DashboardCohort(selection: selection, library: library, scope: scope, now: time)
            try expectEqual(cohort.ranked.map(\.postId), ids)
            let output = cohort.researchReport()
            for line in ["Data Source**: \(source)", "Publication Window**: 90d", "Favorites Only**: Yes", "Sort**: Newest",
                         "As Of**: 1970-01-02T00:00:00.250Z", "Videos Analyzed**: \(ids.count)"] {
                try expect(output.contains(line), output)
            }
        }
        let all = DashboardCohort(selection: reportSelection("Tea"), library: Library(), scope: .anonymous,
                                  now: time.addingTimeInterval(1)).researchReport()
        for line in ["Publication Window**: All", "Favorites Only**: No", "Sort**: Total Views", "00:00:01.250Z", "Videos Analyzed**: 0"] {
            try expect(all.contains(line), all)
        }
    }

    static func testDashboardCohortBoundary() throws {
        let posts = try [metricVideo("expiring", ["views": 300, "publishedAt": 10]), metricVideo("retained", ["views": 20, "publishedAt": 20])]
        let selection = reportSelection("Tea", sort: .viewsPerDay, recency: .last30Days)
        let split = WindowPartition(visibleTop50: posts, hiddenTop100Count: 0, droppedFavorites: [])
        for offset in [-1, 0, 1] {
            let now = Date(timeIntervalSince1970: Double(30 * 86400 + 10 + offset))
            let cohort = DashboardCohort(selection: selection, split: split, library: Library(videos: posts), scope: .anonymous, now: now)
            let ids = offset <= 0 ? ["expiring", "retained"] : ["retained"]
            try expectEqual(cohort.ranked.map(\.postId), ids)
            try expectEqual(cohort.videos.map(\.postId), ids)
            try expectEqual(Set(cohort.topCreators(platform: .tiktok).map(\.handle.rawValue)), Set(ids))
            try expectEqual(cohort.sortAvailabilityNote, "Velocity data available for \(ids.count)/\(ids.count) videos.")
        }
    }

    static func testDashboardKnownCreators() throws {
        let posts = try ["Known", "known", "Other", "", "UNKNOWN", "youtube_creator", "youtube_shorts"].enumerated().map {
            try metricVideo("p\($0.offset)", ["handle": $0.element])
        }
        let creator = try decodeCreator(id: "person", displayName: "Known", accounts: [("tiktok", "KNOWN", 0), ("tiktok", "UNKNOWN", nil)])
        for order in [posts, Array(posts.reversed())] {
            let coverage = DashboardCreatorCoverage(videos: order, platform: .tiktok, library: Library(creators: [creator]), scope: .anonymous)
            try expectEqual(coverage.tracked, 1)
            try expectEqual(coverage.total, 2)
        }
    }

    static func testDashboardMeasurementAdmission() throws {
        let invalid = try metricVideo("a", ["views": -2, "likes": -1, "shares": -2, "comments": -3])
        let missing = try metricVideo("z", [:])
        let zero = try metricVideo("zero", ["views": 0])
        let partial = try metricVideo("partial", ["views": 100, "likes": -1, "comments": 4, "shares": -2, "title": "Tea leaves", "publishedAt": 1])
        try expectEqual([invalid.views, invalid.likes, invalid.comments, invalid.shares], [nil, nil, nil, nil])
        try expectEqual(partial.likeRate, nil)
        try expectEqual(partial.metrics.shareRate, nil)
        try expectEqual(partial.metrics.engagementRate, 0.04)
        try expectEqual(partial.metrics.weightedEngagementRate, 0.12)
        let creator = try decodeCreator(id: "partial", displayName: "Partial", accounts: [("tiktok", "partial", 1)])
        let library = Library(creators: [creator])
        try expect(library.needsStats(partial), "Invalid likes must make the post eligible for sync")
        let dated: [String: Any] = ["views": ["value": -5, "checkedAt": 999], "likes": ["value": 0, "checkedAt": 1000]]
        let splitCounts = try metricVideo("partial", ["views": 80, "likes": 20, "latestTotals": dated, "title": "Tea leaves", "publishedAt": 1])
        try expectEqual(splitCounts.views, 80)
        try expectEqual(splitCounts.likes, 0)
        try expectEqual(splitCounts.likeRate, 0.25)
        try expect(!library.needsStats(splitCounts), "Measured zero likes complete this post")
        let allInvalid = EngagementMetrics(views: 30, likes: -1, comments: -1, shares: -1)
        try expectEqual(allInvalid.engagementRate, nil)
        try expectEqual(allInvalid.weightedEngagementRate, nil)
        try expectEqual(EngagementMetrics(views: 30, likes: 0).weightedEngagementRate, 0)
        try expectEqual(Set([EngagementMetrics(views: 30), allInvalid, EngagementMetrics(views: 30, likes: 0)]).count, 2)
        let deltaFields: [String: Any] = ["previousViews": 10, "viewsDelta": 4, "viewsPerDay": 2, "publishedAt": 1]
        let legacy = try metricVideo("legacy", deltaFields)
        let badCurrent = try metricVideo("bad", deltaFields.merging(["views": -1]) { _, value in value })
        let badTotal = try metricVideo("bad-total", deltaFields.merging(["latestTotals": ["views": ["value": -1, "checkedAt": 3]]]) { _, value in value })
        let instant = Date(timeIntervalSince1970: 2000)
        let rise = RisingFeedSnapshot(library: Library(videos: [legacy, badCurrent, badTotal]), scope: .anonymous, lastSeenAt: 0, now: instant)
        try expectEqual(rise.items.map(\.video.postId), ["legacy"])
        try expectEqual([legacy, badCurrent, badTotal].map { AnalyticsCore.effectiveViewsPerDay(for: $0, now: instant) }, [2, nil, nil])
        let split = WindowPartition(visibleTop50: [missing, zero, partial, invalid], hiddenTop100Count: 0, droppedFavorites: [])
        let cohort = DashboardCohort(selection: reportSelection("Tea"), split: split, library: library, scope: .anonymous, now: Date(timeIntervalSince1970: 2))
        try expectEqual(cohort.ranked.map(\.postId), ["partial", "zero", "a", "z"])
        let markdown = cohort.researchReport()
        try expect(markdown.contains("| @partial | Tea leaves | 100 | — | — |"), markdown)
    }

    static func testDashboardOpportunitySelection() throws {
        func report(_ comments: [String]) throws -> OpportunityAnalysisReport {
            let rows = comments.enumerated().map { ["commentId": String($0.offset), "text": $0.element, "scrapedAt": 1] as [String: Any] }
            return CommentOpportunityAnalyzer.analyze(videos: [try metricVideo("maker", ["savedComments": rows])])
        }
        let many = try report((1...13).map { String(format: "Please add support for @tool%02d", $0) } + ["Please add dark mode"])
        let entity = try require(many.mentionRollup.last)
        let filtered = OpportunityResults(report: many, selectedEntity: entity.id, choiceLimit: 12, category: .request)
        try expectEqual(filtered.entityChoices.count, 13)
        try expectEqual(filtered.entityChoices.last, entity)
        try expectEqual(filtered.matches.map(\.mentionedEntities), [[entity.displayName]])
        try expectEqual(filtered.categoryCounts, [.mention: 1, .request: 1])
        let changed = OpportunityResults(report: try report(["Please add dark mode"]), selectedEntity: entity.id, choiceLimit: 12, category: .request)
        try expectEqual(changed.entityChoices, [])
        try expectEqual(changed.entity, nil)
        try expectEqual(changed.categoryCounts, [.request: 1])
        try expectEqual(changed.matches.map(\.commentText), ["Please add dark mode"])
    }

    static func testDashboardFollowerTargets() throws {
        let posts = try ["two words", "unknown", "ALICE", "alice", "zero", "other"].enumerated().map {
            try metricVideo("p\($0.offset)", ["handle": $0.element])
        }
        let creator = try decodeCreator(id: "zero", displayName: "Zero", accounts: [("tiktok", "zero", 0)])
        let coverage = DashboardCreatorCoverage(videos: posts, platform: .tiktok, library: Library(creators: [creator]), scope: .anonymous)
        try expectEqual(coverage.total, 4)
        try expectEqual(coverage.missingFollowers.map(\.canonical), ["alice", "other"])
    }

    static func testDashboardDatedOrdering() throws {
        let posts = try [
            metricVideo("missing-new", ["checkedAt": 500]), metricVideo("epoch", ["publishedAt": 0]),
            metricVideo("pre-epoch", ["publishedAt": -1]), metricVideo("first", ["publishedAt": 1, "checkedAt": 2]),
            metricVideo("second", ["publishedAt": 1, "checkedAt": 1]), metricVideo("missing-old", ["checkedAt": 400]),
        ]
        for order in [posts, Array(posts.reversed())] {
            let selection = reportSelection("Tea", sort: .newest)
            let ranked = selection.topVideos(in: order, outliers: [:], library: Library(videos: posts), now: Date(timeIntervalSince1970: 1000))
            try expectEqual(ranked.map(\.postId), ["first", "second", "epoch", "pre-epoch", "missing-new", "missing-old"])
        }
    }
}
