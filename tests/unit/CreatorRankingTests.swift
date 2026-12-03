import Foundation
import SwiftUI

extension CatalogTests {
    private static func explorerList(_ videos: [Video], creator: CreatorHandle? = nil) -> NicheResultList {
        let now = Date(timeIntervalSince1970: 2000)
        let posts = videos.map { NichePost.catalogResult($0, term: "tea", window: .tiktok, scope: .anonymous) }
        return NicheResultList(response: NicheSearchResponse(query: "tea", posts: posts, totalIndexed: posts.count, fetchedAt: now),
                               scope: .all, creator: creator, tag: nil, outliersOnly: false, sort: .views,
                               library: Library(videos: videos), now: now)
    }

    static func testExplorerCreatorLookupBeyondLeaderboard() throws {
        let videos = try (1...11).map { try metricVideo("p\($0)", ["views": 100 - $0, "handle": "Maker\($0)"]) }
        let account = AccountKey(platform: .tiktok, handle: CreatorHandle("MAKER11"))
        for order in [videos, Array(videos.reversed())] {
            let ranking = explorerList(order).creatorRanking(for: .tiktok)
            try expectEqual(ranking.leaders.map(\.handle.rawValue), (1...10).map { "Maker\($0)" })
            let matched = try require(ranking.byAccount[account])
            try expectEqual(matched.videoCount, 1)
            try expectEqual(matched.totalViews, 89)
            try expectEqual(ranking.byAccount[AccountKey(platform: .youtube, handle: account.handle)]?.videoCount, nil)
            try expectEqual(ranking.byAccount[AccountKey(platform: .tiktok, handle: CreatorHandle("absent"))]?.videoCount, nil)
            let filtered = explorerList(order, creator: matched.handle)
            try expectEqual(filtered.visible.map(\.postId), ["p11"])
            try expectEqual(filtered.creatorRanking(for: .tiktok).leaders.map(\.id), ranking.leaders.map(\.id))
        }
    }

    @MainActor static func testCreatorTabAvailability() throws {
        var stored = TopCreatorsMode.fromWinningVideos
        let preference = Binding(get: { stored }, set: { stored = $0 })
        for initial in TopCreatorsMode.allCases {
            stored = initial
            for (videos, users, expected) in [(false, false, initial), (true, false, .fromWinningVideos),
                                               (false, true, .platformSearch), (true, true, initial)] {
                let selection = TopCreatorsMode.selection(preference: preference, hasVideos: videos, hasPlatformUsers: users)
                try expectEqual(selection.wrappedValue, expected)
                if videos != users {
                    selection.wrappedValue = expected == .platformSearch ? .fromWinningVideos : .platformSearch
                    try expectEqual(selection.wrappedValue, expected)
                    try expectEqual(stored, initial)
                }
            }
            let both = TopCreatorsMode.selection(preference: preference, hasVideos: true, hasPlatformUsers: true)
            let other: TopCreatorsMode = initial == .platformSearch ? .fromWinningVideos : .platformSearch
            both.wrappedValue = other
            try expectEqual(stored, other)
            try expectEqual(both.wrappedValue, other)
        }
    }

    static func testDashboardCreatorRecencySnapshot() throws {
        let cutoff = Date(timeIntervalSince1970: 1000 + 30 * 86_400)
        let expiry = try metricVideo("expiring", ["handle": "alice", "publishedAt": 1000, "views": 100])
        let retained = try metricVideo("retained", ["handle": "Alice", "publishedAt": 2000, "views": 10])
        let peers = try ["bob", "cam", "dan"].map { try metricVideo($0, ["publishedAt": 2000, "views": 10]) }
        let videos = peers + [expiry, retained]
        let split = WindowPartition(visibleTop50: videos, hiddenTop100Count: 0, droppedFavorites: [])
        let selection = DashboardVideoSelection(term: "tea", window: .tiktok, sort: .outlier, recency: .last30Days, favoritesOnly: false)
        func creators(at time: Date) -> [DerivedTopicCreator] {
            DashboardCohort(selection: selection, split: split, library: Library(videos: videos), scope: .anonymous, now: time)
                .topCreators(platform: .tiktok)
        }
        let leader = try require(creators(at: cutoff).first)
        try expectEqual(leader.handle.canonical, "alice")
        try expectEqual(leader.videoCount, 2)
        try expectEqual(leader.totalViews, 110)
        try expectEqual(leader.bestVideoOutlier?.best?.peerCount, 4)
        try expectEqual(leader.creatorOutlier?.best?.peerCount, 3)
        let later = try require(creators(at: cutoff.addingTimeInterval(1)).first { $0.handle.canonical == "alice" })
        try expectEqual(later.videoCount, 1)
        try expectEqual(later.totalViews, 10)
        try expectEqual(later.bestOutlierSignal?.metric, nil)
    }

    static func testExplorerBreakoutMeasurementSources() throws {
        let peers = try ["bob", "cam", "dan"].map { try metricVideo($0, ["views": 100, "likes": 1, "shares": 1, "comments": 1]) }
        let latest = ["views": 1000, "likes": 80, "comments": 50, "shares": 40]
        for hasPair in [false, true] {
            var fields: [String: Any] = ["views": 100, "latestTotals": latest.mapValues { ["value": $0, "checkedAt": 1200] }]
            if hasPair { fields["likes"] = 20 }
            let candidate = try metricVideo("alice", fields)
            let videos = peers + [candidate]
            let list = explorerList(videos)
            let explorer = try require(list.creatorRanking(for: .tiktok).leaders.first)
            let dashboard = try require(DashboardVideoSelection.outliers(in: videos)[candidate.id])
            let post = try require(list.outliers[candidate.id])
            let creator = try require(explorer.creatorOutlier)
            try expectEqual(explorer.totalViews, 1000)
            var expected = ["Views": 1000.0, "Likes": 80, "Comments": 50, "Shares": 40]
            if hasPair { expected["Like rate"] = 0.2 }
            for result in [post, creator, dashboard] {
                try expectEqual(Dictionary(uniqueKeysWithValues: result.signals.map { ($0.metric, $0.value) }), expected)
            }
            try expectEqual(list.visible.first?.id, candidate.id)
        }
        let single = try metricVideo("alice", ["likes": 20, "views": 100])
        let post = try require(explorerList(peers + [single]).outliers[single.id])
        try expectEqual(post.signals.first { $0.metric == "Like rate" }?.value, 0.2)
    }

    @MainActor static func testMetadataOnlyNicheSources() throws {
        let data = Data(#"""
        {"videos":[],"nicheCreators":[
          {"platform":"tiktok","query":"tea","handle":"maker","position":1,"scrapedAt":200,"sessionMode":"authenticated","sessionLabel":"Work"},
          {"platform":"youtube","query":"tea","handle":"channel","position":1,"scrapedAt":200,"sessionMode":"authenticated","sessionLabel":"Other Platform"},
          {"platform":"tiktok","query":"teas","handle":"teas","position":1,"scrapedAt":200,"sessionMode":"authenticated","sessionLabel":"Other Topic"}],
         "nicheSuggestions":[
          {"platform":"tiktok","query":"tea","suggestion":"oolong leaves","position":1,"scrapedAt":100},
          {"platform":"youtube","query":"teapot","suggestion":"silver teapot","position":1,"scrapedAt":100,"sessionMode":"authenticated","sessionLabel":"Archive"},
          {"platform":"tiktok","query":"tea","suggestion":"茶","position":1,"scrapedAt":200,"sessionMode":"authenticated","sessionLabel":"Hidden"}]}
        """#.utf8)
        let library = try JSONDecoder().decode(Library.self, from: data)
        let sessions = library.nicheMetadataSessions(for: " TEA ", platform: .tiktok)
        let video = try metricVideo("leaf", ["topic": "tea", "sessionMode": "authenticated", "sessionLabel": "Active"])
        let choices = SessionDataScope.availableScopes(in: [video], metadataSessions: sessions)
        try expectEqual(Dictionary(uniqueKeysWithValues: choices.map { ($0.scope, $0.count) }),
                        [.account("Work"): 0, .anonymous: 0, .account("Active"): 1])
        let chosen = SessionDataScope.preferredScope(assignedAccountNames: [], videos: [], metadataSessions: sessions)
        try expectEqual(chosen, .anonymous)
        try expectEqual(library.dashboardSuggestions(for: "tea", platform: .tiktok, scope: chosen), ["oolong leaves"])
        try expectEqual(library.scoped(to: .account("WORK")).nicheCreatorRows(for: "TEA", platform: .tiktok).map(\.handle.rawValue), ["maker"])
        let youtube = library.nicheMetadataSessions(for: "tea", platform: .youtube)
        try expectEqual(SessionDataScope.preferredScope(assignedAccountNames: [], videos: [], metadataSessions: youtube), .account("Other Platform"))
        try expectEqual(SessionDataScope.preferredScope(assignedAccountNames: ["Assigned"], videos: [], metadataSessions: youtube), .account("Assigned"))
        let labels = try dashboardLabels(term: "teapot", library: library).joined(separator: " ").lowercased()
        try expect(labels.contains("archive (account)") && labels.contains("silver teapot"), labels)
    }
}
