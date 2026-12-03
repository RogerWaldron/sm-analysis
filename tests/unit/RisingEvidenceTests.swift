import AppKit
import SwiftUI

extension CatalogTests {
    private static func rising(_ videos: [Video], scope: SessionDataScope = .anonymous, at time: Double = 1000) -> RisingFeedSnapshot {
        RisingFeedSnapshot(library: Library(videos: videos), scope: scope, lastSeenAt: 0, now: Date(timeIntervalSince1970: time))
    }

    @MainActor static func testRisingScrollExtent() throws {
        _ = NSApplication.shared
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for child in view.subviews {
                if let scroll = scrollView(child) { return scroll }
            }
            return nil
        }
        func height(_ count: Int) throws -> CGFloat {
            let videos = try (0..<count).map { try metricVideo("post\($0)", ["hashtags": ["ad"]]) }
            let view = RisingFeedView(library: Library(videos: videos), feed: rising(videos), dataScope: .constant(.anonymous),
                                      onMarkAllSeen: {}, onOpenVideo: { _ in }, onOpenTopic: { _, _ in }, onBatchRefresh: {})
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            let host = NSHostingView(rootView: view)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            return try require(scrollView(host)?.documentView).frame.height
        }
        let sixty = try height(60), seventy = try height(70)
        try expect(sixty > 900 && seventy > sixty + 200, "Ten more ads must extend the scrollable table (\(sixty), \(seventy))")
    }

    static func testRisingGalleryVisit() throws {
        func library(_ count: Int) throws -> Library {
            let series: [String: Any] = ["sessionMode": "anonymous", "allAccounts": false, "topic": "Tea",
                "firstObservedAt": 800, "observationCount": 2, "hashtags": [], "previousViews": 50,
                "snapshots": [["checkedAt": 800, "views": 50], ["checkedAt": 900, "views": count]]]
            let post = try metricVideo("shared", ["sessionMode": "authenticated", "sessionLabel": "Work",
                "topic": "Coffee", "views": 900, "scopedMetrics": [series]])
            let evidence = Outlier(platform: post.platform, creatorId: post.creatorId, topic: "Coffee", kind: "topic",
                                   metric: "views", age: "today", handle: post.handle, median: 900, peerMedian: 10,
                                   peerCount: 6, posts: [post.postId])
            return Library(videos: [post], outliers: [evidence])
        }
        let original = try library(100)
        let feed = rising(original.videos)
        let row = try require(feed.items.first)
        var visit = WorkspaceNavigation()
        visit.visit(.allVideos, galleryScope: feed.scope)
        let filter = GalleryFilter(searchTerm: row.video.topic)
        for count in [100, 130] {
            let current = visit.galleryLibrary(in: try library(count))
            let selected = try require(filter.apply(to: current).first { $0.id == row.id })
            try expectEqual(selected.views, count)
            try expectEqual(selected.session, .anonymous)
            try expectEqual(SnapshotViewHistory(video: selected).points.map(\.value), [50, count])
            try expectEqual(current.outliers.count, 0)
        }
        visit.visit(.allVideos)
        try expectEqual(visit.galleryLibrary(in: original).videos.first?.views, 900)
        try expectEqual(visit.galleryLibrary(in: original).outliers.count, 1)
    }

    @MainActor static func testRisingTopicVisit() throws {
        let videos = try [
            metricVideo("public", ["topic": "Tea", "hashtags": ["ad"]]),
            metricVideo("work", ["topic": " Tea ", "title": "Mountain Oolong", "platform": "youtube", "views": 500,
                                 "sessionMode": "authenticated", "sessionLabel": "Work", "hashtags": ["ad"]]),
            metricVideo("blank", ["topic": " \n ", "hashtags": ["ad"]])
        ]
        let library = Library(videos: videos)
        var visit = WorkspaceNavigation()
        for scope in [SessionDataScope.anonymous, .account("Work"), .allAccounts] {
            let feed = rising(videos, scope: scope)
            if let blank = feed.items.first(where: { $0.video.postId == "blank" }) {
                try expect(feed.topicDestination(for: blank) == nil, "Blank topics must have no link")
            }
            let item = try require(feed.items.first { $0.video.postId != "blank" })
            let target = try require(feed.topicDestination(for: item))
            try expectEqual(target.term, "Tea")
            visit.visit(.topic(target.term), dashboard: target.entry)
            let entry = try require(visit.dashboardEntry)
            try expectEqual(entry.scope, scope)
            let tabs = entry.dashboardTabs(for: target.term, in: library)
            try expectEqual(tabs.platform, scope == .anonymous ? .tiktok : .youtube)
            try expectEqual(tabs.youtube, .all)
            if scope == .account("Work") {
                let labels = try dashboardLabels(term: target.term, library: library, selection: entry).joined(separator: " ").lowercased()
                try expect(labels.contains("work (account)") && labels.contains("mountain oolong"), labels)
            }
        }
        visit.visit(.topic("Tea"))
        try expectEqual(visit.dashboardEntry, nil)
    }

    static func testConsistentViewChanges() throws {
        let down = try metricVideo("down", ["previousViews": 100, "views": 80, "viewsDelta": 20, "viewsDeltaPercent": 0.2])
        let up = try metricVideo("up", ["previousViews": 10, "previousViewsAt": 1000, "views": 15])
        let zero = try metricVideo("zero", ["previousViews": 0, "views": 1, "viewsDeltaPercent": 100])
        let flat = try metricVideo("flat", ["previousViews": 20, "views": 20, "viewsDelta": "unavailable"])
        let reversed = try metricVideo("reversed", ["previousViews": 1, "previousViewsAt": 951, "viewsDelta": 99,
                                                    "latestTotals": ["views": ["value": 100, "checkedAt": 950]]])
        try expectEqual(down.viewsDeltaPercent, -0.2)
        try expectEqual(up.viewsDeltaPercent, 0.5)
        try expectEqual(zero.viewsDeltaPercent, nil)
        try expectEqual(reversed.momentum, nil)
        let videos = [down, up, flat, reversed, zero]
        try expectEqual(AnalyticsCore.rankedByMomentum(videos).map(\.postId), ["up", "zero", "flat", "down", "reversed"])
        try expectEqual(rising(videos).rows(for: .momentum).map(\.deltaViews), [5, 1])

        for (previous, delta, expected) in [(Int.max, 1, nil as Int?), (0, -1, nil), (-1, 2, nil),
                                            (Int.max, -Int.max, -Int.max), (5, 10, 10)] {
            let legacy = try metricVideo("legacy", ["previousViews": previous, "viewsDelta": delta])
            try expectEqual(legacy.viewsDelta, expected)
            try expectEqual(legacy.views, nil)
        }
        for time in [899, 900, 901] {
            let series: [String: Any] = ["sessionMode": "anonymous", "allAccounts": false, "firstObservedAt": 800,
                "observationCount": 3, "hashtags": [], "previousViews": 20, "previousViewsAt": time,
                "latestTotals": ["views": ["value": 25, "checkedAt": 900]], "snapshots": [["checkedAt": 1000, "likes": 3]]]
            let global = try metricVideo("projected", ["scopedMetrics": [series]])
            let projected = try require(global.projected(in: .anonymous))
            try expectEqual(projected.viewsDelta, time <= 900 ? 5 : nil)
            try expectEqual(rising([global]).items.first?.deltaPercent, time <= 900 ? 0.25 : nil)
        }
    }

    static func testRisingVelocityMeasurementTime() throws {
        let post = try metricVideo("split", ["checkedAt": 1000, "likes": 5, "previousViews": 10, "viewsPerDay": 20,
            "firstObservedAt": 500, "hashtags": ["ad"], "latestTotals": ["views": ["value": 30, "checkedAt": 900]]])
        for time in [899, 900, 999, 1000, 1001] {
            let row = try require(rising([post], at: Double(time)).items.first)
            try expectEqual(row.viewsPerDay, time >= 900 ? 20 : nil)
            try expectEqual(row.deltaViews, time >= 900 ? 20 : nil)
            try expectEqual(row.engagement.likes, time >= 1000 ? 5 : nil)
        }
        let legacy = try metricVideo("legacy", ["previousViews": 1, "viewsDelta": 2, "viewsPerDay": 3])
        try expectEqual(rising([legacy], at: 999).items.count, 0)
        try expectEqual(rising([legacy]).items.first?.viewsPerDay, 3)
    }
}
