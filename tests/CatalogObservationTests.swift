import Foundation

private let focusID = "first000001"
private let reelIDs = (1...100).map { String(format: "short%06d", $0) }
private let searchTopic = "coffee"

private func player(_ fields: String, id: String = focusID) -> String {
    #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"\#(id)"\#(fields)}};</script>"#
}

private func fixtureLoader(search: String, watch: String = "") throws -> HTTPDataLoader {
    let rendered = try JSONSerialization.data(withJSONObject: ["data": ["html": search, "markdown": "", "links": []]])
    return { request in
        let url = request.url!
        let data: Data
        if url.host == "fixture.invalid" { data = rendered }
        else if url.path == "/results" { data = Data(search.utf8) }
        else if url.path == "/watch", url.query == "v=" + focusID { data = Data(watch.utf8) }
        else { data = Data() }
        return (data, makeHTTPResponse(url: url))
    }
}

private func searchPage(firstRenderer: String) -> String {
    let first = #"{"\#(firstRenderer)":{"videoId":"\#(focusID)"}}"#
    let reels = reelIDs.map { #"{"reelItemRenderer":{"videoId":"\#($0)"}}"# }
    return #"<script>var ytInitialData={"contents":[\#(([first] + reels).joined(separator: ","))]};</script>"#
}

private func shorts(_ search: String, _ watch: String, at seconds: Double) async throws -> RankingWindowScrape {
    try await YouTubeLocalScraper.scrapeWindowVideos(topic: searchTopic, window: .youtubeShorts,
        localBaseURL: "http://fixture.invalid", now: Date(timeIntervalSince1970: seconds),
        httpLoader: fixtureLoader(search: search, watch: watch))
}

@MainActor
private func withCatalog(_ body: (CatalogStore, CLICommandRunner) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = directory.appending(path: "catalog.sqlite3").path
    let runner: CLICommandRunner = { try await CatalogTool.run(["--database", db] + $0) }
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = CatalogStore(cliRunner: runner, httpLoader: { _ in throw URLError(.notConnectedToInternet) }, defaults: defaults)
    try await body(store, runner)
}

@MainActor
private func sync(_ scrape: RankingWindowScrape, store: CatalogStore, window: RankingWindow = .youtubeLong) async throws -> SyncWindowReport {
    try await store.syncWindowPosts(scrape, topic: searchTopic, window: window, source: "fixture", session: .anonymous)
}

private func observedPost(_ title: String, views: Int? = nil, tags: [String] = []) -> NichePost {
    NichePost(rank: 1, platform: .youtube, postId: focusID, handle: CreatorHandle("author"), session: .anonymous,
              caption: title, postUrl: "", thumbnailUrl: nil, publishedAt: nil, hashtags: tags,
              views: views, likes: nil, comments: nil, shares: nil)
}

private func partial(_ post: NichePost, at seconds: Double) -> RankingWindowScrape {
    RankingWindowScrape(posts: [post], window: .youtubeLong, observedAt: Date(timeIntervalSince1970: seconds),
                        collectionSucceeded: false)
}

extension CatalogTests {
    @MainActor static func testWatchDocumentIdentity() async throws {
        let matching = player(#","viewCount":42"#)
        let other = "other000001"
        let title = "<title>Other #shorts - YouTube</title>"
        let canonical = #"<link rel="canonical" href="https://www.youtube.com/watch?v=\#(other)">"#
        let endpoint = #"<script>var ytInitialData={"currentVideoEndpoint":{"watchEndpoint":{"videoId":"\#(other)"}}};</script>"#
        let foreign = player(#","title":"Other #shorts""#, id: other)
        let mixed = "<head>" + title + canonical + "</head>" + endpoint + foreign + matching
        for document in [mixed, title + foreign + matching, canonical + title + matching, title + endpoint + matching] {
            let details = YouTubeLocalScraper.parseWatchPageDetails(html: document, expectedVideoID: focusID)
            try expectEqual(details.views, 42)
            try expectEqual(details.title, nil)
        }
        let own = canonical.replacingOccurrences(of: other, with: focusID) + title + matching
        try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: own, expectedVideoID: focusID).title, "Other #shorts")
        let search = searchPage(firstRenderer: "videoRenderer")
        try await withCatalog { store, _ in
            for (time, page) in [(1900.0, matching), (2000.0, mixed), (2000.0, matching)] {
                let scrape = try await shorts(search, page, at: time)
                try expectEqual(scrape.posts.map(\.postId), reelIDs)
                let report = try await sync(scrape, store: store, window: .youtubeShorts)
                try expectEqual(report.errors, [])
                try expectEqual(report.saved, 100)
                try expectEqual(report.prunedCount, 0)
            }
        }
    }

    @MainActor static func testDiscoveryCardOwnership() async throws {
        func card(_ id: String, _ author: String, _ title: String, _ views: Int) -> String {
            #"<article><a href="/watch?v=\#(id)" title="\#(title)">\#(title)</a><a href="/@\#(author)">Channel</a><span>\#(views) views</span></article>"#
        }
        let alice = card(focusID, "alice", "Alpha coffee", 100)
        let bob = card("other000001", "bob", "Bravo coffee", 900)
        let ambiguous = "<article><a href='/watch?v=first000001' title='Alpha coffee'></a>" +
            "<a href='/watch?v=other000001' title='Bravo coffee'></a><a href='/@alice'>Alice</a>100 views</article>"
        let unscoped = YouTubeLocalScraper.parseVideos(from: .init(markdown: "", html: ambiguous, links: []))
        try expectEqual(unscoped.map(\.caption), ["Alpha coffee", "Bravo coffee"])
        try expect(unscoped.allSatisfy { $0.handle.isPlaceholder && $0.views == nil }, "Ambiguous card shared its metadata")
        let markdown = "[Alpha](/watch?v=first000001)\n[@alice](/@alice) 100 views\n[Bravo](/watch?v=other000001)\n[@bob](/@bob) 900 views"
        let separate = YouTubeLocalScraper.parseVideos(from: .init(markdown: markdown, html: "", links: []))
        try expectEqual(separate.map { $0.handle.rawValue }, ["alice", "bob"])
        try expectEqual(separate.map(\.views), [100, 900])

        try await withCatalog { _, runner in
            for (i, page) in [alice + bob, bob + alice, alice, bob].enumerated() {
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
                                                                           httpLoader: fixtureLoader(search: page))
                try expectEqual(posts.count, i < 2 ? 2 : 1)
                for post in posts {
                    let isAlice = post.postId == focusID
                    try expectEqual(post.handle.rawValue, isAlice ? "alice" : "bob")
                    try expectEqual(post.caption, isAlice ? "Alpha coffee" : "Bravo coffee")
                    try expectEqual(post.views, isAlice ? 100 : 900)
                }
                let report = try await CatalogClient.recordChecks(posts: posts, topic: searchTopic, source: "fixture",
                    session: .anonymous, now: Date(timeIntervalSince1970: Double(i + 1)), runner: runner)
                try expectEqual(report.issues, [])
                try expectEqual(report.saved, posts.count)
            }
        }
    }

    @MainActor static func testEquivalentPlayerTitleReplay() async throws {
        let nfc = player(#","title":"Café""#)
        let nfd = player(#","title":"Cafe\u0301""#)
        try await withCatalog { store, _ in
            for html in [nfc + nfd, nfd + nfc] {
                let scrape = try await shorts(searchPage(firstRenderer: "reelItemRenderer"), html, at: 2000)
                try expectEqual(scrape.posts.first?.postId, focusID)
                let report = try await sync(scrape, store: store, window: .youtubeShorts)
                try expectEqual(report.errors, [])
                try expectEqual(report.saved, 100)
                try expectEqual(report.prunedCount, 0)
            }
        }
    }

    @MainActor static func testConflictingDiscoveryFormat() async throws {
        let page = """
        <script>var ytInitialData={"contents":[{"videoRenderer":{
          "videoId":"first000001",
          "ownerText":{"runs":[{"navigationEndpoint":{"browseEndpoint":{"canonicalBaseUrl":"/@author"}}}]},
          "navigationEndpoint":{"reelWatchEndpoint":{"videoId":"first000001"}}
        }}]};</script>
        """
        let long = player(#","lengthSeconds":1564,"viewCount":42"#)
        let ranked = try await shorts(page, long, at: 2000)
        try expect(ranked.posts.isEmpty && !ranked.isComplete, "Conflicting reel completed a ranking")
        let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
                                                                   httpLoader: fixtureLoader(search: page, watch: long))
        guard let first = posts.first, first.postId == focusID else { throw TestFailure(description: "Missing conflicting reel") }
        let confirmed = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
            httpLoader: fixtureLoader(search: page, watch: player(#","viewCount":10"#)))
        guard let reel = confirmed.first, reel.postId == focusID else { throw TestFailure(description: "Missing confirmed reel") }
        try expectEqual(reel.knownYouTubeShort, true)
        try expectEqual(first.knownYouTubeShort, nil)
        try expect(!first.isYouTubeShort, "Fixture must send a weaker long-form inference after the confirmed Short")
        try await withCatalog { _, runner in
            for (time, post) in [(1900.0, reel), (2000.0, first)] {
                let report = try await CatalogClient.recordChecks(posts: [post], topic: searchTopic, source: "fixture",
                    session: .anonymous, now: Date(timeIntervalSince1970: time), runner: runner)
                try expectEqual(report.errors, [])
                try expectEqual(report.saved, 1)
            }
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.first?.views, 42)
            try expectEqual(library.videos.first?.creativeFormat, "YouTube Short")
        }
    }

    @MainActor static func testHistoricalSparseReplay() async throws {
        try await withCatalog { store, _ in
            let sparse = partial(observedPost("Corrected caption"), at: 2000)
            let first = partial(observedPost("Opening", views: 100), at: 1000)
            let later = partial(observedPost("New measurement", views: 900), at: 3000)
            for (scrape, expectedViews) in [(first, 100), (sparse, 100), (sparse, 100), (later, 900), (sparse, 900)] {
                let report = try await sync(scrape, store: store)
                try expectEqual(report.errors, [])
                try expectEqual(report.saved, 1)
                try expectEqual(store.library.videos.first?.views, expectedViews)
            }
            try expectEqual(store.library.videos.first?.views, 900)
            try expectEqual(store.library.videos.first?.title, "New measurement")
            try expectEqual(store.library.videos.first?.snapshots?.map(\.checkedAt), [1000, 3000])
        }
    }

    @MainActor static func testObservedTags() async throws {
        try await withCatalog { store, _ in
            for (i, post) in [observedPost("Old caption #ad", tags: ["ad"]), observedPost(""),
                              observedPost("Plain updated caption"), observedPost("Post " + focusID)].enumerated() {
                let report = try await sync(partial(post, at: Double(i + 1)), store: store)
                try expectEqual(report.errors, [])
                try expectEqual(store.library.videos.first?.hashtags, i < 2 ? ["ad"] : [])
                try expectEqual(store.library.videos.first?.isLikelyAd, i < 2)
                try expectEqual(store.library.videos.first?.title, i < 2 ? "Old caption #ad" : "Plain updated caption")
            }
        }
        try await withCatalog { store, _ in
            _ = try await sync(partial(observedPost("Old caption #ad", tags: ["ad"]), at: 1000), store: store)
            let saved = try await store.importNichePosts([observedPost("Plain updated caption")], topic: searchTopic,
                                                         source: "fixture", session: .anonymous)
            try expectEqual(saved, 1)
            try expectEqual(store.library.videos.first?.isLikelyAd, false)
            try expectEqual(store.library.videos.first?.hashtags, [])
        }
    }

    @MainActor static func testTrafficDays() async throws {
        try await withCatalog { store, _ in
            let cal = Calendar.current
            let noon = cal.date(from: DateComponents(year: 2020, month: 1, day: 12, hour: 12))!
            let days = (0..<3).map { cal.date(byAdding: .day, value: $0, to: noon)! }
            for (time, views) in [(days[0], 100), (days[0].addingTimeInterval(3600), 120), (days[1], 200), (days[2], 300)] {
                let report = try await sync(partial(observedPost("Coffee", views: views), at: time.timeIntervalSince1970), store: store)
                try expectEqual(report.errors, [])
            }
            let chart = PlatformTrafficChartCard(term: searchTopic, allTermVideos: store.library.videos,
                selectedPlatform: .constant(.youtube), selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in })
            let trend = chart.trendData
            try expect(!trend.usesPublishDate, "Expected daily observation mode")
            try expectEqual(trend.points.map(\.totalViews), [120, 200, 300])
            try expectEqual(trend.points.map(\.videoCount), [1, 1, 1])
            try expectEqual(trend.points.map(\.date), days.map { cal.startOfDay(for: $0) })

            // When publication dates are known, each video's current total belongs to its release month.
            let videos = try (1...3).map { id in
                try decodeVideo(platform: "youtube", postId: String(id), handle: "author", views: id * 100,
                                publishedAt: days[id - 1].timeIntervalSince1970)
            }
            let monthly = PlatformTrafficChartCard(term: searchTopic, allTermVideos: videos,
                selectedPlatform: .constant(.youtube), selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in }).trendData
            try expect(monthly.usesPublishDate, "Expected publish-month mode")
            try expectEqual(monthly.points.map(\.totalViews), [600])
            try expectEqual(monthly.points.map(\.videoCount), [3])
        }
    }

    static func testMeasuredZeroCohort() throws {
        func signals(_ likes: [Int?]) -> [String] {
            let items = likes.enumerated().map { OutlierMetricItem(id: $0.offset, views: 100, likes: $0.element, comments: nil, shares: nil) }
            return CohortOutlierDetector.detect(in: items)[3]?.signals.map(\.metric).sorted() ?? []
        }
        try expectEqual(signals([0, 1, 1, 10]), ["Like rate", "Likes"])
        try expectEqual(signals([nil, 1, 1, 10]), [])
        try expectEqual(signals([0, 0, 0, 10]), [])
    }
}
