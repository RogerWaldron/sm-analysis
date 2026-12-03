import Foundation
import Observation
import Synchronization

extension CatalogTests {
    private static let emptyBatchPage = Data(#"{"data":{"markdown":"No results found"}}"#.utf8)

    private static func batchSearchURL(_ request: URLRequest) throws -> URLComponents {
        let data = try require(request.httpBody)
        let body = try require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try require(URLComponents(string: try require(body["url"] as? String)))
    }

    @MainActor static func checkBatchRankingOutcome(_ collected: RankingWindowScrape, window: RankingWindow,
                                                    succeeded: Bool) async throws {
        try await withCatalog { store, sqlite in
            let batch = BatchRefreshRunner()
            let plan = BatchRefreshPlan(terms: ["tea"], includeTikTok: window == .tiktok, includeYouTube: window == .youtubeLong,
                                        includeTrackedCreators: false, trackedCreators: [], localBaseURL: "unused")
            let deps = BatchRefreshDependencies(scrapeTikTok: { _,_,_ in .init(posts: []) }, scrapeYouTube: { _,_,_ in .init(posts: []) },
                importPosts: { _,_,_,_ in 0 }, syncWindow: { scrape, term, win, source, session in
                    try await store.syncWindowPosts(scrape, topic: term, window: win, source: source, session: session)
                }, scrapeWindow: { _, win, _, _, _ in
                    win == window ? collected : RankingWindowScrape(posts: [], window: win, observedAt: collected.observedAt, collectionSucceeded: true)
                }, fetchFollowers: { _,_ in 0 }, latestLibrary: { store.library }, recordRefreshNow: store.recordBatchRefresh)
            await batch.start(plan: plan, librarySnapshot: Library(), dependencies: deps)?.value
            guard case let .finished(_, _, summary, false, logs, _) = batch.state else { throw TestFailure(description: "Missing ranked result") }
            try expectEqual(logs.first?.succeeded, succeeded)
            try expectEqual(store.lastBatchRefresh != nil, succeeded)
            try expect(summary.contains("\(collected.posts.count) video snapshot(s) saved"), summary)
            if !succeeded { try expect(logs.first?.detail.contains("incomplete") == true, summary) }
            let library = try await CatalogClient.fetchLibrary(runner: sqlite)
            try expectEqual(Set(library.videos.map(\.postKey)), Set(collected.posts.map(\.postKey)))
        }
    }

    @MainActor static func testBatchStartupReadiness() async throws {
        enum Order { case healthFirst, catalogFirst, disabledWhileLoading, failedLoad }
        for order in [Order.healthFirst, .catalogFirst, .disabledWhileLoading, .failedLoad] {
            let name = UUID().uuidString, defaults = try require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            BatchRefreshStore.saveSchedule(.daily, defaults: defaults)
            let library = AsyncGate(), health = AsyncGate(), searches = RecordingBox<String>()
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            let store = CatalogStore(cliRunner: { args in
                if args.first == "record-checks" { return try acknowledgeEmptyBatch(args, revisions: ["tea":"v1"]) }
                try expectEqual(args, ["library"])
                try await library.signalStartedAndWait()
                if order == .failedLoad { throw TestFailure(description: "catalog unavailable") }
                return Data(#"{"savedNiches":["tea"],"savedTopicRevisions":{"tea":"v1"}}"#.utf8)
            }, httpLoader: { request in
                let url = try require(request.url)
                if request.httpMethod == "POST" {
                    let target = try batchSearchURL(request)
                    await searches.append(target.host ?? "")
                } else if url.host == "fixture.invalid" {
                    try await health.signalStartedAndWait()
                }
                return (emptyBatchPage, makeHTTPResponse(url: url))
            }, defaults: defaults, now: { now })
            let loaded = AsyncStream<Void>.makeStream()
            let task = store.openWorkspace(baseURL: "http://fixture.invalid") { loaded.continuation.finish() }
            await library.waitUntilStarted()
            await health.waitUntilStarted()
            if order == .catalogFirst {
                await library.releaseAll()
                for await _ in loaded.stream {}
                try expectEqual(await searches.snapshot(), [])
                await health.releaseAll()
            } else {
                let online = AsyncStream<Void>.makeStream()
                withObservationTracking { _ = store.localFirecrawlOnline } onChange: { online.continuation.finish() }
                await health.releaseAll()
                for await _ in online.stream {}
                try expectEqual(store.localFirecrawlOnline, true)
                try expectEqual(await searches.snapshot(), [])
                if order == .disabledWhileLoading { BatchRefreshStore.saveSchedule(.off, defaults: defaults) }
                await library.releaseAll()
            }
            await task.value
            let requests = await searches.snapshot()
            if order == .healthFirst || order == .catalogFirst {
                try expect(requests.contains("www.tiktok.com"), "Expected a TikTok collection")
                try expectEqual(requests.filter { $0 == "www.youtube.com" }.count, 1)
                try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), now)
            } else {
                try expectEqual(requests, [])
                try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), nil)
            }
        }
    }

    @MainActor static func testBatchFollowerCompletion() async throws {
        let first = try decodeCreator(id: "a", displayName: "A", accounts: [
            ("youtube", "Maker", nil), ("youtube", "Studio", nil), ("tiktok", "unknown", nil)])
        let duplicate = try decodeCreator(id: "b", displayName: "B", accounts: [("youtube", "maker", nil)])
        let unresolved = try decodeCreator(id: "c", displayName: "C", accounts: [
            ("tiktok", "unknown", nil), ("youtube", "not a handle", nil)])
        func plan(_ creators: [Creator]) -> BatchRefreshPlan {
            BatchRefreshPlan(terms: [], includeTikTok: false, includeYouTube: false, includeTrackedCreators: true,
                             trackedCreators: creators, localBaseURL: "unused")
        }
        for saved in 0...2 {
            var calls = 0, scheduled = false
            let runner = BatchRefreshRunner()
            let deps = BatchRefreshDependencies(scrapeTikTok: { _,_,_ in .init(posts: []) }, scrapeYouTube: { _,_,_ in .init(posts: []) },
                importPosts: { _,_,_,_ in 0 }, fetchFollowers: { platform, handles in
                    calls += 1
                    try expectEqual(platform, .youtube)
                    try expectEqual(handles.map(\.canonical), ["maker", "studio"])
                    return saved
                }, latestLibrary: { Library() }, recordRefreshNow: { scheduled = true })
            try expect(runner.start(plan: plan([unresolved]), librarySnapshot: Library(), dependencies: deps) == nil,
                       "An unresolved-only batch must stay idle")
            let task = try require(runner.start(plan: plan([first, duplicate, unresolved]), librarySnapshot: Library(), dependencies: deps))
            await task.value
            guard case let .finished(steps, total, summary, false, logs, _) = runner.state else {
                throw TestFailure(description: "Missing follower result")
            }
            try expectEqual([steps, total, calls, logs.count], [1, 1, 1, 1])
            try expectEqual(logs.first?.succeeded, saved == 2)
            try expectEqual(scheduled, saved == 2)
            try expect(summary.hasPrefix(["Refresh failed", "Partial refresh", "Refresh complete"][saved]), summary)
            if saved > 0 { try expect(summary.contains("\(saved) account(s) updated"), summary) }
            if saved < 2 { try expect(logs[0].detail.contains("\(saved) of 2"), logs[0].detail) }
        }
    }

    @MainActor static func testUnrankedBatchCollection() async throws {
        let post = NichePost(rank: 1, platform: .tiktok, postId: "10000000001", handle: CreatorHandle("maker"),
            session: .anonymous, caption: "Tea", postUrl: "https://www.tiktok.com/@maker/video/10000000001",
            thumbnailUrl: nil, publishedAt: nil, hashtags: [], views: 42, likes: nil, comments: nil, shares: nil)
        let plan = BatchRefreshPlan(terms: ["tea"], includeTikTok: true, includeYouTube: false, includeTrackedCreators: false,
                                    trackedCreators: [], localBaseURL: "unused")
        for (posts, complete) in [([post], true), ([post], false), ([], false)] {
            let source = FirecrawlLocalScraper.TikTokScrapeOutcome(posts: posts, sessionHealth: .notApplicable,
                observedAt: Date(), collectionSucceeded: complete, primaryRankCount: 0, confirmedEmptyRanking: false)
            var imports: [[PostKey]] = [], recorded = false
            let runner = BatchRefreshRunner()
            let deps = BatchRefreshDependencies(scrapeTikTok: { _,_,_ in try BatchTopicCollection(tikTok: source) },
                scrapeYouTube: { _,_,_ in .init(posts: []) }, importPosts: { collection, _, _, _ in
                    let values = collection.posts
                    imports.append(values.map(\.postKey))
                    return values.count
                }, fetchFollowers: { _,_ in 0 }, latestLibrary: { Library() }, recordRefreshNow: { recorded = true })
            await runner.start(plan: plan, librarySnapshot: Library(), dependencies: deps)?.value
            guard case let .finished(_, _, summary, false, logs, _) = runner.state else {
                throw TestFailure(description: "Missing unranked result")
            }
            try expectEqual(imports, posts.isEmpty ? [] : [[post.postKey]])
            try expectEqual(recorded, complete)
            try expectEqual(logs.first?.succeeded, complete)
            try expect(summary.contains("\(posts.count) video snapshot(s) saved"), summary)
        }
    }

    static func testBatchSchedulePreferences() throws {
        let name = UUID().uuidString, defaults = try require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let epoch = Date(timeIntervalSince1970: 0)
        BatchRefreshStore.recordRefreshNow(now: epoch, defaults: defaults)
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), epoch)
        for (schedule, seconds) in [(AutoRefreshSchedule.daily, 86400), (.everyThreeDays, 259200), (.weekly, 604800)] {
            BatchRefreshStore.saveSchedule(schedule, defaults: defaults)
            for offset in [-0.5, 0, 0.5] {
                let now = epoch.addingTimeInterval(Double(seconds) + offset)
                try expectEqual(BatchRefreshStore.isDueForBackgroundRefresh(now: now, defaults: defaults), offset >= 0)
            }
        }
        for value: Any in [false, true, 1.5, "3.2", -1, 99, Double.infinity, ["daily"]] {
            defaults.set(value, forKey: "SMAnalysis.autoRefreshDays")
            try expectEqual(BatchRefreshStore.loadSchedule(defaults: defaults), .off, "\(value)")
            try expect(!BatchRefreshStore.isDueForBackgroundRefresh(now: Date.distantFuture, defaults: defaults), "\(value)")
        }
        for schedule in [AutoRefreshSchedule.daily, .everyThreeDays, .weekly] {
            let days = schedule.rawValue
            for exact in [String(days), "+000\(days).000", ".00\(days)E+3", "\(days)00e-2"] {
                defaults.set(exact, forKey: "SMAnalysis.autoRefreshDays")
                try expectEqual(BatchRefreshStore.loadSchedule(defaults: defaults), schedule, exact)
            }
            for fraction in ["\(days).00000000000000001", "\(days - 1).99999999999999999"] {
                defaults.set(fraction, forKey: "SMAnalysis.autoRefreshDays")
                try expectEqual(BatchRefreshStore.loadSchedule(defaults: defaults), .off, fraction)
                try expect(!BatchRefreshStore.isDueForBackgroundRefresh(now: .distantFuture, defaults: defaults), fraction)
            }
        }
        defaults.set("3", forKey: "SMAnalysis.autoRefreshDays")
        for invalid: Any in [true, "bad", Double.infinity, Double.nan, [10]] {
            defaults.set(invalid, forKey: "SMAnalysis.lastBatchRefreshAt")
            try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), nil, "\(invalid)")
            try expect(BatchRefreshStore.isDueForBackgroundRefresh(now: epoch, defaults: defaults), "\(invalid)")
        }
        defaults.set("1000.5", forKey: "SMAnalysis.lastBatchRefreshAt")
        BatchRefreshStore.recordRefreshNow(now: Date(timeIntervalSince1970: .infinity), defaults: defaults)
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), Date(timeIntervalSince1970: 1000.5))
    }

    @MainActor static func testBatchRefreshPublication() async throws {
        let name = UUID().uuidString, defaults = try require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let quietDate = Date(timeIntervalSince1970: 1000), manualDate = quietDate.addingTimeInterval(100)
        let clock = Mutex(quietDate)
        let store = CatalogStore(cliRunner: { try acknowledgeEmptyBatch($0, revisions: ["tea":"v1"]) }, httpLoader: { req in
            (emptyBatchPage, makeHTTPResponse(url: try require(req.url)))
        }, defaults: defaults, now: { clock.withLock { $0 } })
        store.library = Library(savedNiches: ["tea"], savedTopicRevisions: ["tea": "v1"])
        let changed = Mutex(false)
        withObservationTracking { _ = store.lastBatchRefresh } onChange: { changed.withLock { $0 = true } }
        await store.runQuietBackgroundRefresh(baseURL: "http://fixture.invalid")
        try expect(changed.withLock { $0 }, "The open sheet must observe background completion")
        try expectEqual(store.lastBatchRefresh, quietDate)
        try expectEqual(CatalogStore(defaults: defaults).lastBatchRefresh, quietDate)
        clock.withLock { $0 = manualDate }
        let runner = BatchRefreshRunner()
        let plan = BatchRefreshPlan(terms: ["tea"], includeTikTok: true, includeYouTube: false, includeTrackedCreators: false,
                                    trackedCreators: [], localBaseURL: "unused")
        let deps = BatchRefreshDependencies(scrapeTikTok: { _,_,_ in .init(posts: []) }, scrapeYouTube: { _,_,_ in .init(posts: []) },
            importPosts: { _,_,_,_ in 0 }, fetchFollowers: { _,_ in 0 }, latestLibrary: { store.library },
            recordRefreshNow: store.recordBatchRefresh)
        await runner.start(plan: plan, librarySnapshot: store.library, dependencies: deps)?.value
        try expectEqual(store.lastBatchRefresh, manualDate)
        try expectEqual(CatalogStore(defaults: defaults).lastBatchRefresh, manualDate)
    }

    @MainActor static func testBatchTopicRevisions() async throws {
        let now = Date(timeIntervalSince1970: 2000)
        for revisions in [[:], ["tea": "t"], ["tea": "t", "coffee": "c"]] as [[String: String]] {
            let name = UUID().uuidString, defaults = try require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            let requests = RecordingBox<URLComponents>()
            let store = CatalogStore(cliRunner: { try acknowledgeEmptyBatch($0, revisions: revisions) }, httpLoader: { req in
                await requests.append(try batchSearchURL(req))
                return (emptyBatchPage, makeHTTPResponse(url: try require(req.url)))
            }, defaults: defaults, now: { now })
            store.library = Library(savedNiches: ["coffee", "tea"], savedTopicRevisions: revisions)
            await store.runQuietBackgroundRefresh(baseURL: "http://fixture.invalid")
            let urls = await requests.snapshot()
            let searched = urls.filter { $0.host == "www.youtube.com" }.compactMap {
                $0.queryItems?.first { $0.name == "search_query" }?.value
            }
            try expectEqual(searched, revisions.keys.sorted())
            for missing in ["coffee", "tea"] where revisions[missing] == nil {
                try expect(!urls.contains { $0.string?.contains(missing) == true }, "Unversioned term was requested")
                try expect(store.error?.contains(missing) == true, "Missing prerequisite was hidden")
            }
            try expectEqual(store.error == nil, revisions.count == 2)
            try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), revisions.count == 2 ? now : nil)
        }
    }
}
