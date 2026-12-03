import Foundation

private let focusID = "first000001"
private let reelIDs = (1...100).map { String(format: "short%06d", $0) }
private let searchTopic = "coffee"

private func player(_ fields: String, id: String = focusID) -> String {
    #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"\#(id)"\#(fields)}};</script>"#
}

func fixtureLoader(search: String, watch: String = "") throws -> HTTPDataLoader {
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
func withCatalog(httpLoader: @escaping HTTPDataLoader = { _ in throw URLError(.notConnectedToInternet) },
                 _ body: (CatalogStore, @escaping CLICommandRunner) async throws -> Void) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let db = directory.appending(path: "catalog.sqlite3").path
    let runner: CLICommandRunner = { try await CatalogTool.run(["--database", db] + $0) }
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = CatalogStore(cliRunner: runner, httpLoader: httpLoader, defaults: defaults)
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
            let trend = chart.sample.trend(calendar: .current)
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
                selectedPlatform: .constant(.youtube), selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in }).sample.trend(calendar: .current)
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

private func tikItem(_ id: Int, title: String = "Coffee", views: Any = 42, likes: Any = 7) -> [String: Any] {
    ["id": String(id), "author": ["uniqueId": "author"], "video": ["duration": 10], "desc": title,
     "stats": ["playCount": views, "diggCount": likes, "commentCount": "0"], "createTime": 100]
}

private func tikHTML(_ object: [String: Any]) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: object)
    return "<script type=\"application/json\">" + String(decoding: data, as: UTF8.self) + "</script>"
}

private func youtubeFallback(_ markdown: String = "", html: String = "", links: [String] = []) -> [NichePost] {
    YouTubeLocalScraper.parseVideos(from: .init(markdown: markdown, html: html, links: links))
}

private func tikMarkdown(_ markdown: String) -> [NichePost] {
    FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: markdown, html: "", links: []))
}

extension CatalogTests {
    @MainActor static func testTikTokPrimaryPruning() async throws {
        let real = (0..<100).map { tikItem(10_000_000_000 + $0) }
        let related = (0..<100).map { tikItem(20_000_000_000 + $0) }
        try await withCatalog { _, runner in
            for (rows, time, complete) in [(real, 1000, true), ([], 2000, false), (real, 2000, true)] {
                let html = try tikHTML(["itemList": rows, "recommendedVideos": related])
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
                    localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: html))
                try expectEqual(outcome.posts.count, rows.count)
                let ranked = try outcome.windowScrape
                try expectEqual(ranked.posts.map(\.postId), rows.compactMap { $0["id"] as? String })
                try expectEqual(ranked.isComplete, complete)
                let report = try await CatalogClient.syncWindow(term: searchTopic, window: .tiktok, posts: ranked.posts,
                    source: "fixture", session: .anonymous, complete: ranked.isComplete,
                    now: Date(timeIntervalSince1970: Double(time)), runner: runner)
                try expectEqual(report.saved, rows.count)
                try expectEqual(report.prunedCount, 0)
                try expectEqual(report.errors, [])
            }
        }
        let unrelated = try tikHTML(["data": related])
        try expectEqual(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: unrelated, links: []), primaryOnly: true).count, 0)
        let scoped = try tikHTML(["__DEFAULT_SCOPE__": ["webapp.search-video": ["data": real.map { ["item": $0] }]]])
        try expectEqual(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: scoped, links: []), primaryOnly: true).count, 100)
        let broken: [Any] = [real[0], NSNull(), real[1]]
        let page = try tikHTML(["itemList": broken, "related": related])
        try expectEqual(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: page, links: []), primaryOnly: true).count, 1)
    }

    @MainActor static func testRankedReelDuration() async throws {
        let duration = #""lengthText":{"simpleText":"26:04"}"#
        for window in [RankingWindow.youtubeLong, .youtubeShorts] {
            let renderer = window == .youtubeLong ? "videoRenderer" : "reelItemRenderer"
            let other = reelIDs.map { #"{"\#(renderer)":{"videoId":"\#($0)"}}"# }.joined(separator: ",")
            let regular = #"{"\#(renderer)":{"videoId":"\#(focusID)"}}"#
            let bare = #"{"reelItemRenderer":{"videoId":"\#(focusID)"}}"#
            let onCard = #"{"reelItemRenderer":{"videoId":"\#(focusID)",\#(duration)}}"#
            try await withCatalog { store, _ in
                for (first, watch, time, complete) in [(regular, "", 1000, true), (onCard, "", 2000, false),
                    (bare, player(#","lengthSeconds":"1564""#), 2000, false), (regular, "", 2000, true)] {
                    let page = #"<script>var ytInitialData={"contents":[\#(first),\#(other)]};</script>"#
                    let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: searchTopic, window: window,
                        localBaseURL: "http://fixture.invalid", now: Date(timeIntervalSince1970: Double(time)),
                        httpLoader: fixtureLoader(search: page, watch: watch))
                    try expectEqual(scrape.isComplete, complete)
                    try expectEqual(scrape.posts.count, complete ? 100 : 0)
                    let report = try await sync(scrape, store: store, window: window)
                    try expectEqual(report.saved, scrape.posts.count)
                    try expectEqual(report.prunedCount, 0)
                }
            }
        }
    }

    static func testTikTokDetailIdentity() async throws {
        let own = tikItem(10_000_000_001), other = tikItem(10_000_000_002, title: "Other #ad", views: 900)
        let base = try require(tikMarkdown("[Search](https://www.tiktok.com/@author/video/10000000001)").first)
        for rows in [[own, other], [other, own], [other]] {
            let page = Data(try tikHTML(["itemList": rows]).utf8)
            let result = await FirecrawlLocalScraper.enrichTikTokPosts([base]) { request in
                (page, makeHTTPResponse(url: request.url!))
            }
            try expectEqual(result.first?.caption, rows.count == 1 ? "Search" : "Coffee")
            try expectEqual(result.first?.views, rows.count == 1 ? nil : 42)
            try expectEqual(result.first?.hashtags, [])
        }
    }

    @MainActor static func testRankedCreatorConflict() async throws {
        func card(_ owner: String) -> String {
            #"{"videoRenderer":{"videoId":"first000001","ownerText":{"runs":[{"text":"\#(owner)","navigationEndpoint":{"browseEndpoint":{"canonicalBaseUrl":"/@\#(owner)"}}}]}}}"#
        }
        try await withCatalog { store, _ in
            for owners in [["alice", "bob"], ["bob", "alice"], ["bob"]] {
                let page = #"<script>var ytInitialData={"contents":[\#(owners.map(card).joined(separator: ","))]};</script>"#
                let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: searchTopic, window: .youtubeLong,
                    localBaseURL: "http://fixture.invalid", now: Date(timeIntervalSince1970: 2000), httpLoader: fixtureLoader(search: page))
                try expectEqual(scrape.posts.map(\.handle.rawValue), owners.count == 1 ? ["bob"] : [])
                let report = try await sync(scrape, store: store)
                try expectEqual(report.saved, scrape.posts.count)
                try expectEqual(report.errors, [])
            }
            try expectEqual(store.library.videos.first?.handle.rawValue, "bob")
        }
    }

    @MainActor static func testIndependentTotals() async throws {
        try await withCatalog { store, _ in
            let work = SessionContext.authenticated(label: "Work")
            for (views, likes, time, scope) in [(100 as Int?, 20 as Int?, 1000, work), (nil, 25, 2000, work),
                (120, nil, 3000, work), (nil, 77, 4000, .anonymous)] {
                let post = observedPost("Coffee", views: views).updating(likes: likes)
                _ = try await store.syncWindowPosts(partial(post, at: Double(time)), topic: searchTopic, window: .youtubeLong,
                                                    source: "fixture", session: scope)
                let all = try require(store.library.videos.first)
                let scoped = try require(all.projected(in: SessionDataScope(session: work)))
                for v in [scoped, all] {
                    try expectEqual(v.views, time < 3000 ? 100 : 120)
                    try expectEqual(v.latestTotals?.views?.checkedAt, time < 3000 ? 1000 : 3000)
                    try expectEqual(v.likeRate, time == 1000 ? 0.2 : nil)
                    let outlier = OutlierMetricItem(id: v.id, video: v)
                    try expectEqual(outlier.likeRate?.value, v.likeRate)
                    try expectEqual(outlier.views, v.views.map(Int128.init(_:)))
                    try expectEqual(outlier.likes, v.likes.map(Int128.init(_:)))
                }
                try expectEqual(scoped.likes, time == 1000 ? 20 : 25)
                try expectEqual(scoped.latestTotals?.likes?.checkedAt, time == 1000 ? 1000 : 2000)
                try expectEqual(all.likes, time == 4000 ? 77 : scoped.likes)
            }
        }
    }

    @MainActor static func testSparseDiscoveryHistory() async throws {
        try await withCatalog { store, _ in
            _ = try await sync(partial(observedPost("Opening", views: 120), at: 3000), store: store)
            let count = try await store.importNichePosts([observedPost("Renamed")], topic: searchTopic, source: "fixture", session: .anonymous)
            try expectEqual(count, 1)
            let video = try require(store.library.videos.first)
            try expectEqual(video.title, "Renamed")
            try expectEqual(video.views, 120)
            try expectEqual(video.snapshots?.map(\.checkedAt), [3000])
            try expectEqual(video.latestTotals?.views?.checkedAt, 3000)
        }
    }

    @MainActor static func testRenderedTitleReplay() async throws {
        let thumbnail = #"<a href="/watch?v=first000001" aria-label="Play video"></a>"#
        let title = #"<a href="/watch?v=first000001" title="Coffee #ad">Coffee #ad</a>"#
        try await withCatalog { _, runner in
            for anchors in [thumbnail + title, title + thumbnail] {
                let posts = youtubeFallback(html: "<article>" + anchors + "</article>")
                try expectEqual(posts.map(\.caption), ["Coffee #ad"])
                try expectEqual(posts.map(\.hashtags), [["ad"]])
                let report = try await CatalogClient.recordChecks(posts: posts, topic: searchTopic, source: "fixture",
                    session: .anonymous, now: Date(timeIntervalSince1970: 1000), runner: runner)
                try expectEqual(report.saved, 1)
                try expectEqual(report.issues, [])
            }
        }
    }

    static func testMarkdownCaptions() throws {
        try expectEqual(youtubeFallback("Coffee https://www.youtube.com/watch?v=first000001").first?.caption, "Coffee")
        try expectEqual(tikMarkdown("Coffee https://www.tiktok.com/@author/video/10000000001").first?.caption, "Coffee")
        for post in [youtubeFallback("[Coffee #ad](/watch?v=first000001) /@author 12 views"),
                     tikMarkdown("[Coffee #ad](/@author/video/10000000001) **1K**")] {
            try expectEqual(post.map(\.caption), ["Coffee #ad"])
            try expectEqual(post.map(\.hashtags), [["ad"]])
        }
    }

    static func testMarkdownDestinations() throws {
        for (url, accepted) in [("https://school.example/watch?v=first000001", false),
            ("https://help.example/youtube.com/shorts/first000001", false), ("//external.example/shorts/first000001", false),
            ("https://www.youtube.com/watch?v=first000001", true), ("/shorts/first000001", true)] {
            for posts in [youtubeFallback("[Coffee](\(url)) /@author 33 views"), youtubeFallback(links: [url]), youtubeFallback(url)] {
                try expectEqual(posts.map(\.postId), accepted ? [focusID] : [])
            }
        }
    }

    static func testWholeViewCount() throws {
        for (text, count) in [("1234567", 1_234_567 as Int?), ("1,234,567", 1_234_567), ("1.25M", 1_250_000),
                              ("12,34,567", nil), ("2.5", nil), ("-42", nil)] {
            let md = "[Coffee](/watch?v=first000001) \(text) views"
            let html = "<article><a href='/watch?v=first000001'>Coffee</a> \(text) views</article>"
            for posts in [youtubeFallback(md), youtubeFallback(html: html)] {
                try expectEqual(posts.count, 1)
                try expectEqual(posts[0].views, count)
            }
        }
    }

    @MainActor static func testZeroTraffic() async throws {
        func card(_ id: String, _ text: String) -> String {
            "<article><a href='/watch?v=\(id)'>Coffee</a> \(text)</article>"
        }
        let page = card(focusID, "0 views") + card("other000001", "10 views") + card("third000001", "")
        let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
                                                                    httpLoader: fixtureLoader(search: page))
        try expectEqual(posts.map(\.views), [0, 10, nil])
        try await withCatalog { store, _ in
            _ = try await store.importNichePosts(posts, topic: searchTopic, source: "fixture", session: .anonymous)
            let videos = store.library.videos
            try expectEqual(videos.first { $0.postId == focusID }?.latestTotals?.views?.value, 0)
            let chart = PlatformTrafficChartCard(term: searchTopic, allTermVideos: videos, selectedPlatform: .constant(.youtube),
                                                 selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in })
            let series = try require(chart.sample.summaries(now: Date()).first { $0.platform == .youtube && $0.totalCount == 3 })
            try expectEqual(series.sampledCount, 2)
            try expectEqual(series.medianViews, 5)
            let trend = chart.sample.trend(calendar: .current)
            try expectEqual(trend.points.map(\.totalViews), [10])
            try expectEqual(trend.points.map(\.videoCount), [2])
        }
    }

    static func testTikTokCountTypes() throws {
        for (views, likes, expectedViews, expectedLikes) in [(true as Any, 7.75 as Any, nil as Int?, nil as Int?),
            (false, 9, nil, 9), ("42", -3, 42, nil), (12.0, "0", 12, 0)] {
            let html = try tikHTML(["itemList": [tikItem(10_000_000_001, views: views, likes: likes)]])
            let post = try require(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: [])).first)
            try expectEqual(post.views, expectedViews)
            try expectEqual(post.likes, expectedLikes)
            try expectEqual(post.comments, 0)
        }
    }

    static func testAdjacentTikTokMarkdown() throws {
        let one = "[Coffee #ad](/@alice/video/10000000001) **1K**"
        let two = "[Tea](/@bob/video/10000000002) **9K**"
        for rows in [[one, two], [two, one], [two], [one]] {
            let posts = tikMarkdown(rows.joined(separator: "\n"))
            try expectEqual(posts.map(\.caption), rows.map { $0 == one ? "Coffee #ad" : "Tea" })
            try expectEqual(posts.map(\.views), rows.map { $0 == one ? 1000 : 9000 })
        }
    }
}

func require<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else { throw TestFailure(description: "Missing fixture value at \(file):\(line)") }
    return value
}

extension CatalogTests {
    @MainActor static func testTikTokScriptProvenance() async throws {
        let real = (0..<100).map { tikItem(10_000_000_000 + $0) }
        let other = (0..<100).map { tikItem(20_000_000_000 + $0) }
        let search = try tikHTML(["__DEFAULT_SCOPE__": ["webapp.search-video": ["itemList": real]]])
        let recs = try tikHTML(["type": "recommendation", "itemList": other])
        try await withCatalog { _, runner in
            for (html,time) in [(search,1000), (recs + search,2000), (search + recs,2000)] {
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
                    localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: html))
                let ranked = try outcome.windowScrape
                try expectEqual(ranked.posts.map(\.postId), real.compactMap { $0["id"] as? String })
                let report = try await CatalogClient.syncWindow(term: searchTopic, window: .tiktok, posts: ranked.posts,
                    source: "fixture", session: .anonymous, complete: ranked.isComplete,
                    now: Date(timeIntervalSince1970: Double(time)), runner: runner)
                try expectEqual(ranked.isComplete, true)
                try expectEqual(report.saved, 100)
                try expectEqual(report.prunedCount, 0)
            }
        }
        let a = try tikHTML(["itemList": real]), b = try tikHTML(["itemList": other])
        for html in [a+b, b+a, recs] {
            try expectEqual(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []), primaryOnly: true).count, 0)
        }
    }

    @MainActor static func testTikTokDisputedOwner() async throws {
        let first = tikItem(10_000_000_000)
        var alice = tikItem(10_000_000_001), bob = alice
        alice["author"] = ["uniqueId": "alice"]
        bob["author"] = ["uniqueId": "bob"]
        try await withCatalog { _, runner in
            for (rows, expected) in [([first,alice,bob],["author"]), ([first,bob,alice],["author"]), ([first,bob],["author","bob"])] {
                let page = try tikHTML(["itemList": rows])
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
                    localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: page))
                let scrape = try outcome.windowScrape
                try expectEqual(scrape.posts.map(\.handle.rawValue), expected)
                let report = try await CatalogClient.syncWindow(term: searchTopic, window: .tiktok, posts: scrape.posts,
                    source: "fixture", session: .anonymous, complete: false,
                    now: Date(timeIntervalSince1970: expected.count == 1 ? 1000 : 2000), runner: runner)
                try expectEqual(report.saved, expected.count)
                try expectEqual(report.errors, [])
            }
        }
    }

    @MainActor static func testMomentumMeasurementTime() async throws {
        try await withCatalog { store, _ in
            for (time,views,likes,unread) in [(1000,100 as Int?,nil as Int?,false),(2000,200,nil,false),
                                               (3000,nil,8,false),(4000,300,nil,true)] {
                _ = try await sync(partial(observedPost("Coffee", views: views).updating(likes: likes), at: Double(time)), store: store)
                if time > 1000 {
                    let signal = try require(RisingFeedSnapshot(library: store.library, scope: .anonymous, lastSeenAt: 2500,
                                                                     now: Date(timeIntervalSince1970: 4000)).items.first)
                    try expectEqual(signal.kinds, [.momentum])
                    try expectEqual(signal.isUnread, unread)
                }
            }
        }
    }

    static func testRenderedTikTokCards() throws {
        func card(_ id: Int, _ title: String, _ count: String) -> String {
            "<article><a href='/@owner/video/\(id)'><img alt=\"\(title)\"></a><strong data-e2e=\"video-views\">\(count)</strong></article>"
        }
        let a = card(10_000_000_001, "Coffee #ad", "1K"), b = card(10_000_000_002, "Tea leaves", "9K")
        for rows in [[a], [b], [a,b], [b,a]] {
            let posts = FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: rows.joined(), links: []))
            try expectEqual(posts.map(\.caption), rows.map { $0 == a ? "Coffee #ad" : "Tea leaves" })
            try expectEqual(posts.map(\.views), rows.map { $0 == a ? 1000 : 9000 })
            try expectEqual(posts.map(\.isLikelyAd), rows.map { $0 == a })
        }
    }

    static func testSplitTikTokDetails() throws {
        let id = "10000000001"
        let title: [String: Any] = ["id":id, "desc":"Tea #ad"]
        let counts: [String: Any] = ["id":id, "stats":["playCount":42]]
        for items in [[title,counts], [counts,title]] {
            let stats = FirecrawlLocalScraper.parseTikTokVideoStats(html: try tikHTML(["items":items]), expectedID: id)
            try expectEqual(stats.caption, "Tea #ad")
            try expectEqual(stats.views, 42)
            try expectEqual(stats.hashtags, ["ad"])
        }
    }

    static func testTitleViewCount() throws {
        for title in ["How I got 1M views", "Tips by 1M views club"] {
            for (label, expected) in [("42 views", 42 as Int?), ("", nil)] {
                let link = "[\(title)](/watch?v=first000001)"
                let html = "<article><a href='/watch?v=first000001' aria-label='\(title)'>\(title)</a> \(label)</article>"
                for posts in [youtubeFallback("\(link) \(label)"), youtubeFallback("\(link) \(link) \(label)"), youtubeFallback(html: html)] {
                    try expectEqual(posts.map(\.views), [expected])
                    try expectEqual(posts.map(\.caption), [title])
                }
            }
        }
    }

    static func testDuplicateReelCaption() async throws {
        let titled = #"{"reelItemRenderer":{"videoId":"first000001","headline":{"simpleText":"Coffee #ad"}}}"#
        let empty = #"{"reelItemRenderer":{"videoId":"first000001"}}"#
        for rows in [[titled], [empty,titled], [titled,empty]] {
            let html = "<script>var ytInitialData={\"contents\":[" + rows.joined(separator: ",") + "]};</script>"
            let scrape = try await shorts(html, "", at: 1000)
            try expectEqual(scrape.posts.map(\.caption), ["Coffee #ad"])
            try expectEqual(scrape.posts.map(\.hashtags), [["ad"]])
        }
        // Ownership and caption may arrive on different cards for the same video.
        let owned = #"{"videoRenderer":{"videoId":"first000001","ownerText":{"runs":[{"navigationEndpoint":{"browseEndpoint":{"canonicalBaseUrl":"/@alice"}}}]}}}"#
        let captioned = #"{"videoRenderer":{"videoId":"first000001","title":{"simpleText":"Coffee #ad"}}}"#
        for rows in [[owned,captioned], [captioned,owned]] {
            let html = "<script>var ytInitialData={\"contents\":[" + rows.joined(separator: ",") + "]};</script>"
            let scrape = try await YouTubeLocalScraper.scrapeWindowVideos(topic: searchTopic, window: .youtubeLong,
                localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: html))
            try expectEqual(scrape.posts.map(\.handle.rawValue), ["alice"])
            try expectEqual(scrape.posts.map(\.caption), ["Coffee #ad"])
            try expectEqual(scrape.posts.map(\.hashtags), [["ad"]])
        }
    }

    static func testTikTokCalendarValidity() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        for raw in ["2025-02-31", "2025-02-29", "2024-04-31"] {
            try expectEqual(FirecrawlLocalScraper.parseTikTokDate(raw, now: now), nil)
        }
        try expectEqual(FirecrawlLocalScraper.parseTikTokDate("2024-02-29", now: now)?.timeIntervalSince1970, 1_709_164_800)
    }
}

private func tikRanking(_ html: String) async throws -> FirecrawlLocalScraper.TikTokScrapeOutcome {
    try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
        localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: html))
}

private func saveTikRanks(_ posts: [NichePost], complete: Bool = false, time: Double = 2000,
                          runner: CLICommandRunner) async throws {
    let report = try await CatalogClient.syncWindow(term: searchTopic, window: .tiktok, posts: posts,
        source: "fixture", session: .anonymous, complete: complete, now: Date(timeIntervalSince1970: time), runner: runner)
    try expectEqual(report.saved, posts.count)
    try expectEqual(report.prunedCount, 0)
    try expectEqual(report.errors, [])
}

private func tikRendered(_ html: String) -> [NichePost] {
    FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []))
}

private func tikDetailLoader(_ items: [[String: Any]]) throws -> HTTPDataLoader {
    let body = Data(try tikHTML(["items": items]).utf8)
    return { request in (body, makeHTTPResponse(url: request.url!)) }
}

extension CatalogTests {
    @MainActor static func testFailedTikTokRanking() async throws {
        let real = (0..<100).map { tikItem(10_000_000_000 + $0) }
        let other = (0..<100).map { tikItem(20_000_000_000 + $0) }
        let good = try tikHTML(["status_code": 0, "itemList": real])
        let failures: [[String: Any]] = [
            ["status_code": 1, "itemList": other],
            ["__DEFAULT_SCOPE__": ["webapp.search-video": ["statusCode": "1", "data": other]]],
            ["data": ["status_code": 1, "itemList": other]]
        ]
        try await withCatalog { _, runner in
            let seed = try await tikRanking(good).windowScrape
            try expectEqual(seed.isComplete, true)
            try await saveTikRanks(seed.posts, complete: seed.isComplete, time: 1000, runner: runner)
            for failure in failures {
                let outcome = try await tikRanking(tikHTML(failure))
                try expectEqual(outcome.primaryRankCount, 0)
                try expectEqual(outcome.collectionSucceeded, false)
                try expect((try? outcome.windowScrape) == nil, "A failed search authorized a ranked write")
            }
            let retry = try await tikRanking(good).windowScrape
            try expectEqual(retry.posts.map(\.postId), real.compactMap { $0["id"] as? String })
            try await saveTikRanks(retry.posts, complete: retry.isComplete, runner: runner)
        }
    }

    @MainActor static func testInertTikTokRanking() async throws {
        let real = (0..<100).map { tikItem(10_000_000_000 + $0) }
        let other = (0..<100).map { tikItem(20_000_000_000 + $0) }
        let live = try tikHTML(["itemList": real])
        let requoted = live.replacingOccurrences(of: "type=\"application/json\"", with: "TYPE='application/json'")
        let template = "<template>" + (try tikHTML(["__DEFAULT_SCOPE__": ["webapp.search-video": ["data": other]]])) + "</template>"
        try await withCatalog { _, runner in
            for (page, time) in [(live, 1000.0), (template + live, 2000), (live, 2000), (requoted, 2000)] {
                let ranked = try await tikRanking(page).windowScrape
                try expectEqual(ranked.posts.map(\.postId), real.compactMap { $0["id"] as? String })
                try expectEqual(ranked.isComplete, true)
                try await saveTikRanks(ranked.posts, complete: ranked.isComplete, time: time, runner: runner)
            }
        }
    }

    @MainActor static func testCardPlayerOwnerAgreement() async throws {
        let watch = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","viewCount":"42"},"microformat":{"playerMicroformatRenderer":{"ownerProfileUrl":"https://www.youtube.com/@bob"}}};</script>"#
        try await withCatalog { _, runner in
            for (owner, time) in [("alice", 1000.0), ("bob", 2000)] {
                let search = "<article><a href='/watch?v=first000001'>Tea</a><a href='/@\(owner)'>Channel</a></article>"
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
                    httpLoader: fixtureLoader(search: search, watch: watch))
                let post = try require(posts.first)
                try expectEqual(post.views, 42)
                try expectEqual(post.handle.isPlaceholder, owner == "alice")
                let report = try await CatalogClient.recordChecks(posts: posts, topic: searchTopic, source: "fixture", session: .anonymous,
                    now: Date(timeIntervalSince1970: time), runner: runner)
                try expectEqual(report.issues, [])
                try expectEqual(report.saved, 1)
            }
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.map(\.handle.rawValue), ["bob"])
        }
    }

    @MainActor static func testTikTokDuplicateRankFields() async throws {
        let id = 10_000_000_001, next = tikItem(10_000_000_002)
        var a = tikItem(id, title: "Coffee #ad", views: 99), b = tikItem(id, title: "Tea", views: 42)
        a["stats"] = ["playCount": 99, "diggCount": 7]
        b["stats"] = ["playCount": 42, "shareCount": 3]
        try await withCatalog { _, runner in
            for rows in [[a, next, b], [b, next, a]] {
                let ranked = try await tikRanking(tikHTML(["itemList": rows])).windowScrape
                try expectEqual(ranked.posts.map(\.postId), [String(id), "10000000002"])
                let post = try require(ranked.posts.first)
                try expectEqual(post.views, nil)
                try expectEqual(post.caption, "")
                try expectEqual(post.hashtags, [])
                try expectEqual(post.likes, 7)
                try expectEqual(post.shares, 3)
                try await saveTikRanks(ranked.posts, runner: runner)
            }
        }
    }

    @MainActor static func testMixedRenderedDestinations() async throws {
        let watch = "<a href='/watch?v=first000001'>Tea</a>", short = "<a href='/shorts/first000001'>Tea</a>"
        try await withCatalog { _, runner in
            for links in [watch + short, short + watch] {
                let page = "<article>\(links)<a href='/@author'>Channel</a></article>"
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: searchTopic, localBaseURL: "http://fixture.invalid",
                    httpLoader: fixtureLoader(search: page))
                try expectEqual(posts.map(\.knownYouTubeShort), [true])
                let report = try await CatalogClient.recordChecks(posts: posts, topic: searchTopic, source: "fixture", session: .anonymous,
                    now: Date(timeIntervalSince1970: 1000), runner: runner)
                try expectEqual(report.issues, [])
                try expectEqual(report.saved, 1)
            }
        }
    }

    @MainActor static func testCanonicalTikTokDetails() async throws {
        let composed = "Caf\u{e9} #Th\u{e9}", decomposed = "Cafe\u{301} #The\u{301}"
        let input = tikMarkdown("[Coffee](/@author/video/10000000001)")
        try await withCatalog { _, runner in
            for titles in [[composed, decomposed], [decomposed, composed]] {
                let loader = try tikDetailLoader(titles.map { ["id": "10000000001", "desc": $0] })
                let result = await FirecrawlLocalScraper.enrichTikTokPosts(input, httpLoader: loader)
                let post = try require(result.first)
                try expectEqual(Array(post.caption.utf8), Array(composed.utf8))
                try expectEqual(post.hashtags.map { Array($0.utf8) }, [Array("thé".utf8)])
                try await saveTikRanks(result, runner: runner)
            }
        }
    }

    @MainActor static func testTikTokDisclosureRefresh() async throws {
        let id = "10000000001"
        let input = tikMarkdown("[Search copy #ad](/@author/video/\(id))")
        let measured = try tikDetailLoader([["id": id, "stats": ["playCount": 42]]])
        let edited = try tikDetailLoader([["id": id, "desc": "Plain updated caption"]])
        let kept = await FirecrawlLocalScraper.enrichTikTokPosts(input, httpLoader: measured)
        try expectEqual(kept.first?.hashtags, ["ad"])
        try expectEqual(kept.first?.views, 42)
        let updated = await FirecrawlLocalScraper.enrichTikTokPosts(input, httpLoader: edited)
        try expectEqual(updated.first?.caption, "Plain updated caption")
        try expectEqual(updated.first?.hashtags, [])
        try await withCatalog { _, runner in
            try await saveTikRanks(input, time: 1000, runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (loader, time, disclosed) in [(measured, 2000.0, true), (edited, 3000, false), (measured, 4000, false)] {
                let store = CatalogStore(cliRunner: runner, httpLoader: loader, defaults: defaults, now: { Date(timeIntervalSince1970: time) })
                try await store.reload()
                let saved = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                try expectEqual(saved.videosUpdated, 1)
                try expectEqual(store.library.videos.first?.isLikelyAd, disclosed)
                try expectEqual(store.library.videos.first?.hashtags, disclosed ? ["ad"] : [])
            }
        }
    }

    static func testVersionedTikTokCounts() throws {
        var item = tikItem(10_000_000_001)
        item["statsV2"] = ["diggCount": "8", "shareCount": 0]
        let html = try tikHTML(["itemList": [item]])
        let ranked = try require(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []), primaryOnly: true).first)
        let details = FirecrawlLocalScraper.parseTikTokVideoStats(html: html, expectedID: "10000000001")
        for counts in [[ranked.views, ranked.likes, ranked.comments, ranked.shares], [details.views, details.likes, details.comments, details.shares]] {
            try expectEqual(counts, [42, 8, 0, 0])
        }
    }

    static func testActiveTikTokCardMetadata() throws {
        let hidden = "<template><img alt='Wrong #ad'><span data-e2e='video-views'>9M</span></template>"
        for quote in ["\"", "'"] {
            let page = "<article><a href='/@author/video/10000000001'><img alt=\(quote)Tea leaves\(quote)></a>" +
                "<strong data-e2e=\(quote)video-views\(quote)>42</strong><span data-e2e=\(quote)like-count\(quote)><svg><path d='M0 0'/></svg><b>7</b></span></article>"
            for html in [page, page.replacingOccurrences(of: "<article>", with: "<article>\(hidden)")] {
                let post = try require(tikRendered(html).first)
                try expectEqual(post.caption, "Tea leaves")
                try expectEqual(post.views, 42)
                try expectEqual(post.likes, 7)
                try expectEqual(post.hashtags, [])
            }
        }
    }

    static func testRenderedTikTokZero() throws {
        for (token, expected) in [("0", 0 as Int?), ("", nil)] {
            let html = "<article><a href='/@author/video/10000000001'><img alt=\"Tea leaves\"></a>" +
                "<span data-e2e=\"video-views\">\(token)</span><span data-e2e=\"like-count\">\(token)</span></article>"
            let post = try require(tikRendered(html).first)
            try expectEqual(post.views, expected)
            try expectEqual(post.likes, expected)
        }
    }

    static func testTikTokMarkdownViewCount() throws {
        for title in ["Recipe for 1M views", "Coffee"] {
            for (metadata, expected) in [("42 views", 42 as Int?), ("1,234 views", 1234), ("**0**", 0), ("", nil)] {
                let post = try require(tikMarkdown("[\(title)](/@author/video/10000000001)\n\(metadata)").first)
                try expectEqual(post.caption, title)
                try expectEqual(post.views, expected)
            }
        }
    }

    @MainActor static func testViewHistoryRetention() async throws {
        try await withCatalog { store, runner in
            let observed = Date(timeIntervalSince1970: 100_000)
            _ = try await sync(partial(observedPost("Coffee", views: 42), at: observed.timeIntervalSince1970), store: store)
            func likeCheck(_ i: Int) -> AccountCheckPayload {
                let video = VideoCheckPayload(postId: focusID, publishedAt: nil, title: nil, topic: searchTopic, creativeFormat: nil,
                    thumbnailUrl: nil, hashtags: nil, likes: i, comments: nil, shares: nil, views: nil)
                return AccountCheckPayload(platform: "youtube", creator: "author", checkedAt: Int64(200_000 + i),
                    singlePost: true, status: "complete", source: "fixture", sessionMode: "anonymous", sessionLabel: nil, videos: [video])
            }
            for range in [1...59, 60...60] {
                let report = try await CatalogClient.recordChecks(range.map(likeCheck), runner: runner)
                try expectEqual(report.saved, range.count)
                try await store.reload()
                let video = try require(store.library.videos.first)
                try expectEqual(video.likes, range.upperBound)
                let trend = PlatformTrafficChartCard(term: searchTopic, allTermVideos: [video], selectedPlatform: .constant(.youtube),
                    selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in }).sample.trend(calendar: .current)
                try expectEqual(trend.points.map(\.totalViews), [42])
                try expectEqual(trend.points.map(\.date), [Calendar.current.startOfDay(for: observed)])
            }
        }
    }

    @MainActor static func testCreatorLatestTotals() async throws {
        try await withCatalog { store, _ in
            let first = observedPost("Tea", views: 42).updating(likes: 1)
            for (post, time) in [(first, 1000.0), (observedPost("Tea").updating(likes: 3), 2000)] {
                let report = try await sync(partial(post, at: time), store: store)
                try expectEqual(report.saved, 1)
                let video = try require(store.library.videos.first)
                let inputs = [CreatorAggregationInput(video: video)]
                let creator = try require(AnalyticsCore.deriveTopicCreators(from: inputs, postOutliers: [:], fallbackPlatform: .youtube).first)
                try expectEqual(creator.totalViews, 42)
                try expectEqual(creator.bestViews, 42)
                try expectEqual(inputs[0].pairedMetrics.likeRate, time == 1000 ? 1.0 / 42.0 : nil)
            }
        }
    }

    static func testCreatorRatePairs() throws {
        func sample(_ owner: String, _ id: String, views: Int?, likes: Int?) -> CreatorAggregationInput {
            CreatorAggregationInput(platform: .youtube, handle: CreatorHandle(owner), postKey: PostKey(platform: .youtube, postId: id),
                                    metrics: EngagementMetrics(views: views, likes: likes), isLikelyAd: false)
        }
        let peers = ["bob", "cam", "dan"].map { sample($0, $0, views: 100, likes: 1) }
        let disjoint = [sample("alice", "a1", views: 100, likes: nil), sample("alice", "a2", views: nil, likes: 50)]
        let paired = sample("alice", "a3", views: 100, likes: 50)
        for (posts, rate) in [(disjoint, nil as Double?), ([paired], 0.5), (disjoint + [paired], 0.5)] {
            let creators = AnalyticsCore.deriveTopicCreators(from: posts + peers, postOutliers: [:], fallbackPlatform: .youtube)
            let alice = try require(creators.first { $0.handle == CreatorHandle("alice") })
            let signals = try require(alice.creatorOutlier).signals
            try expectEqual(signals.first { $0.metric == "Like rate" }?.value, rate)
            try expect(signals.contains { $0.metric == "Likes" }, "Independent like counts should still contribute")
        }
    }
}

extension CatalogTests {
    static func testTikTokDetailResponseIdentity() async throws {
        let id = "10000000001"
        let posts = tikMarkdown("[Search](/@author/video/10000000001)")
        let ownURL = URL(string: try require(posts.first?.postUrl))!
        let direct = #"{"desc":"A \"quoted\" caption","playCount":"42"}"#
        let foreignURL = URL(string: "https://www.tiktok.com/@other/video/20000000002")!
        let hidden = #"<template><script type="application/json">{"desc":"Wrong #ad"}</script></template>"#
        let related = try tikHTML(["recommendation": ["stats": ["playCount": 999]]])
        let matched = try tikHTML(["id": id, "desc": "Wrong #ad", "playCount": 999])
        let foreignHost = URL(string: "https://example.org/@author/video/10000000001")!
        for (html, url, accepted) in [(direct, foreignURL, false), (direct, ownURL, true),
            (matched, foreignURL, false), (matched, foreignHost, false),
            (hidden + related, ownURL, false), (related + hidden, ownURL, false),
            (#"{"statusCode":1,"stats":{"playCount":999}}"#, ownURL, false)] {
            let refreshed = await FirecrawlLocalScraper.enrichTikTokPosts(posts) { _ in
                (Data(html.utf8), makeHTTPResponse(url: url))
            }
            try expectEqual(refreshed.first?.views, accepted ? 42 : nil)
            try expectEqual(refreshed.first?.caption, accepted ? "A \"quoted\" caption" : "Search")
        }
        let own = ["id": id, "desc": "Own"], other = ["id": "20000000002", "desc": "Other"]
        for rows in [[own, other], [other, own]] {
            let html = try tikHTML(["items": rows])
            try expectEqual(FirecrawlLocalScraper.parseTikTokVideoStats(html: html).hasAnyValue, false)
            try expectEqual(FirecrawlLocalScraper.parseTikTokVideoStats(html: html, expectedID: id).caption, "Own")
        }
    }

    static func testTikTokDiscreteProviderNumbers() async throws {
        let id = "9007199254740992"
        let wrong = #"{"id":9007199254740993.0,"desc":"Wrong"}"#
        let own = #"{"id":9007199254740992,"desc":"Own","statsV2":{"playCount":9007199254740993.0,"diggCount":1e-400},"stats":{"playCount":"42","commentCount":0,"shareCount":9223372036854775807}}"#
        let html = "[" + wrong + "," + own + "]"
        let stats = FirecrawlLocalScraper.parseTikTokVideoStats(html: html, expectedID: id)
        try expectEqual(stats.caption, "Own")
        try expectEqual([stats.views, stats.likes, stats.comments, stats.shares], [42, nil, 0, Int.max])
        let failed = #"{"status_code":1e-400,"item":"# + own + "}"
        try expectEqual(FirecrawlLocalScraper.parseTikTokVideoStats(html: failed, expectedID: id).hasAnyValue, false)

        let ranked = #"{"itemList":[{"id":9007199254740993.0,"author":{"uniqueId":"owner"},"video":{},"stats":{"playCount":42}}]}"#
        try expectEqual(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: ranked, links: []),
                                                            primaryOnly: true).count, 0)
        let raw = #"{"alexandria":[{"metadata":{"pagination":{"totalCount":1e-400}},"results":[{"postId":9007199254740993.0,"caption":"Wrong"},{"postId":"9007199254740992","caption":"Own","viewsCount":9007199254740993.0,"playCount":42}]}]}"#
        let result = try await FirecrawlAlexandriaClient.searchTikTokNiche(query: "tea", sort: .views, limit: 20,
            backend: .local, localBaseURL: "http://localhost:3002", apiKey: nil, httpLoader: { request in
                (Data(raw.utf8), makeHTTPResponse(url: try require(request.url)))
            })
        try expectEqual(result.posts.map(\.caption), ["Own"])
        try expectEqual(result.posts.map(\.views), [42])
        try expectEqual(result.totalIndexed, nil)
    }

    static func testTikTokSparseIdentifiedDetails() async throws {
        for id in ["123456", "10000000001"] {
            let date: [String: Any] = ["id": id, "createTime": 100]
            let tags: [String: Any] = ["id": id, "challenges": [["title": "Tea"]]]
            let views: [String: Any] = ["id": id, "playCount": 42]
            let other: [String: Any] = ["id": "20000000002", "createTime": 200, "playCount": 99]
            let card = tikMarkdown("[Search](/@author/video/\(id))")
            for rows in [[date, tags, views, other], [other, views, tags, date]] {
                let posts = await FirecrawlLocalScraper.enrichTikTokPosts(card, httpLoader: try tikDetailLoader(rows))
                let post = try require(posts.first)
                try expectEqual(post.publishedAt, Date(timeIntervalSince1970: 100))
                try expectEqual(post.hashtags, ["tea"])
                try expectEqual(post.views, 42)
            }
        }
    }

    @MainActor static func testTikTokStructuredHashtagObservations() async throws {
        let id = "10000000001"
        let old: [String: Any] = ["id": id, "author": ["uniqueId": "author"], "video": [:] as [String: Any],
                                  "challenges": [["title": "ad"]]]
        let seed = tikRendered(try tikHTML(["itemList": [old]]))
        let empty: [String: Any] = ["id": id, "stats": [:] as [String: Any], "challenges": [] as [Any]]
        let malformed: [String: Any] = ["id": id, "challenges": [["title": "#"]]]
        let measured: [String: Any] = ["id": id, "stats": ["playCount": 7]]
        let tagged: [String: Any] = ["id": id, "challenges": [["title": "tea"]]]
        try expectEqual(seed.first?.observedHashtags, ["ad"])
        for rows in [[measured], [malformed], [empty, tagged], [tagged, empty]] {
            let detail = FirecrawlLocalScraper.parseTikTokVideoStats(html: try tikHTML(["itemList": rows]), expectedID: id)
            try expectEqual(detail.observedHashtags, nil)
            let posts = await FirecrawlLocalScraper.enrichTikTokPosts(seed, httpLoader: try tikDetailLoader(rows))
            try expectEqual(posts.first?.observedHashtags, ["ad"])
        }
        let cleared = await FirecrawlLocalScraper.enrichTikTokPosts(seed, httpLoader: try tikDetailLoader([empty]))
        try expectEqual(cleared.first?.withRank(2).observedHashtags, [])
        let supplemental = await FirecrawlLocalScraper.enrichTikTokPosts(seed, httpLoader: try tikDetailLoader([tagged]))
        try expectEqual(supplemental.first?.observedHashtags, ["ad", "tea"])
        let disputed = [empty, tagged, ["id": id, "textExtra": [] as [Any]]]
        let uncertain = FirecrawlLocalScraper.parseTikTokVideoStats(html: try tikHTML(["items": disputed]), expectedID: id)
        try expectEqual(uncertain.observedHashtags, nil)
        let captioned = tikMarkdown("[Search #tea](/@author/video/10000000001)")
        let retained = await FirecrawlLocalScraper.enrichTikTokPosts(captioned, httpLoader: try tikDetailLoader([empty]))
        try expectEqual(retained.first?.observedHashtags, ["tea"])
        let ranked = old.merging(empty) { _, new in new }
        try expectEqual(tikRendered(try tikHTML(["itemList": [ranked]])).first?.observedHashtags, [])

        try await withCatalog { _, runner in
            try await saveTikRanks(seed, time: 1000, runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (rows, time, expected, saved) in [([malformed], 2000.0, ["ad"], 0), ([empty], 3000, [], 1),
                                                  ([measured], 4000, [], 1)] {
                let store = CatalogStore(cliRunner: runner, httpLoader: try tikDetailLoader(rows), defaults: defaults,
                                         now: { Date(timeIntervalSince1970: time) })
                try await store.reload()
                let report = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                try expectEqual(report.videosUpdated, saved)
                try expectEqual(store.library.videos.first?.hashtags, expected)
            }
            try await saveTikRanks(seed, time: 5000, runner: runner)
            try await saveTikRanks(cleared, time: 6000, runner: runner)
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.first?.hashtags, [])
        }
    }

    @MainActor static func testTikTokCompleteDetailTransport() async throws {
        let posts = tikMarkdown("[Seed](/@author/video/10000000001) **7**")
        let html = try tikHTML(["id": "10000000001", "desc": "Fresh", "stats": ["playCount": 42]])
        let complete = Data(html.utf8)
        let invalid = Data(html.replacingOccurrences(of: "Fresh", with: "X").utf8.map { $0 == 88 ? 0xff : $0 })
        try await withCatalog { _, runner in
            try await saveTikRanks(posts, time: 1000, runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let cases = [(206, complete, false), (202, complete, false), (200, invalid, false),
                         (200, complete, true), (203, complete, false)]
            for (i, entry) in cases.enumerated() {
                let (status, bytes, hasRange) = entry
                let loader: HTTPDataLoader = { request in
                    let response = HTTPURLResponse(url: try require(request.url), statusCode: status, httpVersion: nil,
                        headerFields: hasRange ? ["Content-Range": "bytes 0-9/100"] : nil)!
                    return (bytes, response)
                }
                let now = Date(timeIntervalSince1970: Double(2000 + i))
                let store = CatalogStore(cliRunner: runner, httpLoader: loader, defaults: defaults, now: { now })
                try await store.reload()
                let saved = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                let accepted = status == 203
                try expectEqual(saved.videosUpdated, accepted ? 1 : 0)
                try expectEqual(store.library.videos.first?.title, accepted ? "Fresh" : "Seed")
                try expectEqual(store.library.videos.first?.views, accepted ? 42 : 7)
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testTikTokDetailPublicationTime() async throws {
        let id = "10000000001"
        let seed = tikMarkdown("[Seed](/@author/video/10000000001)").map {
            $0.updating(publishedAt: Date(timeIntervalSince1970: 100))
        }
        let invalid: [String: Any] = ["id": id, "stats": [:] as [String: Any], "createTime": Int.max]
        let search = await FirecrawlLocalScraper.enrichTikTokPosts(seed, httpLoader: try tikDetailLoader([invalid]))
        try expectEqual(search.first?.publishedAt, Date(timeIntervalSince1970: 100))

        try await withCatalog { _, runner in
            try await saveTikRanks(seed, time: 1000, runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let cases: [(time: Int, dates: [Int], views: Int?, saved: Int, published: Int)] = [
                (2000, [2001], nil, 0, 100),
                (3000, [3001], 42, 1, 100),
                (4000, [4001, 4000], nil, 1, 4000),
                (5000, [4999, 5001], nil, 1, 4999),
                (6000, [5999, 6000], nil, 0, 4999)
            ]
            for entry in cases {
                let rows: [[String: Any]] = entry.dates.map { seconds in
                    ["id": id, "stats": entry.views.map { ["playCount": $0] } ?? [:], "createTime": seconds]
                }
                let store = CatalogStore(cliRunner: runner, httpLoader: try tikDetailLoader(rows), defaults: defaults,
                                         now: { Date(timeIntervalSince1970: Double(entry.time)) })
                try await store.reload()
                let saved = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                try expectEqual(saved.videosUpdated, entry.saved)
                try expectEqual(store.library.videos.first?.publishedAt, Double(entry.published))
                if let views = entry.views { try expectEqual(store.library.videos.first?.views, views) }
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testTikTokEmptyRankingProvenance() async throws {
        let empty = try tikHTML(["itemList": [] as [Any]])
        let scoped = try tikHTML(["__DEFAULT_SCOPE__": ["webapp.search-video": ["data": ["item_list": [] as [Any]]]]])
        let other = try tikHTML(["type": "recommendation", "itemList": [] as [Any]])
        let failed = try tikHTML(["statusCode": 1, "itemList": [] as [Any]])
        let malformed = try tikHTML(["itemList": [42]])
        let notice = "<p>No videos found.</p>"
        let ambiguous = try tikHTML(["itemList": [] as [Any], "item_list": [42]])
        let valid = try tikHTML(["itemList": [tikItem(10_000_000_001)]])
        let cases = [(empty, true), (scoped, true), (notice, true), (scoped + other, true),
                     (other, false), ("<script>{\"itemList\":[]}</script>", false),
                     (failed + notice, false), (malformed + notice, false), (ambiguous, false),
                     (empty + valid, false), (valid + empty, false),
                     ("<a href='/@owner/video/10000000001'><img></a>" + notice, false),
                     ("<main>Try again later</main><aside>No results found</aside>", false)]
        for (markdown, confirmed) in [(#"{"itemList":[]}"#, true),
            (#"{"itemList":[{"id":"10000000001","author":{"uniqueId":"author"},"video":{}}]}"#, false)] {
            let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
                localBaseURL: "http://fixture.invalid") { request in
                let data = try JSONSerialization.data(withJSONObject: ["data": ["markdown": markdown]])
                return (data, makeHTTPResponse(url: try require(request.url)))
            }
            try expectEqual(outcome.primaryRankCount, 0)
            try expectEqual((try? outcome.windowScrape)?.posts.count, confirmed ? 0 : nil)
        }
        try await withCatalog { _, runner in
            let seed = try await tikRanking(valid).windowScrape
            try await saveTikRanks(seed.posts, time: 1000, runner: runner)
            for (page, accepted) in cases {
                let outcome = try await tikRanking(page)
                try expectEqual(outcome.collectionSucceeded, accepted)
                if let window = try? outcome.windowScrape {
                    try expect(accepted, "Unverified empty window reached the writer")
                    try expectEqual(window.posts.count, 0)
                    try expectEqual(window.isComplete, false)
                    try await saveTikRanks(window.posts, complete: window.isComplete, runner: runner)
                } else {
                    try expect(!accepted, "Confirmed empty ranking failed")
                }
            }
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.first?.membership(forTerm: searchTopic, window: .tiktok)?.currentRank, 1)
        }
    }

    @MainActor static func testTikTokRankingListAgreement() async throws {
        func page(_ count: String) -> String {
            #"<script type="application/json">{"itemList":[{"id":"10000000001","author":{"uniqueId":"owner"},"video":{},"stats":{"playCount":\#(count)}}]}</script>"#
        }
        let measured = page("0")
        for token in ["false", "0.0", "1e-400"] {
            let sparse = page(token)
            for html in [sparse + measured, measured + sparse] {
                let outcome = try await tikRanking(html)
                try expect((try? outcome.windowScrape) == nil, "Type-disputed count reached the ranked writer")
            }
        }
        try await withCatalog { _, runner in
            let window = try await tikRanking(measured + measured).windowScrape
            try expectEqual(window.posts.map(\.views), [0])
            try await saveTikRanks(window.posts, runner: runner)
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.first?.views, 0)
        }
    }

    static func testTikTokRelatedWindowEvidence() async throws {
        let related = try tikHTML(["itemList": [tikItem(20_000_000_001)]])
        let empty = try tikHTML(["itemList": [] as [Any]])
        for (original, accepted, missDiscover) in [("<p>Search unavailable</p>", false, false), (empty, true, false),
                                                   (empty, true, true)] {
            let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, targetCount: 21,
                localBaseURL: "http://fixture.invalid") { request in
                let url = try require(request.url)
                guard url.path == "/v2/scrape", let payload = request.httpBody,
                      let fields = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                      let target = fields["url"] as? String else { return (Data(), makeHTTPResponse(url: url, status: 404)) }
                let query = URLComponents(string: target)?.queryItems?.first { $0.name == "q" }?.value
                if missDiscover && target.contains("/discover/") { return (Data(), makeHTTPResponse(url: url, status: 503)) }
                let html = query == searchTopic ? original : related
                let data = try JSONSerialization.data(withJSONObject: ["data": ["html": html]])
                return (data, makeHTTPResponse(url: url))
            }
            try expectEqual(outcome.posts.map(\.postId), ["20000000001"])
            try expectEqual(outcome.collectionSucceeded, !missDiscover)
            try expectEqual((try? outcome.windowScrape)?.posts.count, accepted ? 0 : nil)
        }
    }

    static func testTikTokScrapeCompletionControls() async throws {
        let cases: [(Int, String, Bool)] = [
            (200, #"{"data":{"markdown":"No results found"}}"#, true),
            (201, #"{"success":true,"data":{"markdown":"No results found","metadata":{"statusCode":"203"}}}"#, true),
            (200, #"{"success":"false","data":{"markdown":"No results found"}}"#, false),
            (200, #"{"success":1,"data":{"markdown":"No results found"}}"#, false),
            (200, #"{"data":{"markdown":"No results found","metadata":{"statusCode":"403"}}}"#, false),
            (200, #"{"data":{"markdown":"No results found","metadata":{"statusCode":206}}}"#, false),
            (200, #"{"data":{"markdown":"No results found","metadata":{"statusCode":200.0}}}"#, false),
            (202, #"{"data":{"markdown":"No results found"}}"#, false),
            (206, #"{"data":{"markdown":"No results found"}}"#, false)
        ]
        for (status, raw, accepted) in cases {
            do {
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: searchTopic, includeRelated: false,
                    localBaseURL: "http://fixture.invalid") { req in
                    (Data(raw.utf8), makeHTTPResponse(url: try require(req.url), status: status))
                }
                try expect(accepted, "Incomplete scrape authorized an empty ranking")
                try expectEqual(try outcome.windowScrape.posts.count, 0)
            } catch is FirecrawlError { try expect(!accepted, "Complete scrape was rejected") }
        }
    }
}

extension CatalogTests {
    @MainActor static func testTikTokNestedRankingOwnership() async throws {
        let original = (0..<100).map { tikItem(10_000_000_000 + $0) }
        let related = (0..<100).map { tikItem(20_000_000_000 + $0) }
        let nestedSearch = try tikHTML(["data": ["type": "search", "itemList": original]])
        try await withCatalog { _, runner in
            let seed = try await tikRanking(nestedSearch).windowScrape
            try expectEqual(seed.isComplete, true)
            try await saveTikRanks(seed.posts, complete: true, time: 1000, runner: runner)
            for rows in [related, []] {
                let list: [String: Any] = ["type": "recommendation", "itemList": rows]
                for object in [["data": list], ["__DEFAULT_SCOPE__": ["webapp.search-video": ["data": list]]]] as [[String: Any]] {
                    let outcome = try await tikRanking(tikHTML(object))
                    if let window = try? outcome.windowScrape {
                        try await saveTikRanks(window.posts, complete: window.isComplete, runner: runner)
                        throw TestFailure(description: "Nested recommendations authorized a ranking write")
                    }
                }
            }
            let mixed = try tikHTML(["type": "search", "itemList": original,
                                     "data": ["type": "recommendation", "itemList": related]])
            let retry = try await tikRanking(mixed).windowScrape
            try expectEqual(retry.posts.map(\.postId), seed.posts.map(\.postId))
            try await saveTikRanks(retry.posts, complete: retry.isComplete, runner: runner)
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(Set(library.videos.map(\.postId)), Set(seed.posts.map(\.postId)))
        }
    }
}

private func metadataLoader(html: String = "", markdown: String = "", links: [String] = []) throws -> HTTPDataLoader {
    let bytes = try JSONSerialization.data(withJSONObject: ["data": ["rawHtml": html, "markdown": markdown, "links": links]])
    return { request in (bytes, makeHTTPResponse(url: try require(request.url))) }
}

private func metadataUsers(_ loader: @escaping HTTPDataLoader) async throws -> [ScrapedNicheUser] {
    try await FirecrawlLocalScraper.scrapeTopUsers(topic: searchTopic, localBaseURL: "http://fixture.invalid", httpLoader: loader)
}

private func metadataSuggestions(_ loader: @escaping HTTPDataLoader) async throws -> [String] {
    try await FirecrawlLocalScraper.scrapeSuggestedSearches(keyword: searchTopic, localBaseURL: "http://fixture.invalid", httpLoader: loader)
}

extension CatalogTests {
    @MainActor static func testTikTokMetadataReplacementEvidence() async throws {
        let stale = #"{"user_list":[{"uniqueId":"other"}],"sug_list":[{"content":"wrong term"}]}"#
        let empty = #"{"user_list":[],"sug_list":[]}"#
        let valid = try tikHTML(["userList": [["uniqueId": "alice"]], "sugList": [["content": "iced coffee"]]])
        try await withCatalog { _, runner in
            func save(_ terms: [String]?, _ users: [ScrapedNicheUser]?) async throws {
                try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .tiktok, session: .anonymous,
                                                         suggestions: terms, users: users, runner: runner)
            }
            let initial = ScrapedNicheUser(handle: "seed", displayName: nil, followers: nil, bio: nil)
            try await save(["seed term"], [initial])
            for html in [
                #"<script type="application/json">{"statusCode":1,"data":\#(stale)}</script>"#,
                "<template><script type='application/json'>\(stale)</script></template>",
                "<script>\(empty)</script>",
                (try tikHTML(["userList": [7], "sugList": [7]])) + "<p>No results found</p>",
                (try tikHTML(["userList": [], "sugList": []])) + valid,
                #"<script type="application/json">{"type":"recommendation","data":\#(stale)}</script>"#,
                #"<script type="application/json">{"user_list":[</script><p>No results found</p>"#,
                "<pre></pre><p>\(empty)</p>",
                "<p>No results found</p><a href='/@alice'></a><a href='/search?q=iced'></a>",
                "<header>Search unavailable</header><aside>No results found</aside>"
            ] {
                let loader = try metadataLoader(html: html)
                let report = await NicheExplorerView.refreshMetadata(platform: .tiktok, suggestions: { try await metadataSuggestions(loader) },
                    creators: { try await metadataUsers(loader) }, save: save)
                try expectEqual(report.failures.count, 2)
                let library = try await CatalogClient.fetchLibrary(runner: runner)
                try expectEqual(library.nicheCreators.map(\.handle.rawValue), ["seed"])
                try expectEqual(library.nicheSuggestions.map(\.suggestion), ["seed term"])
            }
            let scoped = try tikHTML(["__DEFAULT_SCOPE__": [
                "webapp.search-user": ["data": [["uniqueId": "alice"]]],
                "webapp.search-sug": ["data": [["word": "iced coffee"]]]
            ]])
            for (loader, handles, terms) in [(try metadataLoader(html: valid), ["alice"], ["iced coffee"]),
                                             (try metadataLoader(markdown: empty), [], []),
                                             (try metadataLoader(html: scoped + (try tikHTML(["userList": [], "sugList": []]))), ["alice"], ["iced coffee"]),
                                             (try metadataLoader(markdown: "No results found"), [], [])] {
                let report = await NicheExplorerView.refreshMetadata(platform: .tiktok, suggestions: { try await metadataSuggestions(loader) },
                    creators: { try await metadataUsers(loader) }, save: save)
                try expectEqual(report.failures, [])
                let library = try await CatalogClient.fetchLibrary(runner: runner)
                try expectEqual(library.nicheCreators.map(\.handle.rawValue), handles)
                try expectEqual(library.nicheSuggestions.map(\.suggestion), terms)
            }
        }
    }

    @MainActor static func testTikTokCreatorRowAttribution() async throws {
        let alice = #"{"uniqueId":"alice"}"#
        let bob = #"{"user":{"nickname":"Bob \"B\"","signature":"Coffee\nfarmer","uniqueId":"bob"},"stats":{"followerCount":42}}"#
        let zero = #"{"user_info":{"unique_id":"zero","follower_count":"0"}}"#
        let fraction = #"{"uniqueId":"fraction","followerCount":1.5}"#
        try await withCatalog { _, runner in
            for order in [[alice, bob], [bob, alice]] {
                let document = #"{"data":{"user_list":["# + (order + [zero, fraction]).joined(separator: ",") + "]}}"
                let users = try await metadataUsers(metadataLoader(html: document))
                try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .tiktok, session: .anonymous,
                                                         suggestions: nil, users: users, runner: runner)
                let saved = try await CatalogClient.fetchLibrary(runner: runner).nicheCreators
                let sparse = try require(saved.first { $0.handle.rawValue == "alice" })
                try expectEqual([sparse.displayName, sparse.followers, sparse.bio], [nil, nil, nil])
                let complete = try require(saved.first { $0.handle.rawValue == "bob" })
                try expectEqual([complete.displayName, complete.followers, complete.bio], ["Bob \"B\"", "42 followers", "Coffee\nfarmer"])
                try expectEqual(saved.first { $0.handle.rawValue == "zero" }?.followers, "0 followers")
                try expectEqual(saved.first { $0.handle.rawValue == "fraction" }?.followers, nil)
                try expectEqual(users.map(\.handle), (order.first == alice ? ["alice", "bob"] : ["bob", "alice"]) + ["zero", "fraction"])
            }
        }
    }

    static func testTikTokRenderedMetadataDestinations() async throws {
        let a = "[Alice](https://www.tiktok.com/@alice)"
        let b = "[Bob](/@bob)\n1,234 followers"
        for rows in [[a,b], [b,a], [a], [b]] {
            let text = (["[Clip](https://www.tiktok.com/@wrong/video/123456)", "[Album](https://m.tiktok.com/@wrong/photo/234567)"] + rows).joined(separator: "\n")
            let users = try await metadataUsers(metadataLoader(markdown: text,
                links: ["https://tiktok.com.example.org/@foreign", "https://www.tiktok.com/@other/playlist/123"]))
            try expectEqual(users.map(\.handle), rows.map { $0 == a ? "alice" : "bob" })
            try expectEqual(users.map(\.followers), rows.map { $0 == a ? nil : "1,234 followers" })
        }
        let separated = try await metadataUsers(metadataLoader(markdown: a + "\n  \n59 followers"))
        try expectEqual(separated.map(\.followers), [nil])
        let suggestions = try await metadataSuggestions(metadataLoader(links: [
            "https://example.org/search?q=wrong", "https://www.tiktok.com/not/search?q=wrong",
            "https://www.tiktok.com/search?q=first&q=second", "/search?q=iced%20coffee",
            "https://www.tiktok.com/search/video?q=cold%20brew"
        ]))
        try expectEqual(suggestions, ["iced coffee","cold brew"])
    }

    @MainActor static func testTikTokSuggestionEligibilityOrder() async throws {
        let ineligible = (0..<20).map { ["content": "茶\($0)"] }
        let ordered = (0..<18).map { i in [i.isMultiple(of: 2) ? "word" : "content": "coffee idea \(i)"] }
        let first = ineligible + [["content":"coffee"]] + Array(ordered.prefix(2))
        let rest = [["word":"COFFEE IDEA 0"]] + Array(ordered.dropFirst(2))
        let html = try tikHTML(["sug_list": first + rest])
        let suggestions = try await metadataSuggestions(metadataLoader(html: html))
        let expected = (0..<15).map { "coffee idea \($0)" }
        try expectEqual(suggestions, expected)
        let grouped = try metadataLoader(html: "<pre>{&quot;sug_words&quot;:[{&quot;words&quot;:[{&quot;word&quot;:&quot;iced coffee&quot;}]}]}</pre>")
        try expectEqual(try await metadataSuggestions(grouped), ["iced coffee"])
        try await withCatalog { _, runner in
            try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .tiktok, session: .anonymous,
                                                     suggestions: suggestions, users: nil, runner: runner)
            let saved = try await CatalogClient.fetchLibrary(runner: runner).nicheSuggestions
            try expectEqual(saved.sorted { $0.position < $1.position }.map(\.suggestion), expected)
        }
    }

    static func testTikTokSuggestionFallbackCancellation() async throws {
        let valid = try metadataLoader(links: ["/search?q=iced%20coffee"])
        let empty = try metadataLoader(markdown: #"{"sug_list":[]}"#)
        for failure in ["cancel", "urlCancel", "timeout", "empty"] {
            let calls = RecordingBox<String>()
            do {
                let suggestions = try await metadataSuggestions { request in
                    let body = try JSONSerialization.jsonObject(with: try require(request.httpBody)) as? [String: Any]
                    let path = try require((body?["url"] as? String).flatMap { URL(string: $0)?.path })
                    await calls.append(path)
                    if path.contains("/api/") {
                        switch failure {
                        case "cancel": throw CancellationError()
                        case "urlCancel": throw URLError(.cancelled)
                        case "timeout": throw URLError(.timedOut)
                        default: return try await empty(request)
                        }
                    }
                    return try await valid(request)
                }
                try expect(failure == "timeout" || failure == "empty", "Cancelled fetch returned replacement metadata")
                try expectEqual(suggestions, failure == "timeout" ? ["iced coffee"] : [])
            } catch is CancellationError {
                try expect(failure == "cancel" || failure == "urlCancel", "Unexpected cancellation")
            }
            try expectEqual(await calls.snapshot().count, failure == "timeout" ? 2 : 1)
        }
    }
}

private func youtubeTerms(publicPage: @escaping HTTPDataLoader, searchPage: @escaping HTTPDataLoader,
                          calls: RecordingBox<String> = RecordingBox()) async throws -> [String] {
    try await YouTubeLocalScraper.scrapeSuggestedSearches(keyword: searchTopic, localBaseURL: "http://fixture.invalid") { request in
        let payload = try JSONSerialization.jsonObject(with: try require(request.httpBody)) as? [String: Any]
        let host = try require((payload?["url"] as? String).flatMap { URL(string: $0)?.host })
        await calls.append(host)
        switch host {
        case "suggestqueries.google.com": return try await publicPage(request)
        case "www.youtube.com": return try await searchPage(request)
        default: throw TestFailure(description: "Unexpected suggestion request")
        }
    }
}

extension CatalogTests {
    static func testYouTubeAutocompleteDocument() async throws {
        let empty = #"["coffee",[]]"#
        let list = #"["coffee",["iced coffee","cold brew"]]"#
        let fallback = try metadataLoader(markdown: "No suggestions found")
        for (publicPage, expected, requestCount) in [
            (try metadataLoader(html: "<template>\(list)</template>"), [], 2),
            (try metadataLoader(html: list, markdown: empty), [], 2),
            (try metadataLoader(html: list, markdown: #"["tea",[]]"#), [], 2),
            (try metadataLoader(markdown: "Example: \(list)"), [], 2),
            (try metadataLoader(html: "<html><body><pre>\(list)</pre></body></html>", markdown: list), ["iced coffee", "cold brew"], 1),
            (try metadataLoader(markdown: "```json\n\(list)\n```"), ["iced coffee", "cold brew"], 1),
            (try metadataLoader(markdown: empty), [], 1)
        ] {
            let calls = RecordingBox<String>()
            try expectEqual(try await youtubeTerms(publicPage: publicPage, searchPage: fallback, calls: calls), expected)
            try expectEqual(await calls.snapshot().count, requestCount)
        }
    }

    static func testYouTubeAutocompleteCancellation() async throws {
        let fallback = try metadataLoader(markdown: "No suggestions found")
        for error in [CancellationError() as any Error, URLError(.cancelled), URLError(.timedOut)] {
            let calls = RecordingBox<String>()
            let shouldRetry = (error as? URLError)?.code == .timedOut
            do {
                let terms = try await youtubeTerms(publicPage: { _ in throw error }, searchPage: fallback, calls: calls)
                try expect(shouldRetry, "Cancelled autocomplete returned suggestions")
                try expectEqual(terms, [])
            } catch is CancellationError {
                try expect(!shouldRetry, "Timeout prevented a recoverable search")
            }
            let hosts = await calls.snapshot()
            try expectEqual(hosts, shouldRetry ? ["suggestqueries.google.com", "www.youtube.com"] : ["suggestqueries.google.com"])
        }
    }

    @MainActor static func testYouTubeSearchRefinementReplacement() async throws {
        func document(_ rows: String, secondary: String = "[]") -> String {
            #"<script>var ytInitialData={"contents":{"twoColumnSearchResultsRenderer":{"primaryContents":{"itemSectionRenderer":{"contents":\#(rows)}},"secondaryContents":\#(secondary)}}};</script>"#
        }
        let card = #"{"refinementCardRenderer":{"query":{"simpleText":"iced coffee"}}}"#
        let runs = #"{"refinementCardRenderer":{"query":{"runs":[{"text":"coffee "},{"text":"\"beans\""}]}}}"#
        let message = #"{"messageRenderer":{"text":{"runs":[{"text":"No results found"}]}}}"#
        let video = #"{"videoRenderer":{"title":{"simpleText":"other title"}}}"#
        let missing = #"{"refinementCardRenderer":{}}"#
        let nested = #"[{"horizontalCardListRenderer":{"cards":[\#(card),\#(runs)]}}]"#
        let unavailable = try metadataLoader(markdown: "Autocomplete unavailable")
        try await withCatalog { _, runner in
            func save(_ terms: [String]?) async throws {
                try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .youtube, session: .anonymous,
                                                         suggestions: terms, users: nil, runner: runner)
            }
            try await save(["seed term"])
            for (html, expected) in [
                (document("[\(missing),\(video)]"), nil as [String]?),
                ("<template>\(document("[\(card)]"))</template>", nil),
                (document("[\(video)]", secondary: "[\(card),\(message)]"), nil),
                (document("[\(message),\(video)]"), nil),
                ("<p>Search unavailable</p><aside>No suggestions found</aside>", nil),
                ("<script>var ytInitialData={</script><p>No suggestions found</p>", nil),
                (document("[\(card)]") + document("[\(message)]"), nil),
                (document(nested, secondary: "[\(message)]"), ["iced coffee", "coffee \"beans\""]),
                (document("[\(message)]"), [])
            ] {
                let page = try metadataLoader(html: html)
                let outcome = await NicheExplorerView.refreshMetadata(platform: .youtube, suggestions: {
                    try await youtubeTerms(publicPage: unavailable, searchPage: page)
                }, creators: { [] }, save: { terms, _ in try await save(terms) })
                try expectEqual(outcome.failures.count, expected == nil ? 1 : 0)
                let saved = try await CatalogClient.fetchLibrary(runner: runner).nicheSuggestions
                try expectEqual(saved.sorted { $0.position < $1.position }.map(\.suggestion), expected ?? ["seed term"])
            }
        }
    }
}

private func channelDocument(_ primary: [[String: Any]], sidebar: [[String: Any]] = []) throws -> String {
    let columns: [String: Any] = ["primaryContents": ["sectionListRenderer": ["contents": [["itemSectionRenderer": ["contents": primary]]]]],
                                  "secondaryContents": ["contents": sidebar]]
    let bytes = try JSONSerialization.data(withJSONObject: ["contents": ["twoColumnSearchResultsRenderer": columns]])
    return "<script>var ytInitialData=" + String(decoding: bytes, as: UTF8.self) + ";</script>"
}

private func channelCard(_ handle: String) -> [String: Any] {
    ["channelRenderer": ["navigationEndpoint": ["browseEndpoint": ["canonicalBaseUrl": "/@" + handle]]]]
}

private func youtubeCreators(_ loader: @escaping HTTPDataLoader) async throws -> [ScrapedNicheUser] {
    try await YouTubeLocalScraper.scrapeTopCreators(topic: searchTopic, localBaseURL: "http://fixture.invalid", httpLoader: loader)
}

extension CatalogTests {
    @MainActor static func testYouTubePrimaryCreatorReplacement() async throws {
        let alice = channelCard("alice"), bob = channelCard("bob")
        let empty = ["messageRenderer": ["text": ["runs": [["text": "No results found"]]]]]
        let valid = try channelDocument([bob, alice, bob], sidebar: [channelCard("secondary")])
        try await withCatalog { _, runner in
            func save(_ users: [ScrapedNicheUser]?) async throws {
                try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .youtube, session: .anonymous,
                                                         suggestions: nil, users: users, runner: runner)
            }
            try await save([ScrapedNicheUser(handle: "seed", displayName: nil, followers: nil, bio: nil)])
            let cases: [(String, [String]?, [String])] = [
                (try channelDocument([], sidebar: [alice]), nil, []),
                (try channelDocument([["videoRenderer": [:]]], sidebar: [empty]), nil, []),
                (try channelDocument([alice, ["channelRenderer": [:]]]), nil, []),
                (try channelDocument([empty, alice]), nil, []),
                (valid + (try channelDocument([alice])), nil, []),
                ("<script>var ytInitialData=null</script><p>No results found</p>", nil, []),
                ("<script>var ytInitialData={</script><p>No results found</p>", nil, []),
                ("<script>var ytInitialData={\"error\":{},\"contents\":[]}</script>", nil, ["/@linked"]),
                (valid + valid, ["bob", "alice"], ["https://www.youtube.com/@linked"]),
                (try channelDocument([empty], sidebar: [bob]), [], [])
            ]
            for (html, expected, links) in cases {
                let loader = try metadataLoader(html: html, links: links)
                let result = await NicheExplorerView.refreshMetadata(platform: .youtube, suggestions: { [] },
                    creators: { try await youtubeCreators(loader) }, save: { _, users in try await save(users) })
                try expectEqual(result.failures.count, expected == nil ? 1 : 0)
                let saved = try await CatalogClient.fetchLibrary(runner: runner).nicheCreators
                try expectEqual(saved.sorted { $0.position < $1.position }.map(\.handle.rawValue), expected ?? ["seed"])
            }
        }
    }

    static func testYouTubeRenderedCreatorDestinations() async throws {
        let noise = ["https://example.org/?u=https://youtube.com/@nested", "https://youtube.com/@tab/videos",
                     "https://youtube.com/@cut%2Fnext", "https://other@youtube.com/@credentials",
                     "https://youtube.com:8080/@wrongport", "https://youtube.com.example.org/@foreign"]
        let valid = (0..<12).map { "/@creator\($0)" }
        let loader = try metadataLoader(markdown: "[First](/@FIRST/)", links: noise + [
            "https://www.youtube.com:443/@%46irst?view=1", "https://m.youtube.com/@Second#about"
        ] + valid)
        let users = try await youtubeCreators(loader)
        try expectEqual(users.map(\.handle), ["first", "second"] + (0..<8).map { "creator\($0)" })
        let cards = "<ytd-channel-renderer><a href='/@One'>One</a></ytd-channel-renderer>"
            + "<ytm-channel-renderer><a href='/@Two'>Two</a></ytm-channel-renderer>"
        let cardUsers = try await youtubeCreators(metadataLoader(html: cards, links: ["https://www.youtube.com/@nav"]))
        try expectEqual(cardUsers.map(\.handle), ["one", "two"])
        for page in [try metadataLoader(links: noise), try metadataLoader(markdown: "No channels found", links: ["/@alice"]),
                     try metadataLoader(html: "<ytd-channel-renderer></ytd-channel-renderer>", links: ["/@nav"]),
                     try metadataLoader(html: "<ytm-channel-renderer><a href='/@one'></a><a href='/@two'></a></ytm-channel-renderer>")] {
            do {
                _ = try await youtubeCreators(page)
                throw TestFailure(description: "Unverified rendered page replaced creators")
            } catch is FirecrawlError { }
        }
        try expectEqual(try await youtubeCreators(metadataLoader(markdown: "No channels found")).count, 0)
    }

    @MainActor static func testYouTubeCreatorCardFields() async throws {
        func result(canonical: String?, web: String, label: String, id: String = "UCalice") -> [String: Any] {
            var browse = ["browseId": id]
            browse["canonicalBaseUrl"] = canonical
            let navigation: [String: Any] = ["browseEndpoint": browse, "commandMetadata": ["webCommandMetadata": ["url": web]]]
            return ["channelRenderer": ["channelId": "UCalice", "navigationEndpoint": navigation,
                                        "title": ["runs": [["text": "Alice "], ["text": "& Co"]]],
                                        "descriptionSnippet": ["simpleText": "Daily coffee"],
                                        "subscriberCountText": ["simpleText": label],
                                        "videoCountText": ["simpleText": "0 subscribers"]]]
        }
        let page = try channelDocument([result(canonical: "/@ALICE", web: "/channel/UCalice", label: "@alice")])
        let users = try await youtubeCreators(metadataLoader(html: page))
        try await withCatalog { _, runner in
            try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .youtube, session: .anonymous,
                                                     suggestions: nil, users: users, runner: runner)
            let saved = try require(try await CatalogClient.fetchLibrary(runner: runner).nicheCreators.first)
            try expectEqual([saved.handle.rawValue, saved.displayName, saved.bio, saved.followers], ["alice", "Alice & Co", "Daily coffee", "0 subscribers"])
        }
        for card in [result(canonical: nil, web: "/@Alice", label: "0 subscribers"),
                     result(canonical: nil, web: "https://www.youtube.com/channel/UCalice", label: "@Alice")] {
            let users = try await youtubeCreators(metadataLoader(html: channelDocument([card])))
            try expectEqual(users.map(\.handle), ["alice"])
        }
        for card in [result(canonical: "/@alice", web: "/@bob", label: "@alice"),
                     result(canonical: "/@alice", web: "/channel/UCalice", label: "@bob"),
                     result(canonical: "/@alice", web: "/channel/UCbob", label: "@alice"),
                     result(canonical: "/@alice", web: "/@alice", label: "@alice", id: "UCbob")] {
            do {
                _ = try await youtubeCreators(metadataLoader(html: channelDocument([card])))
                throw TestFailure(description: "Conflicting channel identity accepted")
            } catch is FirecrawlError { }
        }
    }
}

private let followerAccount = CreatorHandle("alice")

private func followerLoader(_ body: String, status: Int = 200, finalURL: URL? = nil,
                            headers: [String: String] = [:], fallback: HTTPDataLoader? = nil) -> HTTPDataLoader {
    { request in
        let url = try require(request.url)
        if request.httpMethod == "POST" {
            guard let fallback else { throw URLError(.resourceUnavailable) }
            return try await fallback(request)
        }
        let response = HTTPURLResponse(url: finalURL ?? url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        return (Data(body.utf8), response)
    }
}

private func followerMeasurement(_ platform: Platform, _ loader: @escaping HTTPDataLoader) async -> Int? {
    await YouTubeLocalScraper.fetchCreatorFollowers(platform: platform, handles: [followerAccount],
        localBaseURL: "http://fixture.invalid", httpLoader: loader)[followerAccount]
}

@MainActor private func checkFollowerWrites(_ platform: Platform, cases: [(HTTPDataLoader, Int?)]) async throws {
    try await withCatalog { _, runner in
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var previous = 91
        _ = try await CatalogClient.setFollowersBatch(platform: platform, counts: [followerAccount: previous], runner: runner)
        for (loader, expected) in cases {
            let store = CatalogStore(cliRunner: runner, httpLoader: loader, defaults: defaults)
            let written = try await store.fetchAndSaveFollowers(platform: platform, handles: [followerAccount])
            try expectEqual(written, expected == nil ? 0 : 1)
            previous = expected ?? previous
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.followerCount(platform: platform, handle: followerAccount), previous)
        }
    }
}

extension CatalogTests {
    static func testFollowerResponseIdentity() async throws {
        for platform in Platform.allCases {
            let host = platform == .youtube ? "youtube.com" : "tiktok.com"
            let body = platform == .youtube ? #"{"subscriberCountText":{"simpleText":"13 subscribers"}}"# : #"{"followerCount":13}"#
            for invalid in [followerLoader(body, finalURL: URL(string: "https://www.\(host)/@bob")),
                            followerLoader(body, status: 206), followerLoader(body, headers: ["Content-Range": "bytes 0-12/18"]),
                            followerLoader(body, finalURL: URL(string: "https://www.\(host)/@alice/videos"))] {
                try expectEqual(await followerMeasurement(platform, invalid), nil)
            }
            try expectEqual(await followerMeasurement(platform, followerLoader(body, finalURL: URL(string: "https://m.\(host)/@ALICE/"))), 13)
            let unicode = CreatorHandle("Café")
            let measurements = await YouTubeLocalScraper.fetchCreatorFollowers(platform: platform, handles: [unicode],
                localBaseURL: "http://fixture.invalid", httpLoader: followerLoader(body, finalURL: URL(string: "https://m.\(host)/@caf%C3%A9")))
            try expectEqual(measurements[unicode], 13)
            let requests = RecordingBox<String>()
            _ = await YouTubeLocalScraper.fetchCreatorFollowers(platform: platform, handles: [CreatorHandle("alice/video"), CreatorHandle("bob?x=1")],
                localBaseURL: "http://fixture.invalid", httpLoader: { req in
                    await requests.append(req.url!.path)
                    return try await followerLoader(body)(req)
                })
            try expectEqual(await requests.snapshot(), [])
        }
        let wrongPage: HTTPDataLoader = { req in
            (Data(#"{"data":{"markdown":"13 followers","metadata":{"url":"https://www.tiktok.com/@bob"}}}"#.utf8), makeHTTPResponse(url: req.url!))
        }
        try expectEqual(await followerMeasurement(.tiktok, followerLoader("", status: 503, fallback: wrongPage)), nil)
    }

    @MainActor static func testYouTubeProfileFollowerWrites() async throws {
        func header(_ handle: String, _ label: String) -> String {
            #"<script>var ytInitialData={"header":{"c4TabbedHeaderRenderer":{"channelHandleText":{"simpleText":"@\#(handle)"},"subscriberCountText":{"runs":[{"text":"\#(label)"}]}}}};</script>"#
        }
        let modern = #"<script>var ytInitialData={"header":{"pageHeaderRenderer":{"content":{"pageHeaderViewModel":{"metadata":{"contentMetadataViewModel":{"metadataRows":[{"metadataParts":[{"text":{"content":"@alice"}},{"text":{"content":"1.2K subscribers"}}]}]}}}}}}};</script>"#
        let other = #"<script>var ytInitialData={"contents":[{"channelRenderer":{"subscriberCountText":{"simpleText":"777 subscribers"}}}]};</script>"#
        try await checkFollowerWrites(.youtube, cases: [
            (followerLoader(other), nil), (followerLoader(header("bob", "99 subscribers")), nil),
            (followerLoader("<template>\(header("alice", "800 subscribers"))</template>"), nil),
            (followerLoader("<p>Help us reach 80 subscribers</p>"), nil),
            (followerLoader("<a href='/@bob'>80 subscribers</a>"), nil),
            (followerLoader(header("alice", "80 followers")), nil),
            (followerLoader("<script>var ytInitialData={oops};</script>" + header("alice", "5 subscribers")), nil),
            (followerLoader(#"<script>var ytInitialData={"metadata":{"channelMetadataRenderer":{"vanityChannelUrl":"/@bob"}}};</script>"# + header("alice", "5 subscribers")), nil),
            (followerLoader(header("alice", "5 subscribers") + header("alice", "6 subscribers")), nil),
            (followerLoader(other + header("ALICE", "0 subscribers")), 0),
            (followerLoader(modern), 1200)
        ])
    }

    @MainActor static func testTikTokProfileFollowerWrites() async throws {
        func profile(_ name: String, _ count: String) -> String {
            #"<script type="application/json">{"__DEFAULT_SCOPE__":{"webapp.user-detail":{"statusCode":0,"userInfo":{"user":{"uniqueId":"\#(name)"},"stats":{"followerCount":\#(count)}}}}}</script>"#
        }
        let unrelated = #"<script type="application/json">{"recommendation":{"followerCount":777}}</script>"#
        let legacy = #"{"UserModule":{"users":{"a":{"uniqueId":"alice"},"b":{"uniqueId":"bob"}},"stats":{"b":{"followerCount":999},"a":{"followerCount":"19"}}}}"#
        let fallback = try metadataLoader(html: profile("alice", "0"))
        try await checkFollowerWrites(.tiktok, cases: [
            (followerLoader(profile("alice", "1.5")), nil), (followerLoader(profile("bob", "55")), nil),
            (followerLoader(profile("alice", "false")), nil), (followerLoader(profile("alice", "5") + profile("alice", "6")), nil),
            (followerLoader(#"{"statusCode":1,"userInfo":{"user":{"uniqueId":"alice"},"stats":{"followerCount":123}}}"#), nil),
            (followerLoader("", status: 404, fallback: try metadataLoader(markdown: "My goal is 900 followers")), nil),
            (followerLoader("<a href='/@bob'>90 followers</a>"), nil),
            (followerLoader(profile("alice", "5") + "<h2 data-e2e='user-title'>bob</h2>"), nil),
            (followerLoader("<h2 data-e2e='user-title'>alice</h2><b data-e2e='followers-count'>5 subscribers</b>"), nil),
            (followerLoader(unrelated + profile("alice", "17")), 17), (followerLoader(legacy), 19),
            (followerLoader("", status: 503, fallback: fallback), 0),
            (followerLoader("<h2 data-e2e='user-title'>alice</h2><strong data-e2e='followers-count'><strong>4.2</strong>K</strong>"), 4200)
        ])
    }

    @MainActor static func testFollowerFallbackCancellation() async throws {
        let page = try metadataLoader(markdown: "42 followers")
        for error in [CancellationError() as any Error, URLError(.cancelled), URLError(.timedOut)] {
            let calls = RecordingBox<String>()
            let loader: HTTPDataLoader = { req in
                await calls.append(req.httpMethod ?? "")
                if req.httpMethod == "POST" { return try await page(req) }
                throw error
            }
            let retry = (error as? URLError)?.code == .timedOut
            try await checkFollowerWrites(.tiktok, cases: [(loader, retry ? 42 : nil)])
            try expectEqual(await calls.snapshot(), retry ? ["GET", "POST"] : ["GET"])
        }
    }

    static func testExactFollowerLabels() async throws {
        for (text, count): (String, Int?) in [("1.5", nil), ("1.0001K", nil), ("1.0000K", 1000), ("42.5K", 42500),
            ("9007199254740.993K", 9007199254740993), ("9223372036.854775807B", Int.max),
            ("9223372036.854775808B", nil), ("0", 0)] {
            let raw = #"{"subscriberCountText":{"simpleText":"\#(text) subscribers"}}"#
            try expectEqual(await followerMeasurement(.youtube, followerLoader(raw)), count, text)
        }
    }
}

extension CatalogTests {
    static func testDiscoveryFollowerUnits() throws {
        for platform in Platform.allCases {
            let unit = platform == .youtube ? "subscribers" : "followers"
            let wrong = platform == .youtube ? "followers" : "subscribers"
            for valid in ["20", "20 " + unit] {
                let records: [[String: Any]] = [valid, "10 " + wrong].enumerated().map { offset, label in
                    ["platform": platform.rawValue, "query": "query-\(offset)", "position": 1,
                     "handle": "Alice", "scrapedAt": offset, "followers": label]
                }
                let library = try JSONDecoder().decode(Library.self, from: JSONSerialization.data(withJSONObject: ["nicheCreators": records]))
                try expectEqual(library.followerCount(platform: platform, handle: followerAccount), 20)
                try expectEqual(library.punchAboveWeight(views: 100, platform: platform, handle: followerAccount)?.ratio, 5)
            }
        }
    }

    @MainActor static func testDiscoveryFollowerPrecision() async throws {
        let html = #"{"user_list":[{"uniqueId":"alice","followerCount":1234567}]}"#
        let users = try await metadataUsers(metadataLoader(html: html))
        try await withCatalog { _, runner in
            try await CatalogClient.saveNicheMetadata(query: searchTopic, platform: .tiktok, session: .anonymous,
                                                     suggestions: nil, users: users, runner: runner)
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.followerCount(platform: .tiktok, handle: followerAccount), 1_234_567)
        }
    }

    static func testRenderedFollowerFields() async throws {
        let link = "[Alice](/@alice)"
        for (suffix, expected): (String, String?) in [
            ("\nOur goal is 900 followers", nil), ("\n1 follower", "1 follower"),
            (" · 20 Followers • 8 likes", "20 Followers"), ("\n1.5 followers", nil),
            ("\n10 followers\n20 followers", nil), ("\n20 followers\n20 followers", "20 followers")
        ] {
            let users = try await metadataUsers(metadataLoader(markdown: link + suffix))
            try expectEqual(users.map(\.handle), ["alice"])
            try expectEqual(users.first?.followers, expected)
        }
    }
}

extension CatalogTests {
    @MainActor static func testWatchResponseBeforeStatWrite() async throws {
        let good = Data(player(#","title":"Measured","viewCount":"42""#).utf8)
        let mobile = "https://m.youtube.com/shorts/" + focusID
        let cases: [(Int, String?, [String: String], Data, Bool)] = [
            (206, nil, [:], good, false), (202, nil, [:], good, false), (200, nil, ["Content-Range": "bytes 0-1/20"], good, false),
            (200, "https://www.youtube.com/watch?v=other000001", [:], good, false),
            (200, "https://example.org/watch?v=" + focusID, [:], good, false),
            (200, "https://www.youtube.com/watch?v=" + focusID + "&v=other", [:], good, false),
            (200, nil, [:], good + Data([255]), false), (203, mobile, [:], good, true)
        ]
        try await withCatalog { _, runner in
            _ = try await CatalogClient.recordChecks(posts: [observedPost("Seed", views: 7)], topic: searchTopic, source: "fixture",
                session: .anonymous, now: Date(timeIntervalSince1970: 1000), runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (status, final, headers, data, accepted) in cases {
                let store = CatalogStore(cliRunner: runner, httpLoader: { req in
                    let url = try require(req.url)
                    guard url.path == "/watch" else { return (Data(), makeHTTPResponse(url: url, status: 404)) }
                    return (data, HTTPURLResponse(url: final.flatMap(URL.init(string:)) ?? url, statusCode: status, httpVersion: nil, headerFields: headers)!)
                }, defaults: defaults, now: { Date(timeIntervalSince1970: 2000) })
                try await store.reload()
                let result = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                try expectEqual(result.videosUpdated, accepted ? 1 : 0)
                let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
                try expectEqual(video.title, accepted ? "Measured" : "Seed")
                try expectEqual(video.views, accepted ? 42 : 7)
            }
        }
    }

    @MainActor static func testWatchOwnerProfileRoute() async throws {
        try await withCatalog { _, runner in
            let seed = observedPost("Seed", views: 7).updating(handle: CreatorHandle("youtube_creator"))
            _ = try await CatalogClient.recordChecks(posts: [seed], topic: searchTopic, source: "fixture",
                session: .anonymous, now: Date(timeIntervalSince1970: 1000), runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (time, path, expected) in [(2000.0, "/unrelated/@wrong", "youtube_creator"), (3000, "/@Alice", "alice")] {
                let watch = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","viewCount":"42"},"microformat":{"playerMicroformatRenderer":{"ownerProfileUrl":"https://www.youtube.com\#(path)"}}};</script>"#
                let store = CatalogStore(cliRunner: runner, httpLoader: try fixtureLoader(search: "", watch: watch),
                    defaults: defaults, now: { Date(timeIntervalSince1970: time) })
                try await store.reload()
                _ = try await store.enrichVideoStats(videos: store.library.videos, topic: searchTopic)
                let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
                try expectEqual(video.handle.canonical, expected)
                try expectEqual(video.views, 42)
            }
        }
    }

    static func testOEmbedResponseIdentity() async throws {
        let endpoint = "https://www.youtube.com/oembed?url="
        let right = "https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3D" + focusID
        let body = #"{"author_url":"https://www.youtube.com/@Alice"}"#
        for loader in [followerLoader(body, status: 206), followerLoader(body, headers: ["Content-Range": "bytes 0-3/40"]),
                       followerLoader(body, finalURL: URL(string: endpoint + right + "x")),
                       followerLoader(body, finalURL: URL(string: endpoint + right + "&url=" + right + "x")),
                       followerLoader(body, finalURL: URL(string: "https://example.org/oembed?url=" + right))] {
            try expectEqual(await YouTubeLocalScraper.resolveCreatorHandles(for: [focusID], httpLoader: loader)[focusID], nil)
        }
        let valid = await YouTubeLocalScraper.resolveCreatorHandles(for: [focusID], httpLoader: followerLoader(body, status: 203))
        try expectEqual(valid[focusID]?.rawValue, "Alice")
    }

    @MainActor static func testFollowerResponseEncoding() async throws {
        for platform in Platform.allCases {
            let html = platform == .youtube
                ? #"<script>var ytInitialData={"header":{"c4TabbedHeaderRenderer":{"subscriberCountText":{"simpleText":"77 subscribers"}}}};</script>"#
                : #"<script type="application/json">{"userInfo":{"user":{"uniqueId":"alice"},"stats":{"followerCount":77}}}</script>"#
            let bytes = Data(html.utf8) + Data([255])
            let fallback = try metadataLoader(markdown: "42 followers")
            let invalid: HTTPDataLoader = { req in
                guard req.httpMethod != "POST" else { throw URLError(.badServerResponse) }
                return (bytes, makeHTTPResponse(url: try require(req.url)))
            }
            try await checkFollowerWrites(platform, cases: [(invalid, nil)])
            if platform == .tiktok {
                let recovered: HTTPDataLoader = { req in
                    if req.httpMethod == "POST" { return try await fallback(req) }
                    return try await invalid(req)
                }
                try await checkFollowerWrites(platform, cases: [(recovered, 42)])
            }
        }
    }
}
