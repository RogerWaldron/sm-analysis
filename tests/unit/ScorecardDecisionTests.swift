import Foundation

extension CatalogTests {
    static func testScorecardMeasuredMaximum() throws {
        for (format, platform, marker) in [(ScorecardFormatFilter.tiktok, "tiktok", ""), (.ytShorts, "youtube", "YouTube Short"), (.ytLong, "youtube", "YouTube Long-Form")] {
            let base: [String: Any] = ["platform": platform, "creativeFormat": marker, "topic": "tea"]
            let missing = try metricVideo("missing", base)
            let invalid = try metricVideo("invalid", base.merging(["latestTotals": ["views": ["value": -1, "checkedAt": 1000]]]) { _, new in new })
            let zero = try metricVideo("zero", base.merging(["views": 0]) { _, new in new })
            let ten = try metricVideo("ten", base.merging(["views": 10]) { _, new in new })
            let cases: [([Video], Int?, Double?)] = [([missing, invalid], nil, nil), ([invalid, zero], 0, 0), ([ten, invalid, zero], 10, 5)]
            for (videos, maximum, median) in cases {
                let row = try require(AnalyticsCore.scorecardRows(for: ["tea"], videos: videos, savedNiches: [], scope: .anonymous).first)
                for slice in [row.metrics(for: format), row.allSlice] {
                    try expectEqual(slice.videoCount, videos.count)
                    try expectEqual(slice.maxViews, maximum)
                    try expectEqual(slice.medianViews, median)
                }
            }
            let report = ResearchExporter.nicheReportMarkdown(selection: reportSelection("tea"), scope: .anonymous, now: Date(timeIntervalSince1970: 0), platform: invalid.platform, sliceLabel: format.rawValue,
                scopedVideos: [invalid], topVideos: [invalid], outliers: [:], hashtags: [], comments: [])
            try expect(report.contains("**Top / Median Views**: — / —") && report.contains("| tea | — |"), report)
        }
    }

    static func testScorecardDashboardVisit() throws {
        let videos = try [
            metricVideo("public", ["topic": "tea", "views": 10]),
            metricVideo("work", ["topic": "tea", "platform": "youtube", "creativeFormat": "YouTube Short",
                                 "sessionMode": "authenticated", "sessionLabel": "Work", "views": 80]),
            metricVideo("home", ["topic": "coffee", "sessionMode": "authenticated", "sessionLabel": "Home"])
        ]
        let library = Library(videos: videos)
        var navigation = WorkspaceNavigation()
        for source in [SessionDataScope.anonymous, .account("Work"), .allAccounts] {
            let rows = AnalyticsCore.scorecardRows(for: ["tea", "empty"], videos: videos, savedNiches: [], scope: source)
            try expectEqual(rows.count, 2)
            for row in rows {
                let choices = SessionDataScope.availableScopes(in: videos, includeAllAccountsOption: true, including: source) {
                    $0.matchesTerm(row.term, in: $1)
                }
                try expectEqual(choices.first { $0.scope == source }?.count, row.term == "tea" ? 1 : 0)
                try expectEqual(SessionDataScope.preferredAvailableScope(choices.map(\.scope), retaining: source), source)
                for format in ScorecardFormatFilter.allCases {
                    navigation.visit(.topic(row.term), scorecard: row.dashboardSelection(for: format))
                    let submitted = try require(navigation.scorecardSelection)
                    try expectEqual(navigation.route, .topic(row.term))
                    try expectEqual(submitted.scope, source)
                    let tabs = submitted.dashboardTabs(for: row.term, in: library)
                    switch format {
                    case .ytShorts, .ytLong:
                        try expectEqual(tabs.platform, .youtube)
                        try expectEqual(tabs.youtube, format == .ytShorts ? .shorts : .longForm)
                    case .tiktok: try expectEqual(tabs.platform, .tiktok)
                    case .all:
                        try expectEqual(tabs.platform, row.term == "tea" && source != .anonymous ? .youtube : .tiktok)
                        try expectEqual(tabs.youtube, .all)
                    }
                }
            }
        }
        navigation.visit(.topic("tea"))
        try expectEqual(navigation.scorecardSelection, nil)
        let defaults = SessionDataScope.availableScopes(in: videos, includeAllAccountsOption: true) { $0.matchesTerm("tea", in: $1) }
        try expectEqual(SessionDataScope.preferredAvailableScope(defaults.map(\.scope)), .anonymous)
    }

    @MainActor static func testScorecardDashboardPresentation() throws {
        let library = try Library(videos: [
            metricVideo("public", ["topic": "tea", "views": 10]),
            metricVideo("private", ["platform": "youtube", "creativeFormat": "YouTube Short", "title": "Mountain Oolong",
                                    "topic": "tea", "views": 500, "sessionMode": "authenticated", "sessionLabel": "Work"])
        ])
        let row = try require(AnalyticsCore.scorecardRows(for: ["tea"], videos: library.videos, savedNiches: [], scope: .account("Work")).first)
        let labels = try dashboardLabels(term: row.term, library: library, selection: row.dashboardSelection(for: .ytShorts))
        let rendered = labels.joined(separator: " ").lowercased()
        try expect(rendered.contains("work (account)") && rendered.contains("youtube shorts") && rendered.contains("mountain oolong"), rendered)
    }

    static func testScorecardHighlightOrder() throws {
        let videos = try [
            metricVideo("a", ["topic": "alpha", "views": 100, "adOverride": true]),
            metricVideo("b", ["topic": "Beta", "views": 100, "adOverride": true]),
            metricVideo("b2", ["topic": "Beta", "views": 0]),
            metricVideo("b3", ["topic": "Beta", "views": 100, "creatorId": "b"]),
            metricVideo("strict", ["topic": "clear", "views": 300, "adOverride": true]),
            metricVideo("strict2", ["topic": "clear", "views": 300, "adOverride": true]),
            metricVideo("zero", ["topic": "zero", "views": 0])
        ]
        let rows = AnalyticsCore.scorecardRows(for: ["alpha", "Beta", "clear", "zero", "empty"], videos: videos, savedNiches: [], scope: .anonymous)
        func winners(_ rows: [NicheScorecardRow], _ format: ScorecardFormatFilter) -> [String?] {
            [NicheScorecardRow.highestMedianReach(in: rows, format: format)?.term,
             NicheScorecardRow.mostOpen(in: rows, format: format)?.term,
             NicheScorecardRow.highestCommercialIntent(in: rows, format: format)?.term]
        }
        let alpha = rows[0], beta = rows[1], clear = rows[2], zero = rows[3], empty = rows[4]
        for pair in [[alpha, beta], [beta, alpha]] {
            try expectEqual(winners(pair, .tiktok), ["alpha", "alpha", "alpha"])
            for mixed in [[clear] + pair, pair + [clear], [pair[0], clear, pair[1]]] {
                try expectEqual(winners(mixed, .all), ["clear", "clear", "clear"])
                try expectEqual(winners(mixed, .ytShorts), [nil, nil, nil])
            }
        }
        let tiedAds = AnalyticsCore.scorecardRows(for: ["Beta", "alpha"], videos: Array(videos.prefix(2)), savedNiches: [], scope: .anonymous)
        for pair in [tiedAds, Array(tiedAds.reversed())] {
            try expectEqual(winners(pair, .all), ["alpha", "alpha", "alpha"])
        }
        try expectEqual(winners([empty, zero], .all), ["zero", nil, nil])
    }

    static func testScorecardExportSource() throws {
        let labels = ["Anonymous", "All Accounts", "Work, \"East\""]
        let privatePosts = try labels.enumerated().map { index, label in
            try metricVideo("post\(index)", ["topic": "tea", "views": 20 + 10 * index, "sessionMode": "authenticated", "sessionLabel": label])
        }
        let videos = try [metricVideo("public", ["topic": "tea", "views": 10])] + privatePosts
        let cases: [(SessionDataScope, String, String)] = [
            (.anonymous, "10", "anonymous,"), (.allAccounts, "30", "allAccounts,"),
            (.account(labels[0]), "20", "account,Anonymous"), (.account(labels[1]), "30", "account,All Accounts"),
            (.account(labels[2]), "40", "account,\"Work, \"\"East\"\"\"")
        ]
        for (scope, median, sourceFields) in cases {
            let rows = AnalyticsCore.scorecardRows(for: ["tea"], videos: videos, savedNiches: [], scope: scope)
            let lines = ResearchExporter.scorecardCSV(rows: rows, format: .tiktok).components(separatedBy: "\n")
            try expectEqual(lines.count, 2)
            try expect(lines[0].hasSuffix(",Top Creator Share %,Data Source,Account"), lines[0])
            try expectEqual(lines[1].components(separatedBy: ",")[6], median)
            try expect(lines[1].hasSuffix("," + sourceFields), lines[1])
        }
    }
}
