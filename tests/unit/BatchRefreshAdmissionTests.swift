import Foundation
import Synchronization

extension CatalogTests {
    static func acknowledgeEmptyBatch(_ args: [String], revisions: [String: String]) throws -> Data {
        try expectEqual(args.count, 6)
        try expectEqual(args[0], "record-checks")
        try expectEqual(Array(args[2...3]), ["--skip-dropped-favorites", "--refresh-topic"])
        try expectEqual(revisions[args[4]], args[5])
        let checks = try require(JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: args[1]))) as? [Any])
        try expect(checks.isEmpty, "Unexpected batch observations")
        return Data(#"{"saved":0,"errors":[]}"#.utf8)
    }

    @MainActor static func testOverlappingBatchActivity() async throws {
        for finishQuietFirst in [false, true] {
            try await withCatalog { _, sqlite in
                let service = AsyncGate(), foreground = AsyncGate()
                let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let store = CatalogStore(cliRunner: { args in
                    if args.first == "track" { try await foreground.signalStartedAndWait() }
                    return try await sqlite(args)
                }, httpLoader: { request in
                    try await service.holdFirstCall()
                    return (Data(#"{"data":{"markdown":"No results found"}}"#.utf8), makeHTTPResponse(url: try require(request.url)))
                }, defaults: defaults)
                _ = try await sqlite(["set-topic-state", "tea", "--state", "saved"])
                try await store.reload()
                let quiet = Task { await store.runQuietBackgroundRefresh(baseURL: "http://fixture.invalid") }
                await service.waitUntilStarted()
                let task = try require(store.run(["track", "maker"]))
                await foreground.waitUntilStarted()
                try expectEqual(store.loadState, .busy(nil))
                if finishQuietFirst {
                    await service.releaseAll()
                    await quiet.value
                    try expectEqual(store.loadState, .busy(nil))
                    await foreground.releaseAll()
                    await task.value
                } else {
                    await foreground.releaseAll()
                    await task.value
                    guard case .backgroundRefreshing = store.loadState else { throw TestFailure(description: "Quiet activity disappeared") }
                    await service.releaseAll()
                    await quiet.value
                }
                try expectEqual(store.loadState, .ready)
                try expect(store.lastBatchRefresh != nil, store.error ?? "Quiet run failed")
            }
        }
    }

    @MainActor static func testForegroundAdmissionDuringInitialReload() async throws {
        let gate = AsyncGate()
        let store = CatalogStore(cliRunner: { args in
            try expectEqual(args, ["library"])
            try await gate.holdFirstCall()
            return Data("{}".utf8)
        })
        let first = try require(store.run())
        await gate.waitUntilStarted()
        try await store.reload()
        try expectEqual(store.loadState, .initialLoading)
        try expect(store.run() == nil, "A concurrent publication admitted another foreground command")
        await gate.releaseAll()
        await first.value
        try expectEqual(store.loadState, .ready)
        await (try require(store.run())).value
    }

    @MainActor static func testBatchRevisionAtWrite() async throws {
        for ranked in [true, false] {
            try await withCatalog { store, sqlite in
                let gate = AsyncGate()
                let term = "-Tea"
                _ = try await sqlite(["set-topic-state", "--state", "saved", "--", term])
                try await store.reload()
                let snapshot = store.library
                let plan = BatchRefreshPlan(terms: [term], includeTikTok: true, includeYouTube: false,
                    includeTrackedCreators: false, trackedCreators: [], localBaseURL: "http://fixture.invalid")
                let post = NichePost(rank: 1, platform: .tiktok, postId: "123456789012", handle: CreatorHandle("maker"),
                    session: .anonymous, caption: "Tea", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                    hashtags: [], views: 42, likes: nil, comments: nil, shares: nil)
                let runner = BatchRefreshRunner()
                var deps = store.batchRefreshDependencies(snapshot: snapshot, baseURL: plan.localBaseURL)
                if ranked {
                    deps.scrapeWindow = { _, win, _, _, _ in
                        try await gate.signalStartedAndWait()
                        return RankingWindowScrape(posts: [post], window: win, observedAt: Date(), collectionSucceeded: true)
                    }
                } else {
                    deps.syncWindow = nil
                    deps.scrapeTikTok = { _, _, _ in
                        try await gate.signalStartedAndWait()
                        return BatchTopicCollection(posts: [post])
                    }
                }
                let task = try require(runner.start(plan: plan, librarySnapshot: snapshot, dependencies: deps))
                await gate.waitUntilStarted()
                _ = try await sqlite(["delete-topic", "--", term])
                _ = try await sqlite(["set-topic-state", "--state", "saved", "--", term])
                await gate.releaseAll()
                await task.value
                try expectEqual(runner.state.logs.first?.succeeded, false)
                try expect(runner.state.logs.first?.detail.contains("changed since") == true, "Missing stale-topic rejection")
                try expectEqual(store.lastBatchRefresh, nil)
                let fresh = try await CatalogClient.fetchLibrary(runner: sqlite)
                try expect(fresh.videos.isEmpty, "Stale response wrote observations")
                try expect(fresh.batchTopicRevisions != snapshot.batchTopicRevisions, "Fixture did not replace the topic")
                let next = store.batchRefreshDependencies(snapshot: fresh, baseURL: plan.localBaseURL)
                try expectEqual(try await next.importPosts(.init(posts: [post]), term, "retry", .anonymous), 1)
                try expectEqual(try await CatalogClient.fetchLibrary(runner: sqlite).videos.first?.views, 42)
            }
        }
    }

    @MainActor static func testBatchSessionAdmission() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        let file = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: file) }
        let until = Int(Date().timeIntervalSince1970) + 86400
        let clock = Mutex(Date(timeIntervalSince1970: Double(until)))
        let jar = "# Netscape HTTP Cookie File\nwww.tiktok.com\tFALSE\t/\tTRUE\t\(until)\tsessionid\tfixture\n"
        try Data(jar.utf8).write(to: file)
        let tiktok = ResearchSessionProfile(id: "tt", name: "Studio", platform: .tiktok, authFilePath: file.path, assignedKeywords: ["private"])
        let youtube = ResearchSessionProfile(id: "yt", name: "Work", platform: .youtube, authFilePath: "", assignedKeywords: ["private"])
        ResearchSessionStore.saveProfiles([tiktok, youtube], defaults: defaults)
        try await withCatalog { _, sqlite in
            let requests = RecordingBox<String>()
            let store = CatalogStore(cliRunner: sqlite, httpLoader: { request in
                let url = try require(request.url)
                let body = try request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                await requests.append(body?["url"] as? String ?? url.absoluteString)
                return (Data(#"{"data":{"markdown":"No results found"}}"#.utf8), makeHTTPResponse(url: url))
            }, defaults: defaults, now: { clock.withLock { $0 } })
            for term in ["private", "public"] { _ = try await sqlite(["set-topic-state",term,"--state","saved"]) }
            try await store.reload()
            let base = "http://fixture.invalid", deps = store.batchRefreshDependencies(snapshot: store.library, baseURL: base)
            for ranked in [true, false] {
                var manual = deps
                if !ranked { manual.syncWindow = nil }
                let runner = BatchRefreshRunner()
                let plan = BatchRefreshPlan(terms: ["private"], includeTikTok: true, includeYouTube: true,
                    includeTrackedCreators: false, trackedCreators: [], localBaseURL: base)
                await (try require(runner.start(plan: plan, librarySnapshot: store.library, dependencies: manual))).value
                try expectEqual(runner.state.logs.map(\.succeeded), [false, false])
                try expect(runner.state.logs[0].detail.contains("Studio") && runner.state.logs[1].detail.contains("Work"), "Lost sign-in recovery")
                try expectEqual(await requests.snapshot(), [])
            }
            await store.runQuietBackgroundRefresh(baseURL: base)
            let targets = await requests.snapshot()
            try expect(targets.contains { $0.contains("public") }, "Eligible anonymous topic was skipped")
            try expect(!targets.contains { $0.contains("private") }, "Assigned topic sent an anonymous request")
            try expectEqual(store.lastBatchRefresh, nil)
            try expect(store.error?.contains("Studio") == true && store.error?.contains("Work") == true, "Lost scheduled account failures")
            clock.withLock { $0 = $0.addingTimeInterval(-1) }
            try expectEqual(try deps.resolveSession(.tiktok, "private").context, .authenticated(label: "Studio"))
            try expectEqual(try deps.resolveSession(.tiktok, "public").context, .anonymous)
        }
    }

    @MainActor static func testBatchFollowerRouting() async throws {
        try await withCatalog { _, sqlite in
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let requests = RecordingBox<URL>()
            let store = CatalogStore(cliRunner: sqlite, httpLoader: { request in
                let url = try require(request.url)
                await requests.append(url)
                if request.httpMethod != "POST" { return (Data(), makeHTTPResponse(url: url, status: 503)) }
                return (Data(#"{"data":{"markdown":"{\"followerCount\":42}"}}"#.utf8), makeHTTPResponse(url: url))
            }, defaults: defaults)
            for handle in ["expired", "ready"] { _ = try await sqlite(["track",handle]) }
            _ = try await sqlite(["set-topic-state", "tea", "--state", "saved"])
            try await store.reload()
            let expired = try require(store.library.creators.first { $0.accounts.contains { $0.handle == CreatorHandle("expired") } })
            let profile = ResearchSessionProfile(id: "work", name: "Work", platform: .tiktok, authFilePath: "")
            ResearchSessionStore.saveProfiles([profile], defaults: defaults)
            try ResearchSessionStore.setAssignedProfileID(profile.id, forCreatorID: expired.id, platform: .tiktok, defaults: defaults)
            let initialURL = "http://submitted.invalid", runner = BatchRefreshRunner()
            let deps = store.batchRefreshDependencies(snapshot: store.library, baseURL: initialURL)
            FirecrawlKeyStore.saveLocalURL("http://replacement.invalid", defaults: defaults)
            let plan = BatchRefreshPlan(terms: [], includeTikTok: false, includeYouTube: false,
                includeTrackedCreators: true, trackedCreators: store.library.creators, localBaseURL: initialURL)
            await (try require(runner.start(plan: plan, librarySnapshot: store.library, dependencies: deps))).value
            let sent = await requests.snapshot()
            try expectEqual(sent.map(\.host), ["www.tiktok.com", "submitted.invalid"])
            try expectEqual(sent.first?.path, "/@ready")
            let library = try await CatalogClient.fetchLibrary(runner: sqlite)
            try expectEqual(library.followerCount(platform: .tiktok, handle: CreatorHandle("ready")), 42)
            try expectEqual(library.followerCount(platform: .tiktok, handle: CreatorHandle("expired")), nil)
            try expectEqual(store.lastBatchRefresh, nil)
            try expect(runner.state.logs.first?.detail.contains("Work") == true, "Missing failed profile")
            for (index, handle) in ["ranked", "unranked"].enumerated() {
                let post = NichePost(rank: 1, platform: .tiktok, postId: "12345678901\(index)", handle: CreatorHandle(handle),
                    session: .anonymous, caption: "Tea", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                    hashtags: [], views: 10, likes: nil, comments: nil, shares: nil)
                if index == 0 {
                    let sync = try require(deps.syncWindow)
                    let scrape = RankingWindowScrape(posts: [post], window: .tiktok, observedAt: Date(), collectionSucceeded: true)
                    try expectEqual(try await sync(scrape, "tea", .tiktok, "ranked", .anonymous).saved, 1)
                } else {
                    try expectEqual(try await deps.importPosts(.init(posts: [post]), "tea", "unranked", .anonymous), 1)
                }
                let backfill = await requests.snapshot().suffix(2)
                try expectEqual(backfill.first?.path, "/@\(handle)")
                try expectEqual(backfill.last?.host, "submitted.invalid")
                try expectEqual(store.library.followerCount(platform: .tiktok, handle: post.handle), 42)
            }
        }
    }
}
