import Foundation

private let anchor = Date(timeIntervalSince1970: 1_800_000_000)
private let reel = #"{"reelItemRenderer":{"videoId":"first000001","headline":{"simpleText":"Coffee #ad"},"viewCountText":{"simpleText":"42 views"}}}"#
private func owned(_ name: String) -> String {
    #"{"videoRenderer":{"videoId":"first000001","ownerText":{"runs":[{"navigationEndpoint":{"browseEndpoint":{"canonicalBaseUrl":"/@\#(name)"}}}]}}}"#
}

private func search(_ rows: [String]) -> String {
    #"<script>var ytInitialData={"contents":[\#(rows.joined(separator: ","))]};</script>"#
}

private func discoveries(html: String = "", markdown: String = "", links: [String] = []) -> [NichePost] {
    YouTubeLocalScraper.parseVideos(from: .init(markdown: markdown, html: html, links: links), now: anchor)
}

private func rankedShorts(_ rows: [String], watch: String = "") async throws -> RankingWindowScrape {
    try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
        localBaseURL: "http://fixture.invalid", now: anchor, httpLoader: fixtureLoader(search: search(rows), watch: watch))
}

extension CatalogTests {
    static func testDecimalSearchCounts() throws {
        for (token, expected) in [("0.5005K", 501 as Int?), ("0.500499999999999999999999K", 500),
                                  ("9,223,372,036,854,775.807K", Int.max), ("9223372036854775.8075K", nil),
                                  ("9.223372036854775807e9B", nil), ("0.0000000005B", 1), ("0K", 0)] {
            try expectEqual(AnalyticsCore.videoViewCount(in: "\(token) views"), expected)
        }
        for n in 0...2000 {
            let digits = String(format: "%04d", n)
            try expectEqual(AnalyticsCore.videoViewCount(in: "0.\(digits)K views"), (n + 5) / 10, digits)
            try expectEqual(Library.parseCompactFollowerCount("0.\(digits)K followers", for: .tiktok),
                            n.isMultiple(of: 10) ? n / 10 : nil, digits)
        }
    }

    static func testMarkdownMetricUnits() throws {
        for (line, count) in [("9K likes", nil as Int?), ("2M followers", nil), ("**7K**", 7000),
                              ("9K likes · 0 views", 0), ("**42**", 42), ("9K likes\n**4K**", 4000)] {
            let posts = FirecrawlLocalScraper.parseTopicVideos(from: .init(
                markdown: "[Coffee](/@alice/video/10000000001)\n\(line)", html: "", links: []), observedAt: anchor)
            try expectEqual(posts.map(\.views), [count])
        }
    }

    static func testRenderedMetricUnits() throws {
        func card(_ fields: String) throws -> NichePost {
            let html = "<article><a href='/@alice/video/10000000001' title='Tea'>Yesterday I got 1M views</a>\(fields)</article>"
            return try require(FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []),
                                                                      observedAt: anchor).first)
        }
        let partial = try card("<strong data-e2e='followers-count'>9K</strong><span data-e2e='like-count'>42 views</span>")
        try expectEqual(partial.views, nil)
        try expectEqual(partial.likes, nil)
        try expectEqual(partial.publishedAt, nil)
        let measured = try card("<span data-e2e='like-count'><b>7</b> likes</span><strong data-e2e='video-views'>0 views</strong>" +
                                "<span data-e2e='video-time'>2d ago</span>")
        try expectEqual(measured.likes, 7)
        try expectEqual(measured.views, 0)
        try expectEqual(measured.publishedAt, anchor.addingTimeInterval(-172800))
    }

    static func testShortsAccessibleMeasurements() async throws {
        for (label, secondary, expected) in [("How I got 1M views, 42 views", "", 42 as Int?),
                                              ("How I got 1M views", "", nil),
                                              ("How I got 1M views, 42 views", "0 views", 0),
                                              ("How I got 1M views, No views", "", 0),
                                              ("How I got 1M views, -42 views", "", nil),
                                              ("How I got 1M views - 42 views", "", 42),
                                              ("Unrelated title with 1M views", "", nil)] {
            let extra = secondary.isEmpty ? "" : #","secondaryText":{"content":"\#(secondary)"}"#
            let row = #"{"shortsLockupViewModel":{"entityId":"first000001","accessibilityText":"\#(label)","overlayMetadata":{"primaryText":{"content":"How I got 1M views"}\#(extra)}}}"#
            let ranked = try await rankedShorts([row])
            for posts in [discoveries(html: search([row])), ranked.posts] {
                try expectEqual(posts.map(\.views), [expected])
                try expectEqual(posts.map(\.caption), ["How I got 1M views"])
            }
        }
    }

    static func testRelativeSearchTokens() throws {
        for token in ["notyesterday", "yesterdays", "-2 days ago", "−2 days ago", "+3h ago", "1.5 days ago", "1,234 days ago",
                      "abc3d ago", "2 days agony", "9223372036854775808 years ago"] {
            try expectEqual(YouTubeLocalScraper.parseRelativeDate(token, now: anchor), nil)
            try expectEqual(FirecrawlLocalScraper.parseTikTokDate(token, now: anchor), nil)
        }
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("Streamed 2 hrs ago · 42 views", now: anchor),
                        anchor.addingTimeInterval(-7200))
        try expectEqual(FirecrawlLocalScraper.parseTikTokDate("Posted YESTERDAY!", now: anchor),
                        anchor.addingTimeInterval(-86400))
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("0 seconds ago", now: anchor), anchor)
        try expectEqual(YouTubeLocalScraper.parseRelativeDate("yesterday", now: Date(timeIntervalSince1970: .infinity)), nil)
    }

    @MainActor static func testDiscoveryDuplicateEvidence() async throws {
        let empty = #"{"reelItemRenderer":{"videoId":"first000001"}}"#
        let other = #"{"reelItemRenderer":{"videoId":"other000001"}}"#
        try await withCatalog { _, runner in
            for rows in [[empty, other, reel], [reel, other, empty]] {
                let posts = discoveries(html: search(rows))
                try expectEqual(posts.map(\.rank), [1, 2])
                try expectEqual(posts.map(\.postId), ["first000001", "other000001"])
                try expectEqual(posts.first?.caption, "Coffee #ad")
                try expectEqual(posts.first?.views, 42)
                try expectEqual(posts.first?.hashtags, ["ad"])
                let report = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "fixture",
                                                                  session: .anonymous, now: anchor, runner: runner)
                try expectEqual(report.issues, [])
                try expectEqual(report.saved, 2)
            }
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            let post = try require(library.videos.first { $0.postId == "first000001" })
            try expectEqual(post.views, 42)
            try expectEqual(post.snapshots?.count, 1)
            try expect(post.isLikelyAd, "Lost disclosure on replay")
        }
        for pair in [[owned("alice"), owned("bob")], [owned("bob"), owned("alice")]] {
            let posts = discoveries(html: search(pair + [other]), markdown: "[Coffee](/watch?v=first000001)",
                                    links: ["/watch?v=first000001"])
            try expectEqual(posts.map(\.postId), ["other000001"])
            try expectEqual(posts.map(\.rank), [1])
        }
    }

    static func testIndependentShortOwner() async throws {
        let watch = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","viewCount":"43"},"microformat":{"playerMicroformatRenderer":{"ownerProfileUrl":"https://www.youtube.com/@bob"}}};</script>"#
        for rows in [[reel, owned("alice")], [owned("alice"), reel]] {
            let ranked = try await rankedShorts(rows)
            for posts in [ranked.posts, discoveries(html: search(rows))] {
                try expectEqual(posts.map(\.handle.rawValue), ["alice"])
                try expectEqual(posts.map(\.knownYouTubeShort), [true])
                try expectEqual(posts.map(\.views), [42])
            }
            let disputed = try await rankedShorts(rows, watch: watch)
            try expectEqual(disputed.posts.map(\.handle.isPlaceholder), [true])
            try expectEqual(disputed.posts.map(\.views), [43])
        }
        let conflict = try await rankedShorts([reel, owned("alice"), owned("bob")])
        try expect(conflict.posts.isEmpty && !conflict.collectionSucceeded, "Disputed owner must stop ranked collection")
    }

    static func testRenderedLinkMeasurements() throws {
        func link(_ label: String) -> String {
            "<a href='/watch?v=first000001' title='Coffee' aria-label='\(label)'></a>"
        }
        let play = "<a href='/watch?v=first000001' aria-label='Play video'></a>"
        let full = link("Coffee by Alice 2 days ago 42 views")
        let count = link("Coffee by Alice 42 views"), date = link("Coffee by Alice 2 days ago")
        let thumbnail = "<a href='/watch?v=first000001' aria-label='Coffee by Alice 2 days ago 42 views'></a>"
        let title = "<a href='/watch?v=first000001'>Coffee</a>"
        for links in [play + full, full + play, count + date, date + count, thumbnail + title, title + thumbnail] {
            let posts = discoveries(html: "<article>\(links)</article>")
            try expectEqual(posts.map(\.caption), ["Coffee"])
            try expectEqual(posts.map(\.views), [42])
            try expectEqual(posts.map(\.publishedAt), [anchor.addingTimeInterval(-172800)])
        }
        let other = link("Coffee by Alice yesterday 9 views")
        for links in [other + full, full + other, play + link("Coffee")] {
            let posts = discoveries(html: "<article>\(links)</article>")
            try expectEqual(posts.map(\.views), [nil])
            try expectEqual(posts.map(\.publishedAt), [nil])
        }
    }

    static func testLinkedChannelEvidence() throws {
        for names in [["alice"], ["alice", "Alice"], ["alice", "bob"], ["bob", "alice"]] {
            let html = names.map { "<a href='/@\($0)'>1M views yesterday</a>" }.joined()
            let md = names.map { "[1M views yesterday](/@\($0))" }.joined(separator: " ")
            for posts in [discoveries(html: "<article><a href='/watch?v=first000001'>Coffee</a>\(html) 42 views</article>"),
                          discoveries(markdown: "[Coffee](/watch?v=first000001)\n\(md) 42 views")] {
                let post = try require(posts.first)
                try expectEqual(post.views, 42)
                try expectEqual(post.publishedAt, nil)
                try expectEqual(post.handle.rawValue, names.contains("bob") ? "youtube_creator" : "alice")
            }
        }
    }

    static func testYouTubeViewAlternatives() throws {
        for (primary, expected) in [("Unavailable", 17), ("No views available", 17), ("−42 views", 17),
                                    ("", 17), ("No views", 0), ("0 views", 0), ("42 views", 42)] {
            let row = #"{"videoRenderer":{"videoId":"first000001","viewCountText":{"simpleText":"\#(primary)"},"shortViewCountText":{"runs":[{"text":"17"},{"text":" views"}]}}}"#
            try expectEqual(discoveries(html: search([row])).map(\.views), [expected])
        }
        let unknown = #"{"videoRenderer":{"videoId":"first000001","viewCountText":{"simpleText":"Unavailable"}}}"#
        try expectEqual(discoveries(html: search([unknown])).map(\.views), [nil])
    }
}

private let otherReel = #"{"reelItemRenderer":{"videoId":"other000001"}}"#
private let apiKeyScript = #"<script>"INNERTUBE_API_KEY":"key"</script>"#
private func nextPage(_ token: String) -> String {
    #"{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"\#(token)"}}}}"#
}
private let nextResponse = #"{"onResponseReceivedCommands":[{"appendContinuationItemsAction":{"targetId":"search-feed","continuationItems":[\#(otherReel)]}}]}"#

private func window(_ html: String, continuation: String = "", requests: RecordingBox<String> = RecordingBox<String>(),
                    fallback: String? = nil) async throws -> RankingWindowScrape {
    let load = try fixtureLoader(search: fallback ?? html)
    return try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
        localBaseURL: "http://fixture.invalid", now: anchor) { request in
        let url = try require(request.url)
        await requests.append(url.path)
        switch url.path {
        case "/results": return (Data(html.utf8), makeHTTPResponse(url: url))
        case "/youtubei/v1/search": return (Data(continuation.utf8), makeHTTPResponse(url: url))
        default: return try await load(request)
        }
    }
}

extension CatalogTests {
    static func testUniqueWatch() async throws {
        for query in ["v=first000001&v=other000001", "v=other000001&v=first000001", "v=first000001&%76=first000001",
                      "v=first000001&list=coffee"] {
            let valid = query.contains("list=")
            let path = "/watch?" + query
            let html = "<article><a href='\(path)' title='Coffee'></a></article>"
            try expectEqual(discoveries(html: html, markdown: "[Tea](\(path))", links: [path]).map(\.postId),
                            valid ? ["first000001"] : [])
            let doc = "<link rel='canonical' href='\(path)'><title>Coffee - YouTube</title>"
            try expectEqual(YouTubeLocalScraper.parseWatchPageDetails(html: doc, expectedVideoID: "first000001").title,
                            valid ? "Coffee" : nil)
            let row = #"{"videoRenderer":{"videoId":"first000001","navigationEndpoint":{"commandMetadata":{"webCommandMetadata":{"url":"\#(path)"}}}}}"#
            let rank = try await rankedShorts([row, otherReel])
            try expectEqual(rank.posts.map(\.postId), valid ? ["other000001"] : [])
            try expectEqual(rank.collectionSucceeded, valid)
        }
    }

    @MainActor static func testFallbackReplay() async throws {
        let a = "<article><a href='/watch?v=first000001'>Coffee #ad</a><a href='/@alice'>A</a></article>"
        let b = "<article><a href='/shorts/first000001'></a>42 views</article>"
        let c = "[Coffee #ad](/watch?v=first000001) [A](/@alice)"
        let d = "[](/shorts/first000001) 42 views"
        try await withCatalog { _, runner in
            for (html, md) in [(a+b,""), (b+a,""), ("",c+"\n"+d), ("",d+"\n"+c)] {
                let posts = discoveries(html: html, markdown: md, links: ["/shorts/other000001"])
                try expectEqual(posts.map(\.rank), [1,2])
                let post = try require(posts.first)
                try expectEqual(post.knownYouTubeShort, true)
                try expectEqual(post.handle.rawValue, "alice")
                try expectEqual(post.caption, "Coffee #ad")
                try expectEqual(post.views, 42)
                let saved = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "fixture",
                    session: .anonymous, now: anchor, runner: runner)
                try expectEqual(saved.issues, [])
            }
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(library.videos.first { $0.postId == "first000001" }?.snapshots?.count, 1)
        }
        let anchors = String(repeating: "<a href='/watch?v=first000001' title='Coffee #ad'></a>", count: 64)
        let shared = discoveries(html: "<article>\(anchors)<a href='/shorts/first000001'></a>42 views</article>")
        try expectEqual(shared.map(\.views), [42])
        try expectEqual(shared.map(\.knownYouTubeShort), [true])
        for links in [["/watch?v=first000001","/shorts/first000001"], ["/shorts/first000001","/watch?v=first000001"]] {
            try expectEqual(discoveries(links: links).map(\.knownYouTubeShort), [true])
            let disputed = a + a.replacingOccurrences(of: "alice", with: "bob")
            try expectEqual(discoveries(html: disputed, markdown: c, links: links).count, 0)
        }
    }

    static func testRejectedDiscovery() async throws {
        let long = #"{"reelItemRenderer":{"videoId":"first000001","lengthText":{"simpleText":"26:04"}}}"#
        let wrong = #"{"shortsLockupViewModel":{"entityId":"first000001","onTap":{"innertubeCommand":{"reelWatchEndpoint":{"videoId":"other000001"}}}}}"#
        let watch = #"{"videoRenderer":{"videoId":"first000001","navigationEndpoint":{"watchEndpoint":{"videoId":"other000001"}}}}"#
        for bad in [long, wrong, watch] {
            for rows in [[bad,otherReel], [bad,reel,otherReel], [reel,bad,otherReel]] {
                let posts = discoveries(html: search(rows) + "<a href='/shorts/first000001'>Coffee</a>",
                                        markdown: "[Tea](/watch?v=first000001)", links: ["/shorts/first000001"])
                try expectEqual(posts.map(\.postId), ["other000001"])
                try expectEqual(posts.map(\.rank), [1])
            }
            let duplicate = try await rankedShorts([reel,bad,otherReel])
            try expect(duplicate.posts.isEmpty && !duplicate.collectionSucceeded, "A disputed earlier rank survived")
            let ranked = try await rankedShorts([bad,otherReel])
            try expect(ranked.posts.isEmpty && !ranked.collectionSucceeded, "Unreliable position was ranked")
        }
    }

    static func testMixedDurations() async throws {
        for time in ["3:01","3:00"] {
            let long = time == "3:01"
            let text = #"{"simpleText":"","runs":[{"text":"\#(time)"}]}"#
            let overlay = #"{"thumbnailOverlayTimeStatusRenderer":{"text":\#(text)}}"#
            let badge = #"{"thumbnailBadgeViewModel":{"text":"\#(time)"}}"#
            let group = #"{"thumbnailOverlayBadgeViewModel":{"thumbnailBadges":[null,\#(badge)]}}"#
            for field in [#""lengthText":\#(text)"#, #""thumbnailOverlays":[null,\#(overlay)]"#,
                          #""contentImage":{"thumbnailViewModel":{"overlays":[null,\#(group)]}}"#] {
                let row = #"{"videoRenderer":{"videoId":"first000001","title":{"simpleText":"Tea #shorts"},\#(field)}}"#
                try expectEqual(discoveries(html: search([row])).map(\.isYouTubeShort), [!long])
                try expectEqual(try await rankedShorts([row,otherReel]).posts.count, long ? 1 : 2)
                let short = #"{"reelItemRenderer":{"videoId":"first000001",\#(field)}}"#
                try expectEqual(try await rankedShorts([short]).collectionSucceeded, !long)
            }
        }
    }

    @MainActor static func testMalformedRank() async throws {
        let tail = (1...100).map { #"{"reelItemRenderer":{"videoId":"short\#(String(format: "%06d", $0))"}}"# }
        let broken = try await rankedShorts([otherReel,"null"] + tail)
        try await withCatalog { store, _ in
            let seed = RankingWindowScrape(posts: discoveries(html: search([reel])), window: .youtubeShorts,
                observedAt: anchor.addingTimeInterval(-60), collectionSucceeded: true)
            func save(_ scrape: RankingWindowScrape) async throws -> SyncWindowReport {
                try await store.syncWindowPosts(scrape, topic: "coffee", window: .youtubeShorts, source: "fixture", session: .anonymous)
            }
            try expectEqual(try await save(seed).saved, 1)
            let report = try await save(broken)
            try expectEqual(report.errors, [])
            try expectEqual(report.prunedCount, 0)
            try expectEqual(report.saved, 1)
            let original = try require(store.library.videos.first { $0.postId == "first000001" })
            try expectEqual(original.membership(forTerm: "coffee", window: .youtubeShorts)?.currentRank, 1)
        }
        try expectEqual(broken.posts.map(\.postId), ["other000001"])
        let emptyObject = try await rankedShorts([otherReel,"{}",reel])
        try expectEqual(emptyObject.posts.map(\.postId), ["other000001"])
        try expect(!emptyObject.collectionSucceeded, "Empty result object completed collection")
        try expect(!broken.collectionSucceeded, "Missing row counted as exhaustion")
        try expectEqual(discoveries(html: search([reel,"null",otherReel])).count, 2)
        try expect(try await rankedShorts(tail + ["null"]).isComplete, "Gap beyond the cutoff changed the window")
    }

    static func testAgreedPagination() async throws {
        let a = nextPage("A"), b = nextPage("B")
        let shelf = #"{"reelShelfRenderer":{"items":[\#(b)]}}"#
        for (rows, advance) in [([a,b],false), ([b,a],false), ([a,nextPage("")],false), ([nextPage("  ")],false),
                                ([a,#"{"continuationItemRenderer":null}"#],false), ([a,a],true), ([shelf,a],true)] {
            let log = RecordingBox<String>()
            let result = try await window(apiKeyScript + search([reel] + rows), continuation: nextResponse, requests: log)
            try expectEqual(await log.snapshot().filter { $0 == "/youtubei/v1/search" }.count, advance ? 1 : 0)
            try expectEqual(result.collectionSucceeded, advance)
            try expectEqual(result.posts.map(\.postId), advance ? ["first000001","other000001"] : ["first000001"])
        }
    }

    static func testFailedSearch() async throws {
        let failed = search([reel]).replacingOccurrences(of: "{\"contents\"", with: "{\"error\":{},\"contents\"")
        try expectEqual(discoveries(html: failed, links: ["/shorts/first000001"]).count, 0)
        let primary = #"<script>ytInitialData={"contents":{"twoColumnSearchResultsRenderer":{"primaryContents":{"error":{},"contents":[\#(reel)]}}}}</script>"#
        try expectEqual(try await window(primary, fallback: search([otherReel])).posts.map(\.postId), ["other000001"])
        let recovered = try await window(failed, fallback: search([otherReel]))
        try expectEqual(recovered.posts.map(\.postId), ["other000001"])
        let errorPage = "{\"error\":{}," + nextResponse.dropFirst()
        let failedAction = nextResponse.replacingOccurrences(of: "\"targetId\"", with: "\"error\":{},\"targetId\"")
        let missingRows = nextResponse.replacingOccurrences(of: "{\"appendContinuationItemsAction\"",
            with: "{\"appendContinuationItemsAction\":{\"targetId\":\"search-feed\"}},{\"appendContinuationItemsAction\"")
        for response in [errorPage, failedAction, missingRows] {
            let partial = try await window(apiKeyScript + search([reel,nextPage("A")]), continuation: response)
            try expectEqual(partial.posts.map(\.postId), ["first000001"])
            try expect(!partial.collectionSucceeded, "Unusable continuation completed a window")
        }
    }


    static func testCompleteRendererText() async throws {
        let broken = #"{"runs":[{"text":"1"},{},{"text":"2 views"}]}"#
        let date = #"{"simpleText":"Unavailable","runs":[{"text":"2 days ago"}]}"#
        let title = #"{"simpleText":"Tea #ad","runs":[{"text":"Tea"},{}]}"#
        let row = #"{"videoRenderer":{"videoId":"first000001","title":\#(title),"publishedTimeText":\#(date),"viewCountText":\#(broken),"shortViewCountText":{"simpleText":"0 views"}}}"#
        let post = try require(discoveries(html: search([row])).first)
        try expectEqual(post.views, 0)
        try expectEqual(post.caption, "Tea #ad")
        try expectEqual(post.publishedAt, anchor.addingTimeInterval(-172800))
        let short = #"{"reelItemRenderer":{"videoId":"first000001","headline":{"simpleText":" ","runs":[{"text":"Tea"},{"text":" #ad"}]},"viewCountText":\#(broken),"lengthText":{"runs":[{"text":"3:"},{},{"text":"01"}]}}}"#
        let ranked = try require(try await rankedShorts([short]).posts.first)
        try expectEqual(ranked.views, nil)
        try expectEqual(ranked.caption, "Tea #ad")
        try expectEqual(ranked.hashtags, ["ad"])
    }

    @MainActor static func testStandaloneShortCount() async throws {
        let player = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","title":"Coffee #ad"}};</script>"#
        for (label, count) in [("42 views",42), ("No views",0)] {
            for extra in ["", #","overlayMetadata":{"primaryText":{"content":"  "}}"#] {
                let row = #"{"shortsLockupViewModel":{"entityId":"first000001","accessibilityText":"\#(label)"\#(extra)}}"#
                let sparse = try require(discoveries(html: search([row])).first)
                try expectEqual(sparse.observedHashtags, nil)
                try expectEqual(sparse.views, count)
                let enriched = try require(try await rankedShorts([row], watch: player).posts.first)
                try expectEqual(enriched.caption, "Coffee #ad")
                try await withCatalog { _, runner in
                    for (i, post) in [enriched,sparse].enumerated() {
                        let report = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "fixture",
                            session: .anonymous, now: anchor.addingTimeInterval(Double(i)), runner: runner)
                        try expectEqual(report.issues, [])
                    }
                    let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
                    try expectEqual(video.title, "Coffee #ad")
                    try expect(video.isLikelyAd, "Sparse count cleared disclosure")
                }
            }
        }
        let caption = #"{"shortsLockupViewModel":{"entityId":"first000001","accessibilityText":"How I got 42 views"}}"#
        try expectEqual(discoveries(html: search([caption])).map(\.caption), ["How I got 42 views"])
    }

    static func testOwnerDestinations() async throws {
        let alice = #"{"navigationEndpoint":{"browseEndpoint":{"canonicalBaseUrl":"/@%41lice/"}}}"#
        let web = #"{"navigationEndpoint":{"commandMetadata":{"webCommandMetadata":{"url":"/@alice"}}}}"#
        let bob = web.replacingOccurrences(of: "alice", with: "bob")
        for (runs, disputed) in [([alice,"{}",web],false), ([web],false), ([alice,bob],true)] {
            for order in [runs,Array(runs.reversed())] {
                let row = #"{"videoRenderer":{"videoId":"first000001","title":{"simpleText":"Tea #shorts"},"ownerText":{"runs":[\#(order.joined(separator: ","))]}}}"#
                let ranked = try await rankedShorts([row])
                try expectEqual(ranked.collectionSucceeded, !disputed)
                for posts in [ranked.posts, discoveries(html: search([row]), links: ["/shorts/first000001"])] {
                    try expectEqual(posts.map(\.handle.rawValue), disputed ? [] : ["alice"])
                }
            }
        }
        try expectEqual(try await rankedShorts([reel]).posts.first?.handle.isPlaceholder, true)
    }

    static func testSearchCancellation() async throws {
        for phase in ["empty","before","discovery","continuation"] {
            let log = RecordingBox<String>()
            let (started, signal) = AsyncStream<Void>.makeStream()
            let (release, resume) = AsyncStream<Void>.makeStream()
            let task = Task {
                defer { signal.finish() }
                let base = try fixtureLoader(search: search([reel]))
                let loader: HTTPDataLoader = { request in
                    let url = try require(request.url)
                    await log.append(url.path)
                    if phase == "discovery" && url.path == "/watch" {
                        signal.finish()
                        for await _ in release {}
                    }
                    if phase == "empty" || url.path == "/youtubei/v1/search" {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                    if url.path == "/results" {
                        let html = phase == "continuation" ? apiKeyScript + search([reel,nextPage("A")]) : "<main>No results found</main>"
                        return (Data(html.utf8), makeHTTPResponse(url: url))
                    }
                    if url.path == "/youtubei/v1/search" { return (Data("{}".utf8), makeHTTPResponse(url: url)) }
                    return try await base(request)
                }
                if phase == "before" { withUnsafeCurrentTask { $0?.cancel() } }
                if phase == "discovery" {
                    _ = try await YouTubeLocalScraper.scrapeTopicVideos(topic: "coffee", localBaseURL: "http://fixture.invalid", httpLoader: loader)
                } else {
                    _ = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: .youtubeShorts,
                        localBaseURL: "http://fixture.invalid", httpLoader: loader)
                }
            }
            if phase == "discovery" {
                for await _ in started {}
                task.cancel()
                resume.finish()
            }
            do {
                try await task.value
                throw TestFailure(description: "Cancelled \(phase) returned success")
            } catch is CancellationError {}
            let paths = await log.snapshot()
            switch phase {
            case "before": try expectEqual(paths, [])
            case "empty": try expectEqual(paths, ["/results"])
            case "discovery": try expectEqual(paths, ["/v2/scrape","/watch"])
            default: try expectEqual(paths.last, "/youtubei/v1/search")
            }
        }
    }

    static func testPrimaryAgreement() async throws {
        let first = search([reel]), other = search([otherReel])
        let config = #"<script>var ytInitialData={"header":{}};</script>"#
        let same = first.replacingOccurrences(of: "{\"contents\"", with: "{\"tracking\":\"different\",\"contents\"")
        try expectEqual(discoveries(html: config, links: ["/shorts/first000001"]).map(\.postId), ["first000001"])
        for page in [first + other, other + first, first + "<script>ytInitialData=null</script>"] {
            try expectEqual(discoveries(html: page, links: ["/shorts/first000001"]).count, 0)
            do {
                _ = try await window(page)
                throw TestFailure(description: "Disputed primary results accepted")
            } catch FirecrawlError.invalidResponse {}
            try expectEqual(try await window(page, fallback: other).posts.map(\.postId), ["other000001"])
        }
        for page in [first + same, config + first, first + config] {
            try expectEqual(discoveries(html: page).map(\.postId), ["first000001"])
            try expectEqual(try await window(page).posts.map(\.postId), ["first000001"])
        }
    }
}
