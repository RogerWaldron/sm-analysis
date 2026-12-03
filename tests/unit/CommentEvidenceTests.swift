import Foundation

private func comments(_ html: String, _ platform: Platform = .tiktok, markdown: String = "") -> [ScrapedCommentItem] {
    CommentMiner.parseComments(from: .init(markdown: markdown, html: html, links: []), platform: platform, postID: "123")
}

private let rendered = "<p data-e2e='comment-level-1'>Please add offline mode</p>"
private let ttQuote = #"{"comments":[{"text":"Please add offline mode"}]}"#
private let ytQuote = #"{"commentRenderer":{"contentText":{"simpleText":"Please add offline mode"}}}"#

private func initial(_ json: String) -> String { "<script>var ytInitialData=" + json + ";</script>" }

@MainActor private func seedCommentPost(_ platform: Platform, runner: @escaping CLICommandRunner) async throws -> Video {
    let post = NichePost(rank: 1, platform: platform, postId: "123", handle: CreatorHandle("alice"),
        session: .anonymous, caption: "Coffee", postUrl: "", thumbnailUrl: nil, publishedAt: nil, hashtags: [],
        views: 1, likes: nil, comments: nil, shares: nil)
    _ = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "fixture", session: .anonymous, runner: runner)
    return try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.platform == platform })
}

extension CatalogTests {
    static func testCommentEndpointAgreement() throws {
        let web = #""commandMetadata":{"webCommandMetadata":{"url":"/shorts/123"}}"#
        let watch = #""watchEndpoint":{"videoId":"123"}"#
        for (endpoint, count) in [
            ("{" + watch + "," + web.replacingOccurrences(of: "123", with: "456") + "}", 0),
            ("null", 0), ("false", 0), ("{}", 0), ("{" + web + "}", 1), ("{" + watch + "," + web + "}", 1)
        ] {
            let root = #"{"currentVideoEndpoint":\#(endpoint),"contents":\#(ytQuote)}"#
            try expectEqual(comments(initial(root), .youtube).count, count, endpoint)
        }
    }

    @MainActor static func testCommentDocumentLocations() async throws {
        try await withCatalog { store, runner in
            for platform in Platform.allCases {
                let video = try await seedCommentPost(platform, runner: runner)
                let body = platform == .tiktok ? rendered : initial(ytQuote)
                let route = platform == .tiktok ? "/@renamed/photo/123/" : "/watch?list=ab&amp;v=123"
                let good = "<link rel='alternate CANONICAL' href='\(route)'>"
                let bad = "<meta property='OG:URL' content='\(route.replacingOccurrences(of: "123", with: "456"))'>"
                for head in [bad, good + bad, bad + good, "<link rel='canonical'>"] {
                    let report = await DashboardCommentBatch(videos: [video]).collect(localBaseURL: "http://fixture.invalid",
                        authHeader: nil, httpLoader: try fixtureLoader(search: head + body), save: store.saveVideoComments)
                    try expectEqual(report.failures.count, 0)
                    try expectEqual(report.savedPosts, 0, head)
                    let fresh = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.platform == platform })
                    try expectEqual(fresh.usableComments.count, 0)
                }
                try expectEqual(comments(good + "<template>" + bad + "</template><body>" + bad + body, platform).count, 1)
                let direct = platform == .tiktok ? #"<script>{"aweme_id":"123","comments":[{"text":"Keep this quote"}]}</script>"#
                    : initial(#"{"videoId":"123","contents":\#(ytQuote)}"#)
                try expectEqual(comments(bad + direct, platform).count, 1)
            }
        }
    }

    @MainActor static func testDuplicateCommentEvidence() async throws {
        let sparse = #"{"cid":"one","text":"Please add offline mode"}"#
        let measured = #"{"cid":"one","text":"Please  add offline mode","user":{"uniqueId":"viewer"},"digg_count":0}"#
        let other = #"{"cid":"one","text":"Different wording","user":{"uniqueId":"other"},"digg_count":9}"#
        let conflict = other.replacingOccurrences(of: "Different wording", with: "Please add offline mode")
        let rest = (2...32).map { #"{"cid":"\#($0)","text":"Another real quote"}"# }
        func read(_ rows: [String]) -> [ScrapedCommentItem] {
            comments(#"{"comments":[\#(rows.joined(separator: ","))]}"#)
        }
        for pair in [[sparse, measured], [measured, sparse]] {
            let items = read([pair[0]] + rest + [other, pair[1]])
            try expectEqual(items.compactMap(\.commentID), ["one"] + (2...30).map(String.init))
            let first = try require(items.first)
            try expectEqual(first.text, "Please add offline mode")
            try expectEqual(first.author, "viewer")
            try expectEqual(first.likes, 0)
        }
        let anonymous = comments(#"{"comments":[{"text":"Another real quote"},{"text":"Another real quote","digg_count":4}]}"#)
        try expectEqual(anonymous.map(\.likes), [4])
        try await withCatalog { store, runner in
            let video = try await seedCommentPost(.tiktok, runner: runner)
            _ = try await store.saveVideoComments(video, comments: read([measured]))
            for rows in [[measured, conflict, measured], [conflict, measured]] {
                let disputed = read(rows)
                try expectEqual(disputed.map(\.author), [nil])
                try expectEqual(disputed.map(\.likes), [nil])
                _ = try await store.saveVideoComments(video, comments: disputed)
            }
            let saved = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.usableComments.first)
            try expectEqual(saved.author, "viewer")
            try expectEqual(saved.likes, 0)
        }
    }

    static func testCommentEnvelopeStatus() throws {
        let good = #"{"statusCode":"0","comments":[{"text":"Keep the valid sibling"}]}"#
        for failure in [#""status_code":1"#, #""statusCode":false"#, #""statusCode":0,"status_code":null"#] {
            let failed = #"{\#(failure),"body":\#(ttQuote)}"#
            let child = #"{"comments":[{\#(failure),"text":"Ignore failed comment","replies":[{"text":"Ignore failed reply"}]}]}"#
            let html = rendered + "<script>[\(failed),\(child),\(good)]</script>"
            try expectEqual(comments(html).map(\.text), ["Keep the valid sibling"], failure)
        }
    }

    static func testCommentDetailOwnership() throws {
        let tree = #""comments":[{"text":"Please add offline mode","replies":[{"text":"A nested reply"}]}]"#
        for detail in [#""itemInfo":{"itemStruct":{"id":"456"}}"#, #""aweme_detail":{"id":456}"#,
                       #""__DEFAULT_SCOPE__":{"webapp.video-detail":{"itemInfo":{"itemStruct":{"id":"456"}}}}"#] {
            try expectEqual(comments("{\(detail),\(tree)}").count, 0, detail)
            let match = detail.replacingOccurrences(of: "456", with: "123")
            try expectEqual(comments("{\(match),\(tree)}").count, 2)
            try expectEqual(comments("{\(match),\"aweme_id\":\"456\",\(tree)}").count, 0)
        }
        let list = #"{"itemList":[{"id":"456",\#(tree)},{"id":"123",\#(tree)}]}"#
        try expectEqual(comments(list).map(\.text), ["Please add offline mode", "A nested reply"])
        for detail in [#"{"id":"123","aweme_id":"456"}"#, #"{"id":"123","statusCode":1}"#, "null"] {
            try expectEqual(comments(#"{"aweme_detail":\#(detail),\#(tree)}"#).count, 0)
        }
        let reply = #"{"aweme_id":"456","replies":[{"aweme_id":"123","text":"Contradictory reply"}]}"#
        try expectEqual(comments(#"{"comments":[\#(reply)]}"#).count, 0)
    }

    @MainActor static func testCommentAuthorEvidence() async throws {
        let tt = #"{"comments":[{"text":"Same customer quote","user":{"unique_id":" ","uniqueId":" viewer "}},{"text":"Same customer quote","user":{"uniqueId":"","nickname":"Someone else"}}]}"#
        try expectEqual(comments(tt).map(\.author), ["viewer", "Someone else"])
        func read(_ author: String) -> [ScrapedCommentItem] {
            comments(#"{"commentRenderer":{"commentId":"one","authorText":{\#(author)},"contentText":{"simpleText":"Keep this quote"}}}"#, .youtube)
        }
        let named = read(#""simpleText":" ","runs":[{"text":"@view"},{"text":"er"}]"#)
        try expectEqual(named.map(\.author), ["@viewer"])
        let blank = read(#""simpleText":" ","runs":[{"text":"wrong"},{}]"#)
        try expectEqual(blank.map(\.author), [nil])
        try await withCatalog { store, runner in
            let video = try await seedCommentPost(.youtube, runner: runner)
            for items in [named, blank] { _ = try await store.saveVideoComments(video, comments: items) }
            let fresh = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(fresh.videos.first?.usableComments.first?.author, "@viewer")
        }
    }

    static func testCommentJSONFallback() throws {
        for (platform, json) in [(Platform.tiktok, ttQuote), (.youtube, ytQuote)] {
            try expectEqual(comments(" \n", platform, markdown: " [\(json)] ").map(\.text), ["Please add offline mode"])
            try expectEqual(comments("", platform, markdown: "Example " + json).count, 0)
            try expectEqual(comments("<body>Empty</body>", platform, markdown: json).count, 0)
        }
    }

    static func testNestedRenderedComments() throws {
        for tag in ["div", "span"] {
            let reply = "<\(tag) data-e2e='comment-level-2'>Please<br>keep replies separate</\(tag)>"
            let parent = "<div data-e2e='comment-level-1'><div>Parent quote</div>" + reply + " continues"
            try expectEqual(comments(parent + "</div>").map(\.text), ["Parent quote continues", "Please keep replies separate"])
            try expectEqual(comments(parent).map(\.text), ["Please keep replies separate"])
            try expectEqual(comments(parent + "</div>" + ttQuote).count, 3)
        }
    }

    static func testCommentDocumentAgreement() throws {
        let foreign = initial(#"{"currentVideoEndpoint":{"watchEndpoint":{"videoId":"456"}}}"#)
        let player = #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"456"}};</script>"#
        let bound = initial(#"{"videoId":"123","commentRenderer":{"contentText":{"simpleText":"Keep this quote"}}}"#)
        for other in [foreign, player] {
            for html in [other + initial(ytQuote) + bound, bound + initial(ytQuote) + other] {
                try expectEqual(comments(html, .youtube).map(\.text), ["Keep this quote"])
            }
        }
        let detail = #"<script>{"itemInfo":{"itemStruct":{"id":"456"}}}</script>"#
        for html in [detail + rendered, rendered + detail] { try expectEqual(comments(html).count, 0) }
        let recommendations = #"<script>{"itemList":[{"id":"456","video":{}}]}</script>"#
        try expectEqual(comments(recommendations + rendered).count, 1)
        let inert = player.replacingOccurrences(of: "<script>", with: "<script type='text/plain'>")
        try expectEqual(comments(inert + initial(ytQuote), .youtube).count, 1)
        let assigned = initial(#"{"commentRenderer":{"commentId":"one","contentText":{"simpleText":"Assigned quote"}}}"#)
        let plain = #"<script type="application/json">{"commentRenderer":{"commentId":"one","contentText":{"simpleText":"Plain quote"}}}</script>"#
        try expectEqual(comments(assigned + plain, .youtube).map(\.text), ["Plain quote"])
    }
}
