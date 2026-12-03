import Foundation

private let videoID = "first000001"
private let otherID = "other000001"
private let instant = Date(timeIntervalSince1970: 1_800_000_000)
private let bareCard = #"{"videoRenderer":{"videoId":"first000001"}}"#
private let aliceCard = "<article><a href='/watch?v=first000001'>Coffee</a><a href='/@alice'>Alice</a></article>"

private func player(_ fields: String = "", micro: String = "", id: String = videoID) -> String {
    #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"\#(id)"\#(fields)},"microformat":{"playerMicroformatRenderer":{\#(micro)}}};</script>"#
}

private func details(_ html: String) -> YouTubeVideoDetails {
    YouTubeLocalScraper.parseWatchPageDetails(html: html, expectedVideoID: videoID)
}

private func discover(_ watch: String, page: String = aliceCard, requests: RecordingBox<String> = .init()) async throws -> NichePost {
    let load = try fixtureLoader(search: page, watch: watch)
    let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: "coffee", localBaseURL: "http://fixture.invalid", now: instant) { request in
        await requests.append(try require(request.url).path)
        return try await load(request)
    }
    return try require(posts.first)
}

private func ranked(_ rows: [String], _ watch: String, window: RankingWindow = .youtubeShorts, at: Date = instant) async throws -> RankingWindowScrape {
    let page = #"<script>var ytInitialData={"contents":[\#(rows.joined(separator: ","))]};</script>"#
    return try await YouTubeLocalScraper.scrapeWindowVideos(topic: "coffee", window: window, localBaseURL: "http://fixture.invalid",
        now: at, httpLoader: fixtureLoader(search: page, watch: watch))
}

private func actions(_ rows: [String], endpoint: String? = nil) -> String {
    let primary = rows.map { #"{"videoPrimaryInfoRenderer":{"videoActions":{\#($0)}}}"# }.joined(separator: ",")
    let identity = endpoint.map { #""currentVideoEndpoint":{\#($0)},"# } ?? ""
    return #"<script>var ytInitialData={\#(identity)"contents":{"twoColumnWatchNextResults":{"results":{"results":{"contents":[\#(primary)]}}}}};</script>"#
}

extension CatalogTests {
    @MainActor static func testOwnerOnlyDispute() async throws {
        let bob = player(micro: #""ownerProfileUrl":"https://www.youtube.com/@bob""#)
        let carol = player(micro: #""ownerProfileUrl":"https://www.youtube.com/@carol""#)
        for pair in [bob + carol, carol + bob] {
            let disputed = try await discover(pair)
            try expect(disputed.handle.isPlaceholder, "An owner-only dispute admitted Alice")
            try expectEqual(try await discover(pair + player(#","viewCount":42"#)).handle, disputed.handle)
            let requests = RecordingBox<String>()
            let unknown = try await discover(pair, page: "<a href='/watch?v=first000001'>Coffee</a>", requests: requests)
            try expect(unknown.handle.isPlaceholder, "Conflict restored an owner")
            try expect(!(await requests.snapshot()).contains("/oembed"), "Conflict triggered fallback")
            try await withCatalog { _, runner in
                let resolved = try await discover(bob, page: "<a href='/watch?v=first000001'>Coffee</a>")
                for (index, post) in [disputed, resolved].enumerated() {
                    let report = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "fixture", session: .anonymous,
                        now: instant.addingTimeInterval(Double(index)), runner: runner)
                    try expectEqual(report.issues, [])
                    try expectEqual(report.saved, 1)
                }
                try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.handle.canonical, "bob")
            }
        }
    }

    static func testWatchActionIdentity() throws {
        let count = [#""likeCount":777"#]
        let match = #""watchEndpoint":{"videoId":"first000001"}"#
        let foreign = #""reelWatchEndpoint":{"videoId":"other000001"}"#
        let web = #""commandMetadata":{"webCommandMetadata":{"url":"/shorts/other000001"}}"#
        for endpoint in [foreign, match + "," + foreign, web, match + "," + web, #""watchEndpoint":{}"#, #""reelWatchEndpoint":null"#] {
            let doc = "<title>Other</title>" + player() + actions(count, endpoint: endpoint)
            try expectEqual(details(doc).likes, nil, endpoint)
            try expectEqual(details(doc).title, nil, endpoint)
        }
        let legacy = actions(count)
        try expectEqual(details(player() + legacy).likes, 777)
        for conflict in ["<link rel='canonical' href='/watch?v=other000001'>", player(id: otherID), actions([], endpoint: foreign)] {
            try expectEqual(details(conflict + player() + legacy).likes, nil)
            let bound = actions([#""likeCount":0"#], endpoint: match)
            try expectEqual(details(conflict + player() + legacy + bound).likes, 0)
        }
        try expectEqual(details(player() + actions(count, endpoint: #""reelWatchEndpoint":{"videoId":"first000001"}"#)).likes, 777)
        try expectEqual(details(player(#","likeCount":9"#) + legacy).likes, 9)
    }

    static func testPrimaryActionAgreement() throws {
        let a = #""likeCount":7"#, b = #""likeCount":9"#
        let label = #""accessibilityLabel":"Like this video along with 33 other people""#
        for pair in [[a,b], [b,a]] {
            for doc in [actions(pair), actions(pair) + actions([a]), actions([pair[0]]) + actions([pair[1]])] {
                try expectEqual(details(player() + doc).likes, nil)
            }
            try expectEqual(details(player() + actions(["", pair[0], pair[0]])).likes, pair[0] == a ? 7 : 9)
        }
        for doc in [actions([label, a]), actions([a]) + actions([label]), actions([label]) + actions([a])] {
            try expectEqual(details(player() + doc).likes, 7)
        }
    }

    static func testAccessibleLikes() throws {
        func count(_ text: String) -> Int? {
            details(player() + actions([#""accessibilityLabel":"\#(text)""#])).likes
        }
        for token in ["1,2", "1,,234", ",123", "123,", "1,2345", "1234,567", "9.5", "-7", "9223372036854775808"] {
            try expectEqual(count("Like this video along with \(token) other people"), nil, token)
        }
        try expectEqual(count("Like this video along with 3 otherwise"), nil)
        try expectEqual(count("Like this video along with 3 other people. Like this video along with 4 other people"), nil)
        for (token, expected) in [("0", 0), ("1,234,567", 1234567), ("12345", 12345), (String(Int.max), Int.max)] {
            try expectEqual(count("Like this video along with \(token) other people"), expected)
        }
    }

    static func testDocumentTitles() async throws {
        func meta(_ value: String) -> String { "<meta name='title' content='\(value)'>" }
        for render in [meta, { "<title>\($0) - YouTube</title>" }] {
            let a = render("Coffee"), b = render("Coffee #shorts")
            for doc in [a + b, b + a] {
                try expectEqual(details(doc).title, nil)
                let scrape = try await ranked([bareCard], doc)
                try expectEqual(scrape.posts.count, 0)
                try expect(!scrape.collectionSucceeded, "Ambiguous title certified the Shorts ranking")
                try expectEqual(details(doc + player(#","title":"Primary""#)).title, "Primary")
            }
            let title = try require(details(render("Cafe\u{301}") + render("Café")).title)
            try expectEqual(Array(title.utf8), Array("Café".utf8))
        }
        try expectEqual(details("<title>Tea</title>" + meta("Coffee")).title, "Coffee")
        let sameFormat = meta("Tea #shorts") + meta("Coffee #shorts")
        try expectEqual(try await ranked([bareCard], sameFormat).posts.map(\.postId), [videoID])
    }

    static func testTitleSuffix() throws {
        for (raw, expected) in [("Coffee - YouTube Studio - YouTube", "Coffee - YouTube Studio"),
                                ("Tea - YouTube - YouTube  ", "Tea - YouTube"), ("Tea - YouTuber", "Tea - YouTuber"),
                                ("Tea &amp; Coffee - YouTube", "Tea & Coffee")] {
            try expectEqual(details("<title>\(raw)</title>").title, expected)
        }
    }

    static func testPlayerDates() throws {
        func date(_ raw: String) -> Date? { details(player(micro: #""publishDate":"\#(raw)""#)).publishedAt }
        for raw in ["2026-02-30", "2025-02-29", "2024-04-31", "2026-02-27junk", "2026-02-27T25:17:00Z",
                    "2026-02-27T01:00:00Zjunk", "2026-02-27T01:00", "2026-02-27T01:60:00Z",
                    "2026-02-27T01:00:00+24:00", "2026-02-27T01:00:00+01:60", "2026-02-27T01:00:00.Z"] {
            try expectEqual(date(raw), nil, raw)
        }
        let leap = Date(timeIntervalSince1970: 1_709_164_800)
        try expectEqual(date(" 2024-02-29 "), leap)
        for raw in ["2024-02-29T00:00:00.250Z", "2024-02-28T16:00:00.250-08:00", "2024-02-29T05:30:00.250+0530"] {
            try expectEqual(date(raw), leap.addingTimeInterval(0.25), raw)
        }
    }

    static func testPlayerDatePrecedence() throws {
        let published = #""publishDate":"2027-01-15T08:00:00Z""#
        let uploaded = #""uploadDate":"2027-01-14T08:00:00Z""#
        for raw in [#""""#, "null", "42", #""2027-02-30""#] {
            try expectEqual(details(player(micro: "\"publishDate\":" + raw + "," + uploaded)).publishedAt, instant.addingTimeInterval(-86400))
        }
        let a = player(micro: published), b = player(micro: uploaded)
        for doc in [a+b, b+a, player(micro: published + "," + uploaded)] {
            try expectEqual(details(doc).publishedAt, instant)
        }
        try expectEqual(details(a + player(micro: #""publishDate":"2027-01-12""#) + b).publishedAt, nil)
    }

    @MainActor static func testPlayerCutoff() async throws {
        let future = player(micro: #""publishDate":"2027-01-15T08:00:01Z""#)
        let current = player(micro: #""publishDate":"2027-01-15T08:00:00Z""#)
        let row = #"{"videoRenderer":{"videoId":"first000001","publishedTimeText":{"simpleText":"1 day ago"}}}"#
        let page = #"<script>var ytInitialData={"contents":[\#(row)]};</script>"#
        for (watch, expected) in [(future, instant.addingTimeInterval(-86400)), (current + future, instant), (future + current, instant)] {
            try expectEqual(try await discover(watch, page: page).publishedAt, expected)
            try expectEqual(try await ranked([row], watch, window: .youtubeLong).posts.first?.publishedAt, expected)
        }
        try await withCatalog { _, runner in
            let seed = try await discover("", page: page)
            _ = try await CatalogClient.recordChecks(posts: [seed], topic: "coffee", source: "fixture", session: .anonymous,
                                                     now: instant.addingTimeInterval(-60), runner: runner)
            let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            for (watch, saved) in [(future, 0), (current, 1)] {
                let store = CatalogStore(cliRunner: runner, httpLoader: try fixtureLoader(search: "", watch: watch),
                                         defaults: defaults, now: { instant })
                try await store.reload()
                let result = try await store.enrichVideoStats(videos: store.library.videos, topic: "coffee")
                try expectEqual(result.videosUpdated, saved)
                let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
                try expectEqual(video.observationCount, 1 + saved)
                try expectEqual(video.publishedAt, instant.timeIntervalSince1970 - (saved == 0 ? 86400 : 0))
            }
        }
    }

    @MainActor static func testMicroformatRanking() async throws {
        let reel = #"{"reelItemRenderer":{"videoId":"first000001"}}"#
        let long = player(micro: #""lengthSeconds":"181""#)
        let short = player(micro: #""lengthSeconds":180"#)
        for window in [RankingWindow.youtubeShorts, .youtubeLong] {
            for watch in [long, short + long, player(#","lengthSeconds":180"#, micro: #""lengthSeconds":181"#)] {
                let scrape = try await ranked([reel], watch, window: window)
                try expectEqual(scrape.posts.count, 0)
                try expect(!scrape.collectionSucceeded, "Contradictory reel completed a window")
            }
        }
        for watch in [short, player(micro: #""lengthSeconds":true"#), player(micro: #""lengthSeconds":181"#, id: otherID)] {
            try expectEqual(try await ranked([reel], watch).posts.map(\.postId), [videoID])
        }
        try expectEqual(try await ranked([bareCard], long, window: .youtubeLong).posts.first?.knownYouTubeShort, false)
        let rows = (1...100).map { #"{"reelItemRenderer":{"videoId":"short\#($0)aaaa"}}"# }
        try await withCatalog { store, runner in
            let seed = try await ranked(rows, "", at: instant.addingTimeInterval(-1))
            try expect(seed.isComplete, "Expected a full incumbent window")
            let initial = try await store.syncWindowPosts(seed, topic: "coffee", window: .youtubeShorts, source: "fixture", session: .anonymous)
            try expectEqual(initial.saved, 100)
            let disputed = try await ranked([reel] + rows, long)
            try expect(!disputed.isComplete, "Disputed rank authorized removal")
            let report = try await store.syncWindowPosts(disputed, topic: "coffee", window: .youtubeShorts, source: "fixture", session: .anonymous)
            try expectEqual(report.errors, [])
            try expectEqual(report.prunedCount, 0)
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(Set(library.videos.map(\.postId)), Set(seed.posts.map(\.postId)))
        }
    }

    static func testPlayerProfiles() async throws {
        let page = "<a href='/watch?v=first000001'>Coffee</a>"
        for path in ["/@B%6Fb/?tab=1", "https://m.youtube.com/@Bob"] {
            let watch = player(micro: #""ownerProfileUrl":"\#(path)""#)
            let requests = RecordingBox<String>()
            try expectEqual(try await discover(watch, page: page, requests: requests).handle.canonical, "bob")
            try expect(!(await requests.snapshot()).contains("/oembed"), "Known owner triggered fallback")
            try expect(try await discover(watch).handle.isPlaceholder, "Contradictory card won")
        }
        for path in ["//example.org/@bob", "/@bob/videos", "/channel/opaque"] {
            let requests = RecordingBox<String>()
            let post = try await discover(player(micro: #""ownerProfileUrl":"\#(path)""#), page: page, requests: requests)
            try expect(post.handle.isPlaceholder, path)
            try expectEqual((await requests.snapshot()).filter { $0 == "/oembed" }.count, 1)
        }
    }

    static func testStandaloneIdentity() throws {
        let body = #"{"videoDetails":{"viewCount":42,"likeCount":7},"microformat":{"playerMicroformatRenderer":{"publishDate":"2024-02-29","ownerProfileUrl":"https://www.youtube.com/@bob"}}}"#
        let other = "<meta property='og:url' content='/watch?v=other000001'>"
        let own = "<meta property='og:url' content='/shorts/first000001'>"
        for doc in [body, "<script>" + body + "</script>"] {
            for prefix in [other, own + other, other + own] {
                try expect(!details(prefix + doc).hasAnyValue, "Unbound foreign evidence survived")
            }
            for prefix in ["", own] {
                let result = details(prefix + doc)
                try expectEqual(result.views, 42)
                try expectEqual(result.likes, 7)
                try expectEqual(result.handle?.canonical, "bob")
                try expect(result.publishedAt != nil, "Lost legacy date")
            }
            let bound = doc.replacingOccurrences(of: #""viewCount""#, with: #""videoId":"first000001","viewCount""#)
            try expectEqual(details(other + bound).views, 42)
        }
    }
}
