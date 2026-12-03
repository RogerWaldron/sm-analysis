import Foundation
import Synchronization

// Older runner fixtures exercise receipts and do not vary observation time.
extension BatchTopicCollection {
    init(posts: [NichePost]) {
        self.init(posts: posts, observedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }
}

extension CatalogTests {
    private static let batchBase = "http://fixture.invalid"
    private static let tikTokBatchPage = #"<script type="application/json">{"itemList":[{"id":"10000000001","author":{"uniqueId":"maker"},"video":{"duration":10},"stats":{"playCount":42}}]}</script>"#
    private static let youtubeBatchPage = #"<script>var ytInitialData={"contents":[{"videoRenderer":{"videoId":"first000001","title":{"simpleText":"Tea"},"viewCountText":{"simpleText":"30 views"},"publishedTimeText":{"simpleText":"1 day ago"}}}]};</script>"#

    private static func scrapedTarget(_ request: URLRequest) throws -> URL {
        let fields = try JSONSerialization.jsonObject(with: try require(request.httpBody)) as? [String: Any]
        return try require((fields?["url"] as? String).flatMap(URL.init(string:)))
    }

    private static func rendered(_ html: String, metadata: [String: Any] = [:]) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["data": ["html": html, "metadata": metadata]])
    }

    @MainActor static func testBatchObservationInstants() async throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = Mutex(start)
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await withCatalog { _, sqlite in
            let store = CatalogStore(cliRunner: sqlite, httpLoader: { request in
                let url = try require(request.url)
                guard url.path == "/v2/scrape" else { return (Data(), makeHTTPResponse(url: url, status: 404)) }
                let target = try scrapedTarget(request)
                var html = "<p>No results found</p>"
                if target.host == "www.youtube.com" {
                    clock.withLock { $0 = $0.addingTimeInterval(90) }
                    html = youtubeBatchPage
                } else if target.path == "/search" {
                    clock.withLock { $0 = start.addingTimeInterval(60) }
                    html = tikTokBatchPage
                }
                return (try rendered(html), makeHTTPResponse(url: url))
            }, defaults: defaults, now: { clock.withLock { $0 } })
            _ = try await sqlite(["set-topic-state", "tea", "--state", "saved"])
            try await store.reload()
            await store.runQuietBackgroundRefresh(baseURL: batchBase)
            try expectEqual(store.error, nil)
            let snapshot = try await CatalogClient.fetchLibrary(runner: sqlite)
            try expectEqual(snapshot.videos.first { $0.platform == .tiktok }?.checkedAt, start.timeIntervalSince1970)
            let youtube = try require(snapshot.videos.first { $0.platform == .youtube })
            let ytStart = start.timeIntervalSince1970 + 60
            try expectEqual(youtube.checkedAt, ytStart)
            try expectEqual(youtube.publishedAt, ytStart - 86_400)
            try expectEqual(store.lastBatchRefresh?.timeIntervalSince1970, ytStart + 90)

            let deps = store.batchRefreshDependencies(snapshot: snapshot, baseURL: batchBase)
            let pending = try await deps.scrapeYouTube("tea", batchBase, .anonymous)
            let original = try require(pending.posts.first)
            let later = BatchTopicCollection(posts: [original.updating(views: 70)], observedAt: pending.observedAt.addingTimeInterval(20))
            _ = try await deps.importPosts(later, "tea", "newer measurement", .anonymous)
            for _ in 0..<2 {
                _ = try await deps.importPosts(pending, "tea", "manual refresh", .anonymous)
                clock.withLock { $0 = $0.addingTimeInterval(10) }
            }
            let readback = try require(try await CatalogClient.fetchLibrary(runner: sqlite).videos.first { $0.platform == .youtube })
            try expectEqual(readback.views, 70)
            let history = try require(readback.snapshots)
            try expectEqual(history.map(\.checkedAt), [ytStart, ytStart + 90, ytStart + 110])
            try expectEqual(history.map(\.views), [30, 30, 70])

            clock.withLock { $0 = Date(timeIntervalSince1970: .infinity) }
            do {
                _ = try await deps.scrapeTikTok("tea", batchBase, .anonymous)
                throw TestFailure(description: "Invalid observation time entered a TikTok search")
            } catch FirecrawlError.invalidResponse { }
        }
    }

    static func testYouTubeBatchResponseIdentity() async throws {
        let requested = "https://www.youtube.com/results?search_query=tea"
        let equivalent = "https://m.youtube.com:443/results?hl=en&search_query=tea"
        for (location, accepted) in [(equivalent, true), (requested + "&sp=other", false),
            (requested + "&search_query=tea", false), (requested.replacingOccurrences(of: "tea", with: "coffee"), false),
            ("https://example.invalid/results?search_query=tea", false), ("?", false)] {
            let data = try rendered("<p>No results found</p>", metadata: ["url": location, "sourceURL": requested])
            do {
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: "tea", localBaseURL: batchBase) { request in
                    (data, makeHTTPResponse(url: try require(request.url)))
                }
                try expect(accepted && posts.isEmpty, "Unexpected unranked admission for \(location)")
            } catch FirecrawlError.invalidResponse { try expect(!accepted, location) }
        }
        let loader: HTTPDataLoader = { request in
            let url = try require(request.url), target = try scrapedTarget(request)
            try expect(target.absoluteString.contains("C%2B%2B%20tea"), target.absoluteString)
            let reported = target.absoluteString.replacingOccurrences(of: "%20", with: "+")
            return (try rendered("<p>No results found</p>", metadata: ["url":reported]), makeHTTPResponse(url: url))
        }
        let youtube = try await YouTubeLocalScraper.scrapeTopicVideos(topic: "C++ tea", localBaseURL: batchBase, httpLoader: loader)
        try expect(youtube.isEmpty, "Expected the submitted YouTube search")
        let tiktok = try await FirecrawlLocalScraper.scrapeTopicVideosResult(topic: "C++ tea", targetCount: 1,
            includeRelated: false, localBaseURL: batchBase, httpLoader: loader)
        try expect(tiktok.confirmedEmptyRanking, "Expected the submitted TikTok search")
        for (location, status, contentRange, needsFallback) in [
            (requested + "&sp=EgIQAQ==", 203, false, false), (requested, 200, false, true),
            (requested + "&sp=EgIQAQ==", 206, false, true), (requested + "&sp=EgIQAQ==", 200, true, true)] {
            let fallbacks = RecordingBox<String>()
            let result = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "tea", window: .youtubeLong,
                localBaseURL: batchBase) { request in
                let url = try require(request.url)
                if url.path == "/results" {
                    let response = try require(HTTPURLResponse(url: try require(URL(string: location)), statusCode: status,
                        httpVersion: nil, headerFields: contentRange ? ["Content-Range":"bytes 0-19/100"] : nil))
                    return (Data(youtubeBatchPage.utf8), response)
                }
                if url.path == "/v2/scrape" {
                    let target = try scrapedTarget(request)
                    await fallbacks.append(target.path)
                    return (try rendered("<p>No results found</p>", metadata: ["url": target.absoluteString]), makeHTTPResponse(url: url))
                }
                return (Data(), makeHTTPResponse(url: url, status: 404))
            }
            try expectEqual(await fallbacks.snapshot(), needsFallback ? ["/results"] : [])
            try expectEqual(result.posts.map(\.postId), needsFallback ? [] : ["first000001"])
        }

        let directRequests = RecordingBox<String>()
        let empty = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "tea", window: .youtubeLong,
            localBaseURL: batchBase) { request in
            let url = try require(request.url)
            await directRequests.append(url.path)
            guard url.path == "/results" else { throw URLError(.cannotConnectToHost) }
            return (Data("<main>No results found</main>".utf8), makeHTTPResponse(url: url))
        }
        try expect(empty.collectionSucceeded && empty.posts.isEmpty, "A complete direct empty search should finish")
        try expectEqual(await directRequests.snapshot(), ["/results"])
        let initial = #"<script>"INNERTUBE_API_KEY":"key";var ytInitialData={"contents":[{"reelItemRenderer":{"videoId":"first000001"}},{"continuationItemRenderer":{"continuationEndpoint":{"continuationCommand":{"token":"NEXT"}}}}]};</script>"#
        let next = #"{"onResponseReceivedCommands":[{"appendContinuationItemsAction":{"targetId":"search-feed","continuationItems":[{"reelItemRenderer":{"videoId":"other000001"}}]}}]}"#
        for (status, redirected, accepted) in [(200, false, true), (206, false, false), (200, true, false)] {
            let result = try await YouTubeLocalScraper.scrapeWindowVideos(topic: "tea", window: .youtubeShorts,
                localBaseURL: batchBase) { request in
                let url = try require(request.url)
                if url.path == "/results" { return (Data(initial.utf8), makeHTTPResponse(url: url)) }
                if url.path == "/youtubei/v1/search" {
                    let final = redirected ? try require(URL(string: "https://www.youtube.com/youtubei/v1/browse?key=key")) : url
                    return (Data(next.utf8), makeHTTPResponse(url: final, status: status))
                }
                return (Data(), makeHTTPResponse(url: url, status: 404))
            }
            try expectEqual(result.collectionSucceeded, accepted)
            try expectEqual(result.posts.map(\.postId), accepted ? ["first000001","other000001"] : ["first000001"])
        }
    }

    @MainActor static func testBatchEmptySearchEvidence() async throws {
        let notice = #"{"messageRenderer":{"text":{"runs":[{"text":"No results found"}]}}}"#
        let primary = #"<script>var ytInitialData={"contents":[\#(notice)]};</script>"#
        let sidebar = #"<script>var ytInitialData={"contents":{"twoColumnSearchResultsRenderer":{"primaryContents":{"error":"unavailable"},"secondaryContents":\#(notice)}}};</script>"#
        for (page, accepted) in [("<p>No results found</p>", true), (primary, true), (sidebar, false),
            ("<header>Unavailable</header><aside>No results found</aside>", false),
            ("<script>var ytInitialData=null;</script><p>No results found</p>", false),
            (#"<script>var ytInitialData={"contents":[{"channelRenderer":false}]};</script>"#, false),
            (primary + "<script>var ytInitialData=null;</script>", false)] {
            for ranked in [false, true] {
                let store = CatalogStore(httpLoader: try fixtureLoader(search: page))
                let snapshot = Library(savedNiches: ["tea"], savedTopicRevisions: ["tea":"v1"])
                var deps = store.batchRefreshDependencies(snapshot: snapshot, baseURL: batchBase)
                var writes = 0, recorded = false
                deps.importPosts = { _, _, _, _ in writes += 1; return 0 }
                if ranked {
                    deps.syncWindow = { _, _, _, _, _ in
                        writes += 1
                        return SyncWindowReport(saved: 0, skippedFrozenFavorites: 0, prunedCount: 0, droppedFavorites: 0,
                                                top50Count: 0, top100Count: 0, errors: [])
                    }
                } else { deps.syncWindow = nil }
                deps.resolveSession = { _,_ in .anonymous }
                deps.recordRefreshNow = { recorded = true }
                let plan = BatchRefreshPlan(terms: ["tea"], includeTikTok: false, includeYouTube: true,
                    includeTrackedCreators: false, trackedCreators: [], localBaseURL: batchBase)
                let runner = BatchRefreshRunner()
                await (try require(runner.start(plan: plan, librarySnapshot: snapshot, dependencies: deps))).value
                try expectEqual(writes, accepted ? (ranked ? 2 : 1) : 0, page)
                try expectEqual(recorded, accepted, page)
                try expectEqual(runner.state.logs.first?.succeeded, accepted, page)
            }
        }
    }

    @MainActor static func testBatchCombinedWarnings() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let rejectedID = "20000000001"
        try await withCatalog { _, sqlite in
            let store = CatalogStore(cliRunner: { args in
                let result = try await sqlite(args)
                if args.first == "record-checks", let result = try JSONSerialization.jsonObject(with: result) as? [String: Any],
                   result["saved"] as? Int == 1 {
                    return try JSONSerialization.data(withJSONObject: result.merging(["exportError": "index unavailable"]) { _, new in new })
                }
                return result
            }, httpLoader: { request in
                let url = try require(request.url)
                guard url.path == "/v2/scrape" else { return (Data(), makeHTTPResponse(url: url, status: 404)) }
                let target = try scrapedTarget(request)
                if target.path.hasPrefix("/discover/") {
                    let wrong = tikTokBatchPage.replacingOccurrences(of: "10000000001", with: rejectedID)
                    return (try rendered(wrong, metadata: ["sourceURL":target.absoluteString, "url":"https://www.tiktok.com/discover/unrelated"]),
                            makeHTTPResponse(url: url))
                }
                return (try rendered(target.path == "/search" ? tikTokBatchPage : "<p>No results found</p>"), makeHTTPResponse(url: url))
            }, defaults: defaults)
            _ = try await sqlite(["set-topic-state", "tea", "--state", "saved"])
            try await store.reload()
            await store.runQuietBackgroundRefresh(baseURL: batchBase)
            let message = try require(store.error)
            let collection = try require(message.range(of: "collection was incomplete"))
            let publication = try require(message.range(of: "index unavailable"))
            try expect(collection.upperBound <= publication.lowerBound && message.contains("Saved 1"), message)
            try expectEqual(store.lastBatchRefresh, nil)
            try expectEqual(try await CatalogClient.fetchLibrary(runner: sqlite).videos.map(\.postId), ["10000000001"])

            let plan = BatchRefreshPlan(terms: ["tea"], includeTikTok: true, includeYouTube: false,
                includeTrackedCreators: false, trackedCreators: [], localBaseURL: batchBase)
            let runner = BatchRefreshRunner()
            var deps = store.batchRefreshDependencies(snapshot: store.library, baseURL: batchBase)
            deps.syncWindow = nil
            deps.importPosts = { _,_,_,_ in throw CatalogSaveIssues(saved: 1, errors: ["reload stopped"], reloadCancelled: true) }
            await (try require(runner.start(plan: plan, librarySnapshot: store.library, dependencies: deps))).value
            guard case let .finished(_, _, summary, true, logs, _) = runner.state else { throw TestFailure(description: "Lost stop") }
            try expect(summary.contains("1 video snapshot(s) saved"), summary)
            let detail = try require(logs.first?.detail)
            try expect(detail.contains("collection was incomplete. · reload stopped"), detail)
            try expectEqual(store.lastBatchRefresh, nil)
        }
    }

    static func testBatchGainsUseOneAccount() throws {
        let anonymous = try metricVideo("shared", ["views":100])
        let work = try metricVideo("shared", ["views":900, "sessionMode":"authenticated", "sessionLabel":"Work"])
        try expect(MomentumDeltaItem.gains(before: [anonymous], after: [work]).isEmpty, "A first account sample cannot establish growth")
        let earlier = try metricVideo("shared", ["views":100, "scopedMetrics":[
            ["allAccounts": false, "sessionMode":"authenticated", "sessionLabel":"WORK", "firstObservedAt":500,
             "observationCount":1, "hashtags":[], "snapshots":[["checkedAt":500, "views":870]]]]])
        try expectEqual(MomentumDeltaItem.gains(before: [earlier], after: [work]).map(\.change.views), [30])
    }
}
