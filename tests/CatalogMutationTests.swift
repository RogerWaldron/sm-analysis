import Foundation

private func withDirectory(_ body: (URL) throws -> Void) throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try body(root)
}

extension CatalogTests {
    static func testExportOwnership() throws {
        try withDirectory { root in
            let source = root.appending(path: "input.mp4")
            try Data([1]).write(to: source)
            var first = HyperframesStoryboardGenerator.deterministicStoryboard(script: "First edit", prompt: "", sourceVideoPath: source.path)
            first.title = "Coffee!"
            var second = first
            second.id = UUID().uuidString
            second.title = "Coffee?"
            let a = try VideoCreatorWorkspaceIO.exportProject(storyboard: first, to: root)
            try Data([2]).write(to: source)
            let b = try VideoCreatorWorkspaceIO.exportProject(storyboard: second, to: root)
            try expect(a != b, "Colliding titles must have separate destinations")
            try expectEqual(try Data(contentsOf: a.appending(path: "assets/source.mp4")), Data([1]))
            try expectEqual(try VideoCreatorWorkspaceIO.exportProject(storyboard: second, to: root), b)
            let extra = a.appending(path: "assets/music.mp3")
            try Data([3]).write(to: extra)
            let mov = root.appending(path: "next.mov")
            try Data([4]).write(to: mov)
            first.sourceVideoPath = mov.path
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: first, to: root)
            try expect(!FileManager.default.fileExists(atPath: a.appending(path: "assets/source.mp4").path), "Obsolete MP4 leaked")
            first.sourceVideoPath = nil
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: first, to: root)
            try expect(!FileManager.default.fileExists(atPath: a.appending(path: "assets/source.mov").path), "Detached footage leaked")
            try expectEqual(try Data(contentsOf: extra), Data([3]))

            // A legacy manifest can already say "detached" while the old asset is still present.
            let orphan = a.appending(path: "assets/source.mp4")
            try Data([9]).write(to: orphan)
            let repaired = try VideoCreatorWorkspaceIO.exportProject(storyboard: first, to: root)
            try expect(repaired != a, "An ambiguous original project was replaced")
            try expectEqual(try Data(contentsOf: orphan), Data([9]))
            try expect(!FileManager.default.fileExists(atPath: repaired.appending(path: "assets/source.mp4").path), "Legacy footage leaked")
            try expectEqual(try Data(contentsOf: repaired.appending(path: "assets/music.mp3")), Data([3]))
            try expectEqual(try VideoCreatorWorkspaceIO.exportProject(storyboard: first, to: root), repaired)
        }
    }

    static func testExportRollback() throws {
        try withDirectory { root in
            let fm = FileManager.default
            let src = root.appending(path: "original.mp4"), replacement = root.appending(path: "new.mp4")
            try Data([1]).write(to: src)
            try Data([2]).write(to: replacement)
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Original", prompt: "", sourceVideoPath: src.path)
            let dest = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let oldHTML = try Data(contentsOf: dest.appending(path: "index.html"))
            let preview = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            defer { try? fm.removeItem(at: preview.readAccessURL) }
            try fm.removeItem(at: src)
            board.sourceVideoPath = replacement.path
            let next = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            try expectEqual(try Data(contentsOf: next.readAccessURL.appending(path: "source.mp4")), Data([2]))
            let blocked = dest.appending(path: "hyperframes.json")
            try fm.removeItem(at: blocked)
            try fm.createDirectory(at: blocked, withIntermediateDirectories: false)
            try Data([3]).write(to: blocked.appending(path: "unrelated"))
            board.beats[0].headline = "Changed"
            do {
                _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
                throw TestFailure(description: "Accepted blocked configuration")
            } catch is CocoaError {}
            try expectEqual(try Data(contentsOf: dest.appending(path: "assets/source.mp4")), Data([1]))
            try expectEqual(try Data(contentsOf: dest.appending(path: "index.html")), oldHTML)
        }
    }

    @MainActor static func testCatalogRevisions() async throws {
        let suite = UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let old = ResearchSessionProfile(id: "research", name: "Research", platform: .tiktok, authFilePath: "old", lastSignedInAt: 100)
        let new = old.withSignedIn(cookieFilePath: "new", at: Date(timeIntervalSince1970: 200))
        ResearchSessionStore.saveProfiles([new], defaults: prefs)
        FirecrawlLocalScraper.TikTokSessionHealth.expired.apply(to: old, defaults: prefs)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: prefs), [new])
        FirecrawlLocalScraper.TikTokSessionHealth.expired.apply(to: new, defaults: prefs)
        FirecrawlLocalScraper.TikTokSessionHealth.valid.apply(to: old, defaults: prefs)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: prefs).first?.sessionExpired, true)
        try await withCatalog { _, runner in
            let gate = AsyncGate()
            let store = CatalogStore(cliRunner: { args in
                if args.first == "set-topic-state", args.last == "archived" { try await gate.signalStartedAndWait() }
                return try await runner(args)
            }, defaults: prefs)
            let archive = try require(store.updateTopicState("Coffee", to: .archived))
            await gate.waitUntilStarted()
            let restore = try require(store.updateTopicState("coffee", to: .active))
            await gate.releaseAll()
            await archive.value
            await restore.value
            try expectEqual(store.error, nil)
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).archivedTopics ?? [], [])
        }
    }

    @MainActor static func testExplorerRevision() async throws {
        let coordinator = NicheExplorerCoordinator(), gate = AsyncGate()
        var advanced = false
        let old = try require(coordinator.runOperation(initialStatus: .searching) {
            try? await gate.signalStartedAndWait()
            advanced = coordinator.advance(to: .scraping("Next step"))
            return .idle
        })
        await gate.waitUntilStarted()
        let tracking = try require(coordinator.runOperation(initialStatus: .idle, allowWhileBusy: true) { .succeeded("Tracked") })
        await tracking.value
        await old.value
        try expect(!advanced && coordinator.status == .succeeded("Tracked"), "Cancelled scrape replaced tracking")
        var publications = 0
        coordinator.publishSearch(query: "coffee", currentQuery: "coffee", source: .ownDB) { publications += 1 }
        coordinator.publishSearch(query: "coffee", currentQuery: "tea", source: .alexandria) { publications += 1 }
        coordinator.publishSearch(query: "coffee", currentQuery: "coffee", source: .alexandria) { publications += 1 }
        try expectEqual(publications, 1)
    }

    @MainActor static func testMetadataOutcomes() async throws {
        let wrong = try fixtureLoader(search: "<template>No users found<script>{\"user_list\":[]}</script></template><p>No suggestions found</p>")
        do {
            _ = try await FirecrawlLocalScraper.scrapeTopUsers(topic: "coffee", localBaseURL: "http://fixture.invalid", httpLoader: wrong)
            throw TestFailure(description: "Unrelated empty message accepted")
        } catch is FirecrawlError {}
        for platform in [Platform.tiktok, .youtube] {
            try await withCatalog { _, runner in
                let user = ScrapedNicheUser(handle: "alice", displayName: nil, followers: nil, bio: nil)
                func save(_ suggestions: [String]?, _ users: [ScrapedNicheUser]?) async throws {
                    try await CatalogClient.saveNicheMetadata(query: "coffee", platform: platform, session: .anonymous, suggestions: suggestions, users: users, runner: runner)
                }
                try await save(["coffee tea"], [user])
                let partial = await NicheExplorerView.refreshMetadata(platform: platform, suggestions: { [] }, creators: { throw URLError(.timedOut) }, save: save)
                try expectEqual(partial.count, 1)
                let lib = try await CatalogClient.fetchLibrary(runner: runner)
                try expectEqual(lib.nicheSuggestions.count, 0)
                try expectEqual(lib.nicheCreators.count, 1)
                let complete = await NicheExplorerView.refreshMetadata(platform: platform, suggestions: { [] }, creators: { [] }, save: save)
                try expectEqual(complete, [])
                try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).nicheCreators.count, 0)
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testDisputedPlayerOwners() async throws {
        func player(_ owner: String) -> String {
            #"<script>var ytInitialPlayerResponse={"videoDetails":{"videoId":"first000001","viewCount":"42"},"microformat":{"playerMicroformatRenderer":{"ownerProfileUrl":"https://www.youtube.com/@\#(owner)"}}};</script>"#
        }
        for disputed in [player("bob") + player("carol"), player("carol") + player("bob")] {
            try await withCatalog { _, runner in
                for (handle, watch, time) in [("alice", disputed, 1000.0), ("bob", player("bob"), 2000)] {
                    let page = "<article><a href='/watch?v=first000001'>Tea</a><a href='/@\(handle)'>Channel</a></article>"
                    let posts = try await YouTubeLocalScraper.scrapeTopicVideos(topic: "coffee", localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: page, watch: watch))
                    try expectEqual(posts.first?.handle.isPlaceholder, handle == "alice")
                    let stored = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "test", session: .anonymous, now: Date(timeIntervalSince1970: time), runner: runner)
                    try expectEqual(stored.saved, 1)
                }
                try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.handle.canonical, "bob")
            }
        }
    }

    @MainActor static func testAutomaticFavoriteWrites() async throws {
        let id = 11_000_000_000
        func page(_ ids: [Int], views: Int) throws -> String {
            let items: [[String: Any]] = ids.map {
                ["id": String($0), "author": ["uniqueId": "author"], "video": ["duration": 20],
                 "desc": "Coffee", "stats": ["playCount": views], "createTime": 100]
            }
            let json = try JSONSerialization.data(withJSONObject: ["itemList": items])
            return "<script type='application/json'>" + String(decoding: json, as: UTF8.self) + "</script>"
        }
        func posts(_ html: String) -> [NichePost] {
            FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []), primaryOnly: true)
        }
        let cohort = (1...100).map { id + $0 }
        let later = try page([id], views: 999)
        let discover = try page(Array(cohort.prefix(99)) + [id], views: 999)
        let gate = AsyncGate()
        let prefsID = UUID().uuidString, prefs = UserDefaults(suiteName: prefsID)!
        defer { prefs.removePersistentDomain(forName: prefsID) }
        try await withCatalog { _, runner in
            func sync(_ html: String, at: Double, complete: Bool = false) async throws -> SyncWindowReport {
                try await CatalogClient.syncWindow(term: "coffee", window: .tiktok, posts: posts(html), source: "test", session: .anonymous, complete: complete, now: Date(timeIntervalSince1970: at), runner: runner)
            }
            func favorite() async throws -> Video {
                try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.postId == String(id) })
            }
            _ = try await sync(page([id], views: 42), at: 1000)
            try await CatalogClient.setFavorite(video: favorite(), favorite: true, runner: runner)
            let store = CatalogStore(cliRunner: runner, httpLoader: { req in
                let url = req.url!
                if url.path.contains("/video/") {
                    try await gate.signalStartedAndWait()
                    return (Data(later.utf8), makeHTTPResponse(url: url))
                }
                return (Data(), makeHTTPResponse(url: url, status: 404))
            }, defaults: prefs, now: { Date(timeIntervalSince1970: 3000) })
            try await store.reload()
            let eligible = try await favorite()
            let fetch = Task { try await store.enrichVideoStats(videos: [eligible], topic: "coffee") }
            await gate.waitUntilStarted()
            let dropped = try await sync(page(cohort, views: 10), at: 2000, complete: true)
            await gate.releaseAll()
            try expectEqual(dropped.droppedFavorites, 1)
            try expectEqual(try await fetch.value.videosUpdated, 0)
            try expectEqual(try await favorite().views, 42)

            try await CatalogClient.setTopicState(term: "coffee", state: .saved, runner: runner)
            let refresh = CatalogStore(cliRunner: runner, httpLoader: try fixtureLoader(search: discover), defaults: prefs, now: { Date(timeIntervalSince1970: 3100) })
            try await refresh.reload()
            try expectEqual(refresh.keptNiches, ["coffee"])
            await refresh.runQuietBackgroundRefresh(baseURL: "http://fixture.invalid")
            let stillFrozen = try await favorite()
            try expect(stillFrozen.isDroppedFavorite(), "Discovery changed rank eligibility")
            try expectEqual(stillFrozen.views, 42)
            let active = try require(refresh.library.videos.first { $0.postId == String(id + 1) })
            try expectEqual(active.views, 999, "The quiet refresh must still update active posts")
            _ = try await sync(later, at: 3200)
            try expectEqual(try await favorite().views, 999)
        }
    }

    @MainActor static func testCommentFidelity() async throws {
        try await withCatalog { _, runner in
            let post = NichePost(rank: 1, platform: .tiktok, postId: "123", handle: CreatorHandle("alice"), session: .anonymous, caption: "coffee", postUrl: "", thumbnailUrl: nil, publishedAt: nil, hashtags: [], views: 42, likes: nil, comments: nil, shares: nil)
            _ = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "test", session: .anonymous, runner: runner)
            let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            let html = #"<script type="application/json">{"banner":{"text":"Please add banner copy"},"comments":[{"cid":"one","text":"Please add offline mode","user":{"unique_id":"viewer"},"digg_count":10},{"cid":"two","text":"Please add offline mode","user":{"unique_id":"other"},"digg_count":5}]}</script>"#
            let comments = try await CommentMiner.scrapeComments(for: video, localBaseURL: "http://fixture.invalid", httpLoader: fixtureLoader(search: html))
            for _ in 0..<2 { _ = try await CatalogClient.saveComments(video: video, comments: comments, runner: runner) }
            let refreshed = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            let quotes = ResearchExporter.customerQuotes(from: [refreshed])
            try expectEqual(quotes.map(\.author), ["viewer", "other"])
            let saved = refreshed.usableComments
            try expectEqual(saved.map(\.commentId), ["one", "two"])
            try expectEqual(saved.map(\.author), ["viewer", "other"])
            try expectEqual(saved.map(\.likes), [10, 5])
            try expectEqual(Set(saved.map(\.text)), ["Please add offline mode"])
        }
        let yt = #"<script>var ytInitialData={"commentRenderer":{"commentId":"three","contentText":{"runs":[{"text":"I wish "},{"text":"this \"app\" worked offline"}]}}};</script>"#
        let comments = CommentMiner.parseComments(from: .init(markdown: "", html: yt, links: []), platform: .youtube)
        try expectEqual(comments.map(\.text), [#"I wish this "app" worked offline"#])
    }

    static func testReportFidelity() throws {
        let zero = try decodeVideo(platform: "tiktok", postId: "1", handle: "alice", views: 0)
        let measured = try decodeVideo(platform: "tiktok", postId: "2", handle: "alice", views: 100)
        let unknown = try decodeVideo(platform: "tiktok", postId: "3", handle: "alice")
        try expectEqual(AnalyticsCore.computeFormatSlice(videos: [zero, measured, unknown], outlierCount: 0).medianViews, 50)
        let md = ResearchExporter.nicheReportMarkdown(term: "coffee", platform: .tiktok, sliceLabel: "All", scopedVideos: [zero, measured], topVideos: [], outliers: [:], hashtags: [], comments: [("viewer", "Please add offline mode", 10), (nil, "Thanks again", nil)])
        try expect(md.contains("100 / 50") && md.contains("— *viewer*") && !md.contains("alice"), "Lost count or quote provenance")
        for separator in ["\r","\n","\r\n"] {
            let field = "Reviews" + separator + "More"
            try expectEqual(ResearchExporter.csvEscape(field), "\"" + field + "\"")
        }
    }

    @MainActor static func testAdEdits() async throws {
        let a = try decodeVideo(platform: "youtube", postId: "one", handle: "alice")
        let b = try decodeVideo(platform: "youtube", postId: "two", handle: "alice")
        var current = AdTagDraft(video: a)
        let old = current
        var applied = false
        current = AdTagDraft(video: b)
        old.publish(ifCurrent: current) { applied = true }
        try expect(!applied, "A completed deconstruction changed the second ad")
        current.brand = "Acme"
        let edits = current.changes(from: b)
        try expectEqual(edits.brand, "Acme")
        try expectEqual(edits.format, nil)
        try await withCatalog { _, runner in
            func save(_ format: String, at: Int) async throws {
                let check: [String: Any] = ["platform":"youtube","creator":"alice","checkedAt":at,"singlePost":true,
                    "status":"complete","source":"test","videos":[["postId":"two","creativeFormat":format,"formatConfirmed":at > 1000]]]
                let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
                defer { try? FileManager.default.removeItem(at: file) }
                try JSONSerialization.data(withJSONObject: check).write(to: file)
                _ = try await runner(["record-check", file.path])
            }
            try await save("YouTube Short", at: 1000)
            let short = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            var draft = AdTagDraft(video: short)
            draft.brand = "Acme"
            let changes = draft.changes(from: short)
            try await CatalogClient.tagVideo(short, brand: changes.brand, format: changes.format, hook: changes.hook, cta: changes.cta, deconstruction: nil, runner: runner)
            try await save("YouTube Long-Form", at: 2000)
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.creativeFormat, "YouTube Long-Form")
        }
    }

    @MainActor static func testOutreachEdits() async throws {
        let base = CreatorOutreachDraft(creatorID: "alice", creatorHandle: CreatorHandle("alice"), platformLabel: "TikTok", tone: .paidUGC, subject: "Collaboration", message: "Original", bestVideoTitle: nil, bestViews: nil, breakoutRatio: nil, topHookStyle: nil, generatedByModel: false)
        typealias Input = CreatorOutreachDrafter.RefinementInput
        var current = Input(draft: base, context: "coffee", message: "Edited before refinement")
        var applied = false
        await CreatorOutreachDrafter.refine(current: { current }, enhance: { input in
            guard input.message == current.message else { return (nil, nil) }
            current = Input(draft: base, context: "coffee", message: "My later edit")
            return (base, nil)
        }, publish: { _, _ in applied = true })
        try expect(!applied && current.message == "My later edit", "Late refinement overwrote the editor")
        await CreatorOutreachDrafter.refine(current: { current }, enhance: { _ in (base, nil) }, publish: { _, _ in applied = true })
        try expect(applied, "Current refinement was discarded")
    }

    static func testLessonOwner() throws {
        try withDirectory { root in
            let movie = root.appending(path: "clip.mov")
            try Data([1]).write(to: movie)
            let obj: [String: Any] = ["platform":"tiktok","postId":"42","creatorId":"alice","handle":"alice","checkedAt":1000,"downloaded":true,"moviePath":movie.path]
            let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: obj))
            let sidecar = root.appending(path: "lesson.json")
            let analysis = CreativeDeconstruction(hookType:"demo", hookSummary:"Intro", creativeFormat:"Tutorial", marketingAngle:"demo", appRevealTiming:"start", cta:"Try it", onScreenHookText:[], transcriptExcerpt:"private clip", generatedByModel:false)
            for (id, filename, matches) in [("youtube:other","clip.mov",false),("tiktok:42","other.mov",false),("tiktok:42","clip.mov",true)] {
                let original = try JSONSerialization.data(withJSONObject: ["recordingId":id,"movie":filename])
                try original.write(to: sidecar)
                try CreativeDeconstructor.persistIntoLessonJSON(for: video, deconstruction: analysis)
                let result = try Data(contentsOf: sidecar)
                try expectEqual(result != original, matches)
            }
        }
    }
}
