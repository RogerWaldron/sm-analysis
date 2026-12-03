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
