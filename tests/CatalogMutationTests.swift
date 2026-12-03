import Foundation
import AVFoundation
import SwiftUI
import JavaScriptCore
import WebKit
import UniformTypeIdentifiers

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
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("sessionid=fixture".utf8).write(to: file)
        let new = old.withSignedIn(cookieFilePath: file.path, at: Date(timeIntervalSince1970: 200), revision: UUID())
        ResearchSessionStore.saveProfiles([new], defaults: prefs)
        let jar = try require(new.loadHeaderValue())
        let oldSession = ResolvedResearchSession.authenticated(profile: old, cookieHeader: jar, source: .defaultSession)
        let newSession = ResolvedResearchSession.authenticated(profile: new, cookieHeader: jar, source: .defaultSession)
        FirecrawlLocalScraper.TikTokSessionHealth.expired.apply(to: oldSession, defaults: prefs)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: prefs), [new])
        FirecrawlLocalScraper.TikTokSessionHealth.expired.apply(to: newSession, defaults: prefs)
        FirecrawlLocalScraper.TikTokSessionHealth.valid.apply(to: oldSession, defaults: prefs)
        try expectEqual(ResearchSessionStore.loadProfiles(defaults: prefs).first?.sessionExpired, true)
        try await withCatalog { _, runner in
            let gate = AsyncGate()
            let store = CatalogStore(cliRunner: { args in
                if args == ["set-topic-state", "--state", "archived", "--", "coffee"] { try await gate.signalStartedAndWait() }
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
        let tracking = try require(coordinator.runOperation(initialStatus: .tracking) { .succeeded("Tracked") })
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
                try expectEqual(partial.failures.count, 1)
                let lib = try await CatalogClient.fetchLibrary(runner: runner)
                try expectEqual(lib.nicheSuggestions.count, 0)
                try expectEqual(lib.nicheCreators.count, 1)
                let complete = await NicheExplorerView.refreshMetadata(platform: platform, suggestions: { [] }, creators: { [] }, save: save)
                try expectEqual(complete.failures, [])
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
            let html = #"<script type="application/json">{"banner":{"text":"Please add banner copy"},"related":{"aweme_id":"other","replies":[{"cid":"nested","text":"Please add foreign analytics"}]},"comments":[{"cid":"wrong","aweme_id":"999","text":"Please add foreign filters"},{"aweme_id":"123","cid":"one","text":"Please add offline mode","user":{"unique_id":"viewer"},"digg_count":10},{"cid":"two","text":"Please add offline mode","user":{"unique_id":"other"},"digg_count":5}]}</script>"#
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
        let comments = CommentMiner.parseComments(from: .init(markdown: "", html: yt, links: []), platform: .youtube, postID: "requested")
        try expectEqual(comments.map(\.text), [#"I wish this "app" worked offline"#])
    }

    static func testReportFidelity() throws {
        let zero = try decodeVideo(platform: "tiktok", postId: "1", handle: "alice", views: 0)
        let measured = try decodeVideo(platform: "tiktok", postId: "2", handle: "alice", views: 100)
        let unknown = try decodeVideo(platform: "tiktok", postId: "3", handle: "alice")
        try expectEqual(AnalyticsCore.computeFormatSlice(videos: [zero, measured, unknown], outlierCount: 0).medianViews, 50)
        let md = ResearchExporter.nicheReportMarkdown(selection: reportSelection("coffee"), scope: .anonymous, now: Date(timeIntervalSince1970: 0), platform: .tiktok, sliceLabel: "All", scopedVideos: [zero, measured], topVideos: [], outliers: [:], hashtags: [], comments: [("viewer", "Please add offline mode", 10), (nil, "Thanks again", nil)])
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
        current = AdTagDraft(video: b)
        var pending: [AdTagDraft.Field: String] = [:]
        try expectEqual(old.rebased(from: old, onto: current, pending: &pending), current)
        current.brand = "Acme"
        let edits = current.pendingFields(from: AdTagDraft(video: b))
        try expectEqual(edits[\.brand], "Acme")
        try expectEqual(edits[\.format], nil)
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
            let baseline = AdTagDraft(video: short)
            _ = try await runner(["tag-video", "two", "--platform", "youtube", "--creative-style", "POV"])
            try await save("YouTube Long-Form", at: 2000)
            let refreshed = AdTagDraft(video: try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first))
            let rebased = draft.rebased(from: baseline, onto: refreshed, pending: &pending)
            try expectEqual(rebased.brand, "Acme")
            try expectEqual(rebased.format, "POV")
            let changes = rebased.pendingFields(from: refreshed)
            try await CatalogClient.tagVideo(short, brand: changes[\.brand], format: changes[\.format], hook: changes[\.hook], cta: changes[\.cta], deconstruction: nil, runner: runner)
            let updated = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            try expectEqual(updated.creativeFormat, "YouTube Long-Form")
            try expectEqual(updated.marketingFormat, "POV")
        }
    }

    @MainActor static func testOutreachEdits() async throws {
        let creator = try decodeCreator(id: "alice", displayName: "Alice", accounts: [])
        var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: [])))
        editor.editMessage("Edited before refinement")
        editor.startRefinement()
        let initial = try require(editor.refinement)
        var applied = false
        await CreatorOutreachDrafter.refine(initial, current: { editor.refinement }, enhance: { input in
            guard input.message == editor.editableMessage else { return (nil, nil) }
            editor.editMessage("My later edit")
            return (initial.draft, nil)
        }, publish: { _, _ in applied = true })
        try expect(!applied && editor.editableMessage == "My later edit", "Late refinement overwrote the editor")
        editor.startRefinement()
        let fresh = try require(editor.refinement)
        await CreatorOutreachDrafter.refine(fresh, current: { editor.refinement }, enhance: { _ in (fresh.draft, nil) },
                                            publish: { _, _ in applied = true })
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

extension CatalogTests {
    static func testExportAfterCollisionMoves() throws {
        try withDirectory { root in
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Coffee", prompt: "", sourceVideoPath: nil)
            board.title = "Coffee"
            let first = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            board.id = UUID().uuidString
            let second = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            try Data([7]).write(to: second.appending(path: "music.txt"))
            try FileManager.default.moveItem(at: first, to: root.appending(path: "moved"))
            board.prompt = "Updated script"
            let updated = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            try expectEqual(updated, second)
            try expectEqual(try String(contentsOf: updated.appending(path: "PROMPT.txt"), encoding: .utf8), board.prompt)
            try expectEqual(try Data(contentsOf: updated.appending(path: "music.txt")), Data([7]))

            let assets = updated.appending(path: "assets")
            try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
            try Data([9]).write(to: assets.appending(path: "source.unknown-codec"))
            let clean = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            try expect(clean != second, "A folder containing an unclaimed source was replaced")
            try expectEqual(try Data(contentsOf: assets.appending(path: "source.unknown-codec")), Data([9]))
            try expect(!FileManager.default.fileExists(atPath: clean.appending(path: "assets/source.unknown-codec").path), "Unexpected footage in clean export")
            try expectEqual(try Data(contentsOf: clean.appending(path: "music.txt")), Data([7]))
        }
    }

    @MainActor static func testOrderedTopicDeletion() async throws {
        try await withCatalog { _, runner in
            let suite = UUID().uuidString
            let prefs = try require(UserDefaults(suiteName: suite))
            defer { prefs.removePersistentDomain(forName: suite) }
            let gate = AsyncGate()
            let store = CatalogStore(cliRunner: { args in
                if args.first == "set-topic-state" { try await gate.signalStartedAndWait() }
                return try await runner(args)
            }, defaults: prefs)
            let archive = try require(store.updateTopicState("Coffee", to: .archived))
            await gate.waitUntilStarted()
            let delete = try require(store.deleteTopic("coffee"))
            await gate.releaseAll()
            await archive.value
            await delete.value
            try expectEqual(store.error, nil)
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).archivedTopics ?? [], [])
        }
    }

    @MainActor static func testTrafficZeroMeasurements() throws {
        func video(_ post: String, views: Int?, rate: Double?) throws -> Video {
            var fields: [String: Any] = ["platform":"tiktok", "postId":post, "creatorId":"alice", "handle":"alice", "checkedAt":1000]
            fields["views"] = views
            fields["viewsPerDay"] = rate
            return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        func bars(_ videos: [Video], _ metric: TrafficCompareMetric) -> [PlatformMetricBar] {
            let chart = PlatformTrafficChartCard(term: "coffee", allTermVideos: videos, selectedPlatform: .constant(.tiktok),
                                                selectedYouTubeTab: .constant(.all), onScrapePlatform: { _ in })
            return PlatformTrafficChartCard.compareBars(chart.sample.summaries(now: Date()), metric: metric)
        }
        let zero = try video("zero", views: 0, rate: 0)
        let fast = try video("fast", views: 100, rate: 100)
        let noRate = try video("unknown", views: 42, rate: nil)
        let mixed = try require(bars([zero, fast, noRate], .velocity).first)
        try expectEqual(mixed.value, 50)
        try expectEqual(mixed.sampleCount, 2)
        for metric: TrafficCompareMetric in [.median, .velocity, .ceiling, .totalSplit] {
            let measured = try require(bars([zero], metric).first)
            try expectEqual(measured.value, 0)
            try expectEqual(measured.sampleCount, 1)
            try expect(bars([try video("missing", views: nil, rate: nil)], metric).isEmpty, "Unknown metric appeared measured")
        }
    }

    @MainActor static func testCreativeToolSelection() throws {
        var activity = CreativeToolActivity()
        let a = try require(activity.start("Mining A"))
        activity = CreativeToolActivity()
        let b = try require(activity.start("Mining B"))
        let post = PostKey(platform: .tiktok, postId: "123")
        let old = VoCInsights(objections: ["A"], featureRequests: [], verbatimPhrases: [], generatedByModel: false)
        activity.finish(a, with: .init(status: .succeeded("A"), report: VoCReport(post: post, topic: nil, texts: ["A"], saved: nil, insights: old)))
        try expectEqual(activity.status, .busy("Mining B"))
        try expect(activity.report == nil, "Old customer quotes appeared on B")
        let own = VoCInsights(objections: ["B"], featureRequests: [], verbatimPhrases: [], generatedByModel: false)
        activity.finish(b, with: .init(status: .succeeded("B"), report: VoCReport(post: post, topic: nil, texts: ["B"], saved: nil, insights: own)))
        try expectEqual(activity.report?.insights.objections, ["B"])
        try expectEqual(activity.status, .succeeded("B"))
    }

    @MainActor static func testCommentCollectionOutcomes() async throws {
        let targets = try (1...4).map { try decodeVideo(platform: "tiktok", postId: String($0), handle: "alice") }
        let mixed = await CommentMiner.scrapeCommentsForVideos(targets, localBaseURL: "http://fixture.invalid", httpLoader: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            let id = URL(string: body["url"] as! String)!.lastPathComponent
            if id == "1" { throw URLError(.notConnectedToInternet) }
            let html = id == "2" ? "{}" : #"{"comments":[{"text":"Please add offline mode"}]}"#
            let data = try JSONSerialization.data(withJSONObject: ["data":["html":html, "markdown":"", "links":[]]])
            return (data, makeHTTPResponse(url: request.url!))
        })
        let saved = await CommentMiner.saveBatch(videos: targets, results: mixed) { video, items in
            if video.postId == "3" { throw CocoaError(.fileWriteUnknown) }
            return .init(saved: items.count, refresh: .available(items.map(\.text)))
        }
        try expectEqual(saved.savedComments, 1)
        try expectEqual(saved.savedPosts, 1)
        try expectEqual(saved.failures.count, 2)
        try expect(saved.failures[0].contains("TikTok 1") && saved.failures[1].contains("TikTok 3"), "Missing per-post failure")
        for (target, expected) in [(targets[0], 1), (targets[1], 0)] {
            let report = await CommentMiner.saveBatch(videos: [target], results: mixed) { _, _ in throw TestFailure(description: "unexpected save") }
            try expectEqual(report.savedPosts, 0)
            try expectEqual(report.failures.count, expected)
        }
    }

    @MainActor static func testLessonPublicationRetry() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "clip.mov")
            try Data([7]).write(to: movie)
            let check = root.appending(path: "check.json")
            let payload: [String: Any] = ["platform":"tiktok", "creator":"alice", "checkedAt":1000, "source":"fixture",
                "status":"complete", "videos":[["postId":"42", "topic":"coffee", "moviePath":movie.path, "views":42]]]
            try JSONSerialization.data(withJSONObject: payload).write(to: check)
            _ = try await runner(["record-check", check.path])
            let video = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            let analysis = CreativeDeconstruction(hookType:"demo", hookSummary:"Intro", creativeFormat:"Tutorial", marketingAngle:"demo",
                appRevealTiming:"start", cta:"Try", onScreenHookText:[], transcriptExcerpt:"sample", generatedByModel:false)
            let sidecar = root.appending(path: "lesson.json")
            let original = try JSONSerialization.data(withJSONObject: ["recordingId":"tiktok:42", "movie":"clip.mov"])
            try original.write(to: sidecar)
            let failing = CatalogStore(cliRunner: { _ in throw CocoaError(.fileWriteUnknown) })
            do {
                try await failing.tagVideo(video, brand:nil, format:nil, hook:nil, cta:nil, deconstruction:analysis)
                throw TestFailure(description: "Catalog rejection was hidden")
            } catch is CocoaError {}
            try expectEqual(try Data(contentsOf: sidecar), original)
            try Data("{".utf8).write(to: sidecar)
            let receipt = try await store.tagVideo(video, brand:nil, format:nil, hook:nil, cta:nil, deconstruction:analysis)
            try expect(receipt.warning?.contains("lesson.json") == true, "Sidecar failure was hidden")
            let saved = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            try expectEqual(saved.deconstruction, analysis)
            try original.write(to: sidecar)
            let batch = BatchDeconstructionRunner()
            let deps = BatchDeconstructionDependencies(downloadVideo: { _ in throw TestFailure(description:"unexpected download") },
                latestVideo: { _ in saved }, deconstruct: { _ in throw TestFailure(description:"unexpected regeneration") },
                reconcileLesson: { try await store.reconcileLesson(for: $0) },
                tagVideo: { _, _ in throw TestFailure(description:"unexpected catalog rewrite") })
            await batch.start(videos:[saved], dependencies:deps)?.value
            try expect(!CreativeDeconstructor.needsLessonPublication(saved), "Retry left a stale lesson")
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecar)) as? [String: Any]
            try expectEqual((json?["deconstruction"] as? [String: Any])?["transcriptExcerpt"] as? String, "sample")
            try expect(batch.start(videos:[saved], dependencies:deps) == nil, "Already published lesson was retried")

            try FileManager.default.removeItem(at: sidecar)
            do {
                try await store.reconcileLesson(for: saved.postKey)
                throw TestFailure(description: "Retry claimed a missing sidecar")
            } catch let error as NSError where error.localizedDescription.contains("no longer available") {}
            try original.write(to: sidecar)
            _ = try await runner(["delete-topic","coffee"])
            await batch.start(videos:[saved], dependencies:deps)?.value
            guard case .finished(0, 1, false, _) = batch.state else {
                throw TestFailure(description: "Missing post counted as a published lesson")
            }
            try expectEqual(try Data(contentsOf: sidecar), original)

        }
    }
}

extension CatalogTests {
    @MainActor static func testDeletedRefresh() async throws {
        try await withCatalog { _, runner in
            let gate = AsyncGate()
            let suite = UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let html = #"<script type="application/json">{"itemList":[{"id":"11000000000","author":{"uniqueId":"other"},"video":{"duration":20},"desc":"Coffee","stats":{"playCount":999},"createTime":100}]}</script>"#
            let posts = FirecrawlLocalScraper.parseTopicVideos(from: .init(markdown: "", html: html, links: []), primaryOnly: true)
            let initial = try await CatalogClient.recordChecks(posts: posts, topic: "coffee", source: "seed", session: .anonymous, now: Date(timeIntervalSince1970: 1000), runner: runner)
            try expectEqual(initial.saved, 1)
            try await CatalogClient.setTopicState(term: "coffee", state: .saved, runner: runner)
            let store = CatalogStore(cliRunner: { args in
                if args.first == "record-checks" { try await gate.signalStartedAndWait() }
                return try await runner(args)
            }, httpLoader: try fixtureLoader(search: html), defaults: prefs, now: { Date(timeIntervalSince1970: 2000) })
            try await store.reload()
            try expectEqual(store.keptNiches, ["coffee"])
            let refresh = Task { await store.runQuietBackgroundRefresh(baseURL: "http://fixture.invalid") }
            await gate.waitUntilStarted()
            await store.deleteTopic("coffee")?.value
            await gate.releaseAll()
            await refresh.value
            try expectEqual(store.allSearchTerms, [])
            try expectEqual(store.lastBatchRefresh, nil)
            try expect(store.error?.contains("changed since") == true, "Stale scheduled work was acknowledged")
            try expect(try await CatalogClient.fetchLibrary(runner: runner).videos.isEmpty, "Deleted post returned after refresh")
        }
    }

    @MainActor static func testDashboardPostResolution() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            func observe(_ at: Int, views: Int, account: String?) async throws {
                let file = root.appending(path: "check.json")
                var body: [String: Any] = ["platform":"tiktok", "creator":"alice", "source":"test", "status":"complete", "singlePost":true,
                    "checkedAt":at, "videos":[["postId":"42", "title":account ?? "Public", "topic":"coffee", "views":views]]]
                if let account { body["sessionMode"] = "authenticated"; body["sessionLabel"] = account }
                try JSONSerialization.data(withJSONObject: body).write(to: file)
                _ = try await runner(["record-check", file.path])
            }
            try await observe(1000, views: 42, account: nil)
            try await observe(2000, views: 999, account: "Work")
            try await store.reload()
            let key = try require(store.library.videos.first).postKey
            let selected = try require(store.library.video(key, in: .anonymous))
            try expectEqual(selected.views, 42)
            try expectEqual(store.library.video(key, in: .account("Work"))?.title, "Work")
            try expectEqual(store.library.video(key, in: .account("Other"))?.views, nil)
            let movie = root.appending(path: "download.mp4")
            let batch = BatchDeconstructionRunner()
            var dependencies = store.batchDeconstruction(in: .anonymous) { video in
                try Data([42]).write(to: movie)
                _ = try await runner(["attach-movie", video.postId, movie.path])
                try await store.reload()
                return MediaDownloadReceipt(savedPath: movie.path)
            }
            dependencies.deconstruct = { video in
                try expectEqual(video.views, 42)
                let path = try require(video.localMedia.fileURL)
                try expectEqual(try Data(contentsOf: path), Data([42]))
                return CreativeDeconstruction(hookType:"Demo", hookSummary:"Intro", creativeFormat:"Tutorial", marketingAngle:"coffee",
                    appRevealTiming:"start", cta:"Try", onScreenHookText:[], transcriptExcerpt:"sample", generatedByModel:false)
            }
            await batch.start(videos: [selected], dependencies: dependencies)?.value
            guard case .finished(1, 0, false, _) = batch.state else { throw TestFailure(description: "Failed first analysis after download") }
            try expectEqual(store.library.video(key, in: .anonymous)?.deconstruction?.creativeFormat, "Tutorial")
            await store.deleteTopic("coffee")?.value
            try expect(store.library.video(key, in: .anonymous) == nil, "Inspector retained deleted selection")
        }
    }

    static func testAdSaveAcknowledgement() throws {
        let initial = AdTagDraft(video: try decodeVideo(platform:"youtube",postId:"42",handle:"alice"))
        var submission = initial
        submission.brand = "Acme"
        var pending = submission.pendingFields(from: initial)
        var external = initial
        external.format = "Interview"
        let undo = initial.rebased(from: initial, onto: external, pending: &pending)
        try expectEqual(undo.brand, "")
        try expectEqual(undo.format, "Interview")
        var acknowledged = external
        acknowledged.brand = "Acme"
        let next = undo.rebased(from: external, onto: acknowledged, pending: &pending)
        try expectEqual(next.pendingFields(from: acknowledged)[\.brand], "")
        try expect(pending.isEmpty, "Acknowledged edit remained pending")
    }

    static func testDirectoryAttachment() throws {
        try withDirectory { root in
            let movie = root.appending(path: "clip.mov")
            let original = Data([42])
            try original.write(to: movie)
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(script:"Coffee", prompt:"", sourceVideoPath: movie.path)
            let dir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            try FileManager.default.removeItem(at: movie)
            try FileManager.default.createDirectory(at: movie, withIntermediateDirectories: false)
            try Data([7]).write(to: movie.appending(path:"unrelated"))
            do {
                _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
                throw TestFailure(description: "Directory published as footage")
            } catch is CocoaError {}
            try expectEqual(try Data(contentsOf: dir.appending(path:"assets/source.mov")), original)
        }
    }

    static func testExportFolderCase() throws {
        try withDirectory { root in
            let fm = FileManager.default
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(script:"Coffee",prompt:"",sourceVideoPath:nil)
            board.title = "Coffee"
            let first = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let renamed = root.appending(path:"COFFEE")
            try fm.moveItem(at: first, to: renamed)
            try Data([9]).write(to: renamed.appending(path:"music.txt"))
            let caseInsensitive = fm.fileExists(atPath: first.path)
            var other = board
            other.id = UUID().uuidString
            let otherDir = try VideoCreatorWorkspaceIO.exportProject(storyboard: other, to: root)
            let next = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            try expect(next != otherDir, "Export used a different board's folder")
            if caseInsensitive {
                try expectEqual(next.lastPathComponent, "COFFEE")
                try expectEqual(try Data(contentsOf: next.appending(path:"music.txt")), Data([9]))
            } else {
                try expect(next != renamed, "A distinct case-sensitive name was claimed")
            }
        }
    }

    static func testRenderedExport() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appending(path:"input.mp4")
        let playable = try Data(contentsOf: URL(fileURLWithPath: "fixtures/role-study.mp4"))
        try playable.write(to: source)
        let npx = root.appending(path:"fixture-render")
        try "#!/bin/sh\ncp assets/source.mp4 \"$5\"\n".write(to:npx,atomically:true,encoding:.utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath:npx.path)
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script:"Coffee",prompt:"",sourceVideoPath:source.path)
        board.title = "Coffee"
        let first = try VideoCreatorWorkspaceIO.exportProject(storyboard:board,to:root)
        let rendered = try await VideoCreatorWorkspaceIO.renderMP4(projectDir:first,storyboard:board,npxURL:npx)
        try Data([1]).write(to:first.appending(path:"music.txt"))
        board.sourceVideoPath = nil
        let next = try VideoCreatorWorkspaceIO.exportProject(storyboard:board,to:root)
        try expectEqual(try Data(contentsOf: rendered), playable)
        try expect(!fm.fileExists(atPath:next.appending(path:"coffee.mp4").path), "Detached render leaked")
        try expect(!fm.fileExists(atPath:next.appending(path:"assets/source.mp4").path), "Detached source leaked")
        try expectEqual(try Data(contentsOf: next.appending(path:"music.txt")), Data([1]))
        try expectEqual(try VideoCreatorWorkspaceIO.exportProject(storyboard:board,to:root), next)
        board.sourceVideoPath = source.path
        try Data([17]).write(to:source)
        let changed = try VideoCreatorWorkspaceIO.exportProject(storyboard:board,to:root)
        try expect(!fm.fileExists(atPath:changed.appending(path:"coffee.mp4").path), "Replacement inherited an older render")
        try expectEqual(try Data(contentsOf: changed.appending(path:"assets/source.mp4")), Data([17]))

        // Replace the project directory after the renderer reads the clip but before it publishes.
        try playable.write(to: changed.appending(path: "fixture.mp4"))
        let lateRenderer = """
        #!/bin/sh
        set -e
        cp fixture.mp4 "$5"
        mv "$PWD" "$PWD.previous"
        mkdir "$PWD"
        """
        try lateRenderer.write(to: npx, atomically: false, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: npx.path)
        do {
            _ = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: changed, storyboard: board, npxURL: npx)
            throw TestFailure(description: "A superseded render was published")
        } catch let error as NSError where error.domain == "VideoCreator" && error.code == 2 {}
        try expect(!fm.fileExists(atPath: changed.appending(path: "coffee.mp4").path), "Late render entered the replacement project")
    }

    static func testMixedBriefAttribution() throws {
        let long = try decodeVideo(platform:"youtube",postId:"long",handle:"longmaker",title:"Coffee walkthrough")
        let analysis = CreativeDeconstruction(hookType:"Demo", hookSummary:"Intro", creativeFormat:"Tutorial", marketingAngle:"coffee",
            appRevealTiming:"start", cta:"Try", onScreenHookText:[], transcriptExcerpt:"sample", generatedByModel:false)
        let row: [String: Any] = ["platform":"youtube", "postId":"short", "creatorId":"shortmaker", "handle":"shortmaker",
            "title":"Coffee #shorts", "checkedAt":100, "deconstructionJson":String(decoding:try JSONEncoder().encode(analysis),as:UTF8.self)]
        let short = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject:row))
        try expectEqual(short.deconstruction, analysis)
        let refs = [long, short].map { BriefReferenceItem(video:$0,outlierNote:nil) }
        try expectEqual(refs.map(\.rankingWindow), [.youtubeLong,.youtubeShorts])
        try expectEqual(refs.last?.creativeFormat, "Tutorial")
        let brief = CreativeBriefGenerator.instantBrief(topic:"coffee",platform:"YouTube",format:.mixed,items:refs)
        try expect(brief.coreAngle.contains("pillar video (modeled on @longmaker)") && brief.coreAngle.contains("Shorts (modeled on @shortmaker)"), "Incorrect mixed brief references")
    }
}

extension CatalogTests {
    static func testDiscoveredCopyReplacement() throws {
        let other = try decodeVideo(platform: "youtube", postId: "other", handle: "bar", title: "Another longer caption", views: 20)
        func rows(_ title: String, views: Int, search: String = "") throws -> [String] {
            let edited = try decodeVideo(platform: "youtube", postId: "edited", handle: "foo", title: title, views: views)
            return DiscoveredCopyCollector.visibleSnippets(in: Library(videos: [edited, other]), topic: nil,
                                                          kind: .caption, search: search).map(\.body)
        }
        try expectEqual(try rows("Original coffee caption", views: 30), ["Original coffee caption", "Another longer caption"])
        try expectEqual(try rows("Revised coffee caption", views: 10), ["Another longer caption", "Revised coffee caption"])
        try expectEqual(try rows("Revised coffee caption", views: 10, search: " ORIGINAL "), [])
        try expectEqual(try rows("Revised coffee caption", views: 10, search: "@FOO"), ["Revised coffee caption"])
    }

    static func testSpeechDraftRestoration() throws {
        let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let words = [
            TimedWord(id: "speech-0", word: "First", start: 1, duration: 0.4),
            TimedWord(id: "speech-1", word: "Second", start: 15.4, duration: 0.2)
        ]
        func board(_ prompt: String, _ words: [TimedWord]) -> HyperframesStoryboard {
            HyperframesStoryboardGenerator.deterministicStoryboard(script: "First second", prompt: prompt,
                sourceVideoPath: "coffee.mov", transcribedWords: words, id: "draft")
        }
        let short = board("15s opener", words)
        try expectEqual(short.timedWords, [words[0]])
        var draft = VideoCreatorWorkspaceIO.DraftState(prompt: short.prompt, script: short.script, aspect: short.aspect,
            style: short.style, sourceVideoPath: short.sourceVideoPath, storyboard: short, transcribedWords: words)
        func reopened() throws -> [TimedWord] {
            VideoCreatorWorkspaceIO.saveDraft(draft, defaults: defaults)
            guard let saved = VideoCreatorWorkspaceIO.loadDraft(defaults: defaults) else { throw TestFailure(description: "Lost draft") }
            return saved.sourceWords
        }
        try expectEqual(try board("30s opener", reopened()), board("30s opener", words))
        draft.transcribedWords = nil // Synthesized Codable omits this key, matching the legacy draft format.
        try expectEqual(try reopened(), [words[0]])
        draft.sourceVideoPath = "other.mov"
        try expectEqual(try reopened(), [])
        draft.sourceVideoPath = short.sourceVideoPath
        draft.storyboard = board(short.prompt, [])
        try expectEqual(try reopened(), [])
        draft.transcribedWords = words
        draft.sourceVideoPath = nil
        try expectEqual(try reopened(), [])
    }

    static func testClipSpeechIntervals() throws {
        let words = [29.0, 29.75, 29.98, 30.0, 30.1].enumerated().map { index, time in
            TimedWord(id: "speech-\(index)", word: "word", start: time, duration: 0.25)
        }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "word", prompt: "30s opener", transcribedWords: words)
        try expectEqual(board.timedWords.map(\.id), words.prefix(3).map(\.id))
        try expectEqual(board.timedWords.map { $0.start + $0.duration }, [29.25, 30, 30])
        let silent = HyperframesStoryboardGenerator.deterministicStoryboard(script: "word", prompt: "30s opener", transcribedWords: Array(words.suffix(2)))
        try expectEqual(silent.timedWords, [])
        let estimated = HyperframesStoryboardGenerator.deterministicStoryboard(script: "word", prompt: "30s opener")
        try expectEqual(estimated.timedWords.map(\.word), ["word"])
    }

    @MainActor static func testCreatorSuccessArtifact() throws {
        try withDirectory { root in
            let coordinator = VideoCreatorCoordinator()
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Coffee", prompt: "")
            coordinator.exportProject(board, to: root)
            guard case .succeeded(_, let folder?) = coordinator.status else { throw TestFailure(description: "Missing exported folder") }
            try expect(FileManager.default.fileExists(atPath: folder.appending(path: "index.html").path), "Missing exported file")
            coordinator.status = coordinator.stagePreview(success: .succeeded("Generated Tea"), stage: {}, clearPreview: {})
            try expectEqual(coordinator.status, .succeeded("Generated Tea", artifact: nil))
            let mp4 = folder.appending(path: "tea.mp4")
            coordinator.status = .succeeded("Rendered", artifact: mp4)
            guard case .succeeded(_, let selected) = coordinator.status else { throw TestFailure(description: "Missing render success") }
            try expectEqual(selected, mp4)
        }
    }

    @MainActor static func testCommittedBatchCancellation() async throws {
        let creator = try decodeCreator(id: "a", displayName: "A", accounts: [
            ("tiktok", "alice", nil), ("tiktok", "studio", nil), ("tiktok", "reviews", nil), ("youtube", "alice", nil)
        ])
        for (followers, partial) in [(false, false), (false, true), (true, false)] {
            var writes = 0, scheduled = false
            let runner = BatchRefreshRunner()
            let plan = BatchRefreshPlan(terms: followers ? [] : ["coffee", "tea"], includeTikTok: true, includeYouTube: false,
                                        includeTrackedCreators: true, trackedCreators: [creator], localBaseURL: "unused")
            let deps = BatchRefreshDependencies(scrapeTikTok: { _, _, _ in .init(posts: []) }, scrapeYouTube: { _, _, _ in .init(posts: []) },
                importPosts: { _, _, _, _ in
                    writes += 1
                    runner.cancel()
                    if partial { throw CatalogSaveIssues(saved: 2, errors: ["one rejected"]) }
                    return 2
                }, fetchFollowers: { _, _ in
                    writes += 1
                    runner.cancel()
                    return 3
                }, latestLibrary: { Library() }, recordRefreshNow: { scheduled = true })
            await runner.start(plan: plan, librarySnapshot: Library(), dependencies: deps)?.value
            guard case .finished(let completed, _, let summary, true, let logs, _) = runner.state else {
                throw TestFailure(description: "Cancellation was lost")
            }
            try expectEqual(writes, 1)
            try expectEqual(completed, 1)
            try expectEqual(logs.first?.succeeded, !partial)
            try expect(summary.contains(followers ? "0 video snapshot(s) saved, 3 account(s) updated" : "2 video snapshot(s) saved"), summary)
            try expect(!scheduled, "Cancelled run advanced the schedule")
        }
    }

    @MainActor static func testCommittedReloadFailure() async throws {
        try await withCatalog { _, sqlite in
            let creator = try decodeCreator(id: "a", displayName: "A", accounts: [("youtube", "alice", nil)])
            let suite = UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let post = NichePost(rank: 1, platform: .youtube, postId: "abcdefghijk", handle: CreatorHandle("alice"),
                session: .anonymous, caption: "Coffee", postUrl: "https://www.youtube.com/watch?v=abcdefghijk",
                thumbnailUrl: nil, publishedAt: nil, hashtags: [], views: 10, likes: nil, comments: nil, shares: nil)
            for followers in [false, true] {
                for cancelReload in [false, true] {
                    let store = CatalogStore(cliRunner: { args in
                        if args == ["library"] {
                            if cancelReload { throw URLError(.cancelled) }
                            throw TestFailure(description: "fixture read failure")
                        }
                        return try await sqlite(args)
                    }, httpLoader: { req in
                        (Data(#"{"subscriberCountText":{"simpleText":"101 subscribers"}}"#.utf8), makeHTTPResponse(url: req.url!))
                    }, defaults: prefs)
                    let runner = BatchRefreshRunner()
                    let plan = BatchRefreshPlan(terms: followers ? [] : ["coffee"], includeTikTok: false, includeYouTube: true,
                                                includeTrackedCreators: followers, trackedCreators: [creator], localBaseURL: "unused")
                    var scheduled = false
                    let deps = BatchRefreshDependencies(scrapeTikTok: { _, _, _ in .init(posts: []) }, scrapeYouTube: { _, _, _ in .init(posts: [post]) },
                        importPosts: { try await store.importNichePosts($0.posts, topic: $1, source: $2, session: $3, observedAt: $0.observedAt) },
                        fetchFollowers: { try await store.fetchAndSaveFollowers(platform: $0, handles: $1) },
                        latestLibrary: { Library() }, recordRefreshNow: { scheduled = true })
                    await runner.start(plan: plan, librarySnapshot: Library(), dependencies: deps)?.value
                    guard case .finished(_, _, let summary, let cancelled, let logs, _) = runner.state else {
                        throw TestFailure(description: "Missing reload outcome")
                    }
                    try expectEqual(cancelled, cancelReload)
                    try expectEqual(logs.first?.succeeded, false)
                    try expect(logs.first?.detail.contains("Library reload") == true, summary)
                    try expect(!scheduled && summary.contains(followers ? "1 account(s) updated" : "1 video snapshot(s) saved"), summary)
                    let library = try await CatalogClient.fetchLibrary(runner: sqlite)
                    if followers { try expectEqual(library.followerCount(platform: .youtube, handle: CreatorHandle("alice")), 101) }
                    else { try expectEqual(library.videos.map(\.postId), ["abcdefghijk"]) }
                }
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testQuietRefreshReplacement() async throws {
        let old = AsyncGate(), fresh = AsyncGate(), writes = RecordingBox<String>()
        let suite = UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        BatchRefreshStore.saveSchedule(.daily, defaults: defaults)
        let library = Data(#"{"savedNiches":["coffee"],"savedTopicRevisions":{"coffee":"one"},"videos":[{"platform":"youtube","postId":"abcdefghijk","creatorId":"alice","handle":"alice","checkedAt":1000,"topic":"coffee"}]}"#.utf8)
        let html = #"<script type="application/json">{"itemList":[{"id":"11000000000","author":{"uniqueId":"old"},"video":{"duration":20},"desc":"Coffee","stats":{"playCount":999},"createTime":100}]}</script>"#
        let late = try JSONSerialization.data(withJSONObject: ["data": ["html": html, "markdown": "", "links": []]])
        let empty = Data(#"{"data":{"markdown":"No results found"}}"#.utf8)
        let now = Date(timeIntervalSince1970: 10_000)
        let store = CatalogStore(cliRunner: { args in
            if args == ["library"] { return library }
            if args.first == "record-checks", let empty = try? acknowledgeEmptyBatch(args, revisions: ["coffee":"one"]) { return empty }
            await writes.append(args[0])
            return Data("1".utf8)
        }, httpLoader: { request in
            let url = request.url!
            var body = empty
            if request.httpMethod == "POST" {
                let isOld = url.host == "old.invalid"
                // This transport can deliver its first response even after the caller cancels it.
                let gate = isOld ? old : fresh
                try await Task.detached { try await gate.holdFirstCall() }.value
                if isOld { body = late }
            }
            return (body, makeHTTPResponse(url: url))
        }, defaults: defaults, now: { now })
        try await store.reload()
        let first = store.checkFirecrawlHealth(baseURL: "http://old.invalid")
        await old.waitUntilStarted()
        let second = store.checkFirecrawlHealth(baseURL: "http://fresh.invalid")
        await fresh.waitUntilStarted()
        await old.releaseAll()
        await first.value
        let stateBeforeRelease = store.loadState
        let dateBeforeRelease = BatchRefreshStore.lastRefreshDate(defaults: defaults)
        await fresh.releaseAll()
        await second.value
        guard case .backgroundRefreshing = stateBeforeRelease else { throw TestFailure(description: "Old request cleared the new refresh") }
        try expectEqual(await writes.snapshot(), [])
        try expectEqual(dateBeforeRelease, nil)
        try expectEqual(BatchRefreshStore.lastRefreshDate(defaults: defaults), now)
        guard case .ready = store.loadState else { throw TestFailure(description: "Refresh indicator did not clear") }
    }

    static func testRenderCancellationBoundaries() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        board.title = "Tea"
        let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        let renderer = root.appending(path: "renderer")
        let marker = project.appending(path: "render.pid")
        func script(_ body: String) throws {
            try ("#!/bin/sh\n" + body + "\n").write(to: renderer, atomically: false, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: renderer.path)
        }
        let renderBoard = board
        @Sendable func render() async throws -> URL {
            try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: renderBoard, npxURL: renderer)
        }
        func waitUntil(_ predicate: () async -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !(await predicate()) {
                guard ContinuousClock.now < deadline else { throw TestFailure(description: "Renderer fixture timed out") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        try script("echo $$ > render.pid\nexec /bin/sleep 8")
        let beforeStart = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await render()
        }
        do { _ = try await beforeStart.value; throw TestFailure(description: "Precancelled render succeeded") }
        catch is CancellationError {}
        try expect(!fm.fileExists(atPath: marker.path), "Renderer launched after cancellation")

        func pid() -> Int32? {
            (try? String(contentsOf: marker, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        let running = Task { try await render() }
        try await waitUntil { pid() != nil }
        running.cancel()
        try await waitUntil { pid().map { kill($0, 0) < 0 && errno == ESRCH } == true }
        do { _ = try await running.value; throw TestFailure(description: "Running render survived cancellation") }
        catch is CancellationError {}
        try fm.removeItem(at: marker)

        let fd = open(root.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw TestFailure(description: "Cannot open export root") }
        defer { close(fd) }
        try expectEqual(flock(fd, LOCK_EX), 0)
        try fm.copyItem(at: URL(fileURLWithPath: "fixtures/role-study.mp4"), to: root.appending(path: "fixture.mp4"))
        try script("cp ../fixture.mp4 \"$5\"\necho $$ > render.pid")
        let cancelled = RecordingBox<Bool>()
        let publishing = Task {
            do { _ = try await render(); await cancelled.append(false) }
            catch is CancellationError { await cancelled.append(true) }
        }
        try await waitUntil { pid().map { kill($0, 0) < 0 && errno == ESRCH } == true }
        publishing.cancel()
        try await waitUntil { !(await cancelled.snapshot()).isEmpty }
        try await publishing.value
        try expectEqual(await cancelled.snapshot(), [true])
        try expect(!fm.fileExists(atPath: project.appending(path: "tea.mp4").path), "Cancelled output published")
        try expect(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".render-") }, "Staged output leaked")
    }

    static func testBoundedSaveCounts() async throws {
        let video = try decodeVideo(platform: "youtube", postId: "abcdefghijk", handle: "alice")
        let comment = ScrapedCommentItem(author: nil, text: "Coffee!", likes: nil)
        for response in ["0", "1\n", "", "updated", "-1", "2"] {
            let run: CLICommandRunner = { _ in Data(response.utf8) }
            for followers in [true, false] {
                do {
                    let count = followers
                        ? try await CatalogClient.setFollowersBatch(platform: .youtube, counts: [CreatorHandle("alice"): 7], runner: run)
                        : try await CatalogClient.saveComments(video: video, comments: [comment], runner: run)
                    try expect(["0", "1\n"].contains(response), "Accepted invalid acknowledgement \(response)")
                    try expectEqual(count, response == "0" ? 0 : 1)
                } catch let error as CocoaError where error.code == .coderReadCorrupt {
                    try expect(!["0", "1\n"].contains(response), "Rejected a valid count")
                }
            }
        }
    }

    @MainActor static func testFollowerZeroRefresh() async throws {
        try await withCatalog { _, sqlite in
            let suite = UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            let alice = CreatorHandle("alice"), unknown = CreatorHandle("unknown")
            let store = CatalogStore(cliRunner: sqlite, httpLoader: { req in
                let url = req.url!
                let body: String
                if url.path == "/@alice" {
                    body = url.host?.contains("youtube") == true
                        ? #"{"subscriberCountText":{"simpleText":"0 subscribers"}}"# : #"{"followerCount":0}"#
                } else { body = #"{"data":{"markdown":""}}"# }
                return (Data(body.utf8), makeHTTPResponse(url: url))
            }, defaults: prefs)
            for platform in [Platform.tiktok, .youtube] {
                try await store.saveNicheMetadata(query: "coffee", platform: platform, session: .anonymous, suggestions: nil,
                    users: [ScrapedNicheUser(handle: "alice", displayName: nil, followers: platform == .youtube ? "80 subscribers" : "80 followers", bio: nil)])
                _ = try await CatalogClient.setFollowersBatch(platform: platform, counts: [alice: 99], runner: sqlite)
                try await store.reload()
                try expectEqual(store.library.followerCount(platform: platform, handle: alice), 99)
                let count = try await store.fetchAndSaveFollowers(platform: platform, handles: [alice, unknown])
                try expectEqual(count, 1)
                try expectEqual(store.library.followerCount(platform: platform, handle: alice), 0)
                try expectEqual(store.library.followerCount(platform: platform, handle: unknown), nil)
                try expect(store.library.punchAboveWeight(views: 90, platform: platform, handle: alice) == nil, "Zero denominator")
            }
        }
    }

    @MainActor static func testChannelCountUnits() async throws {
        func card(_ handle: String, videos: String, subscribers: String?) -> [String: Any] {
            var fields: [String: Any] = ["navigationEndpoint": ["browseEndpoint": ["canonicalBaseUrl": "/@" + handle]],
                                        "videoCountText": ["simpleText": videos]]
            if let subscribers { fields["subscriberCountText"] = ["runs": [["text": subscribers]]] }
            return ["channelRenderer": fields]
        }
        let cards = [card("mixed", videos: "12 videos", subscribers: "900 subscribers"),
                     card("videoonly", videos: "15 videos", subscribers: nil),
                     card("legacy", videos: "2K subscribers", subscribers: nil),
                     card("wrongunit", videos: "5 videos", subscribers: "2K followers")]
        let json = try JSONSerialization.data(withJSONObject: ["contents": cards])
        let html = "<script>var ytInitialData=" + String(decoding: json, as: UTF8.self) + ";</script>"
        let users = try await YouTubeLocalScraper.scrapeTopCreators(topic: "coffee", localBaseURL: "http://fixture.invalid",
                                                                    httpLoader: fixtureLoader(search: html))
        try expectEqual(users.map(\.followers), ["900 subscribers", nil, "2K subscribers", nil])
        try await withCatalog { store, _ in
            let old = ScrapedNicheUser(handle: "old", displayName: nil, followers: "48 videos", bio: nil)
            try await store.saveNicheMetadata(query: "coffee", platform: .youtube, session: .anonymous, suggestions: nil, users: users + [old])
            for (name, count): (String, Int?) in [("mixed", 900), ("videoonly", nil), ("legacy", 2000), ("old", nil)] {
                try expectEqual(store.library.followerCount(platform: .youtube, handle: CreatorHandle(name)), count)
            }
        }
    }
}

extension CatalogTests {
    static func testDashboardRecency() throws {
        let end = 900_000.0, window = 7 * 86_400.0, now = Date(timeIntervalSince1970: end)
        let start = end - window
        let dates: [Double?] = [nil, start - 1, start, start + 1, end - 1, end, end + 1]
        try expectEqual(dates.map { AnalyticsCore.isWithinRecency($0, maxAgeSeconds: window, now: now) },
                        [false, false, true, true, true, true, false])
        try expect(dates.allSatisfy { AnalyticsCore.isWithinRecency($0, maxAgeSeconds: nil, now: now) }, "All Time lost a catalog post")
        try expectEqual(dates.map { AnalyticsCore.compactAgeText(for: $0, now: now) },
                        [nil, "7d", "7d", "6d", "0d", "0d", nil])
    }

    static func testDashboardRanks() throws {
        func post(_ id: String, views: Int, published: Double? = nil, rate: Double? = nil, delta: Int? = nil) throws -> Video {
            var fields: [String: Any] = ["platform": "tiktok", "postId": id, "creatorId": id, "handle": id,
                                         "checkedAt": 900_000, "views": views]
            fields["publishedAt"] = published
            fields["viewsPerDay"] = rate
            fields["previousViews"] = delta.map { views - $0 }
            fields["viewsDelta"] = delta
            return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let now = Date(timeIntervalSince1970: 900_000)
        let recent = try post("recent", views: 500, published: 899_000, rate: 1, delta: 25)
        let older = try post("older", views: 2_000, published: 36_000, rate: 700, delta: -2)
        let undated = try post("undated", views: 10_000)
        let flat = try post("flat", views: 20, rate: 0, delta: 0)
        let zero = try post("zero", views: 0, published: 899_000, delta: 0)
        let future = try post("future", views: 80, published: 901_000)
        let posts = [undated, older, flat, future, recent, zero]
        try expectEqual(posts.map { AnalyticsCore.effectiveViewsPerDay(for: $0, now: now) }, [nil, 200, 0, nil, 500, 0])
        for input in [posts, Array(posts.reversed())] {
            try expectEqual(AnalyticsCore.rankedByVelocity(input, now: now).map(\.postId),
                            ["recent", "older", "flat", "zero", "undated", "future"])
            try expectEqual(AnalyticsCore.rankedByMomentum(input).map(\.postId),
                            ["recent", "flat", "zero", "older", "undated", "future"])
        }
    }

    static func testZeroRatios() throws {
        let creator = try decodeCreator(id: "a", displayName: "A", accounts: [("tiktok", "alice", 20), ("youtube", "alice", 0)])
        let library = Library(creators: [creator])
        let handle = CreatorHandle("alice")
        func ratio(_ views: Int?, _ platform: Platform = .tiktok) -> Double? {
            library.punchAboveWeight(views: views, platform: platform, handle: handle)?.ratio
        }
        try expectEqual(ratio(0), 0)
        try expectEqual(ratio(100), 5)
        try expectEqual(ratio(nil), nil)
        try expectEqual(ratio(-1), nil)
        try expectEqual(ratio(100, .youtube), nil)
        try expectEqual(library.punchAboveWeight(views: 0, platform: .tiktok, handle: CreatorHandle("unknown"))?.ratio, nil)
    }

    static func testScorecardReachHighlight() throws {
        let videos = try [("zero", 0), ("coffee", 400)].map { name, views in
            try decodeVideo(platform: "tiktok", postId: name, handle: "owner", title: name, views: views)
        }
        let rows = AnalyticsCore.scorecardRows(for: ["absent", "zero", "coffee"], videos: videos, savedNiches: [], scope: .anonymous)
        try expectEqual(NicheScorecardRow.highestMedianReach(in: rows, format: .ytShorts)?.term, nil)
        try expectEqual(NicheScorecardRow.highestMedianReach(in: Array(rows.prefix(2)), format: .all)?.term, "zero")
        let best = NicheScorecardRow.highestMedianReach(in: rows, format: .tiktok)
        try expectEqual(best?.channel, "TikTok")
        try expectEqual(best?.term, "coffee")
        try expectEqual(best?.median, 400)
    }

    static func testCreatorLift() throws {
        func cohort(_ views: [Int]) -> [CreatorAggregationInput] {
            views.enumerated().map { index, count in
                let id = String(index)
                return CreatorAggregationInput(platform: .tiktok, handle: CreatorHandle("owner" + id),
                    postKey: PostKey(platform: .tiktok, postId: id), metrics: EngagementMetrics(views: count), isLikelyAd: false)
            }
        }
        let key = PostKey(platform: .tiktok, postId: "0")
        let small = AnalyticsCore.deriveTopicCreators(from: cohort([100, 10, 10]), postOutliers: [:], fallbackPlatform: .tiktok)
        let uniform = AnalyticsCore.deriveTopicCreators(from: cohort(Array(repeating: 10, count: 10)), postOutliers: [:], fallbackPlatform: .tiktok)
        try expect((small + uniform).allSatisfy { $0.creatorOutlier == nil }, "Insufficient and uniform cohorts should both have no winner")
        for lift in [2.0, 10, 12] {
            let signal = OutlierSignal(metric: "Likes", lift: try require(BreakoutLift(count: Int128(10 * lift), lower: 10, upper: 10)), peerCount: 3, isRate: false)
            let creators = AnalyticsCore.deriveTopicCreators(from: cohort([100, 10, 10, 10]),
                postOutliers: [key: PostOutlierSummary(signals: [signal])], fallbackPlatform: .tiktok)
            let leader = try require(creators.first)
            try expectEqual(leader.creatorOutlier?.best?.multiplier, 10)
            try expectEqual(leader.bestOutlierSignal?.metric, lift < 10 ? "Views" : "Likes")
            try expectEqual(leader.bestOutlierSignal?.multiplier, max(lift, 10))
            try expectEqual(leader.bestOutlierMultiplier, max(lift, 10))
        }
    }
}

extension CatalogTests {
    @MainActor static func testResearchSaveOutcomes() throws {
        try withDirectory { root in
            let destination = root.appending(path: "Research.md")
            var failures: [any Error] = []
            var renders: [String] = []
            @MainActor func save(_ text: String, to url: URL?) -> String? {
                ResearchExporter.saveText({ renders.append(text); return text }, defaultFilename: "Research.md", fileType: .plainText,
                    chooseDestination: { _, _ in url }, reportError: { failures.append($0) })
            }
            try expectEqual(save("Coffee ☕", to: destination), "Research.md")
            try expectEqual(save("Cancelled", to: nil), nil)
            try expectEqual(failures.count, 0)
            try expectEqual(try String(contentsOf: destination, encoding: .utf8), "Coffee ☕")
            try expectEqual(save("Failed", to: root), nil)
            try expectEqual(failures.count, 1)
            try expectEqual(try String(contentsOf: destination, encoding: .utf8), "Coffee ☕")
            try expectEqual(save("Revised", to: destination), "Research.md")
            try expectEqual(renders, ["Coffee ☕", "Failed", "Revised"])
            try expectEqual(try String(contentsOf: destination, encoding: .utf8), "Revised")
        }
    }

    static func testResearchScorecardCSV() throws {
        let videos = [
            try decodeVideo(platform: "tiktok", postId: "a", handle: "one", views: 1001),
            try decodeVideo(platform: "tiktok", postId: "b", handle: "one", views: 1002),
            try decodeVideo(platform: "youtube", postId: "c", handle: "two", title: "ASL #ad", views: 0),
        ]
        let row = try require(AnalyticsCore.scorecardRows(for: ["asl"], videos: videos, savedNiches: [], scope: .anonymous).first)
        func cells(_ format: ScorecardFormatFilter) -> [String] {
            ResearchExporter.scorecardCSV(rows: [row], format: format)
                .components(separatedBy: "\n")[1].components(separatedBy: ",")
        }
        try expectEqual(Array(cells(.all)[6...8]), ["1001.5", "", "0"])
        try expectEqual(cells(.tiktok)[10], "0.0")
        try expectEqual(cells(.ytLong)[10], "100.0")
        try expectEqual(cells(.ytShorts)[10], "")
        try expectEqual(cells(.all)[10], "33.3")
        try expect(row.ytLongSlice.hasHigherAdShare(than: row.tiktokSlice), "Sponsored ranks above organic")
        try expect(row.tiktokSlice.hasHigherAdShare(than: row.ytShortsSlice), "A measured zero ranks above an empty slice")

        let more = [
            try decodeVideo(platform: "tiktok", postId: "whole", handle: "one", views: 1003),
            try decodeVideo(platform: "youtube", postId: "long", handle: "two", views: 5),
            try decodeVideo(platform: "youtube", postId: "short1", handle: "youtube_shorts", views: 5),
            try decodeVideo(platform: "youtube", postId: "short2", handle: "youtube_shorts", views: 8),
        ]
        let mixed = try require(AnalyticsCore.scorecardRows(for: ["asl"], videos: videos + more, savedNiches: [], scope: .anonymous).first)
        let csv = ResearchExporter.scorecardCSV(rows: [mixed], format: .all)
        try expectEqual(Array(csv.components(separatedBy: "\n")[1].components(separatedBy: ",")[6...8]), ["1002", "6.5", "2.5"])
    }

    private static func researchVideo(id: String, topic: String, membership: String? = nil,
                                      comments: [String], publishedAt: Double = 1_700_000_000) throws -> Video {
        var raw: [String: Any] = [
            "platform": "tiktok", "postId": id, "creatorId": id, "handle": id, "title": "Research \(id)",
            "checkedAt": publishedAt, "publishedAt": publishedAt, "topic": topic, "hashtags": ["tasting"], "views": 50,
            "savedComments": comments.enumerated().map { ["commentId": "\($0.offset)", "text": $0.element, "scrapedAt": publishedAt] },
        ]
        if let membership {
            raw["windowMemberships"] = [["term": membership, "window": "tiktok", "status": "top50",
                                         "currentRank": 1, "firstSeenAt": publishedAt, "lastSeenAt": publishedAt, "daysSeen": 1]]
        }
        return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    static func testResearchCSVCombiningMarks() throws {
        for (term, quoted) in [("a,\u{301}b", "\"a,\u{301}b\""), ("a\"\u{301}b", "\"a\"\"\u{301}b\"")] {
            let row = try require(AnalyticsCore.scorecardRows(for: [term], videos: [], savedNiches: [], scope: .anonymous).first)
            let csv = ResearchExporter.scorecardCSV(rows: [row], format: .all)
            try expect(csv.contains("\n" + quoted + ","), "The term must occupy one quoted CSV column")

            let video = try researchVideo(id: "one", topic: "Tea", comments: ["Please add " + term])
            let report = CommentOpportunityAnalyzer.analyze(videos: [video])
            let expected = "\"Please add " + quoted.dropFirst()
            try expect(ResearchExporter.opportunityReportCSV(report).hasSuffix("," + expected + ","),
                       "The comment must retain its delimiter and combining mark")
        }
    }

    static func testResearchMarkdownStructure() throws {
        let punctuation = #"A \| B & <C> *D* [E] _F_ `G`"#
        func rendered(_ source: String) throws -> String {
            String(try AttributedString(markdown: source, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)).characters)
        }
        for separator in ["\n", "\r", "\r\n", "\u{2028}"] {
            let caption = punctuation + separator + "## Encore"
            let video = try decodeVideo(platform: "tiktok", postId: "one", handle: "a|b", title: caption)
            let niche = ResearchExporter.nicheReportMarkdown(
                selection: reportSelection("Tea" + separator + "Times"), scope: .anonymous, now: Date(timeIntervalSince1970: 0), platform: .tiktok, sliceLabel: "All", scopedVideos: [video],
                topVideos: [video], outliers: [:], hashtags: [("tea`cup", 1)], comments: [("A*B", caption, nil)]
            )
            let lines = niche.components(separatedBy: "\n")
            try expectEqual(lines.first, "# Tea Times — All Research Report")
            try expectEqual(lines.filter { $0.hasPrefix("## ") }.count, 3)
            let cells = (lines.first { $0.hasPrefix("| 1 |") } ?? "").components(separatedBy: "|")
            try expectEqual(cells.count, 8)
            try expectEqual(try rendered(cells[2].trimmingCharacters(in: .whitespaces)), "@a|b")
            try expectEqual(try rendered(cells[3].trimmingCharacters(in: .whitespaces)), punctuation + " ## Encore")
            let quote = lines.first { $0.hasPrefix("- \"") } ?? ""
            try expectEqual(try rendered(quote), "- \"" + punctuation + " ## Encore\" — A*B")
            let tagLine = lines.first { $0.contains("(1)") } ?? ""
            try expectEqual(try rendered(tagLine), "#tea`cup (1)")

            let source = try researchVideo(id: "author", topic: "Tea", comments: ["taste`test " + caption])
            let keyword = CustomOpportunityKeyword(term: "Tea", category: .request, phrase: "taste`test")
            let report = CommentOpportunityAnalyzer.analyze(videos: [source], customKeywords: [keyword])
            let md = ResearchExporter.opportunityReportMarkdown(report, scopeLabel: "Tea" + separator + "Times")
            let opportunityLines = md.components(separatedBy: "\n")
            try expectEqual(opportunityLines.first, "# Opportunity Signals — Tea Times")
            try expectEqual(opportunityLines.filter { $0.hasPrefix("## ") }.count, 1)
            let match = opportunityLines.first { $0.contains("Encore") } ?? ""
            try expectEqual(try rendered(match), "- taste`test \"taste`test " + punctuation + " ## Encore\" on @author [Tea]")
        }
    }

    static func testResearchMarkdownCombiningMarks() throws {
        func checkSpan(_ line: String, _ expected: String) throws {
            let parsed = try AttributedString(markdown: line)
            let code = parsed.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }
            try expectEqual(code.map { String(parsed[$0.range].characters) }, [expected])
        }
        let tag = "tea``\u{301}cup"
        let niche = ResearchExporter.nicheReportMarkdown(selection: reportSelection("Tea"), scope: .anonymous, now: Date(timeIntervalSince1970: 0), platform: .tiktok, sliceLabel: "All",
            scopedVideos: [], topVideos: [], outliers: [:], hashtags: [(tag, 1)], comments: [])
        try checkSpan(niche.components(separatedBy: "\n").first { $0.contains("(1)") } ?? "", "#" + tag)

        let video = try researchVideo(id: "author", topic: "Tea", comments: [tag + " please"])
        let keyword = CustomOpportunityKeyword(term: "Tea", category: .request, phrase: tag)
        let report = CommentOpportunityAnalyzer.analyze(videos: [video], customKeywords: [keyword])
        let md = ResearchExporter.opportunityReportMarkdown(report, scopeLabel: "Tea")
        try checkSpan(md.components(separatedBy: "\n").first { $0.contains("please") } ?? "", tag)
    }

    static func testIgnoredResearchComments() throws {
        let video = try researchVideo(id: "one", topic: "Coffee", comments: ["ok", "🔥🔥🔥🔥🔥", "pc_web_topics", "Lovely coffee"])
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])
        try expectEqual(report.totalRawComments, 4)
        try expectEqual(report.processedCommentCount, 1)
        try expectEqual(report.ignoredCommentCount, 3)
        try expect(ResearchExporter.opportunityReportMarkdown(report, scopeLabel: "Coffee").contains("1 (3 ignored)"),
                   "Export must account for every rejected comment")
    }

    static func testResearchTopicSignals() throws {
        let shared = try researchVideo(id: "shared", topic: "Tea", membership: "Maße", comments: ["Smooth finish", "Please add tasting notes"])
        let other = try researchVideo(id: "other", topic: "Masse", comments: ["Smooth finish", "Please add tasting notes"])
        let keyword = CustomOpportunityKeyword(term: "maße", category: .frustration, phrase: "smooth finish")
        let library = Library(videos: [other, shared], opportunityKeywords: [keyword])
        try expectEqual(Set(DiscoveredCopyCollector.topics(in: library)), ["Tea", "Maße", "Masse"])
        try expectEqual(library.researchVideos(for: "  maße ").map(\.postId), ["shared"])
        try expectEqual(library.researchVideos(for: "MASSE").map(\.postId), ["other"])
        let report = CommentOpportunityAnalyzer.analyze(videos: library.researchVideos(for: nil), customKeywords: library.opportunityKeywords)
        try expectEqual(report.frustrations.map(\.videoPostKey), [shared.postKey])
        try expectEqual(Set(report.requests.map(\.videoPostKey)), [other.postKey, shared.postKey])
        let matches = report.filteredMatches(category: .request, entity: nil, search: "OTHER")
        try expectEqual(matches.map(\.videoPostKey), [other.postKey])
        try expectEqual(ResearchExporter.opportunityReportCSV(report).components(separatedBy: "\n").count, 4)
        let scoped = DiscoveredCopyCollector.collect(from: library, topic: "Maße", kinds: [.opportunity])
        try expectEqual(scoped.map(\.topic), ["Maße", "Maße"])
        try expectEqual(scoped.map(\.sourceLabel), ["@shared", "@shared"])
        let tea = DiscoveredCopyCollector.collect(from: library, topic: "Tea", kinds: [.opportunity])
        try expectEqual(tea.map(\.body), ["Please add tasting notes"])
    }

    static func testDashboardExportCohort() throws {
        let published = 1_700_000_000.0
        let video = try researchVideo(id: "boundary", topic: "Coffee", comments: ["Bright flavor"], publishedAt: published)
        let split = WindowPartition(visibleTop50: [video], hiddenTop100Count: 0, droppedFavorites: [])
        let selection = DashboardVideoSelection(term: "Coffee", window: .tiktok, sort: .viewsPerDay, recency: .last30Days, favoritesOnly: false)
        func report(at offset: Double) -> String {
            DashboardCohort(selection: selection, split: split, library: Library(videos: [video]), scope: .anonymous,
                            now: Date(timeIntervalSince1970: published + 30 * 86_400 + offset))
                .researchReport()
        }
        let included = report(at: 0)
        let expired = report(at: 1)
        try expect(included.contains("**Videos Analyzed**: 1") && expired.contains("**Videos Analyzed**: 0"), "Inclusive report cutoff")
        for evidence in ["Research boundary", "Bright flavor", "#tasting", "50 / 50"] {
            try expect(included.contains(evidence) && !expired.contains(evidence), "Report section disagrees at cutoff for \(evidence)")
        }
    }
}

extension CatalogTests {
    static func metricVideo(_ id: String, _ fields: [String: Any]) throws -> Video {
        var raw: [String: Any] = ["platform": "tiktok", "postId": id, "creatorId": id, "handle": id, "checkedAt": 1000]
        raw.merge(fields) { _, value in value }
        return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: raw))
    }

    @MainActor static func testTrafficMetricEvidence() throws {
        let now = Date(timeIntervalSince1970: 300_000)
        let videos = try [
            metricVideo("dated", ["publishedAt": 127_200, "views": 100, "viewsPerDay": 100]),
            metricVideo("future", ["publishedAt": 300_001, "views": 0, "viewsPerDay": 90]),
            metricVideo("organic", ["views": 0, "viewsPerDay": 0]),
            metricVideo("ad", ["views": 10, "adOverride": true]),
            metricVideo("invalid", ["views": -1, "viewsPerDay": -1]),
            metricVideo("missing", [:]),
        ]
        let sample = TrafficChartSample(videos: videos, shortFormOnly: false, matchTopN: false)
        let summaries = sample.summaries(now: now)
        let bars = PlatformTrafficChartCard.compareBars(summaries, metric: .velocity)
        try expectEqual(bars.map(\.sampleCount), [2])
        try expectEqual(bars.map(\.value), [25])
        let split = PlatformTrafficChartCard.compareBars(summaries, metric: .totalSplit)
        try expectEqual(split.map(\.value), [100, 10])
        try expectEqual(split.map(\.sampleCount), [3, 1])
        try expectEqual(sample.distributionPoints.map(\.views).sorted(), [0, 0, 10, 100])
        try expect(sample.distributionPoints.allSatisfy { $0.logViews.isFinite }, "Finite distribution coordinates")
        let trend = sample.trend(calendar: Calendar(identifier: .gregorian))
        try expectEqual(trend.points.map(\.videoCount), [4])
        try expectEqual(trend.points.map(\.totalViews), [110])

        let cohort = try [10, 10, 10, 100].enumerated().map { try metricVideo("p\($0.offset)", ["views": $0.element]) }
        let distribution = TrafficChartSample(videos: cohort, shortFormOnly: false, matchTopN: false).distributionPoints
        try expectEqual(distribution.filter { $0.kind == "Outlier" }.map(\.views), [100])
    }

    static func testMatchedTrafficSample() throws {
        let videos = try [
            metricVideo("a", ["views": 10, "adOverride": true]),
            metricVideo("b", ["views": 10]),
            metricVideo("long", ["platform": "youtube", "views": 12]),
            metricVideo("short", ["platform": "youtube", "handle": "youtube_shorts", "viewsPerDay": 80,
                                   "snapshots": [["checkedAt": 800, "views": 8]]]),
        ]
        for input in [videos, Array(videos.reversed())] {
            let sample = TrafficChartSample(videos: input, shortFormOnly: false, matchTopN: true)
            try expectEqual(sample.matchedLimit, 1)
            let summaries = sample.summaries(now: Date(timeIntervalSince1970: 1000))
            try expectEqual(summaries.map(\.sponsoredViews), [10, 0, 0])
            try expectEqual(summaries.map(\.velocityCount), [0, 0, 0])
            try expectEqual(Set(sample.distributionPoints.map(\.handle.rawValue)), ["a", "long"])
            try expectEqual(Set(sample.trend(calendar: .current).points.map(\.series)), ["TikTok", "YouTube Long-Form"])
        }
        let unmatched = TrafficChartSample(videos: videos, shortFormOnly: true, matchTopN: true)
        try expectEqual(unmatched.matchedLimit, nil)
        try expectEqual(unmatched.summaries(now: Date(timeIntervalSince1970: 1000)).map(\.velocityCount), [0, 1])
    }

    static func testTrafficObservationProvenance() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try require(TimeZone(secondsFromGMT: 0))
        let latest: [String: Any] = ["checkedAt": 86_500, "value": 42]
        func trend(history: [[String: Int]]) throws -> [TrendPoint] {
            let video = try metricVideo("post", ["checkedAt": 172_900, "latestTotals": ["views": latest], "snapshots": history])
            return TrafficChartSample(videos: [video], shortFormOnly: false, matchTopN: false).trend(calendar: utc).points
        }
        for history in [[], [["checkedAt": 172_900, "likes": 99]]] {
            let points = try trend(history: history)
            try expectEqual(points.map(\.date.timeIntervalSince1970), [86_400])
            try expectEqual(points.map(\.totalViews), [42])
        }
        let points = try trend(history: [["checkedAt": 86_450, "views": 75], ["checkedAt": 300, "views": 35],
                                         ["checkedAt": 86_500, "views": 42], ["checkedAt": 100, "views": 15]])
        try expectEqual(points.map(\.totalViews), [35, 42])
        try expectEqual(points.map(\.videoCount), [1, 1])
    }

    static func testTrafficCalendarBoundaries() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try require(TimeZone(secondsFromGMT: 0))
        var sydney = utc
        sydney.timeZone = try require(TimeZone(identifier: "Australia/Sydney"))
        // The repeated 02:30 on 7 April in Sydney follows two measurements straddling local midnight.
        let times = try ["2024-04-06T12:59:59Z", "2024-04-06T13:00:00Z", "2024-04-06T15:30:00Z", "2024-04-06T16:30:00Z"]
            .map { try Date($0, strategy: .iso8601).timeIntervalSince1970 }
        let snapshots = times.enumerated().map { ["checkedAt": $0.element, "views": Double($0.offset + 1)] }
        let video = try metricVideo("clock", ["snapshots": snapshots])
        let daily = TrafficChartSample(videos: [video], shortFormOnly: false, matchTopN: false)
        try expectEqual(daily.trend(calendar: sydney).points.map(\.totalViews), [1, 4])
        try expectEqual(daily.trend(calendar: utc).points.map(\.totalViews), [4])

        var japanese = Calendar(identifier: .japanese)
        japanese.timeZone = utc.timeZone
        let published = try Date("2018-05-15T12:00:00Z", strategy: .iso8601)
        let expected = try Date("2018-05-01T00:00:00Z", strategy: .iso8601)
        let releases = try (1...3).map { try metricVideo("p\($0)", ["publishedAt": published.timeIntervalSince1970, "views": $0]) }
        let monthly = TrafficChartSample(videos: releases, shortFormOnly: false, matchTopN: false).trend(calendar: japanese)
        try expect(monthly.usesPublishDate, "Three valid publication months qualify")
        try expectEqual(monthly.points.map(\.date), [expected])

        let invalid = try metricVideo("outside", ["checkedAt": -1e20, "publishedAt": 1e20, "views": 999])
        let partial = TrafficChartSample(videos: releases.prefix(2) + [invalid], shortFormOnly: false, matchTopN: false).trend(calendar: utc)
        try expect(!partial.usesPublishDate, "An unsupported date must not count toward publication coverage")
        try expectEqual(partial.points.map(\.totalViews), [3])
    }
}

extension CatalogTests {
    static func testHookPatternWords() throws {
        let cases: [(String, HookTitlePattern)] = [
            ("Using a tripod", .demoOther), ("How to wrap a present", .howToTutorial),
            ("A classic portrait", .demoOther), ("A poverty study", .demoOther),
            ("Don’t skip this", .mistakeMyth), ("Singing lessons", .songChallenge),
            ("STEP-BY-STEP lighting", .howToTutorial), ("100 tips for photos", .listicle),
            ("Top 4 cameras", .listicle), ("A to Z", .listicle), ("POV: A new lens", .povStory),
            ("3 mistakes beginners make", .mistakeMyth),
        ]
        for (title, pattern) in cases {
            let video = try decodeVideo(platform: "tiktok", postId: "one", handle: "alice", title: title)
            try expectEqual(HookPatternClassifier.classifyDeterministic(video), pattern, title)
        }
        let deconstruction = CreativeDeconstruction(hookType: "Problem / Agitation", hookSummary: "", creativeFormat: "", marketingAngle: "",
                                                   appRevealTiming: "", cta: "", onScreenHookText: [], transcriptExcerpt: "", generatedByModel: false)
        let payload: [String: Any] = ["platform": "youtube", "postId": "one", "creatorId": "alice", "handle": "alice", "checkedAt": 1000,
                                      "hookType": " \n ", "deconstructionJson": String(decoding: try JSONEncoder().encode(deconstruction), as: UTF8.self)]
        let video = try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: payload))
        try expectEqual(HookPatternClassifier.classifyDeterministic(video), .mistakeMyth)
    }

    static func testHookPatternMeasurements() throws {
        func video(_ id: String, _ title: String, _ views: Int?) throws -> Video {
            try decodeVideo(platform: "tiktok", postId: id, handle: "alice", title: title, views: views)
        }
        let videos = try [video("a", "Guide", 0), video("b", "Guide", 100), video("c", "Song", 0),
                          video("d", "Top 3", 200), video("e", "POV", 200), video("f", "Camera", nil), video("g", "Camera", -1)]
        let buckets = HookPatternSample(videos: videos, label: "TikTok").buckets(assignments: [:])
        let tutorial = try require(buckets.first { $0.pattern == .howToTutorial })
        try expectEqual(tutorial.withViewsCount, 2)
        try expectEqual(tutorial.medianViews, 50)
        try expectEqual(tutorial.multiplierVsSlice, 0.5)
        try expectEqual(tutorial.topVideo?.postId, "b")
        let song = try require(buckets.first { $0.pattern == .songChallenge })
        try expectEqual(song.medianViews, 0)
        try expectEqual(song.multiplierVsSlice, 0)
        let unknown = try require(buckets.first { $0.pattern == .demoOther })
        try expectEqual(unknown.medianViews, nil)
        try expectEqual(unknown.topVideo?.postId, nil)
        try expectEqual(unknown.withViewsCount, 0)
        let tie = try require(HookPatternSample.takeaway(buckets: buckets, label: "TikTok"))
        try expect(tie.contains("POV / Relatable") && tie.contains("Listicle / Numbered") && tie.contains("tie"), tie)

        let sparse = try [video("one", "Guide", 100), video("two", "Guide", nil), video("three", "Song", 90)]
        let measured = HookPatternSample(videos: sparse, label: "TikTok").buckets(assignments: [:])
        let lead = try require(HookPatternSample.takeaway(buckets: measured, label: "TikTok"))
        try expect(lead.contains("1 measured video"), lead)

        let zero = HookPatternSample(videos: [videos[0], videos[2]], label: "TikTok").buckets(assignments: [:])
        try expectEqual(zero.compactMap(\.medianViews), [0, 0])
        try expect(zero.allSatisfy { $0.multiplierVsSlice == nil }, "Division by zero must be absent")
    }

    static func testHookPatternSampleAndResponse() throws {
        let videos = try (0..<26).map { i in
            try decodeVideo(platform: "tiktok", postId: String(format: "%02d", i), handle: "alice", title: "Camera", views: 10)
        }
        for input in [videos, Array(videos.reversed())] {
            let sample = HookPatternSample(videos: input, label: "TikTok")
            try expectEqual(sample.input.videos.map(\.postId), videos.prefix(20).map(\.postKey.description))
            let response = [("tiktok:00", " POV / relatable "), ("tiktok:00", "POV / Relatable"),
                            ("tiktok:01", "Song / Challenge"), ("tiktok:01", "POV / Relatable"),
                            ("tiktok:02", "Unknown"), ("tiktok:21", "Song / Challenge"), ("youtube:03", "Song / Challenge")]
            for rows in [response, Array(response.reversed())] {
                let accepted = sample.input.accepted(rows)
                try expectEqual(accepted, ["tiktok:00": .povStory])
                let buckets = sample.buckets(assignments: accepted)
                try expectEqual(buckets.map(\.pattern), [.demoOther, .povStory])
                try expectEqual(buckets.map(\.topVideo?.postId), ["01", "00"])
                try expectEqual(buckets[0].videos.map(\.postId), Array(videos[1...24].map(\.postId)))
            }
        }
        let tutorial = try decodeVideo(platform: "tiktok", postId: "z", handle: "alice", title: "Guide", views: 100)
        let sample = HookPatternSample(videos: videos + [tutorial], label: "TikTok")
        let buckets = sample.buckets(assignments: [:])
        let takeaway = try require(HookPatternSample.takeaway(buckets: buckets, label: "TikTok"))
        let tenfold = 10.0.formatted(.number.precision(.fractionLength(1))) + "×"
        try expect(takeaway.contains(tenfold) && takeaway.contains("100 vs. 10"), takeaway)
    }

    static func testHookPatternRefinementOwnership() throws {
        func input(_ title: String) throws -> HookPatternInput {
            let video = try decodeVideo(platform: "tiktok", postId: "one", handle: "alice", title: title, views: 10)
            return HookPatternSample(videos: [video], label: "TikTok").input
        }
        let a = try input("Old caption"), b = try input("Updated caption")
        var state = HookPatternRefinement.idle
        state.start(a)
        let first = try require(state.pending(for: a))
        let values: [String: HookTitlePattern] = ["tiktok:one": .listicle]
        try expectEqual(state.pending(for: b), nil)
        state.start(b)
        let replacement = try require(state.pending(for: b))
        state.finish(first, assignments: values)
        try expectEqual(state.pending(for: b), replacement)
        state.finish(replacement, assignments: nil)
        guard case .failed(b, _) = state else { throw TestFailure(description: "Missing refinement failure") }
        state.start(b)
        let retry = try require(state.pending(for: b))
        state.finish(replacement, assignments: values)
        try expectEqual(state.pending(for: b), retry)
        state.finish(retry, assignments: values)
        try expectEqual(state.assignments(for: b), values)
        try expectEqual(state.assignments(for: a), [:])
        state.start(b)
        let refresh = try require(state.pending(for: b))
        try expectEqual(state.assignments(for: b), values)
        state.finish(refresh, assignments: nil)
        try expectEqual(state.assignments(for: b), values)
        state.start(b)
        let cancelled = try require(state.pending(for: b))
        state.cancel()
        state.finish(cancelled, assignments: ["tiktok:one": .demoOther])
        try expectEqual(state.assignments(for: b), values)
        state.start(a)
        state.cancel()
        state.finish(first, assignments: values)
        try expectEqual(state.assignments(for: a), [:])
    }
}

extension CatalogTests {
    @MainActor static func testRisingFeedReadScopes() throws {
        let name = "SMAnalysis.ReadScopes." + UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(100.0, forKey: "SMAnalysis.risingFeedLastSeenAt")
        let videos = try [
            metricVideo("public", ["hashtags": ["ad"], "checkedAt": 150]),
            metricVideo("work", ["hashtags": ["ad"], "checkedAt": 180, "sessionMode": "authenticated", "sessionLabel": "Work"]),
        ]
        let library = Library(videos: videos)
        let now = Date(timeIntervalSince1970: 200)
        var state = RisingFeedReadState(defaults: defaults)
        func feed(_ scope: SessionDataScope) -> RisingFeedSnapshot {
            RisingFeedSnapshot(library: library, scope: scope, lastSeenAt: state.lastSeenAt(in: scope), now: now)
        }
        try expectEqual(feed(.anonymous).items.map(\.video.postId), ["public"])
        try expectEqual(feed(.account("Work")).items.map(\.video.postId), ["work"])
        try expectEqual(feed(.anonymous).unreadCount, 1)
        var earlierState = state
        state.markAllSeen(in: .anonymous, through: now, defaults: defaults)
        try expectEqual(feed(.anonymous).unreadCount, 0)
        try expectEqual(feed(.account("Work")).unreadCount, 1)
        state.markAllSeen(in: .account(" Work "), through: now, defaults: defaults)
        earlierState.markAllSeen(in: .account("work"), through: Date(timeIntervalSince1970: 120), defaults: defaults)
        state = RisingFeedReadState(defaults: defaults)
        try expectEqual(state.lastSeenAt(in: .anonymous), 200)
        try expectEqual(state.lastSeenAt(in: .account("WORK")), 200)
        try expectEqual(feed(.account("work")).unreadCount, 0)
        try expectEqual(feed(.allAccounts).unreadCount, 1)
        try expectEqual(state.lastSeenAt(in: .account("anonymous")), 100)
        try expectEqual(state.lastSeenAt(in: .account("allAccounts")), 100)
    }

    static func testRisingFeedDisclosureWindow() throws {
        let disclosed = 1_000_000
        let ad = try metricVideo("ad", ["checkedAt": disclosed - 100, "adDisclosedAt": disclosed, "hashtags": ["ad"]])
        let library = Library(videos: [ad])
        for (offset, count) in [(-1, 0), (0, 1), (1, 1), (604_800, 1), (604_801, 0)] {
            let now = Date(timeIntervalSince1970: Double(disclosed + offset))
            let feed = RisingFeedSnapshot(library: library, scope: .anonymous, lastSeenAt: Double(disclosed - 1), now: now)
            try expectEqual(feed.rows(for: .ads).map(\.kinds), count == 1 ? [[.newAd]] : [])
            try expectEqual(feed.unreadCount, count)
            try expectEqual(feed.count(for: .ads), count)
            try expectEqual(feed.count(for: .all), count)
            let read = RisingFeedSnapshot(library: library, scope: .anonymous, lastSeenAt: Double(disclosed), now: now)
            try expectEqual(read.unreadCount, 0)
        }
    }

    static func testRisingFeedRankAndFilters() throws {
        let videos = try (0..<62).map { i in
            try metricVideo(String(format: "%02d", i / 2), ["platform": i.isMultiple(of: 2) ? "tiktok" : "youtube",
                                                             "hashtags": ["ad"], "views": 10])
        }
        let rising = try metricVideo("growth", ["views": 100, "previousViews": 25, "viewsDelta": 75, "hashtags": ["ad"]])
        let expected = [rising.id.description] + videos.map(\.id.description).sorted()
        for input in [videos + [rising], [rising] + videos.reversed()] {
            let feed = RisingFeedSnapshot(library: Library(videos: input), scope: .anonymous, lastSeenAt: 0, now: Date(timeIntervalSince1970: 1000))
            try expectEqual(feed.items.map(\.id.description), expected)
            try expectEqual(feed.items.first?.kinds, [.momentum, .breakout, .newAd])
            try expectEqual(feed.items.first?.deltaPercent, 3)
            try expectEqual(feed.unreadCount, 63)
            for filter in RisingFeedFilter.allCases {
                let expectedCount = (filter == .all || filter == .ads) ? 63 : 1
                try expectEqual(feed.count(for: filter), expectedCount)
                try expectEqual(feed.rows(for: filter).count, expectedCount)
            }
        }
    }

    static func testRisingFeedMetricProvenance() throws {
        let totals = ["views": ["checkedAt": 900, "value": 200], "shares": ["checkedAt": 850, "value": 8]]
        func item(_ fields: [String: Any]) throws -> RisingFeedItem {
            let base: [String: Any] = ["latestTotals": totals, "hashtags": ["ad"]]
            let video = try metricVideo("partial", base.merging(fields) { _, value in value })
            return try require(RisingFeedSnapshot(library: Library(videos: [video]), scope: .anonymous, lastSeenAt: 0,
                                                  now: Date(timeIntervalSince1970: 1000)).items.first)
        }
        let incomplete = try item(["likes": 10])
        try expectEqual(incomplete.views, 200)
        try expectEqual(incomplete.engagementRate, nil)
        try expect(incomplete.engagementHelpText.contains("unavailable"), incomplete.engagementHelpText)
        let complete = try item(["views": 100, "likes": 10, "comments": -1])
        try expectEqual(complete.engagementRate, 0.1)
        try expectEqual(complete.engagementHelpText, "(10 likes) ÷ 100 views")
        let zero = try item(["views": 100, "shares": 0])
        try expectEqual(zero.engagementRate, 0)
        try expectEqual(zero.engagementHelpText, "(0 shares) ÷ 100 views")
    }

    static func testRisingFeedCohortAndEvidenceTimes() throws {
        let peers = try [metricVideo("a", ["views": 10]), metricVideo("b", ["topic": " \n ", "views": 10]),
                         metricVideo("c", ["views": 10, "checkedAt": 1001])]
        let namesake = try metricVideo("named", ["topic": "uncategorized", "views": 1000])
        let otherPlatform = try metricVideo("other", ["platform": "youtube", "views": 1000])
        let leader = try metricVideo("leader", ["views": 100])
        func feed(_ videos: [Video], at time: Double) -> RisingFeedSnapshot {
            RisingFeedSnapshot(library: Library(videos: videos), scope: .anonymous, lastSeenAt: 999, now: Date(timeIntervalSince1970: time))
        }
        let videos = peers + [leader, namesake, otherPlatform]
        try expectEqual(feed(videos, at: 1000).count(for: .breakouts), 0)
        let admitted = feed(videos, at: 1001)
        try expectEqual(admitted.rows(for: .breakouts).map(\.video.postId), ["leader"])
        try expectEqual(admitted.items.first?.outlierMultiplier, 10)
        let growth = try metricVideo("later", ["previousViews": 5, "previousViewsAt": 900, "viewsDelta": 15,
                                               "checkedAt": 1002, "likes": 3, "latestTotals": ["views": ["checkedAt": 1001, "value": 20]]])
        try expectEqual(feed([growth], at: 1000).items.count, 0)
        let atMeasurement = try require(feed([growth], at: 1001).items.first)
        try expectEqual(atMeasurement.kinds, [.momentum])
        try expectEqual(atMeasurement.deltaViews, 15)
        try expectEqual(atMeasurement.deltaPercent, 3)
        try expectEqual(atMeasurement.engagementRate, nil)
        try expectEqual(atMeasurement.isUnread, true)
        let deltaOnly = try metricVideo("legacy", ["previousViews": 5, "viewsDelta": 15])
        try expectEqual(feed([deltaOnly], at: 1000).items.first?.deltaViews, 15)
    }

    static func testRisingFeedScopedArithmetic() throws {
        func projection(first: Double, last: Double, previous: Int, current: Int) throws -> Video {
            let series: [String: Any] = ["sessionMode": "anonymous", "allAccounts": false, "firstObservedAt": first, "lastObservedAt": last,
                                         "previousViews": previous, "observationCount": 2, "hashtags": [],
                                         "snapshots": [["checkedAt": 1000, "views": current]]]
            let video = try metricVideo("scoped", ["sessionMode": "authenticated", "sessionLabel": "Work",
                                                   "observedSessions": [["sessionMode": "anonymous"]], "scopedMetrics": [series]])
            return try require(video.projected(in: .anonymous))
        }
        let extreme = try projection(first: -1e300, last: 1e300, previous: .min, current: .max)
        try expectEqual(extreme.daysActive, nil)
        try expectEqual(extreme.viewsDelta, nil)
        let reversed = try projection(first: 1001, last: 1000, previous: .max, current: .min)
        try expectEqual(reversed.daysActive, nil)
        try expectEqual(reversed.viewsDelta, nil)
        let valid = try projection(first: 0, last: 86_401, previous: .max, current: 0)
        try expectEqual(valid.daysActive, 1)
        try expectEqual(valid.viewsDelta, -Int.max)
        try expectEqual(valid.viewsDeltaPercent, -1)
    }
}

extension CatalogTests {
    static func testCommandPaletteSelection() throws {
        let a = CommandPaletteAction.route(.allVideos, title: "All", subtitle: "")
        let b = CommandPaletteAction.topic(term: "Tea", isSaved: false, videoCount: 1)
        let c = CommandPaletteAction.creator(id: "tea", name: "Tea", summary: "", handles: [])
        let initial = CommandPaletteResults(items: [a, b, c])
        try expectEqual(initial.selected(nil)?.id, .route(.allVideos))
        try expectEqual(initial.adjacent(to: a.id, forward: false), c.id)
        try expectEqual(initial.adjacent(to: c.id, forward: true), a.id)
        let updated = CommandPaletteAction.creator(id: "tea", name: "Tea Studio", summary: "", handles: [])
        let inserted = CommandPaletteResults(items: [.batchRefresh, a, b, updated])
        try expectEqual(inserted.selected(c.id)?.title, "Tea Studio")
        try expectEqual(inserted.adjacent(to: c.id, forward: false), b.id)
        try expectEqual(CommandPaletteResults(items: [b, a]).selected(c.id)?.id, .topic("tea"))
        try expectEqual(CommandPaletteResults(items: []).adjacent(to: c.id, forward: false), nil)
        try expectEqual(CommandPaletteResults(items: []).selected(c.id)?.id, nil)
    }

    static func testCommandPaletteSearch() throws {
        let studio = try decodeCreator(id: "winner", displayName: "Video", accounts: [
            ("tiktok", "one", nil), ("youtube", "FieldNotes", nil),
        ])
        let untracked = try decodeCreator(id: "retired", displayName: "FieldNotes", accounts: [("youtube", "FieldNotes", nil)],
                                         tracksContent: false, tracksAds: false)
        let unlinked = try decodeCreator(id: "empty", displayName: "Studio", accounts: [])
        let terms = (1...24).map { "Topic \($0)" }
        var measured: [String] = []
        let index = CommandPaletteIndex(allTerms: terms, savedNiches: [], creators: [untracked, unlinked, studio]) { term in
            measured.append(term)
            return 2
        }
        let crowded = index.results(for: "  ViDeO  ").items
        try expectEqual(crowded.count, 16)
        try expectEqual(crowded.first?.id, .creator("winner"))
        guard case .scrapeQuery(let raw)? = crowded.last else { throw TestFailure(description: "Missing discovery action") }
        try expectEqual(raw, "ViDeO")
        try expectEqual(index.results(for: "  ").items.count, 16)
        try expect(index.results(for: "  ").items.allSatisfy { $0.kicker != "DISCOVER" }, "An empty query must not open discovery")
        for query in ["@FIELDNOTES", "fieldnotes", "@fieldn"] {
            try expectEqual(index.results(for: query).items.map(\.id), [.creator("winner"), .discover(query.lowercased())])
        }
        let platforms = index.results(for: "TikTok").items.map(\.id)
        try expect(platforms.contains(.creator("winner")), "A linked TikTok account must be searchable")
        try expect(!platforms.contains(.creator("empty")), "Missing accounts must not imply a platform")
        try expectEqual(unlinked.platformSummary, "No linked accounts")
        try expectEqual(index.results(for: "2 videos").items.first?.id, .topic("topic 1"))
        try expectEqual(measured, terms)
        let rebuilt = CommandPaletteIndex(allTerms: terms, savedNiches: [], creators: []) { _ in 3 }
        try expectEqual(rebuilt.results(for: "Topic 1").items.first?.detail, "3 videos")
    }

    static func testExplorerNavigationTopic() throws {
        var navigation = WorkspaceNavigation()
        navigation.visit(.adExplorer, explorerTopic: "Tea")
        try expectEqual(navigation.route, .adExplorer)
        try expectEqual(navigation.adTopic, "Tea")
        navigation.visit(.adExplorer)
        try expectEqual(navigation.adTopic, nil)
        navigation.visit(.nicheExplorer, explorerTopic: "Cocoa")
        try expectEqual(navigation.route, .nicheExplorer)
        try expectEqual(navigation.nicheQuery, "Cocoa")
        navigation.visit(.nicheExplorer)
        try expectEqual(navigation.nicheQuery, "")
    }

    @MainActor static func testDelayedTopicNavigation() async throws {
        try await withCatalog { _, runner in
            let gate = AsyncGate()
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = CatalogStore(cliRunner: { args in
                if args == ["library"] { try await gate.signalStartedAndWait() }
                return try await runner(args)
            }, defaults: defaults)
            var navigation = WorkspaceNavigation()
            navigation.visit(.topic("Tea"))
            let archive = navigation.begin(.archive, term: "Tea")
            var callbacks = 0
            let task = try require(store.updateTopicState("Tea", to: .archived) {
                callbacks += 1
                if let route = navigation.finish(archive) { navigation.visit(route) }
            })
            await gate.waitUntilStarted()
            try expectEqual(navigation.route, .topic("Tea"))
            try expectEqual(callbacks, 0)
            navigation.visit(.help)
            navigation.visit(.topic("Tea"))
            await gate.releaseAll()
            await task.value
            try expectEqual(callbacks, 1)
            try expectEqual(store.archivedSearchTerms, ["tea"])
            try expectEqual(navigation.route, .topic("Tea"))

            let current = navigation.begin(.archive, term: "TEA")
            try expectEqual(navigation.finish(current), .archive)
            navigation.visit(.archive)
            let first = navigation.begin(.restore, term: "tea")
            let last = navigation.begin(.restore, term: "coffee")
            try expectEqual(navigation.finish(first), nil)
            try expectEqual(navigation.finish(last), .topic("coffee"))
        }
    }

    static func testTopicDeletionReferences() throws {
        var navigation = WorkspaceNavigation()
        navigation.visit(.topic("Maße"))
        navigation.nicheQuery = "Maße"
        navigation.adTopic = "  MASSE "
        let deletion = navigation.begin(.delete, term: "Masse")
        try expectEqual(navigation.finish(deletion), nil)
        try expectEqual(navigation.nicheQuery, "Maße")
        try expectEqual(navigation.adTopic, nil)
        navigation.visit(.topic("Café"))
        navigation.nicheQuery = " CAFE\u{301} "
        let matching = navigation.begin(.delete, term: "café")
        try expectEqual(navigation.finish(matching), .allVideos)
        try expectEqual(navigation.nicheQuery, "")

        navigation.visit(.archive)
        navigation.nicheQuery = "Tea"
        let tea = navigation.begin(.delete, term: "tea")
        let coffee = navigation.begin(.delete, term: "coffee")
        try expectEqual(navigation.finish(tea), nil)
        try expectEqual(navigation.nicheQuery, "")
        navigation.visit(.nicheExplorer)
        navigation.nicheQuery = "coffee"
        try expectEqual(navigation.finish(coffee), nil)
        try expectEqual(navigation.nicheQuery, "coffee")
    }

    @MainActor static func testTopicWriteFailureOutcomes() async throws {
        try await withCatalog { _, runner in
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            var callbacks = 0
            let rejected = CatalogStore(cliRunner: { _ in throw CocoaError(.fileWriteNoPermission) }, defaults: defaults)
            await rejected.updateTopicState("Tea", to: .archived) { callbacks += 1 }?.value
            try expectEqual(rejected.error, CocoaError(.fileWriteNoPermission).localizedDescription)
            await rejected.deleteTopic("Tea") { callbacks += 1 }?.value
            try expectEqual(rejected.error, CocoaError(.fileWriteNoPermission).localizedDescription)
            let stale = CatalogStore(cliRunner: { args in
                if args == ["library"] { throw CocoaError(.fileReadUnknown) }
                let data = try await runner(args)
                if args.first == "delete-topic" { return Data(#"{"publicationError":"Media cleanup is pending."}"#.utf8) }
                return data
            }, defaults: defaults)
            await stale.updateTopicState("Tea", to: .archived) { callbacks += 1 }?.value
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).archivedTopics, ["tea"])
            try expect(stale.error?.contains("Catalog change saved.") == true, "Acknowledge the committed archive")
            await stale.deleteTopic("Tea") { callbacks += 1 }?.value
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).archivedTopics, [])
            try expect(stale.error?.contains("Media cleanup is pending.") == true, "Keep the cleanup warning")
            try expect(stale.error?.contains("Could not reload the catalog.") == true, "Identify the failed read")
            try expectEqual(callbacks, 0)
        }
    }

    @MainActor static func testRestoredEmptyTopic() async throws {
        try await withCatalog { store, runner in
            await store.updateTopicState("missing", to: .active)?.value
            try expectEqual(store.allSearchTerms, [])
            await store.updateTopicState("Tea", to: .saved)?.value
            let firstRevision = try require(store.library.savedTopicRevisions["tea"])
            await store.updateTopicState("Tea", to: .archived)?.value
            await store.updateTopicState("Tea", to: .active)?.value
            let reopened = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(CatalogTopics(library: reopened.scoped(to: .anonymous)).research, ["tea"])
            try expectEqual(store.topics.active, ["tea"])
            try expectEqual(store.library.savedTopicRevisions, [:])
            await store.updateTopicState("tea", to: .saved)?.value
            try expect(try require(store.library.savedTopicRevisions["tea"]) != firstRevision, "Reject pre-archive refreshes")
            await store.updateTopicState("tea", to: .active)?.value
            await store.deleteTopic("tea")?.value
            try expectEqual(store.allSearchTerms, [])
            try expectEqual(store.error, nil)
        }
    }

    @MainActor static func testPalettePersistedTopics() async throws {
        try await withCatalog { store, runner in
            try await CatalogClient.setTopicState(term: "Cocoa", state: .saved, runner: runner)
            try await store.reload()
            let index = CommandPaletteIndex(allTerms: store.keptNiches + store.researchSearchTerms,
                                            savedNiches: store.savedNiches, creators: []) { term in
                AnalyticsCore.videos(in: store.library, matchingTerm: term).count
            }
            let first = index.results(for: "COCOA").selected(nil)
            try expectEqual(first?.id, .topic("cocoa"))
            try expectEqual(first?.kicker, "NICHE")
            try expectEqual(first?.detail, "0 videos")
            try await CatalogClient.setTopicState(term: "Cocoa", state: .archived, runner: runner)
            try await store.reload()
            try expectEqual(store.keptNiches + store.researchSearchTerms, [])
            try expectEqual(store.archivedSearchTerms, ["cocoa"])
            await store.deleteTopic("Cocoa")?.value
            try expectEqual(store.allSearchTerms, [])
        }
    }

    @MainActor static func testPaletteCollationTies() throws {
        let leading = (1...6).map { "Alpha \($0)" }
        func results(_ tail: [String]) throws -> [CommandPaletteAction.ID] {
            let videos = try (leading + tail).enumerated().map { index, term in
                try metricVideo("video-\(index)", ["topic": term])
            }
            let store = CatalogStore()
            store.library = Library(videos: videos)
            let index = CommandPaletteIndex(allTerms: store.researchSearchTerms, savedNiches: [], creators: []) { _ in 1 }
            return index.results(for: "").items.map(\.id)
        }
        let first = try results(["Maße", "Masse"])
        try expectEqual(first.count, 16)
        try expectEqual(first, try results(["Masse", "Maße"]))
        try expect(first.last == .topic("masse") || first.last == .topic("maße"), "The cutoff must divide the tied pair")
    }

    @MainActor static func testExplorerTopicChoices() throws {
        let store = CatalogStore()
        let videos = try ["Coffee", "TeA", "tea"].enumerated().map { index, term in
            try metricVideo("video-\(index)", ["topic": term])
        }
        store.library = Library(videos: videos, savedNiches: ["cocoa", "tea"])
        let previous = store.topics
        try expectEqual(previous.active, ["cocoa", "Coffee", "TeA"])
        try expectEqual(previous.kept, ["cocoa", "TeA"])
        store.library = Library(videos: videos, savedNiches: ["cocoa"], archivedTopics: ["tea"])
        try expectEqual(store.topics.active, ["cocoa", "Coffee"])
        try expectEqual(store.archivedSearchTerms, ["TeA"])
        try expectEqual(store.researchSearchTerms, ["Coffee"])
        store.library = Library()
        try expectEqual(store.topics.active, [])
        try expectEqual(store.savedNiches, [])
        try expectEqual(store.archivedTopics, [])
        try expectEqual(previous.active, ["cocoa", "Coffee", "TeA"])
    }

    static func testCommandPaletteHashtagCount() throws {
        let matching = try metricVideo("tagged", ["hashtags": ["CoFfEe"]])
        let other = try metricVideo("other", ["hashtags": ["Cocoa"]])
        let library = Library(videos: [matching, other])
        let index = CommandPaletteIndex(allTerms: ["Coffee"], savedNiches: [], creators: []) { term in
            AnalyticsCore.videos(in: library, matchingTerm: term).count
        }
        try expectEqual(index.results(for: "COFFEE").items.first?.detail, "1 video")
        let destination = library.videos.filter { $0.matchesTerm("Coffee", in: .anonymous) }
        try expectEqual(destination.map(\.id), [matching.id])
    }
}

extension CatalogTests {
    static func testPipelineRowsAndFilters() throws {
        func creator(_ id: String, stage: String, tracked: Bool = true) throws -> Creator {
            let fields: [String: Any] = ["id": id, "displayName": "Studio", "tracked": tracked,
                "outreachStatus": stage, "outreachNotes": id == "b" ? "summer rates" : "",
                "accounts": [["platform": "tiktok", "handle": id, "followerCount": 20],
                             ["platform": "youtube", "handle": "channel" + id, "followerCount": 10]]]
            return try JSONDecoder().decode(Creator.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let creators = try [creator("b", stage: "active"), creator("a", stage: "contacted"),
                            creator("c", stage: "prospect"), creator("d", stage: "prospect"),
                            creator("x", stage: "active", tracked: false)]
        let videos = try [metricVideo("a", ["views": 100]), metricVideo("b", ["views": 100]),
                          metricVideo("c", ["views": 0]), metricVideo("extra", ["creatorId": "a"])]
        for input in [creators, Array(creators.reversed())] {
            let library = Library(creators: input, videos: videos)
            let pipeline = CreatorPipelineSnapshot(library: library, search: "studio", stage: nil)
            try expectEqual(pipeline.rows.map(\.id), ["a", "b", "c", "d"])
            try expectEqual(pipeline.rows.map(\.videoCount), [2, 1, 1, 0])
            try expectEqual(pipeline.rows.map { $0.bestReach?.ratio }, [5, 5, 0, nil])
            try expectEqual(pipeline.rows.first?.audience, 20)
            for query in [" @ChannelB ", "channelb", "SUMMER"] {
                let match = CreatorPipelineSnapshot(library: library, search: query, stage: .contacted)
                try expectEqual(match.matchingCount, 1)
                try expectEqual(match.matchingStages, [.active: 1])
                try expectEqual(match.totals, [.active: 1, .contacted: 1, .prospect: 2])
                try expect(match.rows.isEmpty, "The selected stage excludes the search match")
                let active = CreatorPipelineSnapshot(library: library, search: query, stage: .active)
                try expectEqual(active.rows.map(\.id), ["b"])
            }
        }
    }

    static func testPipelineFollowerEstimates() throws {
        func estimate(_ time: Int, _ followers: String) throws -> SavedNicheCreator {
            let fields: [String: Any] = ["platform": "tiktok", "query": followers, "handle": "owner",
                                        "followers": followers, "scrapedAt": time, "position": 1]
            return try JSONDecoder().decode(SavedNicheCreator.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        let rows = try [estimate(10, "100"), estimate(20, "20"), estimate(30, "unknown")]
        let owner = try decodeCreator(id: "owner", displayName: "Owner", accounts: [("tiktok", "owner", nil)])
        let zero = try decodeCreator(id: "owner", displayName: "Owner", accounts: [("tiktok", "owner", 0)])
        let post = try metricVideo("owner", ["views": 100])
        let conflict = try estimate(20, "30")
        let later = try estimate(40, "50")
        for (evidence, creator, count, ratio): ([SavedNicheCreator], Creator, Int?, Double?) in [
            (rows, owner, 20, 5), (rows + [conflict], owner, nil, nil), (rows + [conflict, later], owner, 50, 2),
            (rows, zero, 0, nil)
        ] {
            for ordered in [evidence, Array(evidence.reversed())] {
                let library = Library(creators: [creator], videos: [post], nicheCreators: ordered)
                let row = try require(CreatorPipelineSnapshot(library: library, search: "", stage: nil).rows.first)
                try expectEqual(row.audience, count)
                try expectEqual(row.bestReach?.ratio, ratio)
            }
        }
    }

    static func testCreatorAccountStats() throws {
        let posts = try [metricVideo("a", ["handle": "one", "views": 100, "likes": 10]),
                         metricVideo("b", ["handle": "ONE", "views": 0]),
                         metricVideo("c", ["handle": "two", "views": 300]),
                         metricVideo("d", ["handle": "one", "platform": "youtube"])]
        let stats = CreatorAccountStats.byAccount(posts)
        try expectEqual(stats.count, 3)
        try expectEqual(stats[posts[0].accountKey]?.count, 2)
        try expectEqual(stats[posts[0].accountKey]?.medianViews, 50)
        try expectEqual(stats[posts[0].accountKey]?.medianLikeRate, 0.1)
        try expectEqual(stats[posts[2].accountKey]?.medianViews, 300)
        try expectEqual(stats[posts[3].accountKey]?.count, 1)
        try expectEqual(stats[posts[3].accountKey]?.medianViews, nil)
    }

    @MainActor static func testCreatorOutreachWrites() async throws {
        var notes = CreatorNotesDraft()
        try expectEqual(notes.text(saved: "original"), "original")
        notes.reconcile(saved: "reloaded")
        try expectEqual(notes.text(saved: "reloaded"), "reloaded")
        notes.change(" mine ", saved: "reloaded")
        notes.reconcile(saved: "other")
        try expectEqual(notes.text(saved: "other"), " mine ")
        notes.reconcile(saved: "mine")
        try expectEqual(notes.edit, nil)
        try await withCatalog { store, sqlite in
            _ = try await sqlite(["track", "@alice"])
            await store.updateOutreach(.stage(.negotiating), for: "alice")?.value
            await store.updateOutreach(.notes("- revised rate"), for: "alice")?.value
            try await store.reload()
            try expectEqual(store.library.creators.first?.effectiveOutreach, .negotiating)
            try await store.markCreatorContacted("alice", subject: "First")
            try expectEqual(store.library.creators.first?.effectiveOutreach, .contacted)
            try expectEqual(store.library.creators.first?.outreachNotes, "- revised rate")
            await store.updateOutreach(.notes(""), for: "alice")?.value
            try await store.markCreatorContacted("alice", subject: "Second")
            try await store.markCreatorContacted("alice", subject: "Retry")
            try expectEqual(store.library.creators.first?.outreachNotes, "DM drafted: Second")
            await store.updateOutreach(.stage(.active), for: "alice")?.value
            try await store.reload()
            try expectEqual(store.library.creators.first?.outreachNotes, "DM drafted: Second")
        }
    }

    @MainActor static func testOutreachCopyPrerequisites() async throws {
        for (text, succeeds, writes, marks) in [(" \n", true, 0, 0), (" Edited ", false, 1, 0), (" Edited ", true, 1, 1)] {
            var events: [String] = []
            let outcome = await OutreachClipboard.copy(text, subject: "marked", write: { value in
                events.append(value)
                return succeeds
            }) { events.append($0) }
            try expectEqual(outcome, writes == 0 ? .emptyMessage : (marks == 0 ? .writeFailed : .contacted))
            try expectEqual(outcome.didCopy, marks == 1)
            try expectEqual(events, Array(repeating: text, count: writes) + Array(repeating: "marked", count: marks))
        }
        let error = CocoaError(.fileWriteNoPermission)
        let partial = await OutreachClipboard.copy("Ready", subject: "Summer", write: { _ in true }) { _ in throw error }
        try expectEqual(partial, .contactFailed(error.localizedDescription))
        try expect(partial.didCopy && partial.note?.contains("Message copied") == true, "Lost partial success")
        try expect(partial.note?.contains(error.localizedDescription) == true, "Lost contact error")
    }
}

extension CatalogTests {
    static func testOutreachPostOrder() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        let rows = try [
            metricVideo("a", ["creatorId": "owner", "title": "TikTok A", "views": 0]),
            metricVideo("b", ["creatorId": "owner", "title": "TikTok B", "views": 0]),
            metricVideo("a", ["creatorId": "owner", "platform": "youtube", "title": "YouTube A", "views": 0]),
            metricVideo("missing", ["creatorId": "owner", "title": "Unmeasured"]),
            metricVideo("invalid", ["creatorId": "owner", "views": -1]),
            metricVideo("foreign", ["views": 1000])
        ]
        func featured(_ videos: [Video]) -> OutreachEvidence.FeaturedPost? {
            OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: videos)).post
        }
        for offset in rows.indices {
            let rotated = Array(rows[offset...] + rows[..<offset])
            for ordered in [rotated, Array(rotated.reversed())] {
                try expectEqual(featured(ordered)?.title, "TikTok A")
                try expectEqual(featured(ordered)?.views, 0)
            }
        }
        try expectEqual(featured(Array(rows.suffix(3))), nil)
    }

    static func testOutreachAttribution() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio",
                                      accounts: [("tiktok", "primary", 1), ("youtube", "channel", 100)])
        let smaller = try metricVideo("viral", ["creatorId": "owner", "handle": "primary", "views": 90,
                                                "title": "Other title", "hookType": "Other hook"])
        let analysis = CreativeDeconstruction(hookType: "Tutorial", hookSummary: "", creativeFormat: "", marketingAngle: "",
                                              appRevealTiming: "", cta: "", onScreenHookText: [], transcriptExcerpt: "", generatedByModel: false)
        let json = String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
        for (tag, expected) in [(" \n", "Tutorial"), (" Manual ", "Manual")] {
            let featured = try metricVideo("top", ["creatorId": "owner", "platform": "youtube", "handle": "channel",
                                                   "views": 600, "title": "Top title", "hookType": tag, "deconstructionJson": json])
            for ordered in [[smaller, featured], [featured, smaller]] {
                let evidence = OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: ordered))
                let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence, settings: OutreachSettings(tone: .casualDM))
                try expectEqual(evidence.post?.ratio, 6)
                try expectEqual(evidence.post?.hook, expected)
                try expect(draft.subject.contains("YouTube"), "Wrong account platform")
                for fact in ["@channel", "Top title", expected.lowercased(), 6.0.formatted(.number.precision(.fractionLength(1))) + "×"] {
                    try expect(draft.message.contains(fact), "Missing selected post evidence: \(fact)")
                }
                for other in ["@primary", "Other title", "other hook"] {
                    try expect(!draft.message.contains(other), "Another post's evidence leaked into the pitch")
                }
            }
        }
    }

    static func testOutreachMissingFacts() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio Name", accounts: [])
        let untitled = try metricVideo("internal-key", ["creatorId": "owner", "platform": "youtube", "handle": "studio",
                                                        "views": 11, "title": " ", "topic": "catalog topic"])
        for videos in [[], [untitled]] {
            let evidence = OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: videos))
            try expectEqual(evidence.handle?.display, videos.isEmpty ? nil : "@studio")
            try expectEqual(evidence.platform, videos.isEmpty ? nil : .youtube)
            try expectEqual(evidence.post?.title, nil)
            for tone in OutreachPitchTone.allCases {
                let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence, settings: OutreachSettings(tone: tone))
                let text = draft.subject + " " + draft.message
                try expect(text.contains(videos.isEmpty || tone == .paidUGC ? "Studio Name" : "@studio"), "Missing creator greeting")
                if videos.isEmpty { try expect(!text.contains("@"), "Invented a handle") }
                for unsupported in ["TikTok", "internal-key", "catalog topic", "youtube_creator"] {
                    try expect(!text.contains(unsupported), "Unsupported pitch text: \(unsupported)")
                }
                if videos.isEmpty {
                    try expect(!text.contains("watch") && !text.contains("enjoyed"), "Implied a reviewed video without evidence")
                } else {
                    try expect(text.contains("your video (11 views)"), "Known view count was dropped")
                }
            }
        }
        let linked = try decodeCreator(id: "linked", displayName: "Studio", accounts: [("youtube", "channel", nil)])
        let linkedEvidence = OutreachEvidence(creator: linked, library: Library(creators: [linked], videos: []))
        try expectEqual(linkedEvidence.handle?.display, "@channel")
        try expectEqual(linkedEvidence.platform, .youtube)
    }

    static func testOutreachPrompt() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        let linked = try decodeCreator(id: "owner", displayName: "Studio", accounts: [("tiktok", "owner", 5)])
        let zero = try metricVideo("owner", ["views": 0])
        func payload(_ creator: Creator, videos: [Video], product: String) throws -> [String: Any] {
            let evidence = OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: videos))
            var editor = OutreachEditor(evidence: evidence)
            editor.setSettings(tone: .affiliate, productContext: product)
            editor.editMessage("Current hand edit")
            editor.startRefinement()
            let prompt = try require(editor.refinement).prompt()
            return try require(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        }
        let missing = try payload(owner, videos: [], product: " \n ")
        try expectEqual(Set(missing.keys), ["creatorName", "tone", "productContext", "currentDraft"])
        try expectEqual(missing["productContext"] as? String, "our mobile app")
        try expectEqual(missing["currentDraft"] as? String, "Current hand edit")
        let measured = try payload(linked, videos: [zero], product: " Coffee ")
        try expectEqual(measured["bestViews"] as? Int, 0)
        try expectEqual(measured["viewsToFollowersRatio"] as? Double, 0)
        try expectEqual(measured["creatorHandle"] as? String, "@owner")
        try expectEqual(measured["productContext"] as? String, "Coffee")
        try expect(measured["bestVideoTitle"] == nil && measured["topHookStyle"] == nil, "Unknown text must stay absent")
    }

    static func testOutreachSettings() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        let evidence = OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: []))
        for refined in [false, true] {
            var editor = OutreachEditor(evidence: evidence)
            editor.setSettings(tone: .paidUGC, productContext: "Coffee")
            try expect(editor.editableMessage.contains("Coffee"), "Clean draft did not follow the product")
            let custom = "Keep my coffee wording."
            if refined {
                editor.startRefinement()
                editor.finishRefinement(try editor.draft.refined(subject: "Coffee", message: custom))
            } else {
                editor.editMessage(custom)
            }
            let saved = editor.draft
            editor.setSettings(tone: .paidUGC, productContext: " Coffee ")
            editor.applySettings()
            try expectEqual(editor.messageForCopy(), custom)
            editor.setSettings(tone: .affiliate, productContext: "Tea")
            try expect(editor.hasPendingSettings, "Unapplied settings were lost")
            try expectEqual(editor.draft, saved)
            try expectEqual(editor.editableMessage, custom)
            try expectEqual(editor.messageForCopy(), nil)
            editor.startRefinement()
            try expectEqual(editor.refinement, nil)
            editor.keepCurrentDraft()
            try expectEqual(editor.messageForCopy(), custom)
            try expectEqual(editor.productContext, "Coffee")
            try expectEqual(editor.tone, .paidUGC)
            editor.setSettings(tone: .affiliate, productContext: "Tea")
            editor.applySettings()
            try expectEqual(editor.draft.settings, OutreachSettings(tone: .affiliate, productContext: "Tea"))
            try expectEqual(editor.draft.evidence, evidence)
            try expect(editor.messageForCopy()?.contains("Tea") == true, "Explicit replacement ignored the new product")
            try expect(!editor.draft.generatedByModel && !editor.hasPendingSettings, "Replacement should restore template editing")
        }
    }

    static func testOutreachResponse() throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        let base = CreatorOutreachDrafter.instantDraft(evidence: OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: [])))
        for (subject, message) in [(" ", "Message"), ("Subject", "\n")] {
            do {
                _ = try base.refined(subject: subject, message: message)
                throw TestFailure(description: "An incomplete pitch was accepted")
            } catch CreatorOutreachDraft.RefinementError.emptyResponse {}
        }
        let refined = try base.refined(subject: " Subject ", message: " Body\n")
        try expectEqual(refined.evidence, base.evidence)
        try expectEqual(refined.settings, base.settings)
        try expectEqual(refined.subject, "Subject")
        try expectEqual(refined.message, "Body")
        try expect(refined.generatedByModel, "Successful refinement did not reach the draft")
    }

    @MainActor static func testOutreachCancellation() async throws {
        let owner = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        var editor = OutreachEditor(evidence: OutreachEvidence(creator: owner, library: Library(creators: [owner], videos: [])))
        editor.startRefinement()
        let request = try require(editor.refinement)
        let gate = AsyncGate()
        var published = false
        let task = Task {
            await CreatorOutreachDrafter.refine(request, current: { editor.refinement }, enhance: { _ in
                try? await gate.signalStartedAndWait()
                return (request.draft, nil)
            }, publish: { _, _ in published = true })
        }
        await gate.waitUntilStarted()
        task.cancel()
        await task.value
        try expect(!published, "Cancelled sheet task published a model result")

        let original = editor.editableMessage
        var copied: String?
        await CreatorOutreachDrafter.refine(request, current: { editor.refinement }, enhance: { _ in
            copied = editor.messageForCopy()
            editor.startRefinement()
            return (request.draft, "late")
        }, publish: { _, _ in published = true })
        try expectEqual(copied, original)
        try expect(!published && editor.refinement?.id != request.id, "Old completion replaced a newer request for identical text")
        var calls = 0
        await CreatorOutreachDrafter.refine(request, current: { editor.refinement }, enhance: { _ in
            calls += 1
            return (nil, nil)
        }, publish: { _, _ in published = true })
        try expectEqual(calls, 0)
        try expect(!published, "A superseded request started or published")
    }
}

extension CatalogTests {
    static func testSignedMetricLabels() throws {
        for (value, unit, divisor) in [(1000, "K", 1000), (1500, "K", 1000), (1_000_000, "M", 1_000_000)] {
            for signed in [value, -value] {
                let scaled = Double(signed) / Double(divisor)
                try expectEqual(SwissNumber.compact(signed), scaled.formatted(.number.precision(.fractionLength(1))) + unit)
            }
        }
        try expectEqual(SwissNumber.compact(12.5), "13")
        try expectEqual(SwissNumber.compact(-12.5), "-13")
        for value in [Double(Int.min), Double(Int.max), -Double.greatestFiniteMagnitude] {
            try expect(SwissNumber.compact(value).hasSuffix("M"), "Large finite magnitude should retain its unit")
        }
        for value in [Double.nan, .infinity, -.infinity] { try expectEqual(SwissNumber.compact(value), "—") }
    }

    static func testViewHistoryDates() throws {
        let earlier = [["checkedAt": 100, "views": 15], ["checkedAt": 100, "views": 20],
                       ["checkedAt": 100, "likes": 9]]
        let later = [["checkedAt": 500, "views": 25], ["checkedAt": 1100, "likes": 7]]
        for rows in [earlier + later, later + earlier] {
            let history = SnapshotViewHistory(video: try metricVideo("history", ["snapshots": rows]))
            try expectEqual(history.points.map(\.checkedAt), [100, 500])
            try expectEqual(history.points.map(\.value), [20, 25])
            try expectEqual(history.netChange?.views, 5)
            try expectEqual(history.netChange?.fraction, 0.25)
            try expectEqual(history.insufficientHistoryMessage, nil)
        }
        let sameInstant = SnapshotViewHistory(video: try metricVideo("same", ["snapshots": earlier]))
        try expectEqual(sameInstant.points.count, 1)
        try expect(sameInstant.netChange == nil, "Two checks at one instant should produce one chart point")
    }

    static func testViewHistoryMeasurements() throws {
        let rows = [["checkedAt": 10, "views": Int.min], ["checkedAt": 20, "views": Int.max],
                    ["checkedAt": 30, "views": 0]]
        let decline = SnapshotViewHistory(video: try metricVideo("decline", ["snapshots": rows]))
        try expectEqual(decline.points.map(\.value), [Int.max, 0])
        try expectEqual(decline.netChange?.views, -Int.max)
        try expectEqual(decline.netChange?.fraction, -1)

        let partial = [["checkedAt": 10, "views": 0], ["checkedAt": 86410, "likes": 3]]
        for (fields, expectedTime): ([String: Any], Double?) in [
            (["snapshots": [["checkedAt": 86410, "likes": 3]], "observationCount": 4], nil),
            (["snapshots": partial, "checkedAt": 86410], 10),
            (["views": 0, "checkedAt": 12345], 12345),
            ([:], nil)
        ] {
            let history = SnapshotViewHistory(video: try metricVideo("history", fields))
            try expectEqual(history.points.map(\.checkedAt), expectedTime.map { [$0] } ?? [])
            try expect(history.netChange == nil, "A single point cannot establish change")
            let message = try require(history.insufficientHistoryMessage)
            if let expectedTime {
                try expect(message.contains(checkDate(expectedTime)), "A single reading must show its own date")
            } else {
                try expectEqual(message, "No view measurements recorded.")
            }
        }
    }

    static func testBatchViewGainRanking() throws {
        let tied = try ["e", "b", "c", "a", "d"].map { try metricVideo($0, ["views": 50]) }
        let crossPlatform = try metricVideo("a", ["platform": "youtube", "views": 100])
        let leader = try metricVideo("leader", ["views": 200])
        let invalid = try metricVideo("invalid", ["views": Int.max])
        let drop = try metricVideo("drop", ["views": 1])
        let unchanged = try metricVideo("same", ["views": 2])
        let unmeasured = try metricVideo("unknown", [:])
        let newPost = try metricVideo("new", ["views": 150])
        var before = Dictionary(uniqueKeysWithValues: tied.map { ($0.postKey, 0) })
        before[crossPlatform.postKey] = 50
        before[leader.postKey] = 100
        before[invalid.postKey] = Int.min
        before[drop.postKey] = 2
        before[unchanged.postKey] = 2
        before[unmeasured.postKey] = 2
        let videos = tied + [crossPlatform, leader, invalid, drop, unchanged, unmeasured, newPost]
        let originals = try before.map { key, views in
            try metricVideo(key.postId, ["platform": key.platform.rawValue, "views": views])
        }
        for ordered in [videos, Array(videos.reversed())] {
            let items = MomentumDeltaItem.gains(before: originals, after: ordered)
            try expectEqual(items.map(\.id.description), ["tiktok:leader", "tiktok:a", "tiktok:b", "tiktok:c", "tiktok:d", "tiktok:e", "youtube:a"])
            let leaderChange = try require(items.first).change
            let percent = 100.0.formatted(.number.precision(.fractionLength(1)))
            try expectEqual(SwissNumber.changeLabel(leaderChange), "+100 (+\(percent)%)")
            try expectEqual(SwissNumber.changeLabel(items[1].change), "+50")
            try expectEqual(items.last?.change.fraction, 1)
        }
    }
}

extension CatalogTests {
    private static func sessionSeries(_ account: String?, topic: String, views: Int, isAd: Bool = false,
                                      likes: Int? = nil, aggregate: Bool = false) -> [String: Any] {
        var row = ["checkedAt": 900, "views": views]
        row["likes"] = likes
        var series: [String: Any] = ["sessionMode": account == nil ? "anonymous" : "authenticated",
                                    "allAccounts": aggregate, "title": topic, "topic": topic,
                                    "firstObservedAt": 800, "publishedAt": 700, "observationCount": 2,
                                    "hashtags": isAd ? ["ad"] : [], "snapshots": [row]]
        series["sessionLabel"] = account
        return series
    }

    static func testLegacySessionTotals() throws {
        let global = ["views": ["value": 900, "checkedAt": 950], "likes": ["value": 50, "checkedAt": 950]]
        let fields: [String: Any] = ["views": 0, "sessionMode": "authenticated", "sessionLabel": "Work",
                                     "latestTotals": global, "lastObservedAt": 1200, "adDisclosedAt": 500,
                                     "snapshots": [["checkedAt": 950, "views": 900]], "observationCount": 6]
        let mixed = try metricVideo("shared", fields.merging(["observedSessions": [["sessionMode": "anonymous"]]]) { _, new in new })
        for scope: SessionDataScope in [.account("WORK"), .allAccounts] {
            let post = try require(mixed.projected(in: scope))
            try expectEqual(post.views, 0)
            try expectEqual(post.likes, nil)
            try expectEqual(post.lastObservedAt, post.checkedAt)
            try expectEqual(post.adDisclosedAt, nil)
            try expect(post.snapshots == nil && post.latestTotals == nil && post.observationCount == nil, "Mixed history survived projection")
        }
        try expect(mixed.projected(in: .anonymous) == nil, "No anonymous row can be reconstructed")
        try expectEqual(mixed.views, 900)
        let single = try require(metricVideo("work", fields).projected(in: .account("Work")))
        try expectEqual(single.likes, 50)
        try expectEqual(single.lastObservedAt, 1200)
    }

    static func testSessionSeriesWithoutIndex() throws {
        let work = sessionSeries("Work", topic: "coffee", views: 20)
        let home = sessionSeries("Home", topic: "tea", views: 10)
        let combined = sessionSeries("Home", topic: "tea", views: 70, aggregate: true)
        let post = try metricVideo("catalog", ["sessionMode": "authenticated", "sessionLabel": "Home", "views": 999,
                                               "scopedMetrics": [home, combined, work]])
        let scopes = Set(post.allObservedSessions.map(SessionDataScope.init(session:)))
        try expectEqual(scopes, [.account("Home"), .account("Work")])
        let all = try require(post.projected(in: .allAccounts))
        try expectEqual(all.views, 70)
        try expectEqual(all.projected(in: .allAccounts)?.views, 70)
        for (name, expected) in [("Work", 20), ("Home", 10)] {
            try expectEqual(post.projected(in: .account(name))?.views, expected)
            try expectEqual(all.projected(in: .account(name))?.views, expected)
        }
        let singleAccount = try metricVideo("split", ["views": 15, "scopedMetrics": [work]])
        try expectEqual(singleAccount.projected(in: .allAccounts)?.views, 20)
        let foreign: [String: Any] = ["sessionMode": "authenticated", "sessionLabel": "Work", "term": "coffee", "window": "tiktok"]
        let local: [String: Any] = ["term": "coffee", "window": "tiktok", "rank": 12, "scrapedAt": 1]
        let rows = [local, foreign.merging(["rank": 2, "scrapedAt": 3]) { _, new in new }]
        let ranks = try metricVideo("ranked", ["rankHistory": rows, "windowRemovals": [foreign]])
        let retained = try require(ranks.projected(in: .anonymous))
        try expectEqual(retained.rankHistory(forTerm: "coffee", window: .tiktok).map(\.rank), [12])
        try expect(!retained.wasRemoved(forTerm: "coffee", window: .tiktok, scope: nil), "Foreign removal reached the anonymous row")
    }

    static func testPickerCountsByObservation() throws {
        let shared = try metricVideo("shared", ["title": "coffee", "scopedMetrics": [
            sessionSeries(nil, topic: "tea", views: 10), sessionSeries("Work", topic: "coffee", views: 20, isAd: true)]])
        let youtube = try metricVideo("foreign", ["platform": "youtube", "topic": "coffee"])
        let topic: (Video, SessionDataScope) -> Bool = { $0.matchesTerm("coffee", in: $1) }
        let ad: (Video, SessionDataScope) -> Bool = { video, _ in video.isLikelyAd }
        for predicate in [topic, ad] {
            let options = SessionDataScope.availableScopes(in: [shared], matching: predicate)
            try expectEqual(options.map(\.scope), [.account("Work")])
            try expectEqual(options.map(\.count), [1])
            try expectEqual(SessionDataScope.preferredScope(assignedAccountNames: [], videos: [shared], matching: predicate), .account("Work"))
        }
        let defaults = try require(UserDefaults(suiteName: UUID().uuidString))
        try expectEqual(SessionDataScope.preferredScope(forPlatform: .tiktok, term: "coffee",
                        videos: [youtube, shared], matching: topic, defaults: defaults), .account("Work"))
        try expectEqual(SessionDataScope.preferredScope(forPlatform: .youtube, term: "coffee",
                        videos: [shared, youtube], matching: topic, defaults: defaults), .anonymous)
    }

    static func testPickerSelectionAfterReload() throws {
        let assigned = SessionDataScope.availableScopes(in: [], assignedAccountNames: ["Work"])
        try expectEqual(assigned.map(\.count), [0])
        try expectEqual(SessionDataScope.preferredAvailableScope(assigned.map(\.scope), retaining: .account("Home")), .account("Work"))
        let video = try metricVideo("public", ["views": 12])
        let both = SessionDataScope.availableScopes(in: [video], assignedAccountNames: ["Work"]).map(\.scope)
        try expectEqual(SessionDataScope.preferredAvailableScope(both, retaining: .account("WORK")), .account("Work"))
        let reloaded = SessionDataScope.availableScopes(in: [video]).map(\.scope)
        try expectEqual(SessionDataScope.preferredAvailableScope(reloaded, retaining: .account("Work")), .anonymous)
        try expectEqual(SessionDataScope.preferredAvailableScope([.allAccounts, .account("Work")], retaining: .account("Work")), .account("Work"))
    }

    static func testOwnDBResultLibrary() throws {
        let anon: [String: Any] = ["term": "coffee", "window": "tiktok", "status": "top50", "currentRank": 12,
                                    "firstSeenAt": 50, "lastSeenAt": 80, "daysSeen": 2]
        let work = anon.merging(["sessionMode": "authenticated", "sessionLabel": "Work", "currentRank": 2, "daysSeen": 5]) { _, new in new }
        let shared = try metricVideo("owner", ["views": 900, "likes": 90, "title": "Coffee", "publishedAt": 700,
                                                "windowMemberships": [anon, work], "scopedMetrics": [
                                                    sessionSeries(nil, topic: "coffee", views: 10),
                                                    sessionSeries("Work", topic: "coffee", views: 20, likes: 3)]])
        let other = try metricVideo("private", ["sessionMode": "authenticated", "sessionLabel": "Work", "views": 80])
        let publicEstimate: [String: Any] = ["platform": "tiktok", "handle": "owner", "query": "coffee",
                                            "position": 1, "scrapedAt": 100, "followers": "10"]
        let workEstimate = publicEstimate.merging(["sessionMode": "authenticated", "sessionLabel": "Work",
                                                    "scrapedAt": 200, "followers": "50"]) { _, new in new }
        let estimates = try JSONDecoder().decode([SavedNicheCreator].self, from: JSONSerialization.data(withJSONObject: [publicEstimate, workEstimate]))
        let full = Library(videos: [shared, other], nicheCreators: estimates)
        for (scope, rank, days, views, followers, incomplete, indexed): (SessionDataScope, Int, Int, Int, Int, Int, Int) in [
            (.anonymous, 12, 2, 10, 10, 1, 1), (.account("Work"), 2, 5, 20, 50, 0, 2)] {
            let results = NicheSourceMode.ownDB.resultLibrary(full, scope: scope)
            let inspected = try require(results.videos.first { $0.postKey == shared.postKey })
            try expectEqual(results.videos.count, indexed)
            try expectEqual(inspected.membership(forTerm: "coffee", window: .tiktok)?.currentRank, rank)
            try expectEqual(inspected.daysSeen(forTerm: "coffee", window: .tiktok), days)
            try expectEqual(inspected.views, views)
            try expectEqual(results.followerCount(platform: .tiktok, handle: inspected.handle), followers)
            let refresh = results.nicheStatsTargets(for: [shared.postKey])
            try expectEqual(refresh.incompleteCount, incomplete)
            try expectEqual(refresh.videos.map(\.views), [views])
        }
        let deleted = NicheSourceMode.ownDB.resultLibrary(Library(videos: [other]), scope: .anonymous)
        try expect(deleted.videos.isEmpty && deleted.nicheStatsTargets(for: [shared.postKey]).videos.isEmpty, "Removed post remained visible")
        try expectEqual(NicheSourceMode.alexandria.resultLibrary(full, scope: .anonymous).videos.map(\.postKey), full.videos.map(\.postKey))
    }

    @MainActor static func testOwnDBAnalysisReset() async throws {
        let coordinator = NicheExplorerCoordinator()
        let video = try metricVideo("owner", ["views": 10])
        let response = NicheSearchResponse(query: "same topic", posts: [], totalIndexed: 1, fetchedAt: Date(timeIntervalSince1970: 1000))
        let analyze: @Sendable (NicheSearchResponse, NicheContentFilter) async -> NicheInsights = { result, scope in
            NicheInsights(scope: scope, overview: result.query, commonPatterns: [], whatToPostNext: "", relatedNiches: [], dataGaps: "", generatedByModel: false)
        }
        await coordinator.runAnalysis(response, scope: .all, analyzer: analyze).value
        let gate = AsyncGate()
        let pending = coordinator.runAnalysis(response, scope: .all) { result, scope in
            _ = try? await gate.signalStartedAndWait()
            return await analyze(result, scope)
        }
        await gate.waitUntilStarted()
        coordinator.selectedIDs.insert(video.postKey)
        coordinator.activeCreatorFilter = video.handle
        coordinator.activeHashtag = "coffee"
        coordinator.inspectingVideo = video
        try expectEqual(coordinator.analysisState.insights?.overview, "same topic")
        coordinator.resetResults()
        await pending.value
        try expect(coordinator.analysisState.insights == nil && !coordinator.analysisState.isAnalyzing, "Old analysis survived a source or window change")
        try expect(coordinator.selectedIDs.isEmpty && coordinator.activeHashtag == nil &&
                   coordinator.activeCreatorFilter == nil && coordinator.inspectingVideo == nil, "Old result selection survived")
        let fresh = NicheSearchResponse(query: "fresh", posts: [], totalIndexed: 0, fetchedAt: response.fetchedAt)
        await coordinator.runAnalysis(fresh, scope: .all, analyzer: analyze).value
        try expectEqual(coordinator.analysisState.insights?.overview, "fresh")
    }

    static func testNichePlatformRanks() throws {
        let posts = [(8, Platform.tiktok), (17, .youtube), (24, .tiktok)].map { rank, platform in
            NichePost(rank: rank, platform: platform, postId: String(rank), handle: CreatorHandle("owner"), session: .anonymous,
                      caption: "", postUrl: "", thumbnailUrl: nil, publishedAt: nil, hashtags: [],
                      views: nil, likes: nil, comments: nil, shares: nil)
        }
        let base = NicheSearchResponse(query: "coffee", posts: posts, totalIndexed: 1000, fetchedAt: Date(timeIntervalSince1970: 100))
        let local = base.forPlatform(.tiktok, source: .ownDB, indexed: 2)
        try expectEqual(local.posts.map(\.rank), [8, 24])
        try expectEqual(local.posts.map(\.postId), ["8", "24"])
        try expectEqual(local.totalIndexed, 2)
        let external = base.forPlatform(.tiktok, source: .alexandria, indexed: 1000)
        try expectEqual(external.posts.map(\.rank), [1, 2])
        try expectEqual(external.posts.map(\.postId), local.posts.map(\.postId))
        try expectEqual(base.posts.map(\.rank), [8, 17, 24])
    }
}

extension CatalogTests {
    private static func rankPoint(_ term: String, _ time: Double, rank: Int, account: String? = nil) -> [String: Any] {
        var point: [String: Any] = ["term": term, "window": "tiktok", "scrapedAt": time, "rank": rank]
        if let account {
            point["sessionMode"] = "authenticated"
            point["sessionLabel"] = account
        }
        return point
    }

    private static func rankMembership(_ term: String, status: String = "top50") -> [String: Any] {
        ["term": term, "window": "tiktok", "status": status, "firstSeenAt": 10, "lastSeenAt": 20, "daysSeen": 2]
    }

    static func testRankInspectorSelection() throws {
        let points = [rankPoint("coffee", 86_405, rank: 5, account: "Work"),
                      rankPoint("coffee", 20, rank: 9), rankPoint("coffee", 10, rank: 12, account: "Work"),
                      rankPoint("tea", 40, rank: 3)]
        for rows in [points, Array(points.reversed())] {
            let video = try metricVideo("series", ["topic": "tea", "windowMemberships": [rankMembership("tea")], "rankHistory": rows])
            try expect(RankHistoryPresentation(video: video, selection: ("citrus", .tiktok)) == nil, "Unrelated membership in a topic inspector")
            try expect(RankHistoryPresentation(video: video, selection: ("coffee", .youtubeLong)) == nil, "Unrelated window in a topic inspector")
            let coffee = try require(RankHistoryPresentation(video: video, selection: (" COFFEE ", .tiktok)))
            try expectEqual(coffee.session, .authenticated(label: "Work"))
            try expectEqual(coffee.points.map(\.rank), [12, 5])
            try expectEqual(coffee.daysSeen, 2)
            try expect(coffee.membership == nil && coffee.droppedLabel == nil, "Historical ranks invented a membership")
            let general = try require(RankHistoryPresentation(video: video))
            try expectEqual(general.term, "tea")
            try expectEqual(general.points.map(\.rank), [3])
        }
    }

    static func testRankInspectorStatus() throws {
        for (status, favorite, badge): (String, Bool, String?) in [
            ("top50", true, nil), ("top100", false, nil), ("dropped", false, "DROPPED"), ("dropped", true, "DROPPED · FROZEN")
        ] {
            for rows in [[], [rankPoint("tea", 10, rank: 47)]] {
                let video = try metricVideo("status", ["favorite": favorite, "windowMemberships": [rankMembership("tea", status: status)], "rankHistory": rows])
                let result = try require(RankHistoryPresentation(video: video, selection: ("tea", .tiktok)))
                try expectEqual(result.droppedLabel, badge)
                try expectEqual(result.emptyHistoryMessage, rows.isEmpty ? "No rank observations recorded for this series." : nil)
                try expectEqual(result.daysSeen, 2)
            }
        }
    }

    static func testRankObservationBoundaries() throws {
        let rows = [rankPoint("tea", 100.25, rank: 20), rankPoint("tea", 100.75, rank: 20),
                    rankPoint("TEA", 100.25, rank: 20), rankPoint("tea", 1, rank: 1),
                    rankPoint("tea", 253_402_300_799, rank: 100), rankPoint("tea", 1e100, rank: 8),
                    rankPoint("tea", 253_402_300_800, rank: 1), rankPoint("tea", 0, rank: 1),
                    rankPoint("tea", 2, rank: 0), rankPoint("tea", 3, rank: 101)]
        let video = try metricVideo("bounds", ["rankHistory": rows])
        let result = try require(RankHistoryPresentation(video: video, selection: ("tea", .tiktok)))
        try expectEqual(result.points.map(\.scrapedAt), [1, 100.25, 100.75, 253_402_300_799])
        try expectEqual(Set(result.points.map(\.id)).count, 4)
        try expectEqual(result.daysSeen, 2)
        try expectEqual(video.daysSeen(forTerm: "tea", window: .tiktok), 2)
    }

    static func testRankSummaryBoundaries() throws {
        for delta: Int? in [Int.min, -100, -99, 0, 99, 100, Int.max, nil] {
            var row = rankMembership("coffee")
            row["rankDelta"] = delta
            row["currentRank"] = 0
            row["previousRank"] = 100
            row["bestRank"] = 101
            let video = try metricVideo("summary", ["windowMemberships": [row]])
            let membership = try require(RankHistoryPresentation(video: video)?.membership)
            try expectEqual(membership.rankDelta, delta.flatMap { [-99, 0, 99].contains($0) ? $0 : nil })
            try expectEqual(membership.currentRank, nil)
            try expectEqual(membership.bestRank, nil)
            try expectEqual(membership.previousRank, 100)
        }
    }
}

extension CatalogTests {
    private static func catalogListing(_ id: String, window: RankingWindow, status: String, rank: Int?,
                                       favorite: Bool = false, published: Int = 1000) throws -> Video {
        var membership = rankMembership("coffee", status: status)
        membership["window"] = window.rawValue
        membership["currentRank"] = rank
        return try metricVideo(id, ["platform": window.platform.rawValue, "topic": "coffee", "favorite": favorite,
                                    "publishedAt": published, "views": 100, "windowMemberships": [membership]])
    }

    static func testMissingCatalogRank() async throws {
        let dropped = try catalogListing("dropped", window: .tiktok, status: "dropped", rank: nil, favorite: true)
        let legacy = try metricVideo("legacy", ["topic": "coffee"])
        let active = try catalogListing("active", window: .tiktok, status: "top50", rank: 8)
        let posts = [dropped, legacy, active].map { NichePost.catalogResult($0, term: "coffee", window: .tiktok, scope: .anonymous) }
        let response = NicheSearchResponse(query: "coffee", posts: posts, totalIndexed: 3, fetchedAt: Date(timeIntervalSince1970: 1000))
        let rows = response.forPlatform(.tiktok, source: .ownDB, indexed: 3).posts
        try expectEqual(rows.map { RankingWindow.rankLabel($0.rank) }, ["—", "—", "08"])
        let data = try JSONEncoder().encode(NicheAnalyzer.synthesisPayload(response, scope: .all))
        let json = try require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let encoded = try require(json["posts"] as? [[String: Any]])
        try expectEqual(encoded.map { $0["rank"] as? Int }, [nil, nil, 8])
        var stale = rankMembership("coffee", status: "dropped")
        stale["currentRank"] = 2
        stale["rankDelta"] = 3
        let staleVideo = try metricVideo("stale", ["windowMemberships": [stale]])
        let membership = try require(staleVideo.membership(forTerm: "coffee", window: .tiktok))
        try expect(membership.currentRank == nil && membership.rankDelta == nil, "Dropped membership retained a current position")
        for post in [posts[0], posts[2].withRank(101)] {
            do {
                _ = try await CatalogClient.syncWindow(term: "coffee", window: .tiktok, posts: [posts[2], post], source: "test", session: .anonymous) { _ in
                    throw TestFailure(description: "Missing or invalid rank reached the sync command")
                }
                throw TestFailure(description: "Missing or invalid rank accepted for sync")
            } catch let error as CocoaError where error.code == .coderInvalidValue {}
        }
    }

    static func testExternalResultRank() throws {
        let saved = try catalogListing("saved", window: .tiktok, status: "top50", rank: 20)
        let local = NichePost.catalogResult(saved, term: "coffee", window: .tiktok, scope: .anonymous)
        // Alexandria returns ordinary posts with a search position and no local window.
        let hit = NichePost(rank: 7, platform: .tiktok, postId: saved.postId, handle: saved.handle,
                            session: .anonymous, caption: "", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                            hashtags: [], views: nil, likes: nil, comments: nil, shares: nil)
        let response = NicheSearchResponse(query: "coffee", posts: [hit], totalIndexed: 300, fetchedAt: Date(timeIntervalSince1970: 1000))
        let row = try require(response.forPlatform(.tiktok, source: .alexandria, indexed: 300).posts.first)
        try expectEqual(RankingWindow.rankLabel(row.rank), "01")
        try expect(row.catalogMembership(in: saved, term: "coffee") == nil, "External position inherited local movement")
        try expectEqual(local.catalogMembership(in: saved, term: "coffee")?.currentRank, 20)
    }

    static func testResultCutoffOrder() throws {
        let rows = try (0..<52).map { try metricVideo(String(format: "%02d", $0), ["topic": "coffee", "views": 100]) }
        let expected = Array(rows.prefix(50)).map(\.postKey)
        for input in [rows, Array(rows.reversed())] {
            let library = Library(videos: input)
            let split = library.windowPartition(forTerm: "coffee", window: .tiktok, scope: .anonymous)
            try expectEqual(split.visibleTop50.map(\.postKey), expected)
            for sort in DashboardVideoSort.allCases {
                let selection = DashboardVideoSelection(term: "coffee", window: .tiktok, sort: sort, recency: .allTime, favoritesOnly: false)
                try expectEqual(selection.topVideos(in: input, outliers: [:], library: library, now: Date(timeIntervalSince1970: 2000)).map(\.postKey), expected)
            }
        }
    }

    static func testResultWindowProvenance() async throws {
        let original = try catalogListing("short", window: .youtubeShorts, status: "top50", rank: 4)
        let library = Library(videos: [original])
        let shorts = library.windowPartition(forTerm: "coffee", window: .youtubeShorts, scope: .anonymous)
        let long = library.windowPartition(forTerm: "coffee", window: .youtubeLong, scope: .anonymous)
        let listed = try require(shorts.combined(with: long).visibleTop50.first)
        try expectEqual(original.rankingWindow, .youtubeLong)
        try expectEqual(listed.resultWindow, .youtubeShorts)
        try expectEqual(listed.membership(forTerm: "coffee", window: listed.resultWindow)?.currentRank, 4)
        let post = NichePost.catalogResult(listed, term: "coffee", window: listed.resultWindow, scope: .anonymous)
        try expectEqual(post.resultWindow, .youtubeShorts)
        try expectEqual(post.updating(likes: 3).resultWindow, .youtubeShorts)
        try expectEqual(BriefReferenceItem(video: listed, outlierNote: nil).rankingWindow, .youtubeShorts)
        try expectEqual(original.resultWindow, .youtubeLong)
        try await checkBatchAnalysisWindow(listed)
        try await checkAnalysisWindow(listed, expected: .youtubeShorts)
        try await checkAnalysisWindow(original, expected: .youtubeLong)
        try await checkAnalysisWindow(metricVideo("clip", [:]), expected: .tiktok)
    }

    static func testBriefCandidateWindows() throws {
        let now = Date(timeIntervalSince1970: 4_000_000)
        let rows = try [catalogListing("short", window: .youtubeShorts, status: "top50", rank: 5, favorite: true, published: 3_999_999),
                        catalogListing("long", window: .youtubeLong, status: "top50", rank: 8, favorite: true, published: 3_999_999),
                        catalogListing("hidden", window: .youtubeLong, status: "top100", rank: 90, favorite: true, published: 3_999_999),
                        catalogListing("old", window: .youtubeLong, status: "top50", rank: 3, favorite: true),
                        catalogListing("other", window: .youtubeShorts, status: "top50", rank: 2, published: 3_999_999)]
        let library = Library(videos: rows)
        for platform in Platform.allCases {
            let selection = DashboardVideoSelection(term: "coffee", window: platform == .youtube ? .youtubeLong : .tiktok,
                                                    sort: .windowRank, recency: .last30Days, favoritesOnly: true)
            let choices = DashboardBriefCandidates(topic: DashboardTopic(selection: selection, library: library, scope: .anonymous, now: now))
            let refs = choices.brief(format: .mixed)?.references ?? []
            if platform == .tiktok {
                try expectEqual(refs.count, 0)
                try expectEqual(choices.videos[.tiktok]?.count, 0)
            } else {
                try expectEqual(refs.map(\.id), ["youtube:long", "youtube:short"])
                try expectEqual(refs.map(\.rankingWindow), [.youtubeLong, .youtubeShorts])
                try expectEqual(choices.videos[.youtubeShorts]?.count, 1)
                try expectEqual(choices.brief(format: .shortForm)?.references.map(\.id), ["youtube:short"])
            }
        }
    }

    static func testNicheSynthesisEvidence() throws {
        let media: [String: Any] = ["downloaded": true, "moviePath": "/tmp/catalog/Ads/example.mp4", "platform": "youtube", "topic": "coffee"]
        let ad = try metricVideo("paid", media)
        let override = try metricVideo("organic", media.merging(["adOverride": false]) { _, new in new })
        let mediaPosts = [ad, override].map {
            NichePost.catalogResult($0, term: "coffee", window: .youtubeLong, scope: .anonymous).updating(likes: 3)
        }
        let classified = NicheSearchResponse(query: "coffee", posts: mediaPosts, totalIndexed: 2, fetchedAt: Date(timeIntervalSince1970: 90_000))
        try expectEqual(mediaPosts.map(\.displayTitle), ["coffee", "coffee"])
        try expectEqual(NicheAnalyzer.synthesisPayload(classified, scope: .all).posts.map(\.caption), ["", ""])
        try expectEqual(NicheAnalyzer.synthesisPayload(classified, scope: .sponsored).posts.map(\.creator), ["@paid"])
        try expectEqual(NicheAnalyzer.synthesisPayload(classified, scope: .organic).posts.map(\.creator), ["@organic"])
        let posts = try ["d", "b", "a", "c", "youtube_creator"].flatMap { handle in
            try (0..<2).map { index in
                let video = try metricVideo(handle + String(index), ["handle": handle, "platform": "youtube", "views": 1000,
                                                                     "likes": 0, "publishedAt": 86_399, "topic": "coffee"])
                return NichePost.catalogResult(video, term: "coffee", window: .youtubeLong, scope: .anonymous)
            }
        }
        for ordered in [posts, Array(posts.reversed())] {
            let response = NicheSearchResponse(query: "coffee", posts: ordered, totalIndexed: 10, fetchedAt: Date(timeIntervalSince1970: 90_000))
            let payload = NicheAnalyzer.synthesisPayload(response, scope: .organic)
            try expectEqual(payload.posts.count, 10)
            try expect(payload.posts.allSatisfy { $0.platform == .youtube && !$0.likelyAd && $0.publishedDate == "1970-01-01" }, "Platform, day or ad classification changed during synthesis")
            let insights = NicheAnalyzer.deterministicFallback(response, scope: .all)
            try expect(!insights.dataGaps.contains("Oriane"), "Local catalog results were attributed to the search index")
            let repeated = try require(insights.commonPatterns.first { $0.contains("Repeat creators") })
            try expectEqual(repeated, "Repeat creators in this view: @a (2 posts), @b (2 posts), @c (2 posts).")
        }
    }
}

extension CatalogTests {
    @MainActor static func testExplorerAnalysisInputChanges() async throws {
        let video = try metricVideo("same", ["topic": "coffee", "likes": 2])
        let post = NichePost.catalogResult(video, term: "coffee", window: .tiktok, scope: .anonymous)
        func response(_ posts: [NichePost], time: Double = 100) -> NicheSearchResponse {
            NicheSearchResponse(query: "coffee", posts: posts, totalIndexed: 1, fetchedAt: Date(timeIntervalSince1970: time))
        }
        let coordinator = NicheExplorerCoordinator()
        let original = response([post])
        await coordinator.runAnalysis(original, scope: .all, analyzer: NicheAnalyzer.deterministicFallback).value
        let equivalent = NicheAnalysisInput(response([post], time: 200), scope: .all)
        coordinator.invalidateAnalysis(unless: equivalent)
        try expect(coordinator.analysisState(for: equivalent).insights != nil, "A refresh timestamp discarded matching insights")
        let gate = AsyncGate()
        let pending = coordinator.runAnalysis(original, scope: .organic) { result, scope in
            _ = try? await gate.signalStartedAndWait()
            return NicheAnalyzer.deterministicFallback(result, scope: scope)
        }
        await gate.waitUntilStarted()
        let organic = NicheAnalysisInput(original, scope: .organic)
        try expect(coordinator.analysisState(for: organic).insights == nil, "Previous scope's overview appeared while analyzing")
        let changed = NicheAnalysisInput(response([post.withRank(4)]), scope: .organic)
        try expect(!coordinator.analysisState(for: changed).isAnalyzing, "A different rank inherited pending analysis")
        coordinator.invalidateAnalysis(unless: changed)
        await pending.value
        try expect(coordinator.analysisState.insights == nil, "Stale analysis landed after reload")
        await coordinator.runAnalysis(original, scope: .organic, analyzer: NicheAnalyzer.deterministicFallback).value
        coordinator.invalidateAnalysis(unless: NicheAnalysisInput(response([]), scope: .organic))
        try expect(coordinator.analysisState.insights == nil, "An empty favorites list retained previous insights")
    }

    @MainActor static func testExplorerVisibleSelections() async throws {
        let videos = try ["a", "b", "c"].map { try metricVideo($0, ["adOverride": $0 == "b"]) }
        let posts = videos.map { NichePost.catalogResult($0, term: "coffee", window: .tiktok, scope: .anonymous) }
        let now = Date(timeIntervalSince1970: 100)
        let response = NicheSearchResponse(query: "coffee", posts: posts, totalIndexed: 3, fetchedAt: now)
        let list = NicheResultList(response: response, scope: .organic, creator: nil, tag: nil, outliersOnly: false,
                                   sort: .apiOrder, library: Library(videos: videos), now: now)
        let coordinator = NicheExplorerCoordinator()
        coordinator.selectedIDs = [posts[0].id, posts[1].id]
        let submitted = list.selected(coordinator.selectedIDs)
        try expectEqual(submitted.map(\.postId), ["a"])
        let gate = AsyncGate()
        let save = Task {
            await coordinator.importSelection(submitted) {
                try await gate.signalStartedAndWait()
                return submitted.count
            }
        }
        await gate.waitUntilStarted()
        coordinator.selectedIDs.insert(posts[2].id)
        try expectEqual(list.selected(coordinator.selectedIDs).map(\.postId), ["a", "c"])
        await gate.releaseAll()
        _ = await save.value
        try expectEqual(coordinator.selectedIDs, [posts[1].id, posts[2].id])
        try expect(list.selected([posts[1].id]).isEmpty, "Hidden selection entered the brief or import")
        _ = await coordinator.importSelection([posts[2]]) {
            coordinator.selectedIDs.remove(posts[2].id)
            coordinator.selectedIDs.insert(posts[2].id)
            return 1
        }
        try expect(coordinator.selectedIDs.contains(posts[2].id), "Acknowledgement cleared a later selection of the same post")
    }

    static func testExplorerPreferredQueryWindow() throws {
        let short = try catalogListing("short", window: .youtubeShorts, status: "top50", rank: 4)
        let tt = try catalogListing("tt", window: .tiktok, status: "top50", rank: 3)
        func chosen(_ rows: [Video], _ current: RankingWindow, favorites: Bool = false) -> RankingWindow {
            Library(videos: rows).preferredNicheWindow(term: "coffee", current: current, favoritesOnly: favorites) { _ in .anonymous }
        }
        try expectEqual(chosen([short], .tiktok), .youtubeShorts)
        try expectEqual(chosen([short, tt], .tiktok), .tiktok)
        try expectEqual(chosen([short, tt], .youtubeLong), .youtubeShorts)
        try expectEqual(chosen([], .youtubeShorts), .youtubeShorts)
        try expectEqual(chosen([short], .tiktok, favorites: true), .tiktok)
        let suppressed = Library(videos: [short]).preferredNicheWindow(term: "coffee", current: .tiktok, favoritesOnly: false) {
            $0 == .youtube ? .account("unrelated") : .anonymous
        }
        try expectEqual(suppressed, .tiktok)
    }

    static func testExplorerOutlierEvaluation() throws {
        let videos = try (0..<5).map { try metricVideo("p" + String($0), ["views": $0 == 3 ? 1000 : 10]) }
        let posts = videos.map { NichePost.catalogResult($0, term: "coffee", window: .tiktok, scope: .anonymous) }
        let now = Date(timeIntervalSince1970: 100)
        let response = NicheSearchResponse(query: "coffee", posts: posts, totalIndexed: 5, fetchedAt: now)
        var inputs: [[PostKey]] = []
        let list = NicheResultList(response: response, scope: .all, creator: posts[3].handle, tag: nil, outliersOnly: true,
                                   sort: .outlierScore, library: Library(videos: videos), now: now) { items in
            inputs.append(items.map(\.id))
            return CohortOutlierDetector.detect(in: items)
        }
        try expectEqual(list.visible.map(\.postId), ["p3"])
        try expect(list.outliers[posts[3].id]?.best != nil, "Filtered row lost its cohort signal")
        try expectEqual(inputs, [posts.map(\.id)])
    }

    static func testExplorerSourceTitle() throws {
        try expectEqual(NicheSourceMode.ownDB.resultTitle(favoritesOnly: true), "Favorites")
        try expectEqual(NicheSourceMode.ownDB.resultTitle(favoritesOnly: false), "Top 50 Results")
        for stored in [false, true] {
            try expectEqual(NicheSourceMode.alexandria.resultTitle(favoritesOnly: stored), "Search Results")
        }
    }
}

extension CatalogTests {
    @MainActor static func testExplorerPrestartCancellation() async throws {
        let coordinator = NicheExplorerCoordinator()
        let response = NicheSearchResponse(query: "coffee", posts: [], totalIndexed: 0, fetchedAt: Date(timeIntervalSince1970: 1000))
        var operations = 0
        let analyses = RecordingBox<String>()
        let search = try require(coordinator.runOperation(initialStatus: .searching) {
            operations += 1
            return .succeeded("search")
        })
        let analysis = coordinator.runAnalysis(response, scope: .all) { result, scope in
            await analyses.append(result.query)
            return NicheAnalyzer.deterministicFallback(result, scope: scope)
        }
        coordinator.cancelAll()
        await search.value
        await analysis.value
        try expectEqual(operations, 0)
        try expectEqual(await analyses.snapshot(), [])
        let gate = AsyncGate()
        let handoff = Task {
            try? await gate.signalStartedAndWait()
            let result = FirecrawlLocalScraper.TikTokScrapeOutcome(posts: [], sessionHealth: .expired, observedAt: response.fetchedAt,
                                                                    collectionSucceeded: true, primaryRankCount: 0, confirmedEmptyRanking: true)
            _ = try result.windowForExplorer { _ in operations += 1 }
            operations += 1
        }
        await gate.waitUntilStarted()
        handoff.cancel()
        do { try await handoff.value; throw TestFailure(description: "Cancelled scrape reached persistence") }
        catch is CancellationError {}
        try expectEqual(operations, 0)
    }

    @MainActor static func testExplorerTrackingAdmission() async throws {
        let coordinator = NicheExplorerCoordinator(), gate = AsyncGate()
        let task = try require(coordinator.runOperation(initialStatus: .tracking) {
            try? await gate.signalStartedAndWait()
            return .succeeded("tracked")
        })
        await gate.waitUntilStarted()
        coordinator.feedbackError = "Favorite could not be saved"
        try expect(coordinator.status.isBusy, "Feedback interrupted tracking")
        try expect(coordinator.runOperation(initialStatus: .searching) { .idle } == nil, "Search cancelled tracking")
        await gate.releaseAll()
        await task.value
        try expectEqual(coordinator.status, .succeeded("tracked"))
        let search = try require(coordinator.runOperation(initialStatus: .searching) { .idle })
        await search.value
    }

    @MainActor static func testRelatedQueryHandoff() async throws {
        let coordinator = NicheExplorerCoordinator()
        var query = "coffee", events: [String] = []
        var search: Task<Void, Never>?
        func start() {
            events.append(query)
            search = coordinator.runOperation(initialStatus: .searching) { .succeeded(query) }
        }
        coordinator.exploreRelated("tea", current: query, source: .alexandria, changeQuery: { query = $0 }, start: start)
        try expectEqual(events, [])
        coordinator.queryChanged(to: query, source: .alexandria, prepare: { events.append("prepared") }, start: start)
        await search?.value
        try expectEqual(events, ["prepared", "tea"])
        try expectEqual(coordinator.status, .succeeded("tea"))
        coordinator.exploreRelated("tea", current: query, source: .alexandria, changeQuery: { query = $0 }, start: start)
        await search?.value
        coordinator.exploreRelated("chai", current: query, source: .ownDB, changeQuery: { query = $0 }, start: start)
        coordinator.queryChanged(to: "other", source: .ownDB, prepare: {}, start: start)
        try expectEqual(events, ["prepared", "tea", "tea"])
    }

    @MainActor static func testExplorerImportAcknowledgements() async throws {
        let coordinator = NicheExplorerCoordinator()
        let posts = try ["a", "b"].map { id in
            NichePost.catalogResult(try metricVideo(id, [:]), term: "coffee", window: .tiktok, scope: .anonymous)
        }
        let selected = Set(posts.map(\.id))
        for count in [0, 1, 2] {
            for warning in [false, true] {
                coordinator.selectedIDs = selected
                let status = await coordinator.importSelection(posts) {
                    if warning { throw CatalogSaveIssues(saved: count, errors: ["reload failed"]) }
                    return count
                }
                try expectEqual(coordinator.selectedIDs, count == 2 ? [] : selected)
                switch (count, warning, status) {
                case (0, _, .failed), (1, _, .partial), (2, true, .partial), (2, false, .succeeded): break
                default: throw TestFailure(description: "Incorrect acknowledgement for \(count): \(status)")
                }
            }
        }
    }

    @MainActor static func testExplorerScrapeSummary() async throws {
        let metadata = await NicheExplorerView.refreshMetadata(platform: .youtube, suggestions: { [] },
            creators: { throw URLError(.timedOut) }, save: { _, _ in })
        let prefix = "Saved for \"coffee\" — "
        try expectEqual(metadata.notes, ["YouTube: 0 suggestions"])
        let failures = ["window failed"] + metadata.failures
        try expectEqual(NicheExplorerView.multiStepScrapeStatus(topic: "coffee", notes: metadata.notes, failures: failures),
                        .partial(message: prefix + "YouTube: 0 suggestions.", warning: failures.joined(separator: " · ")))
        let rejected = await NicheExplorerView.refreshMetadata(platform: .tiktok, suggestions: { [] }, creators: { [] },
                                                               save: { _, _ in throw URLError(.cannotWriteToFile) })
        try expectEqual(rejected.notes, [])
        try expectEqual(rejected.failures.count, 1)
        let store = CatalogStore(cliRunner: { args in
            if args.first == "niche-save" { return Data() }
            throw URLError(.cannotDecodeContentData)
        })
        let reloaded = await NicheExplorerView.refreshMetadata(platform: .tiktok, suggestions: { [] }, creators: { [] }) { terms, users in
            try await store.saveNicheMetadata(query: "coffee", platform: .tiktok, session: .anonymous, suggestions: terms, users: users)
        }
        try expectEqual(reloaded.notes, ["TikTok: 2 metadata list(s)"])
        try expectEqual(reloaded.failures.count, 1)
        try expectEqual(NicheExplorerView.multiStepScrapeStatus(topic: "coffee", notes: ["3 windows"], failures: []),
                        .succeeded(prefix + "3 windows."))
    }

    @MainActor static func testExplorerCaptionPersistence() async throws {
        let caption = String(repeating: "coffee ", count: 20) + "\nSponsored by our roaster."
        let posts = try ["7180000000000000001", "7180000000000000002"].map { id in
            NichePost.catalogResult(try metricVideo(id, ["title": caption]), term: "coffee", window: .tiktok, scope: .anonymous).withRank(1)
        }
        try expect(posts.allSatisfy { !$0.displayTitle.contains("Sponsored") }, "Fixture disclosure is already in the row title")
        try await withCatalog { _, runner in
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            _ = try await CatalogClient.recordChecks(posts: [posts[0]], topic: "coffee", source: "external", session: .anonymous, now: now, runner: runner)
            _ = try await CatalogClient.syncWindow(term: "coffee", window: .tiktok, posts: [posts[1]], source: "local", session: .anonymous, now: now, runner: runner)
            let videos = try await CatalogClient.fetchLibrary(runner: runner).videos
            try expectEqual(videos.count, 2)
            try expect(videos.allSatisfy { $0.title == caption && $0.isConfirmedAd }, "Catalog lost caption evidence")
        }
    }

    @MainActor static func testStatSyncCommittedCounts() async throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let video = try metricVideo("abcdefghijk", ["platform": "youtube", "handle": "author"])
        for failAtFollowers in [false, true] {
            let calls = RecordingBox<String>()
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                switch args[0] {
                case "record-checks":
                    let json = failAtFollowers ? #"{"saved":1,"errors":[]}"# : #"{"saved":1,"errors":["export warning"]}"#
                    return Data(json.utf8)
                case "set-followers-batch":
                    return Data("1".utf8)
                case "library" where failAtFollowers:
                    if !(await calls.snapshot()).contains("set-followers-batch") { return Data("{}".utf8) }
                    fallthrough
                default:
                    throw URLError(.cannotDecodeContentData)
                }
            }, httpLoader: { request in
                let url = try require(request.url)
                let body = url.path.contains("@author") ? #"{"subscriberCountText":{"simpleText":"125 subscribers"}}"# : #"{"viewCount":"120"}"#
                return (Data(body.utf8), makeHTTPResponse(url: url))
            }, defaults: prefs)
            do {
                _ = try await store.enrichVideoStats(videos: [video], topic: "coffee")
                throw TestFailure(description: "Expected reload failure")
            } catch let issues as StatSyncIssues {
                try expectEqual(issues.videos, 1)
                try expectEqual(issues.followers, failAtFollowers ? 1 : 0)
                try expect(issues.issues.contains { $0.contains("Library reload") }, "Lost reload warning")
                try expectEqual(issues.issues.contains("export warning"), !failAtFollowers)
            }
            let expected = ["record-checks", "library"] + (failAtFollowers ? ["set-followers-batch", "library"] : [])
            try expectEqual(await calls.snapshot(), expected)
        }
    }
}

extension CatalogTests {
    static func testExplorerConnectionCommit() throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let original = FirecrawlConnectionDraft(defaults: prefs, environment: [:], readStoredKey: { nil })
        var draft = original
        draft.edits.backend = .cloud
        draft.edits.localURL = "http://localhost:4000"
        draft.edits.key = "fixture"
        try expectEqual(original.edits.backend, .local)
        do {
            try draft.save(defaults: prefs) { _ in throw URLError(.cannotWriteToFile) }
            throw TestFailure(description: "Failed key write committed preferences")
        } catch is URLError {}
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: [:]), original.edits.backend)
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), original.edits.localURL)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("fixture.key")
        defer { try? FileManager.default.removeItem(at: directory) }
        try draft.save(defaults: prefs) { try FirecrawlKeyStore.save($0, to: file) }
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: [:]), .cloud)
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), draft.edits.localURL)
        try FirecrawlKeyStore.save("replacement", to: file)
        try expectEqual(try String(contentsOf: file, encoding: .utf8), "replacement")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        try expectEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        try FirecrawlKeyStore.save("", to: file)
        try FirecrawlKeyStore.save("", to: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        do {
            try FirecrawlKeyStore.save("", to: file)
            throw TestFailure(description: "Unexpected directory cleared as a key")
        } catch is POSIXError {}
        try expect(FileManager.default.fileExists(atPath: file.path), "Clear removed a directory")
    }
}

extension CatalogTests {
    static func testFirecrawlOverrideEdits() throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        FirecrawlKeyStore.saveLocalURL("http://saved.invalid", defaults: prefs)
        let environment = ["FIRECRAWL_API_URL": " http://override.invalid ", "FIRECRAWL_API_KEY": "fixture"]
        var keyReads = 0
        var draft = FirecrawlConnectionDraft(defaults: prefs, environment: environment) {
            keyReads += 1
            return "stored"
        }
        try expectEqual(keyReads, 0)
        try draft.clearKey { _ in throw TestFailure(description: "Cleared environment-managed key") }
        try expectEqual(draft.edits.backend, .cloud)
        try expectEqual(draft.edits.localURL, "http://override.invalid")
        try expect(draft.usesEnvironmentURL && draft.usesEnvironmentKey, "Environment controls should be identified")
        try draft.save(defaults: prefs) { _ in throw TestFailure(description: "Wrote environment key") }
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), "http://saved.invalid")
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: [:]), .local)
        draft.edits.backend = .local
        try draft.save(defaults: prefs) { _ in throw TestFailure(description: "Wrote key for local backend") }
        try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: environment), .local)
        var editable = FirecrawlConnectionDraft(defaults: prefs, environment: ["FIRECRAWL_API_URL": "  "]) { nil }
        try expect(!editable.usesEnvironmentURL, "Blank override hid the editable URL")
        editable.edits.localURL = "  "
        try editable.save(defaults: prefs)
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), FirecrawlKeyStore.defaultLocalURL)
    }

    static func testFirecrawlCredentialEdits() throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        FirecrawlKeyStore.saveBackend(.cloud, defaults: prefs)
        var stored = "first"
        var draft = FirecrawlConnectionDraft(defaults: prefs, environment: [:]) { stored }
        stored = "rotated"
        draft.edits.localURL = "https://localhost:4000"
        try draft.save(defaults: prefs) { stored = $0 }
        try expectEqual(stored, "rotated")
        try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), draft.edits.localURL)
        do {
            try draft.clearKey { _ in throw URLError(.cannotWriteToFile) }
            throw TestFailure(description: "Clear lost its write failure")
        } catch is URLError {}
        try expect(draft.canClearKey, "Failed clear changed the key baseline")
        try draft.clearKey { stored = $0 }
        try expectEqual(stored, "")
        try expect(!draft.canClearKey, "Successful clear retained the previous baseline")
        try draft.save(defaults: prefs) { _ in throw TestFailure(description: "Save repeated the clear") }
        draft.edits.key = "first"
        try draft.save(defaults: prefs) { stored = $0 }
        try expectEqual(stored, "first")
    }

    static func testFirecrawlEndpointValidation() async throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        var draft = FirecrawlConnectionDraft(defaults: prefs, environment: [:]) { nil }
        draft.edits.backend = .cloud
        draft.edits.key = "edited"
        let calls = RecordingBox<URLRequest>()
        let record: HTTPDataLoader = { request in
            await calls.append(request)
            return (Data(), makeHTTPResponse(url: try require(request.url)))
        }
        for invalid in ["relative", "ftp://localhost", "http://", "http://localhost:65536", "http://localhost?q=x", "http://localhost/#x"] {
            draft.edits.localURL = invalid
            do {
                try draft.save(defaults: prefs) { _ in throw TestFailure(description: "Invalid URL reached the key writer") }
                throw TestFailure(description: "Persisted invalid URL")
            } catch FirecrawlError.apiError {}
            try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: [:]), .local)
            try expectEqual(FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]), FirecrawlKeyStore.defaultLocalURL)
            try expectEqual(await FirecrawlHealthChecker.checkLocal(baseURL: invalid, httpLoader: record), false)
            do {
                _ = try await FirecrawlLocalScraper.scrapePage(url: "https://www.tiktok.com", localBaseURL: invalid, httpLoader: record)
                throw TestFailure(description: "Scraper accepted invalid URL")
            } catch FirecrawlError.apiError {}
            do {
                _ = try await FirecrawlAlexandriaClient.searchTikTokNiche(query: "tea", sort: .views, limit: 1, backend: .local,
                    localBaseURL: invalid, apiKey: nil, httpLoader: record)
                throw TestFailure(description: "Alexandria accepted invalid URL")
            } catch FirecrawlError.apiError {}
        }
        try expectEqual(await calls.snapshot().count, 0)
        FirecrawlKeyStore.saveBackend(.cloud, defaults: prefs)
        FirecrawlKeyStore.saveLocalURL("relative", defaults: prefs)
        for env in [[:], ["FIRECRAWL_API_URL": "http://localhost/#x"]] {
            var existing = FirecrawlConnectionDraft(defaults: prefs, environment: env) { nil }
            existing.edits.backend = .local
            do {
                try existing.save(defaults: prefs)
                throw TestFailure(description: "Activated invalid existing URL")
            } catch FirecrawlError.apiError {}
            try expectEqual(FirecrawlKeyStore.loadBackend(defaults: prefs, environment: env), .cloud)
        }
        let base = " https://[::1]:4000/proxy%2Ftenant/// "
        let expected = "https://[::1]:4000/proxy%2Ftenant"
        let online = await FirecrawlHealthChecker.checkLocal(baseURL: base, httpLoader: record)
        try expect(online, "Valid service base was rejected")
        try expectEqual(await calls.snapshot().first?.url?.absoluteString, expected)
        let international = "https://bücher.example/代理"
        try expectEqual(try FirecrawlService.baseURL(international).absoluteString, "https://xn--bcher-kva.example/%E4%BB%A3%E7%90%86")
        let nonHTTP = await FirecrawlHealthChecker.checkLocal(baseURL: base) { request in
            (Data(), URLResponse(url: try require(request.url), mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        }
        try expect(!nonHTTP, "Non-HTTP response was reported online")
        try expectEqual(try FirecrawlService.baseURL(base).appending(path: "v2/scrape").absoluteString, expected + "/v2/scrape")
    }

    static func testFirecrawlRequestCredentials() async throws {
        let requests = RecordingBox<URLRequest>()
        let record: HTTPDataLoader = { request in
            await requests.append(request)
            let payload = #"{"data":{"markdown":"page","alexandria":[{"results":[]}]}}"#
            return (Data(payload.utf8), makeHTTPResponse(url: try require(request.url)))
        }
        let local = "http://localhost:4000/prefix/"
        for token in [" fixture-local ", "  "] {
            let env = ["FIRECRAWL_LOCAL_TOKEN": token]
            _ = try await FirecrawlLocalScraper.scrapePage(url: "https://www.tiktok.com/@fixture", localBaseURL: local,
                authHeader: "sessionid=fixture-session", environment: env, httpLoader: record)
            _ = try await FirecrawlAlexandriaClient.searchTikTokNiche(query: "tea", sort: .views, limit: 1, backend: .local,
                localBaseURL: local, apiKey: "fixture-cloud", environment: env, httpLoader: record)
        }
        _ = try await FirecrawlAlexandriaClient.searchTikTokNiche(query: "tea", sort: .views, limit: 1, backend: .cloud,
            localBaseURL: local, apiKey: "fixture-cloud", environment: ["FIRECRAWL_LOCAL_TOKEN": "fixture-local"], httpLoader: record)
        let sent = await requests.snapshot()
        try expectEqual(sent.map { $0.value(forHTTPHeaderField: "Authorization") },
                        ["Bearer fixture-local", "Bearer fixture-local", nil, nil, "Bearer fixture-cloud"])
        try expectEqual(sent.prefix(4).compactMap { $0.url?.absoluteString }, Array(repeating: local + "v2/scrape", count: 4))
        try expectEqual(sent.last?.url?.absoluteString, "https://api.firecrawl.dev/v2/scrape")
        let page = try require(sent.first)
        let body = try require(try JSONSerialization.jsonObject(with: require(page.httpBody)) as? [String: Any])
        try expectEqual(body["headers"] as? [String: String], ["Cookie": "sessionid=fixture-session"])
        try expectEqual(page.value(forHTTPHeaderField: "Cookie"), nil)
    }

    @MainActor static func testFirecrawlEndpointHealth() async throws {
        let suite = UUID().uuidString
        let prefs = try require(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let gate = AsyncGate()
        let calls = RecordingBox<String>()
        let store = CatalogStore(httpLoader: { request in
            let url = try require(request.url)
            await calls.append(url.absoluteString)
            if url.host == "second.invalid" {
                try await gate.holdFirstCall()
                throw URLError(.cannotConnectToHost)
            }
            return (Data(), makeHTTPResponse(url: url))
        }, defaults: prefs)
        var draft = FirecrawlConnectionDraft(defaults: prefs, environment: [:]) { nil }
        draft.edits.localURL = "http://first.invalid"
        try draft.save(defaults: prefs)
        await store.checkFirecrawlHealth(baseURL: FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:])).value
        try expectEqual(store.localFirecrawlOnline, true)
        draft.edits.localURL = "http://second.invalid"
        try draft.save(defaults: prefs)
        let replacement = store.checkFirecrawlHealth(baseURL: FirecrawlKeyStore.loadLocalURL(defaults: prefs, environment: [:]))
        await gate.waitUntilStarted()
        let pending = store.localFirecrawlOnline
        await gate.releaseAll()
        await replacement.value
        try expectEqual(pending, nil)
        try expectEqual(store.localFirecrawlOnline, false)
        try expectEqual(await calls.snapshot(), ["http://first.invalid", "http://second.invalid"])
    }

    @MainActor static func testFirecrawlActionFallback() async throws {
        let target = "https://www.tiktok.com/@fixture"
        let service = "http://localhost:4000"
        for (status, error, retry) in [(401, "Access denied", false), (429, "Rate limited", false),
                                       (400, "Invalid page URL", false), (422, "Unsupported actions", true),
                                       (500, "Action execution failed", false), (500, "Actions not supported", true)] {
            let actions = RecordingBox<Bool>()
            do {
                let page = try await FirecrawlLocalScraper.scrapePage(url: target, localBaseURL: service, scrollPasses: 1, environment: [:]) { request in
                    let body = try require(try JSONSerialization.jsonObject(with: require(request.httpBody)) as? [String: Any])
                    let hasActions = body["actions"] != nil
                    await actions.append(hasActions)
                    let data = hasActions ? try JSONSerialization.data(withJSONObject: ["error": error]) : Data(#"{"data":{"markdown":"fallback"}}"#.utf8)
                    return (data, makeHTTPResponse(url: try require(request.url), status: hasActions ? status : 200))
                }
                try expect(retry && page.markdown == "fallback", "Unexpected fallback success for HTTP \(status)")
            } catch FirecrawlError.apiError(let message) {
                try expect(!retry && message == error, "Lost the original failure for HTTP \(status)")
            }
            try expectEqual(await actions.snapshot(), retry ? [true, false] : [true])
        }

        let attempts = RecordingBox<Bool>()
        let recovered = try await FirecrawlLocalScraper.scrapePage(url: target, localBaseURL: service, scrollPasses: 1, environment: [:]) { request in
            let body = try require(try JSONSerialization.jsonObject(with: require(request.httpBody)) as? [String: Any])
            let hasActions = body["actions"] != nil
            await attempts.append(hasActions)
            let payload = hasActions ? #"{"error":"Invalid request","details":[{"path":["actions",0]}]}"# : #"{"data":{"markdown":"plain"}}"#
            return (Data(payload.utf8), makeHTTPResponse(url: try require(request.url), status: hasActions ? 400 : 200))
        }
        try expectEqual(recovered.markdown, "plain")
        try expectEqual(await attempts.snapshot(), [true, false])

        let calls = RecordingBox<URLRequest>()
        let cancelled = Task {
            try await FirecrawlLocalScraper.scrapePage(url: target, localBaseURL: service, scrollPasses: 1, environment: [:]) { request in
                await calls.append(request)
                withUnsafeCurrentTask { $0?.cancel() }
                return (Data(#"{"error":"Unsupported actions"}"#.utf8), makeHTTPResponse(url: try require(request.url), status: 400))
            }
        }
        do {
            _ = try await cancelled.value
            throw TestFailure(description: "Cancelled response completed as a success")
        } catch is CancellationError {}
        try expectEqual(await calls.snapshot().count, 1)
        let beforeSend = Task { @MainActor in
            try await FirecrawlLocalScraper.scrapePage(url: target, localBaseURL: service, environment: [:]) { request in
                await calls.append(request)
                throw TestFailure(description: "Cancelled scrape issued a request")
            }
        }
        beforeSend.cancel()
        do {
            _ = try await beforeSend.value
            throw TestFailure(description: "Pre-cancelled scrape completed")
        } catch is CancellationError {}
        try expectEqual(await calls.snapshot().count, 1)
    }
}

extension CatalogTests {
    /// Feed the real search client one provider reply at a fixed observation time.
    private static func alexandriaReply(_ body: [String: Any], status: Int = 200) async throws -> NicheSearchResponse {
        let bytes = try JSONSerialization.data(withJSONObject: body)
        return try await FirecrawlAlexandriaClient.searchTikTokNiche(
            query: " tea ", sort: .views, limit: 20, backend: .local,
            localBaseURL: "http://localhost:3002", apiKey: nil, environment: [:],
            now: { Date(timeIntervalSince1970: 1_700_000_000) }
        ) { request in
            (bytes, makeHTTPResponse(url: try require(request.url), status: status))
        }
    }

    static func testAlexandriaEnvelopeFailures() async throws {
        let hit = ["results": [["postId": "42"]]]
        let errors: [([String: Any], Int, String)] = [
            (["success": false, "message": "Search failed", "data": ["alexandria": [hit]]], 200, "Search failed"),
            (["data": ["error": ["message": "Service failed"], "alexandria": [hit]]], 200, "Service failed"),
            (["alexandria": [["error": ["code": "ProviderError"], "results": []]]], 200, "ProviderError"),
            (["alexandria": [["data": ["data": ["error": "Nested failure", "results": []]]]]], 200, "Nested failure"),
            (["error": ["message": "Rate limited"]], 429, "Rate limited"),
        ]
        for (body, status, expected) in errors {
            do {
                _ = try await alexandriaReply(body, status: status)
                throw TestFailure(description: "Failed provider search published results")
            } catch FirecrawlError.apiError(let message) { try expectEqual(message, expected) }
        }
        let terms: [String: Any] = ["code": "THIRD_PARTY_DATA_TERMS_REQUIRED", "requiresAction": ["url": "https://firecrawl.dev/terms"]]
        do {
            _ = try await alexandriaReply(["alexandria": [["data": ["error": terms]]]])
            throw TestFailure(description: "Lost nested terms requirement")
        } catch FirecrawlError.termsRequired(let url, _) { try expectEqual(url?.absoluteString, "https://firecrawl.dev/terms") }
    }

    static func testAlexandriaResultLists() async throws {
        let unusable: [[String: Any]] = [[:], ["results": NSNull()], ["results": "none"], ["results": [[:], 12]]]
        for item in unusable {
            do {
                _ = try await alexandriaReply(["alexandria": [item]])
                throw TestFailure(description: "Malformed results published an empty search")
            } catch FirecrawlError.invalidResponse {}
        }
        let rows: [Any] = [["postId": "4", "caption": "first"], 17, ["postId": "4", "caption": "duplicate"], ["postId": "3"]]
        let populated = try await alexandriaReply(["data": ["alexandria": [["data": ["data": ["results": rows]]]]]])
        try expectEqual(populated.query, "tea")
        try expectEqual(populated.posts.map(\.postId), ["4", "3"])
        try expectEqual(populated.posts.map(\.rank), [1, 2])
        try expectEqual(populated.posts.first?.caption, "first")
        let clearError = try await alexandriaReply(["error": false, "alexandria": [["results": []]]])
        try expectEqual(clearError.posts.count, 0)
        let empty: [String: Any] = ["results": [], "success": true, "error": NSNull()]
        for item in [empty, ["data": empty], ["data": ["data": empty]]] {
            try expectEqual(try await alexandriaReply(["alexandria": [item]]).posts.count, 0)
        }
    }

    static func testAlexandriaPostIDs() async throws {
        let rows: [[String: Any]] = [
            ["platformId": true, "caption": "invalid"],
            ["platformId": true, "postId": "002"],
            ["platformId": " ", "videoId": 3],
            ["platformId": "unknown", "awemeId": "4"],
            ["id": 1, "caption": "real"]
        ]
        let result = try await alexandriaReply(["alexandria": [["results": rows]]])
        try expectEqual(result.posts.map(\.postId), ["002", "3", "4", "1"])
        try expectEqual(result.posts.last?.caption, "real")
    }

    static func testAlexandriaPublicationDates() async throws {
        let fields: [[String: Any]] = [
            ["publishedAt": true], ["publishedAt": "Infinity"], ["createdAt": "1e200"],
            ["publishedAt": "2024-01-01T00:00:00Z", "postedAt": 1_600_000_000],
            ["publishedAt": 1_600_000_000_125], ["createTime": "2020-09-13T12:26:40Z"],
            ["publishedAt": 1_700_000_000], ["publishedAt": 1_700_000_001]
        ]
        let rows = fields.enumerated().map { index, field in field.merging(["id": index + 1]) { old, _ in old } }
        let result = try await alexandriaReply(["alexandria": [["results": rows]]])
        try expectEqual(result.fetchedAt.timeIntervalSince1970, 1_700_000_000)
        try expectEqual(result.posts.map { $0.publishedAt?.timeIntervalSince1970 },
                        [nil, nil, nil, 1_600_000_000, 1_600_000_000.125, 1_600_000_000, 1_700_000_000, nil])
    }

    static func testAlexandriaPostDestinations() async throws {
        let foreign = "https://www.tiktok.com/@other/video/77"
        let matching = "https://www.tiktok.com/@alice/video/42?lang=en"
        let share = "https://vm.tiktok.com/fixture/"
        let rows: [[String: Any]] = [
            ["postId": "42", "postUrl": foreign, "url": matching],
            ["postId": "43", "postUrl": foreign],
            ["url": "https://www.tiktok.com/@artist/photo/44"],
            ["postId": "45", "shareUrl": share],
            ["url": "https://example.org/@other/video/99"]
        ]
        let posts = try await alexandriaReply(["alexandria": [["results": rows]]]).posts
        try expectEqual(posts.map(\.postId), ["42", "43", "44", "45"])
        try expectEqual(posts.map { $0.handle.rawValue }, ["alice", "unknown", "artist", "unknown"])
        try expectEqual(posts.map(\.postUrl), [matching, "https://www.tiktok.com/@unknown/video/43", "https://www.tiktok.com/@artist/photo/44", share])
    }

    static func testAlexandriaResultPlatform() async throws {
        let response = try await alexandriaReply(["alexandria": [["results": [["postId": "42"]]]]])
        for catalog in Platform.allCases {
            let external = NicheSourceMode.alexandria.resultPlatform(catalogPlatform: catalog)
            try expectEqual(external, .tiktok)
            try expectEqual(response.forPlatform(external, source: .alexandria, indexed: nil).posts.map(\.postId), ["42"])
            try expectEqual(NicheSourceMode.ownDB.resultPlatform(catalogPlatform: catalog), catalog)
        }
    }

    static func testAlexandriaIndexTotals() async throws {
        let direct: [String: Any] = ["results": [], "metadata": ["pagination": ["totalCount": 91]]]
        let outer = ["pagination": ["totalCount": 12]]
        let fixtures: [([String: Any], Int?)] = [
            (direct, 91), (["data": ["data": direct, "metadata": outer]], 91),
            (["data": ["results": []], "metadata": outer], 12), (["results": []], nil)
        ]
        for (item, expected) in fixtures {
            try expectEqual(try await alexandriaReply(["alexandria": [item]]).totalIndexed, expected)
        }
    }
}

extension CatalogTests {
    static func testAlexandriaTextEvidence() async throws {
        let disclosure = "Coffee tools\nPaid partnership #ad"
        let rows: [[String: Any]] = [
            ["id": "42", "handle": "@", "author": [:], "profile": ["uniqueId": "Alice"],
             "caption": "  ", "desc": disclosure, "thumbnailUrl": "", "coverUrl": "https://example.org/42.jpg"],
            ["id": "43", "handle": "@Bob", "author": ["handle": "Alice"], "caption": "Primary", "desc": disclosure]
        ]
        let posts = try await alexandriaReply(["alexandria": [["results": rows]]]).posts
        try expectEqual(posts.map { $0.handle.rawValue }, ["alice", "bob"])
        try expectEqual(posts.map(\.caption), [disclosure, "Primary"])
        try expectEqual(posts.map(\.isConfirmedAd), [true, false])
        try expectEqual(posts.first?.thumbnailUrl, "https://example.org/42.jpg")
    }
}

extension CatalogTests {
    static func testStructuredSearchHashtags() async throws {
        let rows: [[String: Any]] = [
            ["id": "1", "caption": "#caption", "hashtags": ["#CAFÉ", ["name": " ", "title": "#Tea"], NSNull(), "tea"] as [Any]],
            ["id": "2", "caption": "#cold_brew #茶", "hashtags": ["##", "bad tag", "bad#tag"]],
            ["id": "3", "caption": "#other", "hashtags": [["name": "#first", "title": "second"]]]
        ]
        let result = try await alexandriaReply(["alexandria": [["results": rows]]])
        try expectEqual(result.posts.map(\.hashtags), [["café", "tea"], ["cold_brew", "茶"], ["first"]])
    }

    static func testOrganicHashtagCounts() throws {
        let videos = try [
            metricVideo("a", ["hashtags": [" Tea ", "#TEA", "chai", "FYP", "cold_brew", "bad tag"]]),
            metricVideo("b", ["hashtags": ["#Chai", "mint", "tea", "#COLD_BREW"]]),
            metricVideo("c", ["hashtags": ["brand", "tea"], "adOverride": true]),
        ]
        let now = Date(timeIntervalSince1970: 1000)
        let posts = videos.map { NichePost.catalogResult($0, term: "cold_brew", window: .tiktok, scope: .anonymous) }
        let response = NicheSearchResponse(query: "#Cold_Brew", posts: posts, totalIndexed: nil, fetchedAt: now)
        let dashboard = DashboardVideoSelection(term: "#Cold_Brew", window: .tiktok, sort: .windowRank, recency: .allTime, favoritesOnly: false)
        for counts in [response.organicRelatedHashtags, dashboard.organicHashtags(in: videos)] {
            try expectEqual(counts.map(\.tag), ["chai", "tea", "mint"])
            try expectEqual(counts.map(\.count), [2, 2, 1])
        }
        let filtered = NicheResultList(response: response, scope: .organic, creator: nil, tag: "#TEA", outliersOnly: false,
                                       sort: .apiOrder, library: Library(videos: videos), now: now)
        try expectEqual(filtered.visible.map(\.postId), ["a", "b"])
        try expectEqual(NicheAnalyzer.synthesisPayload(response, scope: .organic).posts.first?.hashtags, ["tea", "chai", "fyp", "cold_brew"])
        let many = (0..<15).map { String(format: "tag%02d", $0) }
        let bounded = ContentClassifier.organicTagCounts(in: [Array(many.reversed()) + ["ColdBrew"]], query: "Cold Brew")
        try expectEqual(bounded.map(\.tag), Array(many.prefix(12)))
    }

    static func testStructuredHashtagDisclosures() throws {
        let videos = try [
            metricVideo("a", ["hashtags": [" #AD ", "promoted"]]),
            metricVideo("b", ["hashtags": ["#Sponsored", "#Garden"], "adOverride": false]),
            metricVideo("c", ["hashtags": ["advice"]])
        ]
        let posts = videos.map { NichePost.catalogResult($0, term: "tea", window: .tiktok, scope: .anonymous) }
        try expectEqual(videos.map(\.isConfirmedAd), [true, true, false])
        try expectEqual(posts.map(\.isLikelyAd), [true, false, false])
        let response = NicheSearchResponse(query: "tea", posts: posts, totalIndexed: nil, fetchedAt: Date())
        try expectEqual(response.organicRelatedHashtags.map(\.tag), ["advice", "garden"])
    }

    static func testRelatedSearchEvidence() async throws {
        let rows: [[String: Any]] = [
            ["id": "1", "caption": "Try loose leaf tea with honey #coldbrew"],
            ["id": "2", "caption": "Buy TurboKettle now #ad"]
        ]
        let response = try await alexandriaReply(["alexandria": [["results": rows]]])
        let all = NicheAnalyzer.synthesisPayload(response, scope: .all)
        let fallback = NicheAnalyzer.deterministicFallback(response, scope: .all).relatedNiches
        let proposals = ["TurboKettle", "honey kettle", "#AD", "tea", "Loose  leaf", "loose LEAF", "cold brew", "honey tea"]
        try expectEqual(NicheAnalyzer.relatedSearches(proposals, in: all, fallback: fallback), ["Loose leaf", "cold brew", "honey tea"])
        try expectEqual(NicheAnalyzer.relatedSearches(["TurboKettle"], in: all, fallback: fallback), ["coldbrew"])
        let paidFocus = NicheAnalyzer.synthesisPayload(response, scope: .sponsored)
        try expectEqual(NicheAnalyzer.relatedSearches(proposals, in: paidFocus, fallback: fallback), ["cold brew"])
        let onlyAds = try await alexandriaReply(["alexandria": [["results": [rows[1]]]]])
        try expectEqual(NicheAnalyzer.relatedSearches(proposals, in: NicheAnalyzer.synthesisPayload(onlyAds, scope: .all),
            fallback: NicheAnalyzer.deterministicFallback(onlyAds, scope: .all).relatedNiches), [])
        try expectEqual(NicheAnalyzer.relatedSearches(["leaf", "loose", "honey", "tea leaf", "honey tea", "loose leaf"],
            in: all, fallback: fallback), ["leaf", "loose", "honey", "tea leaf", "honey tea"])
    }

    @MainActor static func testOrganicHashtagSelection() async throws {
        let rows = [["id": "1", "caption": "#chai"], ["id": "2", "caption": "#chai #ad"]]
        let response = try await alexandriaReply(["alexandria": [["results": rows]]])
        try expectEqual(response.organicRelatedHashtags.first?.count, 1)
        for initial in [NicheContentFilter.all, .sponsored, .organic] {
            let coordinator = NicheExplorerCoordinator()
            var scope = initial
            if initial == .all { coordinator.activeHashtag = "chai" }
            coordinator.toggleOrganicHashtag("chai", scope: &scope)
            try expectEqual(scope, .organic)
            try expectEqual(coordinator.activeHashtag, "chai")
            let list = NicheResultList(response: response, scope: scope, creator: nil, tag: coordinator.activeHashtag,
                                       outliersOnly: false, sort: .apiOrder, library: Library(), now: response.fetchedAt)
            try expectEqual(list.visible.map(\.postId), ["1"])
            coordinator.toggleOrganicHashtag("chai", scope: &scope)
            try expectEqual(coordinator.activeHashtag, nil)
        }
    }

    static func testStructuredShortMarkers() throws {
        for marker in ["shorts", " #Shorts ", "#SHORT"] {
            let video = try metricVideo("clip", ["platform": "youtube", "hashtags": [marker]])
            try expectEqual(video.rankingWindow, .youtubeShorts)
        }
        let long = try metricVideo("clip", ["platform": "youtube", "hashtags": ["#Shorts"], "creativeFormat": "YouTube Long-Form"])
        try expectEqual(long.rankingWindow, .youtubeLong)
        try expectEqual(try metricVideo("clip", ["hashtags": ["#Shorts"]]).isYouTubeShort, false)
    }

    static func testLocalHashtagEvidence() throws {
        let id = "12345678901"
        func parse(_ observations: [[Any]]) throws -> [String] {
            let rows: [[String: Any]] = observations.map { ["id": id, "desc": "#Caption", "textExtra": $0] }
            let data = try JSONSerialization.data(withJSONObject: ["itemList": rows])
            let html = "<script type=\"application/json\">" + String(decoding: data, as: UTF8.self) + "</script>"
            return FirecrawlLocalScraper.parseTikTokVideoStats(html: html, expectedID: id).hashtags
        }
        let caption = "Offer #ad\u{200D}🙂 and \u{0600}#Tea"
        try expectEqual(ContentClassifier.isConfirmedAd(title: caption, hashtags: []), true)
        let fallback = FirecrawlLocalScraper.parseTikTokVideoStats(html: "\"desc\":\"" + caption + "\"")
        try expectEqual(fallback.hashtags, ["ad", "tea"])
        let mixed: [Any] = [42, ["hashtagName": "bad#\u{301}tag"], ["hashtagName": " #Tea "]]
        let invalid: [Any] = [["hashtagName": "#"]]
        try expectEqual(try parse([mixed]), ["caption", "tea"])
        try expectEqual(try parse([invalid, mixed]), ["caption", "tea"])
        try expectEqual(try parse([mixed, []]), ["caption"])
        try expectEqual(try parse([mixed, [["hashtagName": "coffee"]]]), ["caption"])
        let composed = [["hashtagName": "Café"]]
        let decomposed = [["hashtagName": "Cafe\u{301}"]]
        for rows in [[composed, decomposed], [decomposed, composed]] {
            try expectEqual(try parse(rows).map { Array($0.utf8) }, ["café", "caption"].map { Array($0.utf8) })
        }
    }
}

extension CatalogTests {
    @MainActor static func testAnalysisSurvivesThumbnailReload() async throws {
        func response(thumbnail: String, likes: Int) throws -> NicheSearchResponse {
            let video = try metricVideo("clip", ["thumbnailUrl": thumbnail, "likes": likes, "views": 100])
            let post = NichePost.catalogResult(video, term: "tea", window: .tiktok, scope: .anonymous)
            return NicheSearchResponse(query: "tea", posts: [post], totalIndexed: 1, fetchedAt: Date())
        }
        let original = try response(thumbnail: "old.jpg", likes: 2)
        let reload = NicheAnalysisInput(try response(thumbnail: "new.jpg", likes: 2), scope: .all)
        let changed = NicheAnalysisInput(try response(thumbnail: "new.jpg", likes: 3), scope: .all)
        let coordinator = NicheExplorerCoordinator()
        let gate = AsyncGate()
        let pending = coordinator.runAnalysis(original, scope: .all) { rows, scope in
            _ = try? await gate.signalStartedAndWait()
            return NicheAnalyzer.deterministicFallback(rows, scope: scope)
        }
        await gate.waitUntilStarted()
        coordinator.invalidateAnalysis(unless: reload)
        let stillRunning = coordinator.analysisState(for: reload).isAnalyzing
        await gate.releaseAll()
        await pending.value
        try expect(stillRunning, "Thumbnail refresh cancelled analysis")
        coordinator.invalidateAnalysis(unless: reload)
        try expect(coordinator.analysisState(for: reload).insights != nil, "Thumbnail refresh hid matching insights")
        coordinator.invalidateAnalysis(unless: changed)
        try expect(coordinator.analysisState.insights == nil, "Changed likes retained old analysis")
    }

    static func testSynthesisUsesPairedCounts() async throws {
        let video = try metricVideo("clip", ["views": 100, "likes": 2,
            "latestTotals": ["views": ["value": 400, "checkedAt": 1200], "shares": ["value": 7, "checkedAt": 900]]])
        let post = NichePost.catalogResult(video, term: "tea", window: .tiktok, scope: .anonymous)
        try expectEqual(post.views, 400)
        let local = NicheSearchResponse(query: "tea", posts: [post], totalIndexed: 1, fetchedAt: Date())
        let remote = try await alexandriaReply(["alexandria": [["results": [["id": "1", "views": 100, "likes": 2]]]]])
        for response in [local, remote] {
            let sample = try require(NicheAnalyzer.synthesisPayload(response, scope: .all).posts.first)
            try expectEqual(sample.views, 100)
            try expectEqual(sample.likes, 2)
            try expectEqual(sample.likeRatePercent, 2)
            try expectEqual(sample.shares, nil)
        }
    }

    @MainActor static func testFailedSearchRefreshRetainsAnalysis() async throws {
        let initial = try await alexandriaReply(["alexandria": [["results": [["id": "1", "caption": "First"]]]]])
        let updated = try await alexandriaReply(["alexandria": [["results": [["id": "1", "caption": "Updated"]]]]])
        let coordinator = NicheExplorerCoordinator()
        let input = NicheAnalysisInput(initial, scope: .all)
        await coordinator.runAnalysis(initial, scope: .all, analyzer: NicheAnalyzer.deterministicFallback).value
        var received = 0
        let failed = try require(coordinator.refreshSearch { throw URLError(.timedOut) } receive: { _ in received += 1 })
        await failed.value
        guard case .failed = coordinator.status else { throw TestFailure(description: "Expected refresh failure") }
        try expectEqual(received, 0)
        try expect(coordinator.analysisState(for: input).insights != nil, "Failed refresh erased the visible overview")
        let success = try require(coordinator.refreshSearch { updated } receive: { result in
            received += 1
            coordinator.invalidateAnalysis(unless: NicheAnalysisInput(result, scope: .all))
        })
        await success.value
        try expectEqual(received, 1)
        try expect(coordinator.analysisState.insights == nil, "Updated caption retained the old overview")
        await coordinator.runAnalysis(updated, scope: .all, analyzer: NicheAnalyzer.deterministicFallback).value
        coordinator.queryChanged(to: "coffee", source: .alexandria, prepare: {}, start: {})
        try expect(coordinator.analysisState.insights == nil, "Changing the query retained the previous overview")
    }

    @MainActor static func testAnalysisUsesDisplayedCreator() async throws {
        func result(_ handle: String) throws -> NicheSearchResponse {
            let video = try metricVideo("clip", ["handle": handle])
            let post = NichePost.catalogResult(video, term: "tea", window: .tiktok, scope: .anonymous)
            return NicheSearchResponse(query: "tea", posts: [post], totalIndexed: 1, fetchedAt: Date())
        }
        let original = try result("TeaLab")
        let corrected = try result("TEALAB")
        let coordinator = NicheExplorerCoordinator()
        await coordinator.runAnalysis(original, scope: .all, analyzer: NicheAnalyzer.deterministicFallback).value
        let input = NicheAnalysisInput(corrected, scope: .all)
        coordinator.invalidateAnalysis(unless: input)
        try expect(coordinator.analysisState.insights == nil, "Analysis retained an obsolete creator spelling")
        try expectEqual(NicheAnalyzer.synthesisPayload(corrected, scope: .all).posts.first?.creator, "@TEALAB")
    }
}

extension CatalogTests {
    private static func promptReferences(_ brief: CreativeBrief) throws -> [[String: Any]] {
        let prompt = try CreativeBriefGenerator.modelPrompt(for: brief)
        let object = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        return try require(object?["references"] as? [[String: Any]])
    }

    static func testBriefCountEvidence() throws {
        let videos = try [metricVideo("a", ["likes": 0]), metricVideo("b", ["views": 0]), metricVideo("c", ["views": 12, "likes": 3])]
        let refs = videos.map { BriefReferenceItem(video: $0, outlierNote: nil) }
        let rows = try promptReferences(CreativeBriefGenerator.instantBrief(topic: "coffee", platform: "TikTok", items: refs))
        try expectEqual(rows.count, 3)
        try expect(rows[0]["views"] is NSNull && rows[1]["likes"] is NSNull, "Missing counts became measurements")
        try expectEqual(rows[0]["likes"] as? Int, 0)
        try expectEqual(rows[1]["views"] as? Int, 0)
        try expectEqual(rows[2]["views"] as? Int, 12)
        try expectEqual(rows[2]["likes"] as? Int, 3)
    }

    static func testMixedBriefPrompt() throws {
        for firstIsShort in [true, false] {
            let refs = try (0..<10).map { index in
                let short = index < 8 ? firstIsShort : !firstIsShort
                let video = try metricVideo("v\(index)", ["platform": "youtube", "title": short ? "Tea #shorts" : "Tea guide"])
                return BriefReferenceItem(video: video, outlierNote: nil)
            }
            let brief = CreativeBriefGenerator.instantBrief(topic: "tea", platform: "YouTube", format: .mixed, items: refs)
            let rows = try promptReferences(brief)
            try expectEqual(rows.compactMap { $0["creator"] as? String }, ["@v0", "@v1", "@v2", "@v3", "@v4", "@v5", "@v6", "@v8"])
            try expectEqual(Set(rows.compactMap { $0["rankingWindow"] as? String }), [RankingWindow.youtubeShorts.rawValue, RankingWindow.youtubeLong.rawValue])
            try expectEqual(brief.references.map(\.id), refs.map(\.id))
            try expect(brief.markdown.contains("@v9"), "Sampling removed a selected reference from export")
            let interleaved = [refs[8]] + refs.prefix(8)
            let balanced = CreativeBriefGenerator.instantBrief(topic: "tea", platform: "YouTube", format: .mixed, items: interleaved)
            try expectEqual(try promptReferences(balanced).compactMap { $0["creator"] as? String }, interleaved.prefix(8).map { "@" + $0.handle })
        }
    }

    static func testBriefAnnotations() throws {
        let analysis = CreativeDeconstruction(hookType: "Demo", hookSummary: "Intro", creativeFormat: "Tutorial", marketingAngle: "tea",
            appRevealTiming: "start", cta: "Join", onScreenHookText: [], transcriptExcerpt: "", generatedByModel: false)
        let encoded = String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
        for manual in [false, true] {
            let video = try metricVideo("clip", ["platform": "youtube", "title": "Tea", "deconstructionJson": encoded,
                "hookType": manual ? "POV" : " ", "ctaText": manual ? "Subscribe" : ""])
            let post = NichePost.catalogResult(video, term: "tea", window: .youtubeShorts, scope: .anonymous)
            let explorer = BriefReferenceItem(post: post, catalog: video, outlierNote: nil)
            let dashboard = BriefReferenceItem(video: video, outlierNote: nil)
            for ref in [explorer, dashboard] {
                try expectEqual(ref.hookType, manual ? "POV" : "Demo")
                try expectEqual(ref.cta, manual ? "Subscribe" : "Join")
                try expectEqual(ref.creativeFormat, "Tutorial")
            }
            try expectEqual(explorer.rankingWindow, .youtubeShorts)
            let external = BriefReferenceItem(post: post, catalog: nil, outlierNote: nil)
            try expectEqual(external.id, post.postKey.description)
            try expectEqual(external.hookType, nil)
        }
    }

    static func testBriefFormatInference() throws {
        let long = BriefReferenceItem(video: try metricVideo("long", ["platform": "youtube"]), outlierNote: nil)
        let short = BriefReferenceItem(video: try metricVideo("short", ["platform": "youtube", "title": "#shorts"]), outlierNote: nil)
        let tiktok = BriefReferenceItem(video: try metricVideo("clip", [:]), outlierNote: nil)
        let cases: [([BriefReferenceItem], BriefFormat)] = [([long], .longForm), ([short], .shortForm), ([tiktok], .shortForm),
            ([long, short], .mixed), ([short, long], .mixed), ([], .shortForm)]
        for (refs, expected) in cases {
            let brief = CreativeBriefGenerator.instantBrief(topic: "tea", platform: refs.first?.platformLabel ?? "YouTube", items: refs)
            try expectEqual(brief.format, expected)
            try expect(brief.markdown.contains("**Format:** " + expected.rawValue), "Exported outline has the wrong format")
        }
        try expectEqual(CreativeBriefGenerator.instantBrief(topic: "tea", platform: "YouTube", format: .shortForm, items: [long]).format, .shortForm)
    }

    static func testVisibleBriefCandidates() throws {
        let video = try metricVideo("tea", ["platform": "youtube", "hashtags": ["leaf"]])
        let post = NichePost.catalogResult(video, term: "tea", window: .youtubeLong, scope: .anonymous)
        let response = NicheSearchResponse(query: "tea", posts: [post], totalIndexed: 1, fetchedAt: Date())
        for tag in ["missing", "leaf"] {
            let list = NicheResultList(response: response, scope: .all, creator: nil, tag: tag, outliersOnly: false,
                                       sort: .apiOrder, library: Library(videos: [video]), now: response.fetchedAt)
            try expectEqual(list.canGenerateBrief, tag == "leaf")
            for selected: Set<PostKey> in [[], [post.id]] {
                try expectEqual(list.briefPosts(selectedIDs: selected, platform: .youtube, format: .mixed).map(\.id),
                                tag == "leaf" ? [post.id] : [])
            }
        }
    }

    static func testMissingBriefCTA() throws {
        let absent = try metricVideo("a", ["ctaText": " None detected "])
        let real = try metricVideo("b", ["ctaText": "Join the workshop"])
        let refs = [absent, real].map { BriefReferenceItem(video: $0, outlierNote: nil) }
        let brief = CreativeBriefGenerator.instantBrief(topic: "tea", platform: "TikTok", items: refs)
        try expect(brief.ctaOptions.first?.contains("Join the workshop") == true, "Missing CTA masked an observed CTA")
        try expect(!brief.markdown.localizedCaseInsensitiveContains("None detected"), "Missing CTA quoted in exported copy")
        try expectEqual(try promptReferences(brief).compactMap { $0["cta"] as? String }, ["", "Join the workshop"])
    }
}

extension CatalogTests {
    private static func youtubeBriefPost(_ id: String, _ windows: [RankingWindow], comment: String? = nil,
                                         favorite: Bool = true) throws -> Video {
        let memberships = windows.map { window in
            rankMembership("coffee").merging(["window": window.rawValue, "currentRank": 1]) { _, new in new }
        }
        var fields: [String: Any] = ["platform": "youtube", "topic": "coffee", "views": 100,
                                     "favorite": favorite, "windowMemberships": memberships]
        if let comment {
            fields["savedComments"] = [["commentId": id, "text": comment, "scrapedAt": 1000]]
        }
        return try metricVideo(id, fields)
    }

    private static func youtubeBriefCandidates(_ rows: [Video], tab: RankingWindow? = nil,
                                               keywords: [CustomOpportunityKeyword] = []) -> DashboardBriefCandidates {
        let selection = DashboardVideoSelection(term: "coffee", window: tab, sort: .windowRank,
                                               recency: .allTime, favoritesOnly: true)
        let topic = DashboardTopic(selection: selection, library: Library(videos: rows, opportunityKeywords: keywords),
                                   scope: .anonymous, now: Date(timeIntervalSince1970: 2000))
        return DashboardBriefCandidates(topic: topic)
    }

    static func testOverlappingBriefReferences() throws {
        let shared = try (1...3).map { try youtubeBriefPost("a\($0)", [.youtubeLong, .youtubeShorts]) }
        let long = try (1...3).map { try youtubeBriefPost("b\($0)", [.youtubeLong]) }
        let scarce = try require(youtubeBriefCandidates([shared[0], long[0]]).brief(format: .mixed))
        try expectEqual(scarce.references.map(\.id), ["youtube:b1", "youtube:a1"])
        try expectEqual(scarce.references.map(\.rankingWindow), [.youtubeLong, .youtubeShorts])
        try expectEqual(scarce.format, .mixed)

        for rows in [shared + long, Array((shared + long).reversed())] {
            let full = try require(youtubeBriefCandidates(rows).brief(format: .mixed))
            try expectEqual(full.references.map(\.id), (long + shared).map(\.postKey.description))
            try expectEqual(full.references.map(\.rankingWindow),
                            [.youtubeLong, .youtubeLong, .youtubeLong, .youtubeShorts, .youtubeShorts, .youtubeShorts])
        }
        let singleton = try require(youtubeBriefCandidates([shared[0]]).brief(format: .mixed))
        try expectEqual(singleton.format, .longForm)
        try expectEqual(singleton.references.map(\.id), ["youtube:a1"])
    }

    static func testMixedBriefAllocationBounds() throws {
        let long = try (0..<6).map { try youtubeBriefPost("long\($0)", [.youtubeLong]) }
        let shorts = try (0..<6).map { try youtubeBriefPost("short\($0)", [.youtubeShorts]) }
        let shared = try (0..<6).map { try youtubeBriefPost("both\($0)", [.youtubeLong, .youtubeShorts]) }
        for longOnly in 0...6 {
            for shortsOnly in 0...(6 - longOnly) {
                for overlap in 0...(6 - longOnly - shortsOnly) {
                    let rows = Array(long.prefix(longOnly) + shorts.prefix(shortsOnly) + shared.prefix(overlap))
                    let refs = youtubeBriefCandidates(rows).brief(format: .mixed)?.references ?? []
                    let longRefs = refs.filter { $0.rankingWindow == .youtubeLong }
                    let shortRefs = refs.filter { $0.rankingWindow == .youtubeShorts }
                    // Enumerate every split of the shared identities between the two windows.
                    let feasible = (0...overlap).map { assignedLong in
                        let longCount = min(3, longOnly + assignedLong)
                        let shortCount = min(3, shortsOnly + overlap - assignedLong)
                        return (total: longCount + shortCount, windows: [longCount, shortCount].filter { $0 > 0 }.count,
                                long: longCount)
                    }
                    let best = try require(feasible.max(by: <))
                    let description = "long-only \(longOnly), Shorts-only \(shortsOnly), shared \(overlap)"
                    try expect(refs.count == best.total && longRefs.count == best.long && shortRefs.count == best.total - best.long,
                               "Incomplete or unbalanced allocation for \(description)")
                    try expect(Set(refs.map(\.id)).count == refs.count, "Repeated identity for \(description)")
                    let longIDs = Set((long.prefix(longOnly) + shared.prefix(overlap)).map(\.postKey.description))
                    let shortIDs = Set((shorts.prefix(shortsOnly) + shared.prefix(overlap)).map(\.postKey.description))
                    try expect(longRefs.allSatisfy { longIDs.contains($0.id) } && shortRefs.allSatisfy { shortIDs.contains($0.id) },
                               "Reference assigned outside its window for \(description)")
                }
            }
        }
    }

    static func testDashboardBriefOpportunityCohorts() throws {
        let longComment = "Steep curve at the chapter on grinders"
        let shortComment = "Please add a milk steaming clip"
        let sharedComment = "Grinding beans by hand is frustrating"
        let keyword = CustomOpportunityKeyword(term: "coffee", category: .request, phrase: "steep curve")
        let long = try (1...5).map { try youtubeBriefPost("long\($0)", [.youtubeLong]) }
        let rows = try long + [
            youtubeBriefPost("z", [.youtubeLong], comment: longComment),
            youtubeBriefPost("short", [.youtubeShorts], comment: shortComment),
            youtubeBriefPost("both", [.youtubeLong, .youtubeShorts], comment: sharedComment),
            youtubeBriefPost("excluded", [.youtubeShorts], comment: "Please add an unrelated recipe", favorite: false),
        ]
        for tab: RankingWindow? in [.youtubeShorts, .youtubeLong, nil] {
            let candidates = youtubeBriefCandidates(rows, tab: tab, keywords: [keyword])
            for (format, requests): (BriefFormat, [String]) in [
                (.longForm, [longComment]), (.shortForm, [shortComment]), (.mixed, [longComment, shortComment])
            ] {
                let brief = try require(candidates.brief(format: format))
                let context = try require(brief.opportunityContext)
                try expectEqual(brief.format, format)
                try expectEqual(context.requests.sorted(), requests.sorted())
                try expectEqual(context.frustrations, [sharedComment])
                try expect(!brief.references.contains { $0.id == "youtube:z" }, "Cohort-only comment entered the reference sample")
                if format == .longForm {
                    try expect(brief.markdown.contains(longComment) && !brief.markdown.contains(shortComment),
                               "Exported long-form brief quoted comments from the wrong window")
                }
            }
        }
    }
}

extension CatalogTests {
    static func testRankedOpportunityQuotes() throws {
        func report(reversed: Bool) throws -> OpportunityAnalysisReport {
            let rows = try ["a", "b"].map { post in
                let comments: [[String: Any]] = (0..<4).map { index in
                    let handle = index == 3 && post == "b" ? "@Tool" : "@tool"
                    return ["commentId": "\(index)", "text": "Please add \(post)\(index) \(handle)",
                            "likes": handle == "@Tool" ? 10 : 1, "scrapedAt": 1000]
                }
                return try metricVideo(post, ["savedComments": reversed ? Array(comments.reversed()) : comments])
            }
            return CommentOpportunityAnalyzer.analyze(videos: reversed ? Array(rows.reversed()) : rows)
        }
        let ranked = try report(reversed: false)
        try expectEqual(try report(reversed: true), ranked)
        let expected = ["Please add b3 @Tool", "Please add a0 @tool", "Please add a1 @tool",
                        "Please add a2 @tool", "Please add a3 @tool"]
        let entity = try require(ranked.mentionRollup.first)
        try expectEqual(entity.sampleComments.map(\.commentText), expected)
        try expectEqual(entity.displayName, "@Tool")
        try expectEqual(entity.requestCount, 8)
        try expectEqual(OpportunityBriefContext(report: ranked)?.requests, Array(expected.prefix(4)))
    }

    static func testUsageMentionEvidence() throws {
        let comments = ["We use Notion daily", "I've been using Notion", "I’ve been using Notion",
                        "We use the same setup"]
        let video = try researchVideo(id: "team", topic: "coffee", comments: comments)
        let keyword = CustomOpportunityKeyword(term: "coffee", category: .mention, phrase: "daily")
        let report = CommentOpportunityAnalyzer.analyze(videos: [video], customKeywords: [keyword], selectedTopic: "coffee")
        try expectEqual(report.totalSignals, 3)
        let matches = report.filteredMatches(category: .mention, entity: "notion", search: "")
        try expectEqual(matches.map(\.commentText).sorted(), Array(comments.prefix(3)).sorted())
        try expectEqual(matches.first { $0.commentText == comments[0] }?.matchedTrigger, "daily")
        let entity = try require(report.mentionRollup.first)
        try expectEqual(entity.mentionCount, 3)
        try expectEqual(entity.sampleComments, matches)
        let brief = CreativeBriefGenerator.instantBrief(topic: "coffee", platform: "TikTok", items: [], opportunities: report)
        try expectEqual(brief.opportunityContext?.mentions, ["Notion (3 mentions)"])
    }

    static func testMentionTokenBoundaries() throws {
        let longest = String(repeating: "a", count: 40)
        try expectEqual(CommentOpportunityAnalyzer.extractMentionedEntities(from: "See @\(longest)."), ["@\(longest)"])
        try expectEqual(CommentOpportunityAnalyzer.extractMentionedEntities(from: "See @\(longest).team"), [])
        let comments = ["Email help@example.com for details", "Meet me @ noon",
                        "Ask @team.tools.", "Ask @team.tools for help", "I use Foo.Bar. Next question",
                        "I use Foo.Bar", "I use Foo.Bar daily and follow @team.tools."]
        let video = try researchVideo(id: "tools", topic: "coffee", comments: comments)
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])
        try expectEqual(report.processedCommentCount, 7)
        try expectEqual(report.mentions.map(\.commentText).sorted(), Array(comments.dropFirst(2)).sorted())
        try expectEqual(report.mentionRollup.map(\.id), ["@team.tools", "foo.bar"])
        try expectEqual(report.mentionRollup.map(\.mentionCount), [3, 3])
    }
}

extension CatalogTests {
    static func testDiscoveredCopyCutoffs() throws {
        let missing = try (0..<25).map { try metricVideo("missing\($0)", ["hookType": "Demo", "views": 1000]) }
        let short = try (0..<25).map { try metricVideo("short\($0)", ["title": "Clip", "views": 1000]) }
        let rows = try (0...30).map { index in
            let name = index == 30 ? "Needle" : "Clip \(index)"
            return try metricVideo("clip\(index)", ["title": "\(name) walkthrough", "hookType": "POV", "views": 100 - index,
                "savedComments": [["commentId": "one", "text": "Please add \(name) tomorrow", "likes": 100 - index, "scrapedAt": 1]]])
        }
        let library = Library(videos: missing + short + rows)
        for kind in DiscoveredCopyKind.allCases {
            let capped = DiscoveredCopyCollector.visibleSnippets(in: library, topic: nil, kind: kind, search: "")
            try expectEqual(capped.count, [.caption, .hook].contains(kind) ? 25 : 30)
            try expectEqual(capped.first?.sourceLabel, "@clip0")
            let found = DiscoveredCopyCollector.visibleSnippets(in: library, topic: nil, kind: kind, search: " NEEDLE ")
            try expectEqual(found.map(\.sourceLabel), ["@clip30"])
        }
    }

    static func testDiscoveredCopyTieOrder() throws {
        func library(reversed: Bool) throws -> Library {
            let rows = try (0..<31).map { index in
                let id = String(format: "%02d", index)
                let comments = (reversed ? ["b", "a"] : ["a", "b"]).map {
                    ["commentId": $0, "text": "Sample from \(id) \($0)", "likes": 0, "scrapedAt": 1] as [String: Any]
                }
                return try metricVideo(id, ["title": "Opening line \(id)", "hookType": "POV", "savedComments": comments])
            }
            return Library(videos: reversed ? Array(rows.reversed()) : rows)
        }
        let forward = try library(reversed: false)
        let backward = try library(reversed: true)
        for kind: DiscoveredCopyKind in [.hook, .caption, .voc] {
            let original = DiscoveredCopyCollector.collect(from: forward, kinds: [kind])
            try expectEqual(original, DiscoveredCopyCollector.collect(from: backward, kinds: [kind]))
            try expectEqual(original.first?.body, kind == .voc ? "Sample from 00 a" : "Opening line 00")
        }
        try expectEqual(DiscoveredCopyCollector.autoDraftScript(from: forward, topic: nil),
                        DiscoveredCopyCollector.autoDraftScript(from: backward, topic: nil))
    }

    static func testDistinctDraftPoints() throws {
        let quote = "Please add a grinder because this is frustrating."
        let hook = try metricVideo("hook", ["hookType": "Demo", "title": "Start with fresh beans",
            "savedComments": [["commentId": "shared", "text": quote, "scrapedAt": 1]]])
        let caption = try metricVideo("caption", ["views": 500, "title": "Weigh the beans before grinding"])
        let draft = DiscoveredCopyCollector.autoDraftScript(from: Library(videos: [caption, hook]), topic: nil)
        try expectEqual(draft.components(separatedBy: quote).count, 2)
        try expect(draft.contains("2. Weigh the beans before grinding"), "The unused top caption should supply the second point")
        try expect(draft.contains("3. Close with a single"), "Missing fallback point")
    }

    static func testDraftHookEvidence() throws {
        func video(ocr: [String], manualCTA: String) throws -> Video {
            let deconstruction = CreativeDeconstruction(hookType: "Demo", hookSummary: CreativeDeconstruction.metadataOnlySummary,
                creativeFormat: "Tutorial", marketingAngle: "Tea", appRevealTiming: "start", cta: "Subscribe",
                onScreenHookText: ocr, transcriptExcerpt: "", generatedByModel: false)
            return try metricVideo("clip", ["hookType": "  ", "ctaText": manualCTA, "title": "Brew tea without guessing",
                "deconstructionJson": String(decoding: try JSONEncoder().encode(deconstruction), as: UTF8.self)])
        }
        let ctaOnly = try metricVideo("cta", ["views": 500, "ctaText": "Sign up"])
        for hasOCR in [false, true] {
            let rows = try [ctaOnly, video(ocr: hasOCR ? ["  ", "Stop boiling the leaves"] : [], manualCTA: hasOCR ? " " : " None detected ")]
            let library = Library(videos: rows)
            let hooks = DiscoveredCopyCollector.collect(from: library, kinds: [.hook])
            try expectEqual(hooks.map(\.title), ["Hook", "Demo"])
            try expectEqual(hooks.first?.body, "CTA: Sign up")
            let title = "Brew tea without guessing"
            try expectEqual(hooks.last?.body, hasOCR ? "Stop boiling the leaves\n\(title)\nCTA: Subscribe" : title)
            let draft = DiscoveredCopyCollector.autoDraftScript(from: library, topic: nil)
            try expectEqual(draft.components(separatedBy: "\n").first, hasOCR ? "Stop boiling the leaves" : title)
        }
    }

    static func testDraftTopicAttribution() throws {
        let tea = try metricVideo("tea", ["title": "Steep green tea slowly", "topic": "Tea"])
        let coffee = try metricVideo("coffee", ["title": "Grind your coffee beans", "topic": "Coffee"])
        let unknown = try metricVideo("unknown", ["title": "Start with fresh water"])
        for (rows, selected, label): ([Video], String?, String) in [
            ([tea], nil, "Tea"), ([tea, coffee], nil, "your niche"), ([tea, unknown], nil, "your niche"),
            ([], nil, "your niche"), ([tea, coffee], "  Tea  ", "Tea")
        ] {
            let draft = DiscoveredCopyCollector.autoDraftScript(from: Library(videos: rows), topic: selected)
            try expect(draft.contains("move the needle in \(label):"), "Wrong topic in \(draft)")
        }
    }
}

extension CatalogTests {
    private static func scriptBoard(_ script: String, numbered: Bool = true) -> HyperframesStoryboard {
        HyperframesStoryboardGenerator.deterministicStoryboard(script: script, prompt: numbered ? "numbered graphics" : "no numbered graphics",
                                                               id: "script-segmentation")
    }

    static func testParagraphPointMarkers() throws {
        let lines = ["Ready?", "3. Grind beans.", "Step 7. Pour slowly!", "#9. Wait.", "Save this recipe."]
        let paragraph = scriptBoard(lines.joined(separator: " "))
        let multiline = scriptBoard(lines.joined(separator: "\n"))
        try expectEqual(paragraph.beats, multiline.beats)
        try expectEqual(paragraph.beats.map(\.headline), ["Ready?", "Grind beans.", "Pour slowly!", "Wait.", "Save this recipe."])
        try expectEqual(paragraph.beats.map(\.pointNumber), [nil, 3, 7, 9, nil])
        try expectEqual(scriptBoard("We finished step 2. Ready?").beats.map(\.headline), ["We finished step 2.", "Ready?"])
    }

    static func testPointDelimiterText() throws {
        for line in ["2.5 grams", "12:30 tomorrow", "3-5 days"] {
            let beat = try require(scriptBoard(line).beats.first)
            try expectEqual(beat.kind, .hookTitle)
            try expectEqual(beat.headline, line)
        }
        let lines = ["First - Grind beans", "Second: Stir slowly", "NUMBER THREE, Pour", "4)2 cups", "Step 5:Wait"]
        for numbered in [true, false] {
            let beats = scriptBoard(lines.joined(separator: "\n"), numbered: numbered).beats
            try expectEqual(beats.map(\.headline), ["Grind beans", "Stir slowly", "Pour", "2 cups", "Wait"])
            try expectEqual(beats.compactMap(\.pointNumber), numbered ? [1, 2, 3, 4, 5] : [])
        }
    }

    static func testClosingCTACues() throws {
        try expectEqual(scriptBoard("Watch closely.\nSubscribe today!").beats.map(\.kind), [.hookTitle, .ctaCard])
        for prose in ["The following chart shows demand.", "A blinking light appeared.", "The contest ends today."] {
            try expectEqual(scriptBoard("Opening\nMiddle\n\(prose)", numbered: false).beats.last?.kind, .keywordTitle)
        }
        try expectEqual(scriptBoard("Subscribe today!").beats.first?.kind, .hookTitle)
        try expectEqual(scriptBoard("Opening\n2. Click save").beats.last?.kind, .numberedPoint)
    }

    static func testSourceKeywordWords() throws {
        for (line, word) in [("日本語", "日本語"), ("Voici le caféiné", "caféiné"), ("Try\tpiñatas", "piñatas"),
                             ("Think long-term", "long-term")] {
            let beat = try require(scriptBoard(line).beats.first)
            try expectEqual(beat.keyword, word)
        }
        let beat = try require(scriptBoard("one\ttwo three four five six seven eight").beats.first)
        try expectEqual(beat.headline, "one two three four five six")
        try expectEqual(beat.subtitle, "seven eight")
    }

    static func testSourceKeywordHTML() throws {
        var board = scriptBoard("Mix & AMP <now>")
        for (word, expected) in [
            ("amp", #"Mix &amp; <span class="hf-kw">AMP</span> &lt;now&gt;"#),
            ("&", #"Mix <span class="hf-kw">&amp;</span> AMP &lt;now&gt;"#),
            ("<now>", #"Mix &amp; AMP <span class="hf-kw">&lt;now&gt;</span>"#),
            ("lt", "Mix &amp; AMP &lt;now&gt;"),
        ] {
            board.beats[0].keyword = word
            let bundle = HyperframesHTMLCompiler.compile(board)
            for html in [bundle.previewHTML, bundle.exportHTML] {
                try expect(html.contains("<h1 class=\"hf-headline\">\(expected)</h1>"), "Incorrect highlight for \(word)")
            }
        }
    }

    static func testHeadlineColonContext() throws {
        for line in ["Meet at 12:30", "Visit https://example.com"] {
            let beat = try require(scriptBoard(line).beats.first)
            try expectEqual(beat.headline, line)
            try expectEqual(beat.subtitle, "")
        }
        let labeled = try require(scriptBoard("Meet at 12:30: Bring coffee").beats.first)
        try expectEqual(labeled.headline, "Meet at 12:30")
        try expectEqual(labeled.subtitle, "Bring coffee")
    }
}

extension CatalogTests {
    static func testEditDirectiveWords() throws {
        let prose = "Entitled to a photographic viewpoint on unhooking a piano terminal. A zoomorphic design."
        try expectEqual(HyperframesPromptParser.parse(prose).badgeLabels, ["30s Teaser"])
        try expectEqual(HyperframesPromptParser.parse(" \t\n ").badgeLabels,
                        ["30s Teaser", "Timed Keyword Titles", "Numbered Graphics"])

        let durations = [30.0, 15, 30, 25]
        let graphics = [true, false, true, true]
        try expectEqual(HyperframesPromptPreset.all.count, durations.count)
        for (index, preset) in HyperframesPromptPreset.all.enumerated() {
            let expected = HyperframesPromptDirectives(
                targetDurationSeconds: durations[index], keywordTitlesTimedToWords: true,
                numberedPointGraphics: graphics[index], punchInsEnabled: true, noTerminalMode: true, isOpener: true
            )
            try expectEqual(HyperframesPromptParser.parse(preset.prompt), expected, preset.name)
        }
        let affirmative = HyperframesPromptParser.parse("An introduction with captions, steps and PUSH‑INS.")
        try expectEqual(affirmative.badgeLabels, ["30s Opener", "Timed Keyword Titles", "Numbered Graphics", "Punch-Ins"])
    }

    static func testEditDirectiveNegation() throws {
        let script = "Ready?\n1. Pour slowly.\nSave this recipe."
        func board(_ prompt: String) -> HyperframesStoryboard {
            HyperframesStoryboardGenerator.deterministicStoryboard(script: script, prompt: prompt, id: "directive-negation")
        }
        for prompt in [
            "skip captions, without callouts, no punchins, no opener",
            "No titles or zooms. Do not add any point graphics.",
            "No captions, numbered point graphics, or punch-ins.",
            "A teaser, not an opener. Without a push-in. Disable the captions and graphics.",
            "Don't use captions and numbered graphics or push ins.",
            "Use captions, callouts and punch-ins. Without keywords or steps or zooms."
        ] {
            let result = board(prompt)
            try expectEqual(result.directives.badgeLabels, ["30s Teaser"], prompt)
            try expect(result.punchIns.isEmpty, prompt)
            try expect(!result.beats.contains { $0.kind == .numberedPoint }, prompt)
            let html = HyperframesHTMLCompiler.compile(result)
            for page in [html.previewHTML, html.exportHTML] {
                try expect(!page.contains(#"<div id="hf-caption-rail""#), prompt)
            }
        }
        try expectEqual(board("no captions, punch-ins").directives.badgeLabels, ["30s Teaser", "Punch-Ins"])
        let mixed = board("No captions or zooms, but add numbered graphics. Skip renders.")
        try expectEqual(mixed.directives.badgeLabels, ["30s Teaser", "Numbered Graphics", "No Terminal"])
        try expectEqual(mixed.beats.compactMap(\.pointNumber), [1])
        let positive = board("Skip titles. Add punch-ins with graphics and captions.")
        try expect(!positive.punchIns.isEmpty, "The independent punch-in request must emit cues")
        try expectEqual(positive.directives.badgeLabels, ["30s Teaser", "Numbered Graphics", "Punch-Ins"])
    }

    static func testEditNumericSeconds() throws {
        for (prompt, seconds) in [
            ("a 15-second teaser", 15.0), ("10.5 seconds", 10.5), ("10.5s", 10.5), ("7.125 sec", 7.13),
            ("4s", 6), ("0 seconds", 6), ("-10 seconds", 6), (".75 sec", 6), ("6 secs", 6),
            ("120s", 120), ("181 seconds", 120), ("1,000 seconds", 120), ("no duration here", 30)
        ] {
            try expectEqual(HyperframesPromptParser.parse(prompt).targetDurationSeconds, seconds, prompt)
        }
        let words = [TimedWord(id: "crossing", word: "finish", start: 10.25, duration: 1),
                     TimedWord(id: "outside", word: "later", start: 10.5, duration: 1)]
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: "Start now.\nFinish here.", prompt: "edit the first 10.5 seconds", transcribedWords: words, id: "duration"
        )
        try expectEqual(board.durationSeconds, 10.5)
        try expectEqual(board.directives.badgeLabels.first, "10.5s Opener")
        try expectEqual(board.timedWords.map(\.id), ["crossing"])
        try expectEqual(board.timedWords.first?.duration, 0.25)
        let last = try require(board.beats.last)
        try expectEqual(last.start + last.duration, board.durationSeconds)
        let bundle = HyperframesHTMLCompiler.compile(board)
        let config = try require(try JSONSerialization.jsonObject(with: Data(bundle.configJSON.utf8)) as? [String: Any])
        try expectEqual(config["duration"] as? Double, board.durationSeconds)
    }

    static func testEditDurationContext() throws {
        for (prompt, seconds, opening) in [
            ("edit fifteen seconds with a cut at 8s", 15.0, false),
            ("twenty seconds with a cut at sixty seconds", 20, false),
            ("first twenty-five seconds with a cut at 10s", 25, true),
            ("first thirty five secs", 35, true), ("edit the first forty", 40, true),
            ("the first twenty into a teaser", 20, true), ("first twenty points", 30, false),
            ("first ten captions, then make a 12s clip", 12, false),
            ("wait often seconds", 30, false), ("the first tenfold increase", 30, false),
            ("one hundred and fifteen seconds", 115, false), ("first shot with a 9s cut", 9, true)
        ] {
            let parsed = HyperframesPromptParser.parse(prompt)
            try expectEqual(parsed.targetDurationSeconds, seconds, prompt)
            try expectEqual(parsed.isOpener, opening, prompt)
        }
    }
}

extension CatalogTests {
    static func testRecordedWordTimeline() throws {
        let legacy = #"[{"id":"cross","word":"start","start":-1,"duration":2},{"id":"before","word":"before","start":-4,"duration":1}]"#
        let decoded = try JSONDecoder().decode([TimedWord].self, from: Data(legacy.utf8))
        let words = [
            TimedWord(id: "tail", word: "tail", start: 5.75, duration: 1),
            TimedWord(id: "tie1", word: "first", start: 2, duration: 0.1),
            TimedWord(id: "tie2", word: "second", start: 2, duration: 0.2),
            TimedWord(word: "empty", start: 2, duration: 0),
            TimedWord(word: " ", start: 4, duration: 1),
            TimedWord(word: "outside", start: .greatestFiniteMagnitude, duration: 2),
            TimedWord(word: "invalid", start: .infinity, duration: 2)
        ] + decoded
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Ready?", prompt: "6s", transcribedWords: words)
        try expectEqual(board.timedWords.map(\.id), ["cross", "tie1", "tie2", "tail"])
        try expectEqual(board.timedWords.map(\.duration), [1, 0.1, 0.2, 0.25])
        try expectEqual(board.timedWords.first?.start, 0)
        try expectEqual(TimedWord(word: "word", start: 1.25, duration: 1).id, "1250-word")
        let silent = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Ready?", prompt: "6s", transcribedWords: [decoded[1]])
        try expect(silent.timedWords.isEmpty, "A transcript ending before the clip must leave the clip silent")
    }

    static func testSpokenKeywordAnchors() throws {
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Ready?\nArt", prompt: "30s captions", id: "anchor")
        board.timedWords = []
        let baseline = HyperframesStoryboardGenerator.replacingSource(in: board, with: "clip").beats[1].start
        for (keyword, spoken, matches) in [
            ("art", ["carton"], false), ("art", ["ART!"], true), ("AI", ["AI"], true),
            ("green tea", ["Green", "tea."], true), ("green tea", ["green tea"], true),
            ("green tea", ["green", "team"], false), ("green tea", ["green", "hot", "tea"], false)
        ] {
            board.beats[1].keyword = keyword
            board.timedWords = spoken.enumerated().map { offset, word in
                TimedWord(word: word, start: baseline + 1 + Double(offset) / 4, duration: 0.25)
            }
            let aligned = HyperframesStoryboardGenerator.replacingSource(in: board, with: "clip")
            try expect(abs(aligned.beats[1].start - baseline - (matches ? 0.9 : 0)) < 0.001, "Incorrect anchor for \(keyword) in \(spoken)")
        }
    }

    static func testAnchoredBeatPartition() throws {
        func generate(_ word: String, at time: Double) -> HyperframesStoryboard {
            HyperframesStoryboardGenerator.deterministicStoryboard(
                script: "Opening line\nCoffee beans\nPour slowly", prompt: "30s keyword titles",
                transcribedWords: [TimedWord(word: word, start: time, duration: 0.25)], id: "partition"
            )
        }
        let baseline = generate("unrelated", at: 0)
        let board = generate(baseline.beats[1].keyword, at: baseline.beats[1].start + 1)
        try expect(board.beats[1].start > baseline.beats[1].start + 0.8, "Speech must actually delay the transition")
        for (previous, next) in zip(board.beats, board.beats.dropFirst()) {
            try expect(abs(previous.end - next.start) < 0.001, "A beat must cover the time up to its successor")
        }
        try expect(abs(board.beats.map(\.duration).reduce(0, +) - board.durationSeconds) < 0.001, "The beats must cover the composition")
    }

    static func testCaptionPlaybackTiming() throws {
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Caption test", prompt: "6s captions")
        // A saved storyboard can reach the HTML compiler without passing through generation again.
        board.timedWords = [
            TimedWord(word: "second", start: 1.5, duration: 0.25),
            TimedWord(word: "first", start: 1, duration: 0.5),
            TimedWord(word: "last", start: 5.5, duration: 2),
            TimedWord(word: "empty", start: 1.6, duration: 0)
        ]
        let bundle = HyperframesHTMLCompiler.compile(board)
        board.timedWords = []
        let silent = HyperframesHTMLCompiler.compile(board)
        for (html, isSilent) in [(bundle.previewHTML, false), (bundle.exportHTML, false),
                                 (silent.previewHTML, true), (silent.exportHTML, true)] {
            let start = try require(html.range(of: "<script>")).upperBound
            let end = try require(html.range(of: "</script>", range: start..<html.endIndex)).lowerBound
            let js = try require(JSContext())
            js.evaluateScript("""
                const window = {addEventListener() {}};
                const rail = {style: {}, innerHTML: ''};
                const document = {
                    querySelectorAll() { return []; },
                    getElementById(id) { return id === 'stage' ? {style:{}} : id === 'hf-caption-rail' ? rail : null; }
                };
                """)
            js.evaluateScript(String(html[start..<end]))
            for (time, active) in [(0.5, ""), (1, "first"), (1.5, "second"), (1.6, "second"), (1.8, "second"),
                                   (2.5, ""), (5.9, "last"), (6, ""), (1.4, "first")] {
                js.evaluateScript("window.hfPlayer.seek(\(time))")
                try expect(js.exception == nil, js.exception?.toString() ?? "Player failed")
                let contents = try require(js.evaluateScript("rail.innerHTML")?.toString())
                if isSilent || active.isEmpty {
                    try expectEqual(js.evaluateScript("rail.style.opacity")?.toString(), "0")
                    try expectEqual(contents, "")
                } else {
                    try expectEqual(js.evaluateScript("rail.style.opacity")?.toString(), "1")
                    try expect(contents.contains("class=\"hf-word active\">\(active)</span>"), "Incorrect caption at \(time): \(contents)")
                }
            }
        }
    }
}

extension CatalogTests {
    private static func transportRuntime(export: Bool = false, media: Bool = false) throws -> JSContext {
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Opening", prompt: "6s")
        let bundle = HyperframesHTMLCompiler.compile(board, previewVideoSrc: media ? "clip.mp4" : nil,
                                                    exportVideoRelativeSrc: media ? "assets/clip.mp4" : nil)
        let html = export ? bundle.exportHTML : bundle.previewHTML
        let start = try require(html.range(of: "<script>")).upperBound
        let end = try require(html.range(of: "</script>", range: start..<html.endIndex)).lowerBound
        let js = try require(JSContext())
        js.evaluateScript("""
            let state = {}, serial = 0, frames = new Map();
            const window = {addEventListener(){}, webkit:{messageHandlers:{hfPlayer:{postMessage(s){state = s}}}}};
            const video = {duration:3, currentTime:0, paused:true, ended:false,
                play(){this.paused=false; this.ended=false; return Promise.resolve()}, pause(){this.paused=true}};
            const document = {querySelectorAll(){return []}, getElementById(id){
                if(id==='stage') return {style:{}};
                if(id==='hf-source-video' && \(media)) return video;
                return null;
            }};
            function requestAnimationFrame(callback){const id=serial++; frames.set(id,callback); return id}
            function cancelAnimationFrame(id){frames.delete(id)}
            function advance(ts){const batch=Array.from(frames.values()); frames.clear(); batch.forEach(fn=>fn(ts))}
            """)
        js.evaluateScript(String(html[start..<end]))
        js.evaluateScript("const p = window.hfPlayer")
        return js
    }

    static func testSinglePlaybackLoop() throws {
        let js = try transportRuntime()
        for (command, count) in [("p.play(); p.play()", 1), ("p.seek(0); p.play(); advance(100)", 1),
                                 ("p.pause()", 0), ("p.play(); advance(200); advance(700)", 1),
                                 ("p.toggle(); p.toggle()", 1), ("p.toggle()", 0)] {
            js.evaluateScript(command)
            try expect(js.exception == nil, js.exception?.toString() ?? command)
            try expectEqual(js.evaluateScript("frames.size")?.toInt32(), Int32(count), command)
            try expectEqual(js.evaluateScript("state.playing")?.toBool(), count == 1, command)
        }
        try expectEqual(js.evaluateScript("state.time")?.toDouble(), 0.5)
    }

    static func testPlaybackEndpoints() throws {
        for export in [false, true] {
            let js = try transportRuntime(export: export)
            for (command, expected) in [("p.play()", 0.0), ("p.pause(); p.seek(5.98); p.play()", 5.98),
                                        ("advance(0); advance(50)", 6), ("p.play()", 0)] {
                js.evaluateScript(command)
                try expect(js.exception == nil, js.exception?.toString() ?? command)
                try expectEqual(js.evaluateScript("state.time")?.toDouble(), expected, command)
                try expectEqual(js.evaluateScript("state.playing")?.toBool(), expected != 6)
            }
        }
    }

    static func testPlayerMediaSeeks() throws {
        for export in [false, true] {
            let js = try transportRuntime(export: export, media: true)
            for (command, timeline, source, paused) in [
                ("window.__hfSeek(1)", 1.0, 1.0, true), ("p.play(); window.__hfSeek(2)", 2, 2, false),
                ("p.seek(4); advance(100); advance(600)", 4.5, 3, true),
                ("window.__hfSeek(1.25); advance(900)", 1.25, 1.25, false),
                ("p.seek(6)", 6, 3, true),
                ("video.duration=9; p.play(); video.currentTime=6.2; advance(1000)", 6, 6, true)
            ] {
                js.evaluateScript(command)
                try expect(js.exception == nil, js.exception?.toString() ?? command)
                try expectEqual(js.evaluateScript("state.time")?.toDouble(), timeline, command)
                try expectEqual(js.evaluateScript("video.currentTime")?.toDouble(), source, command)
                try expectEqual(js.evaluateScript("video.paused")?.toBool(), paused, command)
            }
        }
    }

    @MainActor static func testStagePlaybackOwnership() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Ready?", prompt: "6s")
        let url = dir.appending(path: "preview.html")
        try HyperframesHTMLCompiler.compile(board).previewHTML.write(to: url, atomically: true, encoding: .utf8)
        let controller = HyperframesStageController()
        func makeView() -> WKWebView {
            let config = WKWebViewConfiguration()
            config.userContentController.add(controller, name: "hfPlayer")
            let view = WKWebView(frame: .zero, configuration: config)
            view.navigationDelegate = controller
            return view
        }
        func waitUntil(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(10)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try expect(condition(), "Timed out waiting for the preview bridge")
        }
        let first = makeView()
        controller.load(in: first, htmlURL: url, readAccessURL: dir, duration: 6, revision: 1)
        controller.seek(to: 4)
        try expectEqual(controller.currentTime, 0)
        try await waitUntil { controller.isReady }
        let firstID = try require(try await first.evaluateJavaScript("window.hfDocumentID") as? String)
        _ = try await first.evaluateJavaScript("window.hfPlayer.seek(2.5); true")
        try await waitUntil { controller.currentTime == 2.5 }
        _ = try await first.evaluateJavaScript("""
            window.pauseCount = 0;
            const pausePlayer = window.hfPlayer.pause;
            window.hfPlayer.pause = () => { window.pauseCount++; pausePlayer(); };
            true
            """)
        let next = makeView()
        controller.load(in: next, htmlURL: url, readAccessURL: dir, duration: 6, revision: 1)
        controller.detach(first)
        try expect(!controller.isReady, "A replacement must initialize its own document")
        try await waitUntil { controller.isReady }
        let pauses = try await first.evaluateJavaScript("window.pauseCount")
        try expectEqual(pauses as? Int, 1)
        let restored = try await next.evaluateJavaScript("parseFloat(document.getElementById('hf-progress-fill').style.width)")
        try expectEqual(restored as? Double, 41.67)
        let nextID = try require(try await next.evaluateJavaScript("window.hfDocumentID") as? String)
        try expect(firstID != nextID, "The replacement needs its own bridge identity")
        _ = try await next.evaluateJavaScript("window.hfPlayer.pause(); true")
        try expectEqual(controller.currentTime, 2.5)
        controller.load(in: next, htmlURL: url, readAccessURL: dir, duration: 6, revision: 2)
        try await waitUntil { controller.isReady }
        let receipt = PlaybackTestReceipt()
        next.configuration.userContentController.add(receipt, name: "received")
        _ = try await next.evaluateJavaScript("""
            window.webkit.messageHandlers.hfPlayer.postMessage({documentID:'\(nextID)',time:5,playing:true});
            window.webkit.messageHandlers.received.postMessage(true);
            true
            """)
        try await waitUntil { receipt.received }
        try expectEqual(controller.currentTime, 0)
        try expect(!controller.isPlaying, "A superseded document cannot resume the new preview")
        _ = try await next.evaluateJavaScript("window.hfPlayer.seek(3); true")
        try await waitUntil { controller.currentTime == 3 }
        controller.load(in: next, htmlURL: url, readAccessURL: dir, duration: 6, revision: 3, preservePlayhead: true)
        try await waitUntil { controller.isReady }
        try expectEqual(controller.currentTime, 3)
    }

    static func testVideoTimecodeCarry() throws {
        for (time, label) in [(0.0, "00:00.0"), (-2, "00:00.0"), (59.94, "00:59.9"), (59.96, "01:00.0"),
                              (119.99, "02:00.0"), (.greatestFiniteMagnitude, "--:--.-"), (.infinity, "--:--.-")] {
            try expectEqual(formatVideoTimecode(time), label)
        }
    }
}

@MainActor private final class PlaybackTestReceipt: NSObject, WKScriptMessageHandler {
    var received = false

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        received = true
    }
}

extension CatalogTests {
    private static func refinementFixture(prompt: String = "6s captions, numbered graphics and punch-ins")
        -> (HyperframesStoryboard, GeneratedTeaserPlan) {
        let script = "Open the carton of ART\n7. Brew green tea\nSave this recipe\nEnjoy the café"
        let base = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: script, prompt: prompt, topic: "Tea", aspect: .square1x1, sourceVideoPath: "source.mov",
            transcribedWords: [TimedWord(word: "ART", start: 0.25, duration: 0.5)], id: "model-plan"
        )
        let plan = GeneratedTeaserPlan(title: "A tea recipe", beats: [
            GeneratedTeaserBeat(role: "hook", headline: "Open the carton of ART", keyword: "art", subtitle: "", pointNumber: 0),
            GeneratedTeaserBeat(role: "point", headline: "Brew Green Tea", keyword: "green tea", subtitle: "", pointNumber: 7),
            GeneratedTeaserBeat(role: "cta", headline: "Save this recipe", keyword: "save", subtitle: "", pointNumber: 0),
            GeneratedTeaserBeat(role: "keyword", headline: "Enjoy the café", keyword: "CAFÉ", subtitle: "", pointNumber: 0)
        ])
        return (base, plan)
    }

    static func testRefinementBeatCounts() throws {
        let (base, template) = refinementFixture()
        for count in [0, 1, 3, 4, 5, 6, 7, 8, 25] {
            var plan = template
            plan.beats = Array(repeating: template.beats[0], count: count)
            let board = HyperframesStoryboardGenerator.applying(plan, to: base)
            guard (4...7).contains(count) else {
                try expectEqual(board, base, "Rejected \(count)-beat plan")
                continue
            }
            try expect(board.generatedByModel, "Valid plan must reach the storyboard")
            try expectEqual(board.beats.count, count)
            try expectEqual(board.id, base.id)
            try expectEqual(board.sourceVideoPath, base.sourceVideoPath)
            try expectEqual(board.timedWords, base.timedWords)
            try expectEqual(board.aspect, base.aspect)
            try expectEqual(board.beats.first?.start, 0)
            let last = try require(board.beats.last)
            try expect(abs(last.end - 6) < 0.001, "Model timeline must end at six seconds")
            for (earlier, later) in zip(board.beats, board.beats.dropFirst()) {
                try expect(earlier.duration >= 0.25 && abs(earlier.end - later.start) < 0.001, "Invalid beat boundary")
            }
        }
    }

    static func testRefinementRoles() throws {
        let (base, template) = refinementFixture()
        var plan = template
        plan.beats[0].role = " Keyword "
        let board = HyperframesStoryboardGenerator.applying(plan, to: base)
        try expectEqual(board.beats.map(\.kind), [.keywordTitle, .numberedPoint, .ctaCard, .keywordTitle])
        try expectEqual(board.beats.map(\.pointNumber), [nil, 7, nil, nil])
        let (plain, _) = refinementFixture(prompt: "6s captions, no graphics or punch-ins")
        let noEffects = HyperframesStoryboardGenerator.applying(plan, to: plain)
        try expect(noEffects.generatedByModel, "Disabling graphics still permits a text refinement")
        try expectEqual(noEffects.beats.map(\.kind), [.keywordTitle, .keywordTitle, .ctaCard, .keywordTitle])
        try expect(noEffects.beats.compactMap(\.pointNumber).isEmpty && noEffects.punchIns.isEmpty, "Disabled effects must stay off")
        plan.beats[0].pointNumber = -1
        plan.beats[2].pointNumber = 4
        try expectEqual(HyperframesStoryboardGenerator.applying(plan, to: base), board, "Ignore unused numbers on non-point roles")
        for (role, number) in [("viewpoint", 1), ("unhook", 0), ("point", -1), ("point", 0)] {
            plan.beats[1].role = role
            plan.beats[1].pointNumber = number
            try expectEqual(HyperframesStoryboardGenerator.applying(plan, to: base), base, role)
        }
    }

    static func testRefinementCopy() throws {
        let (base, template) = refinementFixture()
        for (headline, subtitle) in [(" \n ", ""), ("?!", ""), ("one two three four five six seven eight nine", ""),
                                     ("Enjoy the café", String(repeating: "tea ", count: 11))] {
            var plan = template
            plan.beats[3].headline = headline
            plan.beats[3].subtitle = subtitle
            try expectEqual(HyperframesStoryboardGenerator.applying(plan, to: base), base)
        }
        for title in ["   ", "a title with more than six words"] {
            var plan = template
            plan.title = title
            plan.beats[1].headline = "  Brew!\n"
            let board = HyperframesStoryboardGenerator.applying(plan, to: base)
            try expect(board.generatedByModel, "A short usable headline should survive")
            try expectEqual(board.title, base.title)
            try expectEqual(board.beats[1].headline, "Brew!")
            try expectEqual(board.beats[1].keyword, "Brew")
        }
    }

    static func testRefinementEmphasis() throws {
        let (base, template) = refinementFixture()
        let board = HyperframesStoryboardGenerator.applying(template, to: base)
        try expectEqual(board.beats.map(\.keyword), ["ART", "Green Tea", "Save", "café"])
        let bundle = HyperframesHTMLCompiler.compile(board)
        for html in [bundle.previewHTML, bundle.exportHTML] {
            try expect(html.contains(#"carton of <span class="hf-kw">ART</span>"#), "Highlight the complete standalone keyword")
            try expect(html.contains(#"Brew <span class="hf-kw">Green Tea</span>"#), "Highlight the whole phrase")
        }
        for keyword in ["term", "missing", "long-term value grows", ""] {
            var plan = template
            plan.beats[2].headline = "Long-term value grows"
            plan.beats[2].keyword = keyword
            try expectEqual(HyperframesStoryboardGenerator.applying(plan, to: base).beats[2].keyword, "Long-term")
        }
    }

    static func testRefinementPointLabels() throws {
        let (base, template) = refinementFixture()
        for (number, label) in [(7, "07"), (4_294_967_297, "4294967297")] {
            var plan = template
            plan.beats[1].pointNumber = number
            let board = HyperframesStoryboardGenerator.applying(plan, to: base)
            try expectEqual(board.beats[1].pointNumber, number)
            try expect(board.punchIns.contains { $0.reason == "Point \(number) reveal" }, "Cue number disagrees with board")
            let bundle = HyperframesHTMLCompiler.compile(board)
            for html in [bundle.previewHTML, bundle.exportHTML] {
                try expect(html.contains("<div class=\"hf-point-num\">\(label)</div>"), "Wrong point label for \(number)")
            }
        }
    }
}

extension CatalogTests {
    private static func priorTeaserDraft() -> VideoCreatorWorkspaceIO.DraftState {
        let words = [TimedWord(id: "speech-0", word: "older", start: 1, duration: 0.4),
                     TimedWord(id: "speech-1", word: "later", start: 10, duration: 0.3)]
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: "Older post", prompt: "6s captions and punch-ins", topic: "Old topic", aspect: .square1x1,
            style: .studioClean, sourceVideoPath: "older.mov", transcribedWords: words, id: "previous"
        )
        return .init(prompt: board.prompt, script: board.script, topic: board.topic, aspect: board.aspect,
                     style: board.style, sourceVideoPath: board.sourceVideoPath, storyboard: board, transcribedWords: words)
    }

    static func testSeedContentOwnership() throws {
        let previous = priorTeaserDraft()
        for path in [nil, "different.mov", previous.sourceVideoPath] {
            let seed = VideoCreatorSeed(copy: "Incoming caption", sourceVideoPath: path)
            let draft = seed.draft(replacing: previous)
            let board = try require(draft.storyboard)
            try expectEqual(draft.topic, nil)
            try expectEqual(board.topic, nil)
            try expectEqual(draft.sourceVideoPath, path)
            try expectEqual(board.sourceVideoPath, path)
            try expectEqual(board.prompt, previous.prompt)
            try expectEqual(board.aspect, previous.aspect)
            try expectEqual(board.style, previous.style)
            if path == previous.sourceVideoPath {
                try expectEqual(draft.sourceWords, previous.sourceWords, "Retain even speech beyond this opener")
                try expectEqual(board.timedWords, Array(previous.sourceWords.prefix(1)))
            } else {
                try expectEqual(draft.sourceWords, [])
                try expectEqual(board.timedWords.map(\.word), ["Incoming", "caption"])
            }
        }
    }

    @MainActor static func testSeedDraftPublication() throws {
        let previous = priorTeaserDraft()
        let seed = VideoCreatorSeed(copy: "Brew fresh tea\nSave this recipe", topic: "Tea")
        defer { removeTestPreview(seed.id.uuidString) }
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        VideoCreatorWorkspaceIO.saveDraft(previous, defaults: defaults)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        var incoming: VideoCreatorSeed? = seed
        let host = NSHostingView(rootView: VideoCreatorView(library: Library(videos: []),
            incomingSeed: Binding(get: { incoming }, set: { incoming = $0 }), draftDefaults: defaults))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try expectEqual(incoming, nil, "The editor must consume its seed when opened")
        // No suspension between opening and leaving. Refinement cannot publish here.
        let published = try require(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults))
        window.contentView = nil
        let reopened = try require(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults))
        let board = try require(reopened.storyboard)
        try expectEqual(published, seed.draft(replacing: previous))
        try expectEqual(reopened, published)
        try expectEqual(board.script, seed.copy)
        try expectEqual(board.topic, seed.topic)
        try expectEqual(board.id, seed.id.uuidString)
        try expectEqual(board.beats.first?.headline, "Brew fresh tea")
        try withDirectory { root in
            let folder = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let saved = try JSONDecoder().decode(HyperframesStoryboard.self, from: Data(contentsOf: folder.appending(path: "storyboard.json")))
            try expectEqual(saved, board)
            try expect(!FileManager.default.fileExists(atPath: folder.appending(path: "assets").path), "Text-only handoff exported old footage")
        }
        let (_, plan) = refinementFixture()
        let refined = HyperframesStoryboardGenerator.applying(plan, to: board)
        try expect(refined.generatedByModel, "Exercise accepted refinement")
        try expectEqual(refined.id, board.id)
        try expectEqual(refined.script, seed.copy)
    }

    static func testBeatEditIdentity() throws {
        let (origin, plan) = refinementFixture()
        let id = origin.beats[0].id
        var current = origin
        current.beats.swapAt(0, 1)
        let other = current.beats[0]
        for value in ["F", "Fresh headline"] {
            try expect(current.editBeat(id, from: origin, field: .headline, to: value), "Accept typing from original row")
            try expectEqual(current.beats[1].headline, value)
            try expectEqual(current.beats[0], other)
        }
        var replacement = current
        replacement.id = "replacement"
        var removed = current
        removed.beats.removeAll { $0.id == id }
        let refined = HyperframesStoryboardGenerator.applying(plan, to: origin)
        for original in [replacement, removed, refined] {
            var board = original
            try expect(!board.editBeat(id, from: origin, field: .subtitle, to: "Late edit"), "An obsolete row still has write access")
            try expectEqual(board, original)
        }
    }

    static func testEditedKeywordCues() throws {
        let (base, template) = refinementFixture()
        var plan = template
        plan.beats[2].role = "keyword"
        var board = HyperframesStoryboardGenerator.applying(plan, to: base)
        board.sourceVideoPath = nil
        let origin = board
        let oldCue = try require(origin.punchIns.first { $0.reason == "Keyword emphasis: Save" })
        try expect(board.editBeat(origin.beats[2].id, from: origin, field: .keyword, to: "recipe"), "Keyword edit rejected")
        var expected = origin
        expected.beats[2].keyword = "recipe"
        let index = try require(expected.punchIns.firstIndex { $0.id == oldCue.id })
        expected.punchIns[index].reason = "Keyword emphasis: recipe"
        try expectEqual(board, expected)
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        VideoCreatorWorkspaceIO.saveDraft(.init(prompt: board.prompt, script: board.script, aspect: board.aspect,
                                              style: board.style, storyboard: board), defaults: defaults)
        try expectEqual(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults)?.storyboard, expected)
        try withDirectory { root in
            let folder = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let data = try Data(contentsOf: folder.appending(path: "storyboard.json"))
            try expectEqual(try JSONDecoder().decode(HyperframesStoryboard.self, from: data), expected)
        }
    }

    private static func removeTestPreview(_ id: String) {
        let preview = FileManager.default.temporaryDirectory.appending(path: "SMAnalysis-Hyperframes-Preview").appending(path: id)
        try? FileManager.default.removeItem(at: preview)
    }

    @MainActor private static func textField(_ placeholder: String, in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.placeholderString == placeholder { return field }
        return view.subviews.lazy.compactMap { textField(placeholder, in: $0) }.first
    }

    @MainActor static func testBeatSubtitleField() throws {
        let (base, plan) = refinementFixture()
        let origin = HyperframesStoryboardGenerator.applying(plan, to: base)
        let controller = HyperframesStageController()
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        for beat in origin.beats {
            var board = origin
            let index = try require(board.beatIndex(beat.id, from: origin))
            let row = StageBeatRowView(currentBeat: { board.beats[index] }, controller: controller,
                                       onSeek: { _ in }, onEdit: { field, text in
                _ = board.editBeat(beat.id, from: origin, field: field, to: text)
            })
            let host = NSHostingView(rootView: row)
            window.contentView = host
            for value in ["First subtitle", "", "Second subtitle"] {
                host.layoutSubtreeIfNeeded()
                let field = try require(textField("Supporting subtitle (optional)", in: host))
                try expectEqual(field.stringValue, board.beats[index].subtitle)
                try expect(window.makeFirstResponder(field), "Subtitle field must accept focus")
                let editor = try require(field.currentEditor() as? NSTextView)
                editor.selectAll(nil)
                if value.isEmpty { editor.deleteBackward(nil) }
                else { editor.insertText(value, replacementRange: editor.selectedRange()) }
                window.makeFirstResponder(nil)
                try expectEqual(board.beats.first { $0.id == beat.id }?.subtitle, value, beat.kind.rawValue)
                let html = HyperframesHTMLCompiler.compile(board).exportHTML
                if value.isEmpty { try expect(!html.contains("First subtitle"), "Cleared subtitle survived export") }
                else { try expect(html.contains(">\(value)</p>"), "Entered subtitle missing from export") }
            }
        }
    }

    @MainActor static func testTimelinePointBadges() throws {
        let (base, template) = refinementFixture()
        for (number, label) in [(7, "07"), (4_294_967_297, "4294967297"), (Int.max, String(Int.max))] {
            var plan = template
            plan.beats[1].pointNumber = number
            let board = HyperframesStoryboardGenerator.applying(plan, to: base)
            let row = StageBeatRowView(currentBeat: { board.beats[1] }, controller: HyperframesStageController(),
                                       onSeek: { _ in }, onEdit: { _, _ in })
            try expectEqual(row.roleBadge.text, "POINT \(label)")
            let bundle = HyperframesHTMLCompiler.compile(board)
            for html in [bundle.previewHTML, bundle.exportHTML] {
                try expect(html.contains("<div class=\"hf-point-num\">\(label)</div>"), "Rendered point disagrees with badge")
            }
        }
    }

    @MainActor static func testPendingBeatPublication() throws {
        let coordinator = VideoCreatorCoordinator()
        var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Fresh tea", prompt: "")
        var stages = 0
        var stagedHTML = ""
        var failure: (any Error)?
        var preview: URL?
        defer { if let preview { try? FileManager.default.removeItem(at: preview) } }
        func queue(_ value: String) {
            board.beats[0].subtitle = value
            coordinator.schedulePreviewStage(delayNanoseconds: 60_000_000_000, currentStoryboard: { board }) { latest in
                stages += 1
                do {
                    let staged = try VideoCreatorWorkspaceIO.stagePreview(storyboard: latest)
                    preview = staged.readAccessURL
                    stagedHTML = staged.bundle.exportHTML
                } catch { failure = error }
            }
        }
        for leaving in [false, true] {
            let edited = leaving ? "Final edit before leaving" : "Final edit before copying"
            let before = stages
            queue("Superseded typing")
            queue(edited)
            try expectEqual(stages, before)
            if leaving { coordinator.finishEditing() } else { coordinator.flushPreviewStage() }
            if let failure { throw failure }
            coordinator.flushPreviewStage()
            try expectEqual(stages, before + 1)
            try withDirectory { root in
                let folder = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
                let export = try String(contentsOf: folder.appending(path: "index.html"), encoding: .utf8)
                for html in [stagedHTML, export] {
                    try expect(html.contains(">\(edited)</p>") && !html.contains("Superseded typing"), "Consumer read stale HTML")
                }
            }
        }
        queue("Superseded by an explicit stage")
        coordinator.discardPendingPreviewStage()
        coordinator.finishEditing()
        try expectEqual(stages, 2)
    }

    @MainActor static func testBeatFieldFocusLoss() throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Open the carton", prompt: "")
        defer { removeTestPreview(board.id) }
        VideoCreatorWorkspaceIO.saveDraft(.init(prompt: board.prompt, script: board.script, aspect: board.aspect,
                                              style: board.style, storyboard: board), defaults: defaults)
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 900),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: VideoCreatorView(library: Library(videos: []),
                                                            incomingSeed: .constant(nil), draftDefaults: defaults))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        for (placeholder, value) in [("Headline", "Pour the tea"), ("Keyword", "tea"), ("Supporting subtitle (optional)", "Steep gently")] {
            let field = try require(textField(placeholder, in: host))
            try expect(window.makeFirstResponder(field), "Cannot focus " + placeholder)
            let editor = try require(field.currentEditor() as? NSTextView)
            editor.selectAll(nil)
            editor.insertText(value, replacementRange: editor.selectedRange())
            window.makeFirstResponder(nil)
        }
        window.contentView = nil
        let reopened = try require(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults)?.storyboard)
        let edited = try require(reopened.beats.first)
        try expectEqual(edited.headline, "Pour the tea")
        try expectEqual(edited.keyword, "tea")
        try expectEqual(edited.subtitle, "Steep gently")
    }
}

extension CatalogTests {
    static func testStableStoryboardPublication() throws {
        try withDirectory { root in
            let source = root.appending(path: "clip.mp4")
            try Data([1]).write(to: source)
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(
                script: "Brew green tea", prompt: "6s captions and punch-ins", sourceVideoPath: source.path
            )
            let preview = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            defer { try? FileManager.default.removeItem(at: preview.readAccessURL) }
            let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let html = try String(contentsOf: project.appending(path: "index.html"), encoding: .utf8)
            try expectEqual(preview.bundle.exportHTML, html)
            let canonical = JSONEncoder()
            canonical.outputFormatting = [.sortedKeys]
            let manifest = try Data(contentsOf: project.appending(path: "storyboard.json"))
            try expectEqual(manifest, try canonical.encode(board))
            try expect(!board.punchIns.isEmpty && !board.timedWords.isEmpty, "Fixture must exercise both embedded payloads")
            let words = String(decoding: try canonical.encode(board.timedWords), as: UTF8.self)
            let cues = String(decoding: try canonical.encode(board.punchIns), as: UTF8.self)
            for document in [preview.bundle.previewHTML, html] {
                try expect(document.contains("const WORDS = \(words);"), "Embedded words have unstable field order")
                try expect(document.contains("const PUNCH_INS = \(cues);"), "Embedded cues have unstable field order")
            }
        }
    }

    @MainActor private static func loadPlayerHTML(_ html: String, baseURL: URL? = nil) async throws -> WKWebView {
        let view = WKWebView()
        _ = view.loadHTMLString(html, baseURL: baseURL)
        let deadline = ContinuousClock.now + .seconds(10)
        while view.isLoading && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expect(!view.isLoading, "Timed out loading the compiled HTML")
        try expectEqual(try await view.evaluateJavaScript("typeof window.hfPlayer") as? String, "object")
        return view
    }

    @MainActor static func testLiteralHTMLCaptions() async throws {
        let words = ["<!--", "<script>", "Café", "&", "tea"]
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: "Reading markup", prompt: "6s captions and punch-ins", transcribedWords: words.enumerated().map {
                TimedWord(word: $0.element, start: Double($0.offset), duration: 0.9)
            }
        )
        let bundle = HyperframesHTMLCompiler.compile(board, previewVideoSrc: "source.mov", exportVideoRelativeSrc: "assets/source.mov")
        for html in [bundle.previewHTML, bundle.exportHTML] {
            let view = try await loadPlayerHTML(html)
            let visible = try await view.evaluateJavaScript("""
                window.hfPlayer.seek(1);
                Array.from(document.querySelectorAll('.hf-word'), node => node.textContent)
                """) as? [String]
            try expectEqual(visible, words)
            try expectEqual(try await view.evaluateJavaScript("document.querySelector('.hf-word.active').textContent") as? String, "<script>")
        }
    }

    @MainActor static func testPublishedAssetURLs() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        for (ext, stagedName) in [("mp4", "source.mp4"), ("x#1", "source.x#1"), ("x?tag", "source.x?tag"),
                                  ("%41", "source.%41"), ("café&tea", "source.café&tea"), ("two words", "source.mp4")] {
            let data = Data(ext.utf8)
            let source = root.appending(path: "input." + ext)
            try data.write(to: source)
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", sourceVideoPath: source.path)
            let stage = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            defer { try? fm.removeItem(at: stage.readAccessURL) }
            let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            let index = project.appending(path: "index.html")
            for url in [stage.htmlURL, index] {
                let view = try await loadPlayerHTML(try String(contentsOf: url, encoding: .utf8), baseURL: url)
                let src = try require(try await view.evaluateJavaScript("document.querySelector('video').src") as? String)
                let resolved = try require(URL(string: src))
                try expectEqual(resolved.query, nil)
                try expectEqual(resolved.fragment, nil)
                try expectEqual(resolved.lastPathComponent, stagedName)
                try expectEqual(try Data(contentsOf: resolved), data)
            }
        }
    }

    static func testCaptionDataDemand() throws {
        let speech = TimedWord(word: "speechOnlyMarker", start: 0, duration: 1)
        for captions in [false, true] {
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Show the recipe",
                prompt: captions ? "6s captions" : "6s without captions", transcribedWords: [speech])
            try expectEqual(board.timedWords, [speech])
            let bundle = HyperframesHTMLCompiler.compile(board, previewVideoSrc: "source.mp4", exportVideoRelativeSrc: "assets/source.mp4")
            for html in [bundle.previewHTML, bundle.exportHTML] {
                try expectEqual(html.contains("speechOnlyMarker"), captions)
                try expectEqual(html.contains(#"<div id="hf-caption-rail""#), captions)
            }
        }
    }

    static func testEquivalentMediaReferences() throws {
        for style in TeaserVisualStyle.allCases {
            let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", style: style)
            let studio = HyperframesHTMLCompiler.compile(board)
            for (preview, export) in [(nil as String?, ""), ("", nil), ("", "")] {
                try expectEqual(HyperframesHTMLCompiler.compile(board, previewVideoSrc: preview, exportVideoRelativeSrc: export), studio)
            }
            let same = HyperframesHTMLCompiler.compile(board, previewVideoSrc: "source.mov", exportVideoRelativeSrc: "source.mov")
            try expectEqual(same.previewHTML, same.exportHTML)
            try expect(same.previewHTML.contains(#"src="source.mov""#), "Equal movie references must keep the video")
            let different = HyperframesHTMLCompiler.compile(board, previewVideoSrc: "", exportVideoRelativeSrc: "source.mov")
            try expectEqual(different.previewHTML, studio.previewHTML)
            try expectEqual(different.exportHTML, same.exportHTML)
        }
    }

    @MainActor static func testCaptionDOMTransitions() async throws {
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "6s captions",
            transcribedWords: [TimedWord(word: "first", start: 0, duration: 0.5), TimedWord(word: "second", start: 1, duration: 0.5)])
        let bundle = HyperframesHTMLCompiler.compile(board)
        let view = try await loadPlayerHTML(bundle.exportHTML)
        let result = try await view.evaluateJavaScript("""
            (() => {
                const rail = document.querySelector('#hf-caption-rail');
                const active = () => rail.querySelector('.active');
                const first = active();
                hfPlayer.seek(0.25);
                const retained = first === active() && first.textContent === 'first';
                hfPlayer.seek(1);
                const second = active().textContent;
                hfPlayer.seek(2);
                const silent = !rail.firstChild && rail.style.opacity === '0';
                hfPlayer.seek(0);
                return [retained, second === 'second', silent, active().textContent === 'first'];
            })()
            """) as? [Bool]
        try expectEqual(result, [true, true, true, true])
    }

    @MainActor static func testAttachmentAdmission() throws {
        try withDirectory { root in
            let source = root.appending(path: "original.mov")
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "", sourceVideoPath: source.path)
            defer { removeTestPreview(board.id) }
            let coordinator = VideoCreatorCoordinator()
            for path in [source.path, root.path] {
                board.sourceVideoPath = path
                var cleared = false
                let result = coordinator.stagePreview(success: .succeeded("Ready")) {
                    _ = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
                } clearPreview: { cleared = true }
                guard case .failed = result, cleared else { throw TestFailure(description: "Unavailable attachment staged successfully") }
                do {
                    _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
                    throw TestFailure(description: "Unavailable attachment exported successfully")
                } catch is CocoaError {}
            }
            board.sourceVideoPath = source.path
            try Data([1]).write(to: source)
            let recovered = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            try expect(recovered.bundle.previewHTML.contains(#"src="source.mov""#), "Restored file must stage")
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
            board.sourceVideoPath = nil
            let detached = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            try expect(detached.bundle.previewHTML.contains(#"<div class="hf-studio-backdrop""#), "Detachment must select the studio")
            _ = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        }
    }
}

extension CatalogTests {
    private static func writeRenderer(_ body: String, to url: URL) throws {
        try ("#!/bin/sh\nset -e\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    static func testRenderPreparation() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        let renderer = root.appending(path: "renderer")
        let precancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await VideoCreatorWorkspaceIO.exportAndRenderMP4(storyboard: board, to: root, npxURL: renderer)
        }
        do { _ = try await precancelled.value; throw TestFailure(description: "Cancelled request exported a project") }
        catch is CancellationError {}
        try expect(!fm.fileExists(atPath: root.path), "Pre-cancelled request created its export directory")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = open(root.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw TestFailure(description: "Cannot open test export directory") }
        defer { close(fd) }
        try expectEqual(flock(fd, LOCK_EX), 0)
        let (attempts, attempt) = AsyncStream<Void>.makeStream()
        final class ObservedDirectory: FileManager, @unchecked Sendable {
            let attempt: AsyncStream<Void>.Continuation
            init(_ attempt: AsyncStream<Void>.Continuation) { self.attempt = attempt }
            override func createDirectory(at url: URL, withIntermediateDirectories intermediates: Bool,
                                          attributes: [FileAttributeKey: Any]? = nil) throws {
                try super.createDirectory(at: url, withIntermediateDirectories: intermediates, attributes: attributes)
                attempt.yield()
            }
        }
        let cancelled = RecordingBox<Bool>()
        let task = Task {
            do {
                _ = try await VideoCreatorWorkspaceIO.exportAndRenderMP4(storyboard: board, to: root, npxURL: renderer,
                                                                        fileManager: ObservedDirectory(attempt))
                await cancelled.append(false)
            } catch is CancellationError { await cancelled.append(true) }
        }
        for await _ in attempts { break }
        task.cancel()
        let deadline = ContinuousClock.now + .seconds(3)
        while await cancelled.snapshot().isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try expectEqual(await cancelled.snapshot(), [true], "Render must finish cancellation while the lock is held")
        try await task.value
        try expectEqual(try fm.contentsOfDirectory(atPath: root.path), [])
        try expectEqual(flock(fd, LOCK_UN), 0)
        try fm.copyItem(at: URL(fileURLWithPath: "fixtures/role-study.mp4"), to: root.appending(path: "fixture.mp4"))
        try writeRenderer("cp ../fixture.mp4 \"$5\"", to: renderer)
        let movie = try await VideoCreatorWorkspaceIO.exportAndRenderMP4(storyboard: board, to: root, npxURL: renderer)
        try expectEqual(try Data(contentsOf: movie), try Data(contentsOf: root.appending(path: "fixture.mp4")))
    }

    static func testRendererLookup() throws {
        try withDirectory { root in
            let fm = FileManager.default
            let first = root.appending(path: "first"), next = root.appending(path: "next"), nvm = root.appending(path: "nvm")
            let nine = nvm.appending(path: "v9.10.1/bin"), newer = nvm.appending(path: "v22.12.0/bin")
            for dir in [first, next, nine, newer] { try fm.createDirectory(at: dir, withIntermediateDirectories: true) }
            func lookup() -> String? {
                VideoCreatorWorkspaceIO.findExecutable("npx", directories: [first.path, next.path], nvmRoot: nvm)
            }
            try expectEqual(lookup(), nil)
            for dir in [nine, newer, next] { try writeRenderer("exit 0", to: dir.appending(path: "npx")) }
            let firstTool = first.appending(path: "npx"), nextTool = next.appending(path: "npx")
            try fm.createDirectory(at: firstTool, withIntermediateDirectories: false)
            try expectEqual(lookup(), nextTool.path, "A searchable directory cannot launch as npx")
            try fm.removeItem(at: firstTool)
            try fm.createSymbolicLink(at: firstTool, withDestinationURL: nextTool)
            try expectEqual(lookup(), firstTool.path)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: nextTool.path)
            try expectEqual(lookup(), newer.appending(path: "npx").path)
        }
    }

    static func testRenderArtifactAdmission() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        let renderer = root.appending(path: "renderer"), output = project.appending(path: "tea.mp4")
        let audioURL = root.appending(path: "audio.m4a")
        let audio = try AVAudioFile(forWriting: audioURL, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1
        ])
        let buffer = try require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4410))
        buffer.frameLength = buffer.frameCapacity
        let samples = try require(buffer.floatChannelData)
        samples[0].update(repeating: 0, count: Int(buffer.frameLength))
        try audio.write(from: buffer)
        audio.close()
        let audioAsset = AVURLAsset(url: audioURL)
        try expect(try await audioAsset.load(.isPlayable), "Exercise playable media without a video track")
        for body in ["exit 0", ": > \"$5\"", "printf x > \"$5\"", "cp ../audio.m4a \"$5\""] {
            try writeRenderer(body, to: renderer)
            do {
                _ = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: board, npxURL: renderer)
                throw TestFailure(description: "Published an absent or invalid movie")
            } catch let failure as TestFailure { throw failure } catch {}
            try expect(!fm.fileExists(atPath: output.path), "An invalid output occupied the movie path")
            try expect(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix(".render-") }, "Staging leaked")
        }
        let fixture = URL(fileURLWithPath: "fixtures/role-study.mp4")
        try fm.copyItem(at: fixture, to: root.appending(path: "fixture.mp4"))
        try writeRenderer("cp ../fixture.mp4 \"$5\"", to: renderer)
        let movie = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: board, npxURL: renderer)
        try expectEqual(movie.path, output.path)
        try expectEqual(try Data(contentsOf: movie), try Data(contentsOf: fixture))
    }

    static func testRenderDiagnostics() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        let renderer = root.appending(path: "renderer")
        let noisy = "/usr/bin/yes progress | /usr/bin/head -c 400000"
        for (body, reason) in [(noisy + "\necho stdout-end\n" + noisy + " >&2\necho video-failed >&2", "video-failed"),
                               (noisy + "\necho stdout-end\nprintf '  \\n' >&2", "stdout-end"), (":", "status 7.")] {
            try writeRenderer(body + "\nexit 7", to: renderer)
            do {
                _ = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: board, npxURL: renderer)
                throw TestFailure(description: "Expected renderer failure")
            } catch let error as NSError where error.domain == "VideoCreator" && error.code == 7 {
                try expect(error.localizedDescription.hasSuffix(reason), error.localizedDescription)
                try expect(error.localizedDescription.count <= 320, "Displayed log exceeded its bound")
            }
        }
    }

    static func testRenderWorkerLifetime() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        let project = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: root)
        let renderer = root.appending(path: "renderer"), marker = project.appending(path: "worker.pid")
        let spawn = "/bin/sleep 8 &\necho $! > worker.pid\n"
        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(4)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try expect(condition(), "Timed out waiting for renderer worker")
        }
        try writeRenderer(spawn + "wait", to: renderer)
        let running = Task { try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: board, npxURL: renderer) }
        func workerPID() -> Int32? {
            (try? String(contentsOf: marker, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        try await waitFor { workerPID() != nil }
        let pid = try require(workerPID())
        running.cancel()
        try await waitFor { kill(pid, 0) < 0 && errno == ESRCH }
        do { _ = try await running.value; throw TestFailure(description: "Cancelled worker succeeded") }
        catch is CancellationError {}

        // The wrapper exits, but its helper keeps both pipe writers open until the test releases it.
        let release = project.appending(path: "release")
        defer { try? Data().write(to: release) }
        try writeRenderer("(for i in 1 2 3 4 5 6 7 8; do [ -f release ] && break; /bin/sleep 1; done; touch finished) &\necho final-message >&2\nexit 9", to: renderer)
        let start = ContinuousClock.now
        do {
            _ = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: project, storyboard: board, npxURL: renderer)
            throw TestFailure(description: "Failed wrapper returned success")
        } catch let error as NSError where error.domain == "VideoCreator" && error.code == 9 {
            try expectEqual(error.localizedDescription, "final-message")
        }
        let elapsed = start.duration(to: .now)
        try Data().write(to: release)
        try await waitFor { fm.fileExists(atPath: project.appending(path: "finished").path) }
        try expect(elapsed < .seconds(4), "Operation waited for an inherited writer after wrapper exit")
    }
}

extension CatalogTests {
    static func testGalleryPickerChanges() throws {
        let tea = try metricVideo("tea", ["topic": "Tea", "hashtags": ["green", "shared"]])
        let coffee = try metricVideo("coffee", ["topic": "Coffee", "hashtags": ["roast", "shared"]])
        let library = Library(videos: [tea, coffee])
        var filter = GalleryFilter(searchTerm: "Tea", hashtag: "green")
        filter.searchTerm = "coffee"
        let choices = filter.pickerChoices(in: filter.scope(library))
        filter.reconcile(choices)
        try expectEqual(filter.hashtag, nil)
        try expectEqual(filter.searchTerm, "Coffee")
        try expectEqual(choices.tags, ["roast", "shared"])
        try expectEqual(filter.apply(to: library).map(\.id), [coffee.id])
        filter.hashtag = "shared"
        filter.searchTerm = "Tea"
        filter.reconcile(filter.pickerChoices(in: library.videos))
        try expectEqual(filter.hashtag, "shared")
        let renamed = try metricVideo("tea", ["topic": "TEA", "hashtags": ["shared"]])
        filter.reconcile(filter.pickerChoices(in: [renamed]))
        try expectEqual(filter.searchTerm, "TEA")
        try expectEqual(filter.hashtag, "shared")
    }

    static func testGalleryDownloadEligibility() throws {
        func playlist(_ allowed: Bool) -> CatalogPlaylist {
            CatalogPlaylist(id: "p", channel: "author", name: "playlist", url: "", entries: [
                .init(postId: "first", saveAvailable: true), .init(postId: "second", saveAvailable: allowed)])
        }
        let first = try metricVideo("first", [:]), second = try metricVideo("second", [:])
        let chosen = Set([first.id, second.id])
        let visible = [second, first]
        let initial = PlaylistDownloadChoices(playlist: playlist(true), rows: visible, visible: visible)
        try expectEqual(initial.selectedPosts(from: visible, chosen: chosen).map(\.id), [second.id, first.id])
        let saved = try metricVideo("first", ["downloaded": true, "moviePath": "/tmp/catalog/first.mp4"])
        let refreshed = [second, saved]
        let changed = PlaylistDownloadChoices(playlist: playlist(false), rows: refreshed, visible: refreshed)
        try expectEqual(changed.availableCount, 0)
        try expect(changed.eligible.isEmpty, "Downloaded and unavailable rows cannot be checked")
        try expect(changed.selectedPosts(from: refreshed, chosen: chosen).isEmpty, "Stale checks cannot be submitted")
        let filtered = PlaylistDownloadChoices(playlist: playlist(true), rows: visible, visible: [second])
        try expectEqual(filtered.availableCount, 2)
        try expectEqual(filtered.eligible, [second.id])
        try expectEqual(filtered.selectedPosts(from: [second], chosen: chosen).map(\.id), [second.id])
    }

    static func testGallerySearchEvidence() throws {
        let post = try metricVideo("one", ["handle": "SignCoach", "title": "Lesson", "hashtags": ["asl"],
            "windowMemberships": [["term": "practice", "window": "tiktok", "status": "top50",
                                    "firstSeenAt": 1000, "lastSeenAt": 1000, "daysSeen": 1]]])
        let other = try metricVideo("two", ["title": "A separate lesson"])
        let library = Library(videos: [other, post])
        for query in [" @SignCo ", "#ASL", "signcoach", "ASL", "pract"] {
            try expectEqual(GalleryFilter(searchText: query).apply(to: library).map(\.id), [post.id], query)
        }
        try expectEqual(GalleryFilter(searchText: "lesson").apply(to: library).map(\.id), [other.id, post.id])
    }

    static func testGalleryOutlierDemand() throws {
        let rows = try ["b", "a", "c"].map { try metricVideo($0, [:]) }
        var reads = 0
        func outliers() -> [Outlier] {
            reads += 1
            return [Outlier(platform: .tiktok, creatorId: "a", topic: "Tea", kind: "topic", metric: "views",
                            age: "all", handle: CreatorHandle("author"), median: 4, peerMedian: 1,
                            peerCount: 5, posts: ["c", "b"])]
        }
        var filter = GalleryFilter()
        try expectEqual(filter.apply(to: rows, outliers: outliers()).map(\.postId), ["b", "a", "c"])
        try expectEqual(reads, 0)
        filter.outliersOnly = true
        try expectEqual(filter.apply(to: rows, outliers: outliers()).map(\.postId), ["b", "c"])
        try expectEqual(reads, 1)
    }
}

extension CatalogTests {
    @MainActor static func testPlaylistBatchOutcomes() async throws {
        let posts = try ["1", "2", "3"].map { try metricVideo($0, ["title": "Clip " + $0]) }
        let calls = RecordingBox<[String]>()
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CatalogStore(cliRunner: { args in
            await calls.append(args)
            switch args {
            case ["download", "123", "1", "--report"]:
                return Data(#"{"publicationError":"Offline index unavailable."}"#.utf8)
            case ["download", "123", "2", "--report"]:
                throw CocoaError(.fileWriteNoPermission)
            case ["download", "123", "3", "--report"]:
                return Data(#"{"publicationError":null}"#.utf8)
            default:
                throw CocoaError(.fileReadCorruptFile)
            }
        }, defaults: defaults)
        var saved = [PostKey]()
        await store.downloadSelection(playlistID: "123", posts: posts) { saved.append($0) }?.value
        try expectEqual(saved, [posts[0].id, posts[2].id])
        try expectEqual(await calls.snapshot(), posts.map { ["download", "123", $0.postId, "--report"] } + [["library"]])
        try expectEqual(store.error, [
            "Confirmed downloads: 2 of 3.", "Clip 1: Offline index unavailable.",
            "Clip 2: " + CocoaError(.fileWriteNoPermission).localizedDescription,
            "Could not reload the catalog. " + CocoaError(.fileReadCorruptFile).localizedDescription
        ].joined(separator: "\n"))
    }

    @MainActor static func testPlaylistBatchCancellation() async throws {
        let posts = try ["1", "2", "3"].map { try metricVideo($0, [:]) }
        let gate = AsyncGate()
        let calls = RecordingBox<[String]>()
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CatalogStore(cliRunner: { args in
            await calls.append(args)
            if args == ["download", "123", "2", "--report"] { try await gate.signalStartedAndWait() }
            try Task.checkCancellation()
            return Data("{}".utf8)
        }, defaults: defaults)
        var saved = [PostKey]()
        let beforeStarting = try require(store.downloadSelection(playlistID: "123", posts: posts))
        beforeStarting.cancel()
        await beforeStarting.value
        try expectEqual(await calls.snapshot(), [])
        let batch = try require(store.downloadSelection(playlistID: "123", posts: posts) { saved.append($0) })
        await gate.waitUntilStarted()
        try expect(store.downloadSelection(playlistID: "123", posts: posts) == nil, "Reject a second foreground batch")
        batch.cancel()
        await batch.value
        try expectEqual(saved, [posts[0].id])
        try expectEqual(await calls.snapshot(), [["download", "123", "1", "--report"],
                                                 ["download", "123", "2", "--report"], ["library"]])
        try expectEqual(store.error, nil)
        try expectEqual(store.loadState, .ready)
    }
}

extension CatalogTests {
    @MainActor static func testPlaylistImportPublication() async throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let link = "https://www.tiktok.com/@author/playlist/Tea-123"
        let library = Data(#"{"playlists":[{"id":"123","name":"Tea","channel":"author","url":"link","entries":[]}]}"#.utf8)
        for (rejectWrite, rejectRead) in [(true, false), (false, true), (false, false)] {
            let calls = RecordingBox<[String]>()
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args)
                if args == ["import-playlist", "--report", "--", link] {
                    if rejectWrite { throw CocoaError(.fileWriteNoPermission) }
                    return Data(#"{"id":"123","publicationError":"Offline index unavailable."}"#.utf8)
                }
                if rejectRead { throw CocoaError(.fileReadUnknown) }
                return library
            }, defaults: defaults)
            var opened = [String]()
            await store.importPlaylist(link: link) { opened.append($0) }?.value
            try expectEqual(await calls.snapshot(), [["import-playlist", "--report", "--", link]] + (rejectWrite ? [] : [["library"]]))
            try expectEqual(opened, rejectWrite || rejectRead ? [] : ["123"])
            try expectEqual(store.loadState, opened.isEmpty ? .uninitialized : .ready)
            if rejectWrite {
                try expectEqual(store.error, CocoaError(.fileWriteNoPermission).localizedDescription)
            } else {
                try expectEqual(store.error, "Playlist saved. Offline index unavailable." +
                    (rejectRead ? "\nCould not reload the catalog. " + CocoaError(.fileReadUnknown).localizedDescription : ""))
            }
        }
    }

    @MainActor static func testPlaylistImportCancellation() async throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for acknowledgesWrite in [true, false] {
            let calls = RecordingBox<[String]>()
            let gate = AsyncGate()
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args)
                if args == ["library"] {
                    try Task.checkCancellation()
                    return Data(#"{"playlists":[{"id":"1","name":"Tea","channel":"author","url":"link","entries":[]}]}"#.utf8)
                }
                do { try await gate.signalStartedAndWait() }
                catch is CancellationError where acknowledgesWrite { }
                return Data(#"{"id":"1"}"#.utf8)
            }, defaults: defaults)
            var opened = [String]()
            let early = try require(store.importPlaylist(link: "link") { opened.append($0) })
            early.cancel()
            await early.value
            try expectEqual(await calls.snapshot(), [])
            try expectEqual(store.loadState, .uninitialized)
            let task = try require(store.importPlaylist(link: "link") { opened.append($0) })
            await gate.waitUntilStarted()
            task.cancel()
            await task.value
            try expectEqual(await calls.snapshot(), [["import-playlist", "--report", "--", "link"], ["library"]])
            try expectEqual(store.library.playlists.map(\.id), ["1"])
            try expectEqual(opened, [])
            try expectEqual(store.error, nil)
        }
    }
}

extension CatalogTests {
    @MainActor static func testDashboardFollowerScope() async throws {
        let alice = CreatorHandle("alice"), bob = CreatorHandle("bob")
        let videos = try [metricVideo("alice", ["views": 100]), metricVideo("bob", ["views": 50])]
        let selection = DashboardVideoSelection(term: "coffee", window: .tiktok, sort: .punchAboveWeight,
                                               recency: .allTime, favoritesOnly: false)
        try await withCatalog { store, runner in
            for (session, count): (SessionContext, String) in [(.anonymous, "100"), (.authenticated(label: "Work"), "10")] {
                try await store.saveNicheMetadata(query: "coffee", platform: .tiktok, session: session, suggestions: nil,
                    users: [ScrapedNicheUser(handle: "alice", displayName: nil, followers: count, bio: nil)])
            }
            _ = try await CatalogClient.setFollowersBatch(platform: .tiktok, counts: [bob: 10], runner: runner)
            try await store.reload()
            for (scope, expected, first): (SessionDataScope, Int?, CreatorHandle) in [
                (.anonymous, 100, bob), (.account("wOrK"), 10, alice), (.account("Home"), nil, bob), (.allAccounts, 10, alice)
            ] {
                let ranked = selection.topVideos(in: videos, outliers: [:], library: store.library, scope: scope,
                                                 now: Date(timeIntervalSince1970: 1000))
                try expectEqual(ranked.first?.handle, first)
                try expectEqual(store.library.followerCount(platform: .tiktok, handle: alice, in: scope), expected)
            }
            let requests = RecordingBox<String>()
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let refreshStore = CatalogStore(cliRunner: runner, httpLoader: { request in
                let url = try require(request.url)
                await requests.append(url.path)
                return (Data(#"{"followerCount":12}"#.utf8), makeHTTPResponse(url: url))
            }, defaults: defaults)
            let post = NichePost(rank: 1, platform: .tiktok, postId: "1001234567890123456", handle: alice,
                session: .anonymous, caption: "Coffee", postUrl: "https://www.tiktok.com/@alice/video/1001234567890123456",
                thumbnailUrl: nil, publishedAt: nil, hashtags: [], views: 100, likes: nil, comments: nil, shares: nil)
            for session in [SessionContext.anonymous, .authenticated(label: "Home")] {
                _ = try await refreshStore.importNichePosts([post], topic: "coffee", source: "fixture", session: session)
                let paths = await requests.snapshot()
                try expectEqual(paths, session.isAuthenticated ? ["/@alice"] : [])
            }
            try expectEqual(refreshStore.library.followerCount(platform: .tiktok, handle: alice, in: .account("Home")), 12)
            _ = try await CatalogClient.setFollowersBatch(platform: .tiktok, counts: [alice: 0], runner: runner)
            try await store.reload()
            for scope in [SessionDataScope.anonymous, .account("Home"), .allAccounts] {
                try expectEqual(store.library.followerCount(platform: .tiktok, handle: alice, in: scope), 0)
                try expectEqual(store.library.punchAboveWeight(views: 100, platform: .tiktok, handle: alice, in: scope)?.ratio, nil)
            }
        }
    }
}

extension CatalogTests {
    private static func frozenSyncVideo() throws -> Video {
        try metricVideo("frozen", ["favorite": true, "windowMemberships": [
            ["term": "coffee", "window": "tiktok", "status": "dropped", "firstSeenAt": 10, "lastSeenAt": 20, "daysSeen": 1]
        ]])
    }

    static func testDashboardStatsBatch() throws {
        let creator = try decodeCreator(id: "alice", displayName: "Alice", accounts: [("tiktok", "alice", 0)])
        let library = Library(creators: [creator])
        let ranked = try (1...25).map { try decodeVideo(platform: "tiktok", postId: "p\($0)", handle: "alice", views: 0, likes: 0, publishedAt: 100) }
        let missing = try decodeVideo(platform: "tiktok", postId: "last", handle: "alice", views: 0, publishedAt: 100)
        let audienceOnly = try decodeVideo(platform: "tiktok", postId: "extra", handle: "bob", views: 10, likes: 0, publishedAt: 100)
        let frozen = try frozenSyncVideo()
        let batch = DashboardVideoSelection.statsTargets(ranked: [frozen] + ranked + [missing], scopedVideos: [missing, audienceOnly], library: library, scope: .anonymous)
        try expectEqual(batch.videos.map(\.postId), [missing.postId, audienceOnly.postId] + ranked.prefix(22).map(\.postId))
        try expectEqual(batch.incompleteCount, 2)
        let estimate = try JSONDecoder().decode(SavedNicheCreator.self, from: Data(
            #"{"platform":"tiktok","query":"coffee","position":1,"scrapedAt":100,"handle":"bob","sessionMode":"authenticated","sessionLabel":"Work","followers":"10"}"#.utf8))
        let scopedLibrary = Library(creators: [creator], nicheCreators: [estimate])
        for (scope, count): (SessionDataScope, Int) in [(.anonymous, 1), (.account("Work"), 0)] {
            let audience = DashboardVideoSelection.statsTargets(ranked: [audienceOnly], scopedVideos: [], library: scopedLibrary, scope: scope)
            try expectEqual(audience.incompleteCount, count)
        }
        for platform in Platform.allCases {
            let unknown = try decodeVideo(platform: platform.rawValue, postId: "unresolved", handle: "unknown", views: 0, likes: 0, publishedAt: 100)
            let batch = DashboardVideoSelection.statsTargets(ranked: [unknown], scopedVideos: [], library: library, scope: .anonymous)
            try expectEqual(batch.incompleteCount, platform == .youtube ? 1 : 0)
        }
        let complete = DashboardVideoSelection.statsTargets(ranked: ranked, scopedVideos: [], library: library, scope: .anonymous)
        try expectEqual(complete.videos.map(\.postKey), Array(ranked.prefix(24)).map(\.postKey))
        try expectEqual(complete.incompleteCount, 0)
        let allMissing = DashboardVideoSelection.statsTargets(ranked: ranked, scopedVideos: ranked, library: Library(), scope: .anonymous)
        try expectEqual(allMissing.incompleteCount, 24)
        try expectEqual(DashboardVideoSelection.statsTargets(ranked: [frozen], scopedVideos: [], library: library, scope: .anonymous).videos.count, 0)
    }

    static func testOwnDBStatsBatch() throws {
        let creator = try decodeCreator(id: "measured", displayName: "Measured", accounts: [("tiktok", "measured", 10)])
        let complete = try decodeVideo(platform: "tiktok", postId: "keep", handle: "measured", title: "Post your favorite idea", views: 0, likes: 0, publishedAt: 100)
        let placeholder = try decodeVideo(platform: "tiktok", postId: "seed", handle: "measured", title: "Post seed", views: 0, likes: 0, publishedAt: 100)
        let missing = try (1...41).map { try decodeVideo(platform: "tiktok", postId: "v\($0)", handle: "unmeasured", views: 0, likes: 0, publishedAt: 100) }
        let frozen = try frozenSyncVideo()
        let library = Library(creators: [creator], videos: missing + [frozen, complete, placeholder])
        let order = [frozen, complete, placeholder, placeholder] + missing.reversed()
        let batch = library.nicheStatsTargets(for: order.map(\.postKey))
        try expectEqual(batch.incompleteCount, 40)
        try expectEqual(batch.videos.map(\.postId), [placeholder.postId] + missing.reversed().prefix(39).map(\.postId))
        let full = library.nicheStatsTargets(for: [complete.postKey, frozen.postKey])
        try expectEqual(full.videos.map(\.postKey), [complete.postKey])
        try expectEqual(full.incompleteCount, 0)
    }
}

extension CatalogTests {
    private static func commentItems(_ html: String, platform: Platform = .tiktok) -> [ScrapedCommentItem] {
        CommentMiner.parseComments(from: .init(markdown: "", html: html, links: []), platform: platform, postID: "123")
    }

    @MainActor static func testCommentPageIdentity() async throws {
        try await withCatalog { store, runner in
            for platform in Platform.allCases {
                let post = NichePost(rank: 1, platform: platform, postId: "123", handle: CreatorHandle("alice"),
                    session: .anonymous, caption: "Coffee", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                    hashtags: [], views: 7, likes: nil, comments: nil, shares: nil)
                _ = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "test", session: .anonymous, runner: runner)
                try await store.reload()
                let video = try require(store.library.videos.first { $0.platform == platform })
                let url = try require(AnalyticsCore.postURL(for: video)).absoluteString
                let alias = platform == .tiktok ? "https://m.tiktok.com/@renamed/photo/123/" : "https://m.youtube.com/shorts/123/"
                let foreign = url.replacingOccurrences(of: "123", with: "456")
                let html = platform == .tiktok ? #"<p data-e2e="comment-level-1">Please add offline mode</p>"#
                    : #"{"commentRenderer":{"contentText":{"simpleText":"Please add offline mode"}}}"#
                let locations: [Any] = [foreign, "https://example.org/watch?v=123", NSNull(),
                    platform == .tiktok ? "https://www.tiktok.com/unrelated/@alice/video/123" : url + "&v=456", alias]
                for (index, location) in locations.enumerated() {
                    let data = try JSONSerialization.data(withJSONObject: ["data": ["html": html,
                        "metadata": ["sourceURL": url, "url": location]]])
                    let batch = DashboardCommentBatch(videos: [video])
                    let report = await batch.collect(localBaseURL: "http://fixture.invalid", authHeader: nil,
                        httpLoader: { request in (data, makeHTTPResponse(url: request.url!)) }, save: store.saveVideoComments)
                    let accepted = index == locations.count - 1
                    try expectEqual(report.failures.count, accepted ? 0 : 1)
                    let reloaded = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.platform == platform })
                    try expectEqual(reloaded.usableComments.map(\.text), accepted ? ["Please add offline mode"] : [])
                }
            }
        }
    }

    static func testCommentEndpointOwnership() throws {
        let renderer = #""contents":{"commentRenderer":{"contentText":{"simpleText":"Please add offline mode"}}}"#
        for (endpoints, accepted) in [
            ("", true), (#""watchEndpoint":{"videoId":"123"}"#, true), (#""reelWatchEndpoint":{"videoId":"123"}"#, true),
            (#""watchEndpoint":{"videoId":"other"}"#, false), (#""reelWatchEndpoint":{}"#, false),
            (#""watchEndpoint":{"videoId":"123"},"reelWatchEndpoint":{"videoId":"456"}"#, false),
        ] {
            let header = endpoints.isEmpty ? "" : #""currentVideoEndpoint":{\#(endpoints)},"#
            let html = "<script>var ytInitialData={" + header + renderer + "};</script>"
            try expectEqual(commentItems(html, platform: .youtube).map(\.text), accepted ? ["Please add offline mode"] : [])
        }
    }

    static func testCommentDocumentSources() throws {
        let example = #"{"comments":[{"text":"Please add the sample quote"}]}"#
        let json = #"[{"comments":[{"text":"Please keep the <b> characters"}]}]"#
        let html = "<pre>" + example + "</pre><script type='text/plain'>" + example
            + "</script><script src='/other.js'>" + example + "</script><script type='application/json'>" + json + "</script>"
        for input in [json, html] {
            try expectEqual(commentItems(input).map(\.text), ["Please keep the <b> characters"])
        }
    }

    static func testCommentMalformedSiblings() throws {
        let tiktok = #"{"comments":[null,{"text":"Please keep this comment"},{"replies":[false,{"text":"Please keep this reply"}]}]}"#
        try expectEqual(commentItems(tiktok).map(\.text), ["Please keep this comment", "Please keep this reply"])
        let youtube = #"[{"commentRenderer":{"contentText":{"runs":[{"text":"Please "},{},{"text":"remove offline mode"}]}}},{"commentRenderer":{"contentText":{"runs":[{},{"text":"Incomplete"}],"simpleText":"The complete quote"}}},{"commentRenderer":{"contentText":{"runs":[{"text":"Another "},{"text":"complete quote"}]}}}]"#
        try expectEqual(commentItems(youtube, platform: .youtube).map(\.text), ["The complete quote", "Another complete quote"])
    }

    @MainActor static func testNormalizedCommentIdentity() async throws {
        let html = #"{"comments":[{"cid":" ","text":"First anonymous quote"},{"cid":" ","text":"Second anonymous quote"},{"cid":9007199254740993,"text":"Same comment text"},{"cid":18446744073709551615,"text":"Same comment text"},{"cid":" padded ","text":"Original padded quote"},{"cid":"padded","text":"Repeated padded quote"}]}"#
        let items = commentItems(html)
        try expectEqual(items.map(\.commentID), [nil, nil, "9007199254740993", "18446744073709551615", "padded"])
        try await withCatalog { store, runner in
            let post = NichePost(rank: 1, platform: .tiktok, postId: "123", handle: CreatorHandle("alice"),
                session: .anonymous, caption: "Coffee", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                hashtags: [], views: 1, likes: nil, comments: nil, shares: nil)
            _ = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "test", session: .anonymous, runner: runner)
            try await store.reload()
            let video = try require(store.library.videos.first)
            for _ in 0..<2 { try expectEqual(try await store.saveVideoComments(video, comments: items).saved, 5) }
            let saved = try require(store.library.videos.first).usableComments
            try expectEqual(saved.count, 5)
            try expectEqual(saved.filter { $0.text == "Same comment text" }.map(\.commentId).sorted(), ["18446744073709551615", "9007199254740993"])
            try expectEqual(saved.first { $0.commentId == "padded" }?.text, "Original padded quote")
        }
    }

    @MainActor static func testExactCommentLikes() async throws {
        try await withCatalog { store, runner in
            for platform in Platform.allCases {
                let post = NichePost(rank: 1, platform: platform, postId: "123", handle: CreatorHandle("alice"),
                    session: .anonymous, caption: "Coffee", postUrl: "", thumbnailUrl: nil, publishedAt: nil,
                    hashtags: [], views: 1, likes: nil, comments: nil, shares: nil)
                _ = try await CatalogClient.recordChecks(posts: [post], topic: "coffee", source: "test", session: .anonymous, runner: runner)
                try await store.reload()
                let video = try require(store.library.videos.first { $0.platform == platform })
                for (raw, expected) in [("7", 7), ("true", 7), ("false", 7), ("-3", 7), ("1.5", 7),
                                         ("9007199254740992.5", 7), ("9223372036854775808", 7), (#""42""#, 42), ("0", 0)] {
                    let html = platform == .tiktok
                        ? #"{"comments":[{"cid":"one","text":"A real comment","digg_count":\#(raw)}]}"#
                        : #"{"commentRenderer":{"commentId":"one","contentText":{"simpleText":"A real comment"},"likeCount":\#(raw)}}"#
                    _ = try await store.saveVideoComments(video, comments: commentItems(html, platform: platform))
                    let saved = try require(store.library.videos.first { $0.platform == platform }).usableComments
                    try expectEqual(saved.map(\.likes), [expected], "\(platform) count \(raw)")
                }
            }
        }
    }

    static func testRenderedCommentText() throws {
        let html = #"<p data-e2e="comment-level-1">Please<br>add &#x1F600; &amp;lt; and &#233;</p><script type="application/json">{"comments":[{"cid":"one","text":"Please add 😀 &lt; and é"}]}</script>"#
        let items = commentItems(html)
        try expectEqual(items.map(\.text), ["Please add 😀 &lt; and é"])
        try expectEqual(items.map(\.commentID), ["one"])
    }

    @MainActor static func testAcknowledgedCommentPosts() async throws {
        let videos = try ["101", "102"].map { try decodeVideo(platform: "tiktok", postId: $0, handle: "alice") }
        let item = ScrapedCommentItem(author: nil, text: "Please keep this", likes: nil)
        for counts in [[0, 1], [0, 0]] {
            let results = Dictionary(uniqueKeysWithValues: videos.map { ($0.postKey, Result<[ScrapedCommentItem], any Error>.success([item])) })
            let report = await CommentMiner.saveBatch(videos: videos, results: results) { video, _ in
                .init(saved: video.postId == "101" ? counts[0] : counts[1], refresh: .available([]))
            }
            try expectEqual(report.savedPosts, counts[1])
            try expectEqual(report.extractedComments, 2)
            try expectEqual(report.savedComments, counts[1])
            try expect(report.summary(targetCount: 2).contains(counts[1] == 0 ? "None were saved" : "1/2"), "Unexpected write summary")
        }
        let empty = await CommentMiner.saveBatch(videos: [videos[0]], results: [videos[0].postKey: .success([])]) { _, _ in
            throw TestFailure(description: "An empty scrape reached the writer")
        }
        try expectEqual(empty.failures, [])
        try expect(empty.summary(targetCount: 1).contains("No processable comments"), "Empty scrape appeared extracted")
    }

    @MainActor static func testCapturedCommentSelection() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let oldest = try decodeVideo(platform: "tiktok", postId: "101", handle: "alice", views: 10,
            publishedAt: now.timeIntervalSince1970 - 30 * 86_400)
        let newer = try decodeVideo(platform: "tiktok", postId: "102", handle: "alice", views: 7, publishedAt: now.timeIntervalSince1970)
        let split = WindowPartition(visibleTop50: [newer, oldest], hiddenTop100Count: 0, droppedFavorites: [])
        let selection = DashboardVideoSelection(term: "coffee", window: .tiktok, sort: .totalViews, recency: .last30Days, favoritesOnly: false)
        let library = try JSONDecoder().decode(Library.self, from: Data(#"{"creators":[],"videos":[],"outliers":[]}"#.utf8))
        let ranked = selection.topVideos(in: selection.videos(in: split, now: now), outliers: [:], library: library, now: now)
        let batch = DashboardCommentBatch(videos: ranked)
        try expectEqual(selection.videos(in: split, now: now.addingTimeInterval(1)).map(\.postId), ["102"])
        var saved: [String] = []
        let report = await batch.collect(localBaseURL: "http://fixture.invalid", authHeader: nil,
            httpLoader: try fixtureLoader(search: #"{"comments":[{"text":"A comment from the page"}]}"#)) { video, items in
            saved.append(video.postId)
            return .init(saved: items.count, refresh: .available(items.map(\.text)))
        }
        try expectEqual(report.failures, [])
        try expectEqual(saved, ["101", "102"])
    }
}

extension CatalogTests {
    static func testBuiltInOpportunityBoundaries() throws {
        let complaints = ["After a scamper, the player crashes", "Another glitchy release", "The scamper was a scam!"]
        let requests = ["A swish is fine, but I wish it had captions", "Where is the link?"]
        let neutral = ["A scamper through the park", "A swish of color", "Watch the lights blink?",
                       "A paywallpaper collage", "Please address the audience", "Read the word scam\u{301}."]
        let video = try researchVideo(id: "one", topic: "film", comments: neutral + complaints + requests)
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])
        let brief = try require(OpportunityBriefContext(report: report))
        try expectEqual(brief.frustrations.sorted(), complaints.sorted())
        try expectEqual(brief.requests.sorted(), requests.sorted())
        try expectEqual(report.frustrations.first { $0.commentText == complaints[0] }?.matchedTrigger, "crash")
    }

    static func testOpportunityTriggerTypography() throws {
        let quotes = ["Playback doesn’t work", "I can’t   find captions", "Please\t add captions",
                      "I’ve tried   this before"]
        let video = try researchVideo(id: "one", topic: "film", comments: quotes)
        let keywords = [OpportunityCategory.mention, .request].map {
            CustomOpportunityKeyword(term: "film", category: $0, phrase: "i've tried this")
        } + [CustomOpportunityKeyword(term: "film", category: .frustration, phrase: "playback doesn't work")]
        let report = CommentOpportunityAnalyzer.analyze(videos: [video], customKeywords: keywords)
        try expectEqual(report.frustrations.map(\.commentText).sorted(), Array(quotes.prefix(2)).sorted())
        try expectEqual(report.frustrations.first { $0.commentText == quotes[0] }?.matchedTrigger, "playback doesn't work")
        try expectEqual(report.requests.first { $0.commentText == quotes[2] }?.matchedTrigger, "please add")
        try expectEqual(report.requests.first { $0.commentText == quotes[3] }?.matchedTrigger, "i've tried this")
        try expectEqual(report.mentions.map(\.commentText), [quotes[3]])
        try expectEqual(report.mentions.first?.matchedTrigger, "i've tried this")
    }

    static func testOpportunityEntityOccurrences() throws {
        let quotes = ["We use Pixel\tStudio app", "We use Pixel Studio app", "Try @notion app",
                      "We use Pixel Studio app alongside Studio app"]
        let video = try researchVideo(id: "one", topic: "film", comments: quotes)
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])
        try expectEqual(report.mentionRollup.map(\.displayName), ["Pixel Studio", "@notion", "Studio"])
        try expectEqual(report.mentionRollup.map(\.mentionCount), [3, 1, 1])
        let matches = report.filteredMatches(category: .mention, entity: "studio", search: "")
        try expectEqual(matches.map(\.commentText), [quotes[3]])
        try expectEqual(OpportunityBriefContext(report: report)?.mentions.first, "Pixel Studio (3 mentions)")
    }

    static func testCompleteOpportunityEntityTokens() throws {
        let limit = String(repeating: "Z", count: 29)
        let tooLong = limit + "Q"
        let rejected = ["We use Café", "Ask @café for help", "We use \(tooLong)", "Try \(tooLong) app",
                        "We use Alpha \(tooLong)", "We use \(limit).tools"]
        for quote in rejected {
            try expectEqual(CommentOpportunityAnalyzer.extractMentionedEntities(from: quote), [], quote)
        }
        let valid = "We use \(limit) and visit Foo.Bar app or @team.tools."
        try expectEqual(Set(CommentOpportunityAnalyzer.extractMentionedEntities(from: valid)),
                        ["@team.tools", limit, "Foo.Bar"])
    }
}

extension CatalogTests {
    static func testHookBankEntitySelection() throws {
        let comments = (1...17).map { String(format: "Please add support for @tool%02d", $0) }
        let videos = try [researchVideo(id: "coffee", topic: "Coffee", comments: comments),
                          researchVideo(id: "tea", topic: "Tea", comments: ["Please add mint tea"])]
        func selection(topic: String, entity: String?) -> HookBankOpportunities {
            HookBankOpportunities(library: Library(videos: videos), selectedTopic: topic,
                selectedEntity: entity, category: .request, search: "")
        }
        let first = selection(topic: "Coffee", entity: nil)
        try expectEqual(first.results.entityChoices.count, 16)
        let last = try require(first.report.mentionRollup.last)
        let retained = selection(topic: "Coffee", entity: last.id)
        try expectEqual(retained.results.entity, last.id)
        try expectEqual(retained.results.entityChoices.last?.id, last.id)
        try expectEqual(retained.results.matches.map(\.mentionedEntities), [[last.displayName]])
        let changed = selection(topic: "Tea", entity: last.id)
        try expectEqual(changed.results.entity, nil)
        try expectEqual(changed.results.entityChoices, [])
        try expectEqual(changed.results.matches.map(\.commentText), ["Please add mint tea"])
    }

    @MainActor static func testHookBankQuoteAttribution() throws {
        let comments: [[String: Any]] = [
            ["commentId":"a", "author":"Val, \"V\" *Lee*", "text":"Please add captions", "scrapedAt":1000],
            ["commentId":"b", "text":"Please add translations", "scrapedAt":1000],
        ]
        let video = try metricVideo("Maker", ["topic":"Film", "savedComments":comments])
        let report = CommentOpportunityAnalyzer.analyze(videos: [video], selectedTopic: "Film")
        try withDirectory { root in
            let csv = root.appending(path: "comments.csv")
            let md = root.appending(path: "comments.md")
            try expectEqual(ResearchExporter.saveText({ ResearchExporter.opportunityReportCSV(report) },
                defaultFilename: "comments.csv", fileType: .commaSeparatedText, chooseDestination: { _, _ in csv }), "comments.csv")
            try expectEqual(ResearchExporter.saveText({ ResearchExporter.opportunityReportMarkdown(report, scopeLabel: "Film") },
                defaultFilename: "comments.md", fileType: .plainText, chooseDestination: { _, _ in md }), "comments.md")
            let rows = try String(contentsOf: csv, encoding: .utf8).components(separatedBy: "\n")
            try expectEqual(rows.first, "Category,Trigger,Entities,Topic,Creator,Video,Likes,Comment,Comment Author")
            try expect(rows.contains { $0.contains(",@Maker,") && $0.hasSuffix(#",Please add captions,"Val, ""V"" *Lee*""#) }, "Missing known quote attribution")
            try expect(rows.contains { $0.hasSuffix(",Please add translations,") }, "Expected empty author field")
            let markdown = try String(contentsOf: md, encoding: .utf8)
            try expect(markdown.contains(#""Please add captions" by *Val, "V" \*Lee\** on *@Maker*"#), "Missing commenter or source post")
            try expect(markdown.contains(#""Please add translations" on *@Maker*"#), "An anonymous quote acquired an author")
        }
    }

    static func testHookBankCreatorSearch() throws {
        let videos = try ["Maker", "Other"].map { try researchVideo(id: $0, topic: "Film", comments: ["Please add captions"]) }
        let report = CommentOpportunityAnalyzer.analyze(videos: videos)
        for query in [" maker ", "@MAKER", "@mak"] {
            try expectEqual(report.filteredMatches(category: .request, entity: nil, search: query).map(\.videoHandle.rawValue), ["Maker"])
        }
        try expectEqual(report.filteredMatches(category: .request, entity: nil, search: "@absent"), [])
    }

    static func testHookBankTopicChoices() throws {
        let shared = try researchVideo(id: "shared", topic: "Tea", membership: "Maße", comments: ["Please add cups"])
        let other = try researchVideo(id: "other", topic: "Masse", comments: ["Please add spoons"])
        let library = Library(videos: [shared, other])
        func selection(_ raw: String) -> HookBankOpportunities {
            HookBankOpportunities(library: library, selectedTopic: raw, selectedEntity: nil, category: nil, search: "")
        }
        let renamed = selection(" maße ")
        try expectEqual(renamed.topic, "Maße")
        try expectEqual(renamed.results.matches.map(\.videoTopic), ["Maße"])
        try expectEqual(renamed.results.matches.map(\.videoPostKey), [shared.postKey])
        try expectEqual(selection("MASSE").results.matches.map(\.videoPostKey), [other.postKey])
        let removed = selection("Deleted")
        try expectEqual(removed.topic, nil)
        try expectEqual(Set(removed.results.matches.map(\.videoPostKey)), [shared.postKey, other.postKey])
    }

    static func testHookBankFeedbackExpiry() throws {
        var export = HookBankFeedback<String>()
        var copy = HookBankFeedback<HookBankCopyResult>()
        let row = HookBankCopyTarget.comment(.init(platform: .tiktok, postId: "123"), "same")
        let other = HookBankCopyTarget.comment(.init(platform: .youtube, postId: "123"), "same")
        export.show("Exported report.md.")
        copy.show(HookBankCopyResult(text: "Original", target: row, write: { _ in true }))
        let oldExport = try require(export.id), oldCopy = try require(copy.id)
        export.show("Exported report.md.")
        copy.show(HookBankCopyResult(text: "Original", target: row, write: { _ in true }))
        let newCopy = try require(copy.id), newExport = try require(export.id)
        export.expire(oldExport)
        copy.expire(oldCopy)
        try expectEqual(export.value, "Exported report.md.")
        try expectEqual(copy.value?.acknowledgement(for: row, text: "Original"), true)
        try expectEqual(copy.value?.acknowledgement(for: other, text: "Original"), nil)
        copy.expire(newCopy)
        try expectEqual(copy.value, nil)
        try expectEqual(export.value, "Exported report.md.")
        export.expire(newExport)
        try expectEqual(export.value, nil)
    }

    static func testHookBankCopyReceipt() throws {
        for target in [HookBankCopyTarget.opportunity("signal"), .comment(.init(platform: .youtube, postId: "123"), "c1")] {
            var writes: [String] = []
            var notice = HookBankFeedback<HookBankCopyResult>()
            for accepted in [true, false, true] {
                notice.show(HookBankCopyResult(text: "Please add captions", target: target) { text in
                    writes.append(text)
                    return accepted
                })
                try expectEqual(notice.value?.acknowledgement(for: target, text: "Please add captions"), accepted)
                try expectEqual(notice.value?.acknowledgement(for: target, text: "Please add chapters"), nil)
            }
            try expectEqual(writes, Array(repeating: "Please add captions", count: 3))
        }
    }

    static func testHookBankCategoryCounts() throws {
        let videos = try [researchVideo(id: "maker", topic: "Film", comments: ["@tool is broken", "Please add captions @tool"]),
                          researchVideo(id: "other", topic: "Film", comments: ["Please add subtitles @other"])]
        func selection(_ category: OpportunityCategory?) -> HookBankOpportunities {
            HookBankOpportunities(library: Library(videos: videos), selectedTopic: "Film",
                selectedEntity: "@tool", category: category, search: "captions")
        }
        let all = selection(nil)
        try expectEqual(all.report.totalSignals, 6)
        try expectEqual(all.results.allCount, 2)
        try expectEqual(all.results.categoryCounts, [.request: 1, .mention: 1])
        for category in OpportunityCategory.allCases {
            let subset = selection(category)
            try expectEqual(subset.results.categoryCounts, all.results.categoryCounts)
            try expectEqual(subset.results.matches, all.results.matches.filter { $0.category == category })
            try expectEqual(subset.results.matches.count, all.results.categoryCounts[category, default: 0])
        }
        try expect(ResearchExporter.opportunityReportCSV(all.report).contains("Please add subtitles @other"),
                   "Topic export dropped a quote hidden by the search and entity filters")
    }
}

extension CatalogTests {
    private static func hookAnalysis(summary: String = "Opening summary", ocr: [String] = []) throws -> String {
        let analysis = CreativeDeconstruction(hookType: "Tutorial", hookSummary: summary, creativeFormat: "Split-screen",
            marketingAngle: " Save time ", appRevealTiming: "Opening", cta: "Try the sample",
            onScreenHookText: ocr, transcriptExcerpt: "", generatedByModel: false)
        return String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
    }

    static func testHookBankTypeSelection() throws {
        let tagged = try metricVideo("a", ["topic": "Tea", "hookType": " Demo "])
        let lower = try metricVideo("b", ["topic": "Tea", "hookType": "demo"])
        let analyzed = try metricVideo("c", ["topic": "Tea", "hookType": " ", "deconstructionJson": hookAnalysis()])
        let other = try metricVideo("d", ["topic": "Coffee", "hookType": "POV"])
        for videos in [[lower, tagged, analyzed, other], [other, analyzed, tagged, lower]] {
            let library = Library(videos: videos)
            let demo = HookBankRows(library: library, topic: "Tea", selectedHookType: " DEMO\n", search: "")
            try expectEqual(demo.hookTypes, ["Demo", "Tutorial"])
            try expectEqual(demo.hookType, "Demo")
            try expectEqual(demo.hooks.map(\.id), [tagged.id, lower.id])
            let tutorial = HookBankRows(library: library, topic: "Tea", selectedHookType: "Tutorial", search: "")
            try expectEqual(tutorial.hooks.map(\.id), [analyzed.id])
            let switched = HookBankRows(library: library, topic: "Coffee", selectedHookType: demo.hookType, search: "")
            try expectEqual(switched.hookType, nil)
            try expectEqual(switched.hooks.map(\.id), [other.id])
        }
        let refreshed = HookBankRows(library: Library(videos: [analyzed]), topic: "Tea", selectedHookType: "Demo", search: "")
        try expectEqual(refreshed.hookType, nil)
        try expectEqual(refreshed.hooks.map(\.id), [analyzed.id])
    }

    static func testHookBankRowEvidence() throws {
        let analysis = try hookAnalysis()
        let inferred = try metricVideo("inferred", ["deconstructionJson": analysis, "ctaText": "  ", "creativeFormat": " "])
        let manual = try metricVideo("manual", ["deconstructionJson": analysis, "ctaText": " Visit today ",
                                                "creativeFormat": " Green screen ", "brand": " Acme "])
        let style = try metricVideo("style", ["platform": "youtube", "creativeStyle": " App screen demo "])
        let plain = try metricVideo("short", ["platform": "youtube", "creativeFormat": "YouTube Short"])
        let empty = try metricVideo("empty", ["hookType": " ", "brand": "  ", "ctaText": " None detected "])
        let library = Library(videos: [inferred, manual, style, plain, empty])
        func rows(_ search: String) -> [HookBankHook] {
            HookBankRows(library: library, topic: nil, selectedHookType: nil, search: search).hooks
        }
        try expectEqual(rows("").map(\.id), [inferred.id, manual.id, style.id])
        for query in ["Try the sample", "split-screen"] { try expectEqual(rows(query).map(\.id), [inferred.id]) }
        for query in ["Visit today", "Green screen", "acme"] { try expectEqual(rows(query).map(\.id), [manual.id]) }
        let analyzed = try require(rows("try the sample").first)
        try expectEqual(analyzed.cta, "Try the sample")
        try expectEqual(analyzed.format, "Split-screen")
        try expectEqual(rows("save time").map(\.angle), ["Save time", "Save time"])
        try expectEqual(rows("app screen").map(\.id), [style.id])
    }

    static func testHookBankTeaserCopy() throws {
        for summary in ["  ", CreativeDeconstruction.metadataOnlySummary, " Actual hook "] {
            let analysis = try hookAnalysis(summary: summary, ocr: [" ", " First ", "", "Second", "Third", "Fourth", "Fifth"])
            for manualCTA in ["  ", " None detected "] {
                let video = try metricVideo("hook", ["deconstructionJson": analysis, "title": " Caption ", "ctaText": manualCTA])
                let rows = HookBankRows(library: Library(videos: [video]), topic: nil, selectedHookType: nil, search: "")
                let hook = try require(rows.hooks.first)
                let caption = summary == " Actual hook " ? "Actual hook" : "Caption"
                let expected = "First Second Third\n" + caption + (manualCTA == "  " ? "\nCTA: Try the sample" : "")
                try expectEqual(hook.headline, caption)
                try expectEqual(hook.openingText, "First · Second · Third · Fourth")
                try expectEqual(hook.teaserSeed?.copy, expected)
            }
        }
        let tagOnly = try metricVideo("label", ["brand": "Product", "title": " "])
        let label = try require(HookBankRows(library: Library(videos: [tagOnly]), topic: nil, selectedHookType: nil, search: "").hooks.first)
        try expectEqual(label.headline, "Post label")
        try expectEqual(label.teaserSeed, nil)
        let ctaOnly = try metricVideo("cta", ["ctaText": "Join today"])
        try expectEqual(HookBankHook(ctaOnly, topic: nil)?.teaserSeed?.copy, "CTA: Join today")
    }

    static func testHookBankTeaserTopic() throws {
        let path = "/tmp/tea.mov"
        let shared = try metricVideo("shared", ["topic": "Coffee", "hookType": "Demo", "title": "Steep slowly",
            "downloaded": true, "moviePath": path, "savedComments": [["commentId": "1", "text": "Please add tea", "scrapedAt": 2]],
            "windowMemberships": [["term": "Tea", "window": "tiktok", "status": "top50", "currentRank": 1,
                                    "firstSeenAt": 1, "lastSeenAt": 2, "daysSeen": 1]]])
        for topic: String? in ["Tea", nil] {
            let rows = HookBankRows(library: Library(videos: [shared]), topic: topic, selectedHookType: nil, search: "")
            let hook = try require(rows.hooks.first)
            let quote = try require(rows.quotes.first)
            let expected = topic ?? "Coffee"
            try expectEqual(hook.topic, expected)
            try expectEqual(quote.topic, expected)
            for (seed, copy) in [(try require(hook.teaserSeed), "Steep slowly"), (quote.teaserSeed, "Please add tea")] {
                let draft = seed.draft(replacing: priorTeaserDraft())
                try expectEqual(draft.topic, expected)
                try expectEqual(draft.storyboard?.topic, expected)
                try expectEqual(draft.script, copy)
                try expectEqual(draft.sourceVideoPath, path)
            }
        }
    }

    static func testHookBankRowRanking() throws {
        func comment(_ id: String, likes: Int) -> [String: Any] {
            ["commentId": id, "likes": likes, "text": "Please show sample \(id)", "scrapedAt": 2]
        }
        let comments = (0...100).map { comment(String(format: "%03d", $0), likes: 1) }
        let other = try metricVideo("a", ["platform": "youtube", "hookType": "Demo", "views": 2,
                                          "savedComments": [comment("000", likes: 9)]])
        let leader = try metricVideo("z", ["hookType": "Demo", "views": 3])
        for reverse in [false, true] {
            let first = try metricVideo("a", ["hookType": "Demo", "views": 2,
                "savedComments": reverse ? Array(comments.reversed()) : comments])
            let library = Library(videos: reverse ? [leader, first, other] : [other, first, leader])
            let rows = HookBankRows(library: library, topic: nil, selectedHookType: nil, search: "")
            try expectEqual(rows.hooks.map(\.id), [leader.id, first.id, other.id])
            try expectEqual(rows.quotes.count, 102)
            try expectEqual(rows.visibleQuotes.first?.id, CatalogQuote.ID(post: other.id, comment: "000"))
            try expectEqual(rows.visibleQuotes.dropFirst().map(\.id), (0..<99).map {
                CatalogQuote.ID(post: first.id, comment: String(format: "%03d", $0))
            })
            let searched = HookBankRows(library: library, topic: nil, selectedHookType: nil, search: "sample 100")
            try expectEqual(searched.visibleQuotes.map(\.id), [CatalogQuote.ID(post: first.id, comment: "100")])
        }
    }

    static func testHookBankEmptyResults() throws {
        let source = try metricVideo("source", ["topic": "Tea", "brand": "Leaves",
            "savedComments": [["commentId": "1", "text": "Which tea is this?", "scrapedAt": 2]]])
        let other = try metricVideo("empty", ["topic": "Coffee"])
        let library = Library(videos: [source, other])
        for (topic, query, hidden) in [(nil as String?, "missing", true), ("Coffee", "", true), ("Tea", " \n ", false)] {
            let rows = HookBankRows(library: library, topic: topic, selectedHookType: nil, search: query)
            try expectEqual(rows.hooksHiddenByFilters, hidden)
            try expectEqual(rows.quotesHiddenByFilters, hidden)
            try expectEqual(rows.hooks.isEmpty, hidden)
            try expectEqual(rows.quotes.isEmpty, hidden)
        }
        let empty = HookBankRows(library: Library(videos: [other]), topic: "Coffee", selectedHookType: nil, search: "missing")
        try expect(empty.hooks.isEmpty && !empty.hooksHiddenByFilters, "A library without hooks should show collection guidance")
        try expect(empty.quotes.isEmpty && !empty.quotesHiddenByFilters, "A library without usable quotes should show mining guidance")
    }
}

extension CatalogTests {
    static func testAdTagPickerChoices() throws {
        let saved = AdTagDraft(video: try metricVideo("one", ["hookType": " Cold open ", "creativeFormat": "Walkthrough"]))
        for (suggestions, custom) in [(CreativeDeconstructor.hookTypes, saved.hook),
                                      (CreativeDeconstructor.creativeFormats, saved.format)] {
            for current in [custom, suggestions[0], ""] {
                let choices = AdTagDraft.choices(suggestions, saved: custom, current: current)
                try expectEqual(choices, suggestions + [custom])
            }
            try expectEqual(AdTagDraft.choices(suggestions, saved: nil, current: ""), suggestions)
            try expectEqual(AdTagDraft.choices(suggestions, saved: custom, current: "Local edit"),
                            suggestions + [custom, "Local edit"])
        }
        var draft = saved
        draft.brand = "Acme"
        try expectEqual(draft.pendingFields(from: saved), [\.brand: "Acme"])
    }

    static func testAdTagFieldOwnership() throws {
        let original = AdTagDraft(video: try metricVideo("shared", ["ctaText": " Old CTA \n"]))
        var edited = original
        edited.brand = " Acme "
        edited.cta += " "
        try expectEqual(edited.pendingFields(from: original), [\.brand: "Acme"])
        let refreshed = AdTagDraft(video: try metricVideo("shared", ["ctaText": "New CTA"]))
        var pending: [AdTagDraft.Field: String] = [:]
        var rebased = edited.rebased(from: original, onto: refreshed, pending: &pending)
        try expectEqual(rebased.cta, "New CTA")
        try expectEqual(rebased.brand, " Acme ")
        try expectEqual(rebased.pendingFields(from: refreshed), [\.brand: "Acme"])
        rebased.cta = " \n"
        try expectEqual(rebased.pendingFields(from: refreshed), [\.brand: "Acme", \.cta: ""])
    }

    static func testAdTagNoChange() throws {
        let saved = AdTagDraft(video: try metricVideo("one", ["brand": "Acme", "hookType": "Demo"]))
        var draft = saved
        try expect(draft.pendingFields(from: saved).isEmpty, "Untouched draft offered a save")
        draft.hook = ""
        try expectEqual(draft.pendingFields(from: saved), [\.hook: ""])
        draft.hook = " Demo "
        draft.cta = "\n"
        try expect(draft.pendingFields(from: saved).isEmpty, "Reverted edits offered a save")
    }

    @MainActor static func testAdTagLiteralValues() async throws {
        try await withCatalog { store, runner in
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: file) }
            let analysis = CreativeDeconstruction(hookType: "Demo", hookSummary: "Opening", creativeFormat: "Tutorial",
                marketingAngle: "Speed", appRevealTiming: "Early", cta: "Join", onScreenHookText: [], transcriptExcerpt: "",
                generatedByModel: false)
            for (platform, id) in [("youtube", "-a123456789"), ("tiktok", "42")] {
                let payload: [String: Any] = ["platform": platform, "creator": "alice", "checkedAt": 1000,
                    "source": "test", "singlePost": true, "status": "complete", "videos": [["postId": id, "views": 42]]]
                try JSONSerialization.data(withJSONObject: payload).write(to: file)
                _ = try await runner(["record-check", file.path])
                try await store.reload()
                let video = try require(store.library.videos.first { $0.postId == id })
                try await store.tagVideo(video, brand: "--help", format: "-split", hook: "--", cta: "-20% today", deconstruction: analysis)
                let saved = try require(store.library.videos.first { $0.id == video.id })
                let row = try require(HookBankHook(saved, topic: nil))
                try expectEqual([row.brand, row.format, row.type, row.cta], ["--help", "-split", "--", "-20% today"])
                try expectEqual(saved.deconstruction, analysis)
                try await store.tagVideo(saved, brand: "", format: nil, hook: nil, cta: nil, deconstruction: nil)
                let cleared = try require(store.library.videos.first { $0.id == video.id })
                try expectEqual(cleared.brand, nil)
                try expectEqual(cleared.ctaText, "-20% today")
                try expectEqual(cleared.marketingFormat, "-split")
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testLiteralCatalogPostActions() async throws {
        try await withCatalog(httpLoader: { request in
            let url = try require(request.url)
            try expectEqual(url.path, "/oembed")
            return (Data(#"{"author_url":"https://www.youtube.com/@confirmed"}"#.utf8), makeHTTPResponse(url: url))
        }) { store, _ in
            let id = "-a123456789"
            let check: [String: Any] = ["platform": "youtube", "creator": "youtube_creator", "checkedAt": 1000,
                "source": "fixture", "singlePost": true, "status": "complete", "videos": [["postId": id, "views": 12]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            try await store.setFavorite(video, favorite: true)
            try await store.setAdOverride(video, state: .ad)
            try expectEqual(try await store.resolveYouTubeCreators([video], topic: "coffee"), 1)
            let movie = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mov")
            defer { try? FileManager.default.removeItem(at: movie) }
            try Data([42]).write(to: movie)
            await store.run(CatalogClient.attachMovieArguments(to: video.postKey, file: movie))?.value
            try expectEqual(store.error, nil)
            let saved = try require(store.library.videos.first { $0.postKey == video.postKey })
            try expectEqual(saved.favorite, true)
            try expectEqual(saved.adOverrideState, .ad)
            try expectEqual(saved.handle, CreatorHandle("confirmed"))
            try expectEqual(saved.localMedia.fileURL?.resolvingSymlinksInPath().path, movie.resolvingSymlinksInPath().path)
        }
    }

    @MainActor static func testLiteralCatalogTopic() async throws {
        try await withCatalog { store, _ in
            await store.updateTopicState("coffee", to: .saved)?.value
            await store.updateTopicState("--help", to: .saved)?.value
            try expectEqual(store.savedNiches, ["coffee", "--help"])
            await store.updateTopicState("--help", to: .archived)?.value
            try expectEqual(store.archivedTopics, ["--help"])
            try expectEqual(store.savedNiches, ["coffee"])
            await store.deleteTopic("--help")?.value
            try expectEqual(store.allSearchTerms, ["coffee"])
            try expectEqual(store.error, nil)
        }
    }

    @MainActor static func testLiteralCatalogKeywords() async throws {
        try await withCatalog { store, _ in
            let term = "--"
            try await store.addOpportunityKeyword(term: term, category: .frustration, phrase: "paywall")
            try await store.addOpportunityKeyword(term: term, category: .frustration, phrase: "-cost")
            try expectEqual(Set(store.library.customKeywords(forTerm: term).map(\.phrase)), ["paywall", "-cost"])
            try await store.removeOpportunityKeyword(term: term, category: .frustration, phrase: "-cost")
            try expectEqual(store.library.customKeywords(forTerm: term).map(\.phrase), ["paywall"])
        }
    }

    @MainActor static func testLiteralCatalogDownload() async throws {
        try await withCatalog { store, runner in
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            _ = try await runner(["media-folder", root.path])
            let topic = "-sale", id = "first000001", handle = CreatorHandle("-maker")
            let url = "https://www.youtube.com/shorts/" + id
            do {
                _ = try await store.downloadVideo(MediaDownloadCommand(bucket: .ad, url: url, topic: topic, handle: handle,
                    credential: .file(path: "-missing-" + UUID().uuidString)))
                throw TestFailure(description: "Accepted a missing cookie file")
            } catch {
                try expect(error.localizedDescription.contains("opening cookie file"), error.localizedDescription)
            }

            _ = try await runner(["export-hashtags", "--platform", "youtube", "--", topic])
            let folder = try require(fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                .first { $0.lastPathComponent.hasPrefix("sale~") })
            let lesson = folder.appending(path: "maker/youtube/Ads/" + id)
            try fm.createDirectory(at: lesson, withIntermediateDirectories: true)
            let movie = lesson.appending(path: "source.mp4")
            try Data([1, 2, 3]).write(to: movie)
            let check: [String: Any] = ["platform": "youtube", "creator": handle.rawValue, "source": "fixture",
                "checkedAt": 1000, "status": "complete", "singlePost": true,
                "videos": [["postId": id, "topic": "coffee", "moviePath": movie.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let saved = try await store.downloadVideo(MediaDownloadCommand(bucket: .ad, url: url, topic: topic, handle: handle, credential: nil))
            try expectEqual(URL(fileURLWithPath: saved.savedPath).resolvingSymlinksInPath().path, movie.resolvingSymlinksInPath().path)
            try expectEqual(store.library.videos.first?.creativeFormat, "YouTube Short")
            try expectEqual(try Data(contentsOf: movie), Data([1, 2, 3]))
        }
    }

    @MainActor static func testLiteralCatalogAccounts() async throws {
        try await withCatalog { store, _ in
            await store.run(CreatorAccountCommand.track("-maker").arguments)?.value
            let creator = try require(store.library.creators.first)
            try expectEqual(creator.primaryAccount?.handle, CreatorHandle("-maker"))
            try await store.saveCreatorAccount(.setTracking(CreatorHandle("-maker"), .tiktok, .set(content: false, ads: true)))
            let tracked = try require(store.library.creators.first)
            try expectEqual(tracked.tracksContent, false)
            try expectEqual(tracked.tracksAds, true)
            await store.run(CreatorAccountCommand.link(creatorID: creator.id, handle: "-studio", platform: .youtube).arguments)?.value
            await store.run(CreatorAccountCommand.markChecked(CreatorHandle("-studio"), .youtube).arguments)?.value
            try expectEqual(store.error, nil)
            try expectEqual(store.library.creators.map(\.id), [creator.id])
            let accounts = try require(store.library.creators.first).accounts
            let checked = try require(accounts.first { $0.platform == .youtube })
            try expectEqual(checked.handle, CreatorHandle("-studio"))
            try expect(checked.lastAccountCheck != nil, "Expected a completed check on the linked account")
            try expectEqual(accounts.first { $0.platform == .tiktok }?.lastAccountCheck, nil)
        }
    }

    @MainActor static func testLiteralPlaylistInput() async throws {
        try await withCatalog { store, runner in
            var opened = [String]()
            await store.importPlaylist(link: "--help") { opened.append($0) }?.value
            let error = try require(store.error)
            try expect(error.contains("Paste a TikTok creator playlist link."), error)
            try expect(!error.contains("Playlist saved."), error)
            try expectEqual(opened, [])
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).playlists.map(\.id), [])
        }
    }
}

extension CatalogTests {
    private static func browseAd(_ id: String, _ fields: [String: Any] = [:]) throws -> Video {
        try metricVideo(id, ["adOverride": true].merging(fields) { _, value in value })
    }

    static func testAdBrowseTagChoices() throws {
        let first = try browseAd("a", ["brand": " Studio ", "creativeFormat": " Demo "])
        let second = try browseAd("b", ["brand": "studio", "creativeFormat": "demo"])
        let untagged = try browseAd("other", ["brand": "  "])
        func browse(_ videos: [Video]) -> AdExplorerRows {
            AdExplorerRows(videos: videos, platform: .tiktok, scope: .anonymous, topic: nil,
                           brand: "STUDIO", format: "demo", now: Date(timeIntervalSince1970: 1000))
        }
        for videos in [[first, second, untagged], [untagged, second, first]] {
            let rows = browse(videos)
            try expectEqual(rows.brands.choices, ["Studio"])
            try expectEqual(rows.formats.choices, ["Demo"])
            try expectEqual(rows.brands.selection, "Studio")
            try expectEqual(rows.formats.selection, "Demo")
            try expectEqual(rows.visible.map(\.postId), ["a", "b"])
        }
        let renamed = browse([untagged, second])
        try expectEqual(renamed.brands.selection, "studio")
        try expectEqual(renamed.visible.map(\.postId), ["b"])
        let cleared = browse([untagged])
        try expectEqual(cleared.brands.selection, nil)
        try expectEqual(cleared.formats.selection, nil)
        try expectEqual(cleared.visible.map(\.postId), ["other"])
    }

    static func testAdBrowseRankings() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let ids = ["a", "b", "c", "d", "e", "f"]
        for metrics: [String: Any] in [[:], ["likes": 3, "views": 6, "shares": 1, "daysActive": 7, "publishedAt": 900]] {
            let ties = try ids.map { try browseAd($0, metrics) }
            for pivot in ties.indices {
                let rotated = Array(ties[pivot...] + ties[..<pivot])
                for order in AdSort.allCases {
                    let rows = AdExplorerRows(videos: rotated, platform: .tiktok, scope: .anonymous, topic: nil, sort: order, now: now)
                    try expectEqual(rows.visible.map(\.postId), ids, order.rawValue)
                    try expectEqual(rows.briefSources(checked: [], inspected: nil).map(\.postId), Array(ids.prefix(5)), order.rawValue)
                }
            }
        }
        let highViews = try browseAd("a", ["views": 200, "likes": 1, "shares": 2, "daysActive": 3, "publishedAt": 0])
        let recent = try browseAd("z", ["views": 90, "likes": 20, "shares": 11, "daysActive": 13, "publishedAt": 250_000])
        let rankings: [(AdSort, String)] = [(.views, "a"), (.velocity, "z"), (.daysActive, "z"), (.likeRate, "z"),
                                            (.likes, "z"), (.shares, "z"), (.newest, "z"), (.outlierScore, "a")]
        for (order, winner) in rankings {
            let rows = AdExplorerRows(videos: [recent, highViews], platform: .tiktok, scope: .anonymous, topic: nil,
                                      sort: order, now: Date(timeIntervalSince1970: 260_000))
            try expectEqual(rows.visible.first?.postId, winner, order.rawValue)
        }
    }

    static func testAdBrowseDownloadEligibility() throws {
        let a = try browseAd("a"), b = try browseAd("b")
        let attached = try browseAd("a", ["downloaded": true, "moviePath": "/tmp/ad.mp4"])
        let chosen = Set([a.id, b.id])
        func rows(_ videos: [Video], _ download: DownloadFilter = .all) -> AdExplorerRows {
            AdExplorerRows(videos: videos, platform: .tiktok, scope: .anonymous, topic: nil, download: download, now: .distantPast)
        }
        try expectEqual(rows([a, b]).selectedDownloads(chosen).map(\.id), [a.id, b.id])
        let refreshed = rows([attached, b])
        try expectEqual(refreshed.visible.map(\.id), [a.id, b.id])
        try expectEqual(refreshed.eligibleDownloads, [b.id])
        try expectEqual(refreshed.selectedDownloads(chosen).map(\.id), [b.id])
        let savedOnly = rows([attached, b], .saved)
        let checked = savedOnly.selectedDownloads(chosen)
        try expect(checked.isEmpty, "An invisible checkbox must not dispatch a download")
        let inspected = try require(savedOnly.visible.first { $0.id == a.id })
        try expectEqual(savedOnly.briefSources(checked: checked, inspected: inspected).first?.moviePath, "/tmp/ad.mp4")
    }

    static func testAdBrowseCohortReuse() throws {
        let peers = try ["a", "b", "c"].map { try browseAd($0, ["topic": "tea", "views": 10]) }
        let winner = try browseAd("winner", ["topic": "tea", "views": 200, "brand": "Studio"])
        let unrelated = try browseAd("other", ["topic": "coffee", "views": 999])
        var cohorts: [[String]] = []
        let rows = AdExplorerRows(videos: peers + [winner, unrelated], platform: .tiktok, scope: .anonymous,
                                  topic: "tea", brand: "studio", outliersOnly: true, sort: .outlierScore,
                                  now: .distantPast) { items in
            cohorts.append(items.map(\.id.postId))
            return CohortOutlierDetector.detect(in: items)
        }
        try expectEqual(rows.visible.map(\.id), [winner.id])
        try expectEqual(rows.outliers[winner.id]?.best?.multiplier, 20)
        try expectEqual(rows.briefSources(checked: [], inspected: nil).map(\.id), [winner.id])
        try expectEqual(cohorts, [["a", "b", "c", "winner"]])
    }

    static func testAdBrowseEmptyReasons() throws {
        let now = Date(timeIntervalSince1970: 1000)
        let peers = try ["a", "b", "c"].map { try browseAd($0, ["views": 10, "topic": "tea"]) }
        let winner = try browseAd("z", ["views": 80, "topic": "tea"])
        func reason(_ videos: [Video], scope: SessionDataScope = .anonymous, topic: String? = nil,
                    download: DownloadFilter = .all, outliers: Bool = false) -> AdExplorerRows.EmptyReason? {
            AdExplorerRows(videos: videos, platform: .tiktok, scope: scope, topic: topic, download: download,
                           outliersOnly: outliers, now: now).emptyReason
        }
        try expectEqual(reason([]), .platform)
        try expectEqual(reason(peers, scope: .account("Work")), .source)
        try expectEqual(reason(peers, scope: .account("Work"), topic: "coffee"), .filters)
        try expectEqual(reason(peers, topic: "coffee", outliers: true), .filters)
        try expectEqual(reason(peers, outliers: true), .noOutliers)
        try expectEqual(reason(peers), nil)
        try expectEqual(reason(peers + [winner], download: .saved, outliers: true), .filters)
        try expectEqual(reason(peers + [winner], outliers: true), nil)
    }

    static func testAdBrowseTopicSource() throws {
        let tea = try browseAd("tea", ["topic": "tea"])
        let coffee = try browseAd("coffee", ["topic": "coffee", "sessionMode": "authenticated", "sessionLabel": "Work"])
        let organic = try metricVideo("organic", ["topic": "coffee"])
        let videos = [tea, coffee, organic]
        let matches = AdTopics.sourcePredicate(for: "COFFEE")
        let scopes = SessionDataScope.availableScopes(in: videos, matching: matches)
        try expectEqual(scopes.map(\.scope), [.account("Work")])
        try expectEqual(scopes.map(\.count), [1])
        let preferred = SessionDataScope.preferredScope(assignedAccountNames: [], videos: videos, matching: matches)
        let rows = AdExplorerRows(videos: videos, platform: .tiktok, scope: preferred, topic: "COFFEE", now: .distantPast)
        try expectEqual(rows.visible.map(\.id), [coffee.id])
        let absent = AdExplorerRows(videos: videos, platform: .tiktok, scope: .anonymous, topic: "cocoa", now: .distantPast)
        try expectEqual(absent.topics, ["cocoa", "tea"])
        try expectEqual(absent.visible.count, 0)
        try expectEqual(AdTopics.retainedTopic("coffee", on: .tiktok, in: videos), "coffee")
        try expectEqual(AdTopics.retainedTopic("coffee", on: .youtube, in: videos), nil)
        try expectEqual(AdTopics.retainedTopic("coffee", on: .tiktok, in: [tea, organic]), nil)
    }

    @MainActor static func testAdBrowseActiveSessions() throws {
        let suite = UUID().uuidString
        let defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        ResearchSessionStore.saveProfiles([
            ResearchSessionProfile(id: "yt", name: "YT", platform: .youtube, authFilePath: ""),
            ResearchSessionProfile(id: "tt", name: "TT", platform: .tiktok, authFilePath: "")
        ], defaults: defaults)
        try ResearchSessionStore.setActiveProfileID("yt", for: .youtube, defaults: defaults)
        try ResearchSessionStore.setActiveProfileID("tt", for: .tiktok, defaults: defaults)
        let selections = ResearchSessionStore.activeProfileIDs(defaults: defaults)
        try expectEqual(selections[.youtube], "yt")
        try expectEqual(selections[.tiktok], "tt")
        try ResearchSessionStore.setActiveProfileID(nil, for: .youtube, defaults: defaults)
        try expectEqual(ResearchSessionStore.activeProfileIDs(defaults: defaults), [.tiktok: "tt"])
    }

    static func testAdBrowseCookieFile() throws {
        var checked: [String] = []
        func label(_ platform: Platform, _ path: String) -> String? {
            AdCookiePicker.label(for: platform, fallbackPath: path) {
                checked.append($0)
                return $0 == "/test/tiktok.txt"
            }
        }
        try expectEqual(label(.youtube, "/test/tiktok.txt"), nil)
        try expectEqual(label(.tiktok, ""), "Cookie File")
        try expectEqual(label(.tiktok, "/missing"), "Cookie File")
        try expectEqual(label(.tiktok, "/test/tiktok.txt"), "tiktok.txt")
        try expectEqual(checked, ["/missing", "/test/tiktok.txt"])
    }
}

extension CatalogTests {
    @MainActor static func testSubmittedAdBatch() async throws {
        let coordinator = AdExplorerCoordinator(), gate = AsyncGate()
        let first = try metricVideo("101", ["topic": "tea"])
        let second = try metricVideo("102", [:])
        var account = "Work"
        var routedTopics: [String?] = [], sent: [MediaDownloadCommand] = [], saved: [PostKey] = []
        let task = try require(coordinator.download([first, second], selectedTopic: "coffee", resolve: { _, topic, _ in
            routedTopics.append(topic)
            return .account(label: account, cookies: Data(account.utf8))
        }, save: { command in
            sent.append(command)
            if sent.count == 1 { try await gate.signalStartedAndWait() }
            return MediaDownloadReceipt(savedPath: "/movie")
        }, didSave: { saved.append($0) }))
        await gate.waitUntilStarted()
        account = "Personal"
        await gate.releaseAll()
        await task.value
        try expectEqual(routedTopics, ["tea", "coffee"])
        try expectEqual(sent.map(\.topic), ["tea", "coffee"])
        try expectEqual(sent.map { $0.credential?.label }, ["Work", "Work"])
        try expectEqual(sent.compactMap(\.credential), Array(repeating: .account(label: "Work", cookies: Data("Work".utf8)), count: 2))
        try expectEqual(saved, [first.id, second.id])
        try expectEqual(coordinator.status, .succeeded("Downloaded 2 of 2 ads."))
    }

    @MainActor static func testAdURLAdmissionAndRouting() async throws {
        let coordinator = AdExplorerCoordinator(), gate = AsyncGate()
        let url = "  https://youtu.be/abc12345  "
        let first = try require(coordinator.runOperation(activity: "Busy") {
            try? await gate.signalStartedAndWait()
            return .succeeded("Done")
        })
        await gate.waitUntilStarted()
        var topics: [String?] = [], platforms: [Platform] = [], sent: [MediaDownloadCommand] = []
        func submit(_ topic: String) throws -> Task<Void, Never>? {
            try coordinator.download(url: url, topic: topic, resolve: { platform, requested, _ in
                topics.append(requested)
                platforms.append(platform)
                return requested.map { .account(label: $0, cookies: Data($0.utf8)) }
            }, save: { command in
                sent.append(command)
                return MediaDownloadReceipt(savedPath: "/movie")
            })
        }
        try expect(try submit(" coffee ") == nil, "A busy submission must keep the form open")
        try expectEqual(topics.count, 0)
        await gate.releaseAll()
        await first.value
        for topic in [" coffee ", "   "] {
            let admitted = try require(submit(topic))
            await admitted.value
        }
        try expectEqual(topics, ["coffee", nil])
        try expectEqual(platforms, [.youtube, .youtube])
        try expectEqual(sent.map(\.topic), topics)
        try expectEqual(sent.map(\.credential), [.account(label: "coffee", cookies: Data("coffee".utf8)), nil])
        try expectEqual(sent.map(\.url), Array(repeating: "https://youtu.be/abc12345", count: 2))
    }

    @MainActor static func testAdURLRecoveryAndCredentials() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func profile(_ id: String, _ platform: Platform) throws -> ResearchSessionProfile {
            let file = root.appending(path: id + ".txt")
            try Data((platform == .youtube ? "SID=fixture" : "sessionid=fixture").utf8).write(to: file)
            return ResearchSessionProfile(id: id, name: id, platform: platform, authFilePath: file.path)
        }
        let yt = try profile("Studio", .youtube), tt = try profile("Work", .tiktok)
        ResearchSessionStore.saveProfiles([yt, tt.withExpired(true)], defaults: defaults)
        try ResearchSessionStore.setActiveProfileID(yt.id, for: .youtube, defaults: defaults)
        try ResearchSessionStore.setActiveProfileID(tt.id, for: .tiktok, defaults: defaults)
        let coordinator = AdExplorerCoordinator()
        let draftURL = "https://www.tiktok.com/@author/video/123", draftTopic = "coffee"
        var sent: [MediaDownloadCommand] = []
        func submit() throws -> Task<Void, Never>? {
            try coordinator.download(url: draftURL, topic: draftTopic, resolve: { platform, topic, creator in
                try MediaDownloadCredential.resolve(platform: platform, topic: topic, creatorID: creator,
                                                 fallback: yt.authFilePath, defaults: defaults)
            }, save: { command in
                sent.append(command)
                return MediaDownloadReceipt(savedPath: "/movie")
            })
        }
        do {
            _ = try submit()
            throw TestFailure(description: "An expired selected account must request sign-in")
        } catch let recovery as MediaDownloadSignIn {
            try expectEqual(recovery.platform, .tiktok)
        }
        try expectEqual(sent.count, 0)
        try expectEqual(coordinator.status, .idle)
        ResearchSessionStore.saveProfiles([yt, tt], defaults: defaults)
        await (try require(submit())).value
        try expectEqual(sent, [MediaDownloadCommand(bucket: .ad, url: draftURL, topic: draftTopic, handle: nil,
                                                  credential: .account(label: "Work", cookies: Data(try require(tt.loadHeaderValue()).utf8)))])
        try ResearchSessionStore.setActiveProfileID(nil, for: .youtube, defaults: defaults)
        try ResearchSessionStore.setAssignedProfileID(yt.id, forTopic: "coffee", platform: .youtube, defaults: defaults)
        func resolve(_ platform: Platform, _ topic: String?) throws -> MediaDownloadCredential? {
            try MediaDownloadCredential.resolve(platform: platform, topic: topic, creatorID: nil,
                                             fallback: tt.authFilePath, defaults: defaults)
        }
        try expectEqual(try resolve(.youtube, "coffee")?.label, "Studio")
        try expectEqual(try resolve(.youtube, nil), nil)
        try ResearchSessionStore.setActiveProfileID(nil, for: .tiktok, defaults: defaults)
        try expectEqual(try resolve(.tiktok, nil), .file(path: tt.authFilePath))
    }

    @MainActor static func testAdPostAdmission() async throws {
        let coordinator = AdExplorerCoordinator()
        var resolutions = 0, sends = 0
        let valid = ["https://m.youtube.com/watch?v=abc123&t=40", "https://youtu.be/abc123",
                     "https://www.youtube.com/shorts/abc123", "https://www.youtube.com/embed/abc123",
                     "https://www.youtube-nocookie.com/embed/abc123"]
        for url in valid { try expectEqual(MediaDownloadCommand.post(in: url), PostKey(platform: .youtube, postId: "abc123")) }
        try expectEqual(MediaDownloadCommand.post(in: "https://www.tiktok.com/@a.b/video/123?lang=en"),
                        PostKey(platform: .tiktok, postId: "123"))
        for url in ["hello", "https://example.org", "https://youtube.com/@channel", "https://www.tiktok.com/",
                    "https://youtube.com/watch?v=a", "https://youtube.com/watch?v=abc123&v=xyz789",
                    "https://www.tiktok.com/@author/video/title"] {
            let task = try coordinator.download(url: url, topic: "", resolve: { _, _, _ in resolutions += 1; return nil },
                                                save: { _ in sends += 1; return MediaDownloadReceipt(savedPath: "/movie") })
            try expect(task == nil, "Expected local validation for " + url)
        }
        try expectEqual(resolutions, 0)
        try expectEqual(sends, 0)
        try await withCatalog { store, _ in
            let check: [String: Any] = ["platform": "youtube", "creator": "author", "source": "fixture",
                "status": "complete", "checkedAt": 1000,
                "videos": [["postId": "clip", "title": "#ad"], ["postId": "abc123", "title": "#ad"]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let rows = AdExplorerRows(videos: store.library.videos, platform: .youtube, scope: .anonymous,
                                      topic: nil, now: Date(timeIntervalSince1970: 1000))
            let chosen = rows.selectedDownloads(Set(store.library.videos.map(\.id)))
            try expectEqual(Set(chosen.map(\.postId)), ["clip", "abc123"])
            let bad = try metricVideo("abc123&other=value", ["platform": "youtube"])
            var saved: [PostKey] = []
            await (try require(coordinator.download(chosen + [bad], selectedTopic: nil,
                resolve: { _, _, _ in resolutions += 1; return nil },
                save: { command in
                    sends += 1
                    try expectEqual(command.url, "https://www.youtube.com/watch?v=abc123")
                    return MediaDownloadReceipt(savedPath: "/movie")
                }, didSave: { saved.append($0) }))).value
            try expectEqual(resolutions, 1)
            try expectEqual(sends, 1)
            try expectEqual(saved, [PostKey(platform: .youtube, postId: "abc123")])
            try expectEqual(coordinator.status, .partial(message: "Downloaded 1 of 3 ads.",
                warning: "Cannot construct a download URL for clip.\nCannot construct a download URL for abc123&other=value."))
        }
    }

    @MainActor static func testCancelledAdDownloadEffects() async throws {
        let coordinator = AdExplorerCoordinator(), gate = AsyncGate()
        var sends = 0, saved: [PostKey] = []
        let post = try metricVideo("123", [:])
        func start() throws -> Task<Void, Never> {
            try require(coordinator.download([post], selectedTopic: nil, resolve: { _, _, _ in nil }, save: { _ in
                sends += 1
                // The external command can still acknowledge a save after the waiter was cancelled.
                try? await gate.signalStartedAndWait()
                return MediaDownloadReceipt(savedPath: "/old")
            }, didSave: { saved.append($0) }))
        }
        let queued = try start()
        coordinator.cancel()
        await queued.value
        try expectEqual(sends, 0)
        let running = try start()
        await gate.waitUntilStarted()
        coordinator.cancel()
        let next = try require(coordinator.runOperation(activity: "New") { .succeeded("Replacement") })
        await running.value
        await next.value
        try expectEqual(sends, 1)
        try expectEqual(saved, [])
        try expectEqual(coordinator.status, .succeeded("Replacement"))
    }

    @MainActor static func testAdDownloadReceipts() async throws {
        let log = RecordingBox<[String]>()
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = CatalogStore(cliRunner: { args in
            await log.append(args)
            if args.first == "library" { throw NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "offline"]) }
            if args.last?.contains("/202") == true {
                throw NSError(domain: "fixture", code: 2, userInfo: [NSLocalizedDescriptionKey: "transfer rejected"])
            }
            return Data(#"{"savedPath":"/media/source.mp4","publicationError":"export blocked"}"#.utf8)
        }, defaults: defaults)
        let coordinator = AdExplorerCoordinator(), a = try metricVideo("101", [:]), b = try metricVideo("202", [:])
        let credential = MediaDownloadCredential.account(label: "Work", cookies: Data("sessionid=test".utf8))
        let resolve: AdExplorerCoordinator.Resolve = { _, _, _ in credential }
        await (try require(coordinator.download(url: "https://www.tiktok.com/@101/video/101", topic: "coffee",
                                                resolve: resolve, save: store.downloadVideo))).value
        let issues = ["Could not publish topic exports. export blocked", "Could not refresh the catalog. offline"]
        try expectEqual(coordinator.status, .partial(message: "Saved to /media/source.mp4", warning: issues.joined(separator: "\n")))
        var saved: [PostKey] = []
        await (try require(coordinator.download([a, b], selectedTopic: nil, resolve: resolve, save: store.downloadVideo,
                                                didSave: { saved.append($0) }))).value
        let details = issues.map { "@101 (101): " + $0 } + ["@202 (202): transfer rejected"]
        try expectEqual(coordinator.status, .partial(message: "Downloaded 1 of 2 ads.", warning: details.joined(separator: "\n")))
        try expectEqual(saved, [a.id])
        let calls = await log.snapshot()
        try expectEqual(calls.compactMap(\.first), ["download-url", "library", "download-url", "library", "download-url"])
        try expect(calls[0].contains("--session-label=Work") && calls[0].contains { $0.hasPrefix("--cookie-file=") }
                   && calls[0].contains("--report"), "Expected a named download receipt request")
    }
}

extension CatalogTests {
    @MainActor static func testGalleryMovieCommand() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "session ")
        try Data("SID=fixture; sessionid=fixture".utf8).write(to: file)
        try Data("unrelated".utf8).write(to: root.appending(path: "session"))
        var picks = 0
        func command(_ post: Video) throws -> MediaDownloadCommand {
            try CatalogMovieDownload.command(for: post, defaults: defaults) { picks += 1; return file.path }
        }
        let youtube = try metricVideo("abcd1234", ["platform":"youtube", "topic":"tea", "title":"#shorts"])
        let tiktok = try metricVideo("1234", ["topic":"tea", "adOverride":true])
        let invalid = try metricVideo("clip", ["platform":"youtube"])
        do {
            _ = try command(invalid)
            throw TestFailure(description: "Accepted a catalog-only post ID")
        } catch let error as URLError { try expectEqual(error.code, .badURL) }
        let anonymous = try command(youtube)
        try expectEqual(anonymous.url, "https://www.youtube.com/watch?v=abcd1234")
        try expectEqual(anonymous.bucket, .content)
        try expectEqual(anonymous.credential, nil)
        try expectEqual(picks, 0)
        let external = try command(tiktok)
        try expectEqual(external.bucket, .ad)
        try expectEqual(external.credential, .file(path: file.path))
        try expectEqual(try command(tiktok), external)
        try expectEqual(picks, 1, "Only the first TikTok download should need the picker")

        for post in [youtube, tiktok] {
            func profile(_ id: String) -> ResearchSessionProfile {
                ResearchSessionProfile(id: id, name: id, platform: post.platform, authFilePath: file.path)
            }
            let owner = profile("Owner"), topic = profile("Topic"), active = profile("Active")
            ResearchSessionStore.saveProfiles([owner, topic, active], defaults: defaults)
            try ResearchSessionStore.setActiveProfileID(active.id, for: post.platform, defaults: defaults)
            try expectEqual(try command(post).credential?.label, active.name)
            try ResearchSessionStore.setAssignedProfileID(topic.id, forTopic: "tea", platform: post.platform, defaults: defaults)
            try expectEqual(try command(post).credential?.label, topic.name)
            try ResearchSessionStore.setAssignedProfileID(owner.id, forCreatorID: post.creatorId, platform: post.platform, defaults: defaults)
            let selected = try command(post)
            try expectEqual(selected.credential?.label, owner.name)
            let expectedJar = try require(owner.loadHeaderValue())
            _ = try await CatalogClient.downloadVideo(selected) { args in
                let path = try require(args.first { $0.hasPrefix("--cookie-file=") }).dropFirst("--cookie-file=".count)
                try expectEqual(try String(contentsOfFile: String(path), encoding: .utf8), expectedJar)
                try expect(args.contains("--session-label=Owner"), "The cookie selected from the exact source path must travel with its account")
                return Data(#"{"savedPath":"/media/source.mp4"}"#.utf8)
            }
            ResearchSessionStore.saveProfiles([owner.withExpired(true), topic, active], defaults: defaults)
            do {
                _ = try command(post)
                throw TestFailure(description: "An expired creator profile silently changed download routes")
            } catch let issue as MediaDownloadSignIn { try expectEqual(issue.platform, post.platform) }
        }
        try expectEqual(picks, 1)
    }

    @MainActor static func testGalleryDownloadWarnings() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            let folder = root.appending(path: "tea/maker/youtube/Content/first000001")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try await runner(["media-folder", root.path])
            let movie = folder.appending(path: "source.mp4")
            try Data([42]).write(to: movie)
            let payload: [String: Any] = ["platform":"youtube", "creator":"maker", "source":"fixture",
                "checkedAt":1000, "status":"complete", "singlePost":true,
                "videos":[["postId":"first000001", "topic":"tea", "moviePath":movie.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: payload))
            let export = root.appending(path: "tea/youtube/hashtags.json")
            try FileManager.default.removeItem(at: export)
            try FileManager.default.createDirectory(at: export, withIntermediateDirectories: false)
            let scope = UUID().uuidString, defaults = try require(UserDefaults(suiteName: scope))
            defer { defaults.removePersistentDomain(forName: scope) }
            let command = try CatalogMovieDownload.command(for: require(store.library.videos.first), defaults: defaults)
            let unavailable = CatalogStore(cliRunner: { args in
                if args == ["library"] { throw URLError(.notConnectedToInternet) }
                return try await runner(args)
            }, defaults: defaults)
            let result = try await CreativeToolResult.download { try await unavailable.downloadVideo(command) }
            guard case .savedWithWarnings(let message) = result.status else {
                throw TestFailure(description: "Lost the acknowledged organic download")
            }
            try expect(message.contains("/Content/first000001/source.mp4") && message.contains("publish topic exports")
                       && message.contains("refresh the catalog"), message)
            try expectEqual(try Data(contentsOf: movie), Data([42]))
            try await store.reload()
            try expectEqual(store.library.videos.first?.downloaded, true)
        }
    }

    @MainActor static func testGalleryPickerDismissal() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let post = try metricVideo("123", [:])
        var selections = 0, transfers = 0
        func download(_ post: Video) async throws -> MediaDownloadReceipt {
            _ = try CatalogMovieDownload.command(for: post, defaults: defaults) { selections += 1; return nil }
            transfers += 1
            return MediaDownloadReceipt(savedPath: "/unexpected")
        }
        let result = try await CreativeToolResult.download { try await download(post) }
        try expectEqual(result.status, .idle)
        let batch = BatchDeconstructionRunner()
        let deps = BatchDeconstructionDependencies(downloadVideo: download, latestVideo: { _ in post },
            deconstruct: { _ in throw TestFailure(description: "Unexpected analysis") },
            reconcileLesson: { _ in }, tagVideo: { _, _ in CreativeTagReceipt() })
        await batch.start(videos: [post], dependencies: deps)?.value
        guard case .finished(0, 0, true, _) = batch.state else { throw TestFailure(description: "Picker dismissal counted as failure") }
        try expectEqual(selections, 2)
        try expectEqual(transfers, 0)
    }

    @MainActor static func testBatchDownloadWarnings() async throws {
        let posts = try ["101","102","103"].map { try metricVideo($0, [:]) }
        let attached = try metricVideo("101", ["downloaded":true, "moviePath":"/101/source.mp4"])
        let analysis = CreativeDeconstruction(hookType:"Demo", hookSummary:"Coffee", creativeFormat:"Demo", marketingAngle:"",
            appRevealTiming:"", cta:"", onScreenHookText:[], transcriptExcerpt:"", generatedByModel:false)
        var library = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
        var saved: [PostKey] = []
        let attempts = RecordingBox<PostKey>()
        let runner = BatchDeconstructionRunner()
        let deps = BatchDeconstructionDependencies(downloadVideo: { post in
            switch post.postId {
            case "101":
                library[post.id] = attached
                return MediaDownloadReceipt(savedPath: "/101/source.mp4", publicationError: "export unavailable")
            case "102": return MediaDownloadReceipt(savedPath: "/102/source.mp4", reloadError: "reload unavailable")
            default: throw URLError(.resourceUnavailable)
            }
        }, latestVideo: { library[$0] }, deconstruct: { post in await attempts.append(post.id); return analysis }, reconcileLesson: { _ in },
        tagVideo: { post, _ in saved.append(post.id); return CreativeTagReceipt() })
        await runner.start(videos: posts, dependencies: deps)?.value
        let analyzed = await attempts.snapshot()
        try expectEqual(analyzed, [posts[0].id])
        try expectEqual(saved, analyzed)
        guard case .finished(1, 2, false, let summary) = runner.state else { throw TestFailure(description: "Wrong batch totals") }
        for detail in ["tiktok:101", "export unavailable", "/102/source.mp4", "reload unavailable", "no attachment",
                       "tiktok:103", URLError(.resourceUnavailable).localizedDescription] {
            try expect(summary.contains(detail), summary)
        }
    }
}

extension CatalogTests {
    static func testCreativeOpeningFrames() async throws {
        let asset = AVURLAsset(url: URL(fileURLWithPath: "fixtures/role-study.mp4"))
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let late = try await generator.image(at: CMTime(seconds: 3.2, preferredTimescale: 600))
        try expect(late.actualTime.seconds >= 3, "Fixture has no post-opening frame")
        let early = try await generator.image(at: .zero)
        var actual = [early.actualTime, CMTime(seconds: 2.99, preferredTimescale: 600),
                      CMTime(seconds: 3, preferredTimescale: 600), late.actualTime]
        var requests: [Double] = []
        var recognized = 0
        let lines = try await CreativeDeconstructor.openingOCR { requested in
            requests.append(requested.seconds)
            let time = actual.removeFirst()
            return (time.seconds >= 3 ? late.image : early.image, time)
        } recognize: { _ in
            recognized += 1
            return ["Shared", "line \(recognized)"]
        }
        try expectEqual(requests.count, 4)
        try expect(requests.allSatisfy { $0 >= 0 && $0 < 3 }, "Out-of-window frame requested")
        try expectEqual(lines, ["Shared", "line 1", "line 2"])
        var frames = 0
        let bounded = try await CreativeDeconstructor.openingOCR { _ in
            frames += 1
            return early
        } recognize: { _ in (1...14).map { "Line \($0)" } }
        try expectEqual(frames, 1)
        try expectEqual(bounded, (1...12).map { "Line \($0)" })
    }

    static func testCreativeFallbackEvidence() throws {
        for title in ["Happy pottery", "Country walks", "Poverty in Appalachia", "Demographics", ""] {
            let video = try metricVideo("42", ["title": title])
            let result = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: [], speech: CreativeSpeech())
            try expectEqual([result.hookType, result.creativeFormat, result.cta, result.appRevealTiming],
                            ["Other", "Other", "None detected", "Not explicitly detected"], title)
        }
        let video = try metricVideo("42", ["title": "Link in"])
        let split = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["bio"], speech: CreativeSpeech())
        try expectEqual(split.cta, "None detected")
        for (line, hook, cta) in [("POV: Try it free!", "POV", "Try it free"),
                                 ("Learn how to paint. Link in bio.", "Tutorial", "Link in bio"),
                                 ("Struggling? Download the app.", "Problem / Agitation", "Download the app"),
                                 ("App screen demo", "Demo-first", "None detected"),
                                 ("Try it today", "Other", "Try it today"),
                                 ("Try it for free", "Other", "Try it for free"),
                                 ("DOWNLOAD NOW", "Other", "DOWNLOAD NOW")] {
            let result = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: [line], speech: CreativeSpeech())
            try expectEqual([result.hookType, result.cta], [hook, cta])
            if line == "App screen demo" {
                try expectEqual(result.creativeFormat, "App screen demo")
                try expectEqual(result.appRevealTiming, "Mentioned in opening")
            }
        }
    }

    static func testCreativeTimedSpeech() throws {
        let video = try metricVideo("42", ["title": "Tea"])
        let transcript = "First words. Download the app."
        let speech = CreativeSpeech(transcript: transcript, segments: [
            (-1, "invalid"), (0, "First"), (2.99, "words."), (3, "Download"), (12, "the app.")
        ])
        let early = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: [], speech: speech)
        try expectEqual(early.hookSummary, "Opening spoken line: \"First words.\"")
        try expectEqual(early.transcriptExcerpt, transcript)
        try expectEqual(early.cta, "Download the app")
        try expectEqual(early.appRevealTiming, "Not explicitly detected")
        let late = CreativeSpeech(transcript: "POV: Download the app", segments: [(12, "POV: Download the app")])
        let result = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: [], speech: late)
        try expectEqual(result.hookSummary, CreativeDeconstruction.noOpeningSummary)
        try expectEqual(result.summaryForCopy, nil)
        try expectEqual(result.hookType, "Other")
        try expectEqual(result.transcriptExcerpt, "POV: Download the app")
    }

    static func testCreativeMediaPrerequisites() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let text = root.appending(path: "clip.mov")
        try Data("not a movie".utf8).write(to: text)
        let audio = root.appending(path: "silence.caf")
        do {
            let format = try require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            let buffer = try require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 800))
            buffer.frameLength = 800
            try file.write(from: buffer)
        }
        let stages = RecordingBox<String>()
        for url in [audio, text, URL(fileURLWithPath: "fixtures/role-study.mp4")] {
            let video = try metricVideo("42", ["moviePath": url.path, "downloaded": true])
            do {
                let result = try await CreativeDeconstructor.deconstruct(video: video, openingText: { _ in
                    await stages.append("OCR")
                    return ["Intro"]
                }, speech: { _ in await stages.append("Speech"); return CreativeSpeech() },
                analysis: { video, lines, speech in
                    await stages.append("Analysis")
                    return CreativeDeconstructor.deterministicFallback(video: video, ocrLines: lines, speech: speech)
                })
                try expectEqual(url.lastPathComponent, "role-study.mp4")
                try expectEqual(result.onScreenHookText, ["Intro"])
            } catch let failure as TestFailure { throw failure }
            catch { try expect([audio, text].contains(url), error.localizedDescription) }
        }
        try expectEqual(await stages.snapshot(), ["OCR", "Analysis"])
    }

    static func testCreativeCancellationBoundaries() async throws {
        let video = try metricVideo("42", ["downloaded": true, "moviePath": URL(fileURLWithPath: "fixtures/role-study.mp4").path])
        let effects = RecordingBox<String>()
        let task = Task {
            try await CreativeDeconstructor.deconstruct(video: video, openingText: { _ in
                await effects.append("OCR")
                withUnsafeCurrentTask { $0?.cancel() }
                return ["partial"]
            }, speech: { _ in await effects.append("Speech"); return CreativeSpeech() },
            analysis: { video, lines, speech in
                await effects.append("Analysis")
                return CreativeDeconstructor.deterministicFallback(video: video, ocrLines: lines, speech: speech)
            })
        }
        do { _ = try await task.value; throw TestFailure(description: "Cancelled analysis returned success") }
        catch is CancellationError {}
        try expectEqual(await effects.snapshot(), ["OCR"])

        let notStarted = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await CreativeDeconstructor.deconstruct(video: metricVideo("missing", [:]))
        }
        do { _ = try await notStarted.value; throw TestFailure(description: "Cancelled task tried to open media") }
        catch is CancellationError {}

        let (callbacks, registered) = AsyncStream<@Sendable (CreativeSpeech) -> Void>.makeStream()
        let (cancellations, cancelled) = AsyncStream<Bool>.makeStream()
        let waiter = Task {
            try await CreativeDeconstructor.recognizeSpeech { finish in
                registered.yield(finish)
                return { cancelled.yield(true); cancelled.finish() }
            }
        }
        var iterator = callbacks.makeAsyncIterator()
        let lateCompletion = try require(await iterator.next())
        // Release even a broken waiter, so a regression reports a failure instead of hanging the suite.
        let callbackNeeded = Task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return false }
            lateCompletion(CreativeSpeech(transcript: "timeout"))
            return true
        }
        defer { callbackNeeded.cancel() }
        waiter.cancel()
        do { _ = try await waiter.value; throw TestFailure(description: "Cancelled recognition returned speech") }
        catch is CancellationError {}
        callbackNeeded.cancel()
        try expectEqual(await callbackNeeded.value, false, "Cancellation waited for a provider callback")
        var stops = cancellations.makeAsyncIterator()
        try expectEqual(await stops.next(), true)
        lateCompletion(CreativeSpeech(transcript: "late"))
        registered.finish()
    }

    static func testCreativeLessonOwnershipFields() throws {
        try withDirectory { root in
            let video = try metricVideo("42", ["moviePath": root.appending(path: "source.mp4").path, "downloaded": true])
            let analysis = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["Intro"], speech: CreativeSpeech())
            let lesson = root.appending(path: "lesson.json")
            for (field, expected) in [("movie", "source.mp4"), ("postId", "42"), ("platform", "tiktok")] {
                for value: Any? in [nil, expected, "other", NSNull(), 42, ["other"]] {
                    var object: [String: Any] = ["recordingId": "tiktok:42", "marker": "keep"]
                    object[field] = value
                    let initial = try JSONSerialization.data(withJSONObject: object)
                    try initial.write(to: lesson)
                    let admissible = value == nil || value as? String == expected
                    let published = try CreativeDeconstructor.persistIntoLessonJSON(for: video, deconstruction: analysis)
                    try expectEqual(published, admissible, field)
                    try expectEqual(try Data(contentsOf: lesson) != initial, admissible, field)
                }
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testCreativeBatchCurrentEvidence() async throws {
        let waiting = try metricVideo("41", [:])
        let downloading = try metricVideo("42", [:])
        let analysis = CreativeDeconstructor.deterministicFallback(video: waiting, ocrLines: ["Intro"], speech: CreativeSpeech())
        let raw = String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
        func saved(_ video: Video) throws -> Video {
            try metricVideo(video.postId, ["moviePath": "/unused/\(video.postId).mov", "downloaded": true, "deconstructionJson": raw])
        }
        let savedFirst = try saved(waiting), savedSecond = try saved(downloading)
        var current = [waiting.id: savedFirst, downloading.id: downloading]
        var downloads: [PostKey] = []
        let deps = BatchDeconstructionDependencies(downloadVideo: { video in
            downloads.append(video.id)
            current[video.id] = savedSecond
            return MediaDownloadReceipt(savedPath: "/unused/42.mov")
        }, latestVideo: { current[$0] }, deconstruct: { _ in throw TestFailure(description: "Regenerated current analysis") },
        reconcileLesson: { _ in throw TestFailure(description: "Tried to publish a nonexistent lesson") },
        tagVideo: { _, _ in throw TestFailure(description: "Rewrote saved analysis") })
        let runner = BatchDeconstructionRunner()
        await runner.start(videos: [waiting, downloading], dependencies: deps)?.value
        guard case .finished(2, 0, false, _) = runner.state else { throw TestFailure(description: "\(runner.state)") }
        try expectEqual(downloads, [downloading.id])
    }

    @MainActor static func testCreativeBatchCancellationBeforeSave() async throws {
        let video = try metricVideo("42", ["downloaded": true, "moviePath": "/fixture/clip.mov"])
        let gate = AsyncGate()
        var writes = 0
        let deps = BatchDeconstructionDependencies(downloadVideo: { _ in throw TestFailure(description: "Unexpected download") },
            latestVideo: { _ in video }, deconstruct: { video in
                try? await gate.signalStartedAndWait()
                return CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["late"], speech: CreativeSpeech())
            }, reconcileLesson: { _ in throw TestFailure(description: "Unexpected publication") },
            tagVideo: { _, _ in writes += 1; return CreativeTagReceipt() })
        let batch = BatchDeconstructionRunner()
        let task = try require(batch.start(videos: [video], dependencies: deps))
        await gate.waitUntilStarted()
        batch.cancel()
        await task.value
        try expectEqual(writes, 0)
        guard case .finished(0, 0, true, _) = batch.state else { throw TestFailure(description: "\(batch.state)") }
    }

    @MainActor static func testCreativeBatchRankingAndLimit() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try metricVideo("40", [:])
        let analysis = CreativeDeconstructor.deterministicFallback(video: first, ocrLines: ["Intro"], speech: CreativeSpeech())
        let raw = String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
        var ranking: [Video] = []
        for id in ["44", "42", "46", "41", "43", "45"] {
            let folder = root.appending(path: id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var fields: [String: Any] = ["moviePath": folder.appending(path: "source.mp4").path, "downloaded": true]
            if ranking.count < 5 {
                fields["deconstructionJson"] = raw
                try JSONSerialization.data(withJSONObject: ["recordingId": "tiktok:" + id]).write(to: folder.appending(path: "lesson.json"))
            }
            ranking.append(try metricVideo(id, fields))
        }
        let displayed = ranking
        let latest = Dictionary(uniqueKeysWithValues: ranking.reversed().map { ($0.id, $0) })
        var effects: [PostKey] = []
        let deps = BatchDeconstructionDependencies(downloadVideo: { _ in throw TestFailure(description: "Unexpected download") },
            latestVideo: { latest[$0] },
            deconstruct: { _ in throw TestFailure(description: "Ran sixth item") },
            reconcileLesson: { effects.append($0) }, tagVideo: { _, _ in throw TestFailure(description: "Unexpected write") })
        let runner = BatchDeconstructionRunner()
        try expect(runner.start(videos: displayed, limit: 0, dependencies: deps) == nil, "Zero-limit batch started")
        let task = runner.start(videos: displayed, limit: 5, dependencies: deps)
        await task?.value
        guard case .finished(5, 0, false, _) = runner.state else { throw TestFailure(description: "\(runner.state)") }
        try expectEqual(effects, displayed.prefix(5).map(\.id))
    }

    @MainActor static func testCreativeSaveReceipts() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "source.mp4")
            try Data([42]).write(to: movie)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42", "moviePath": movie.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            let analysis = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["Intro"], speech: CreativeSpeech())
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let unavailable = CatalogStore(cliRunner: { args in
                if args == ["library"] { throw CocoaError(.fileReadUnknown) }
                return try await runner(args)
            }, defaults: defaults)
            let receipt = try await unavailable.tagVideo(video, brand: nil, format: nil, hook: nil, cta: nil, deconstruction: analysis)
            guard case .savedWithWarnings(let message) = receipt.analysisStatus(generatedByModel: false) else {
                throw TestFailure(description: "Inspector hid the saved analysis")
            }
            try expect(message.contains("Analysis saved to the catalog.") && message.contains("Library refresh failed"), message)
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.deconstruction, analysis)

            let lesson = root.appending(path: "lesson.json")
            try Data("{".utf8).write(to: lesson)
            var deps = store.batchDeconstruction(in: .anonymous) { _ in throw TestFailure(description: "Unexpected download") }
            deps.deconstruct = { _ in analysis }
            let batch = BatchDeconstructionRunner()
            await batch.start(videos: [video], dependencies: deps)?.value
            guard case .finished(1, 0, false, let summary) = batch.state else { throw TestFailure(description: "\(batch.state)") }
            try expect(summary.contains("tiktok:42 analysis saved") && summary.contains("lesson.json"), summary)
            try expectEqual(try Data(contentsOf: lesson), Data("{".utf8))
        }
    }

    @MainActor static func testCreativeAttachmentPreconditions() async throws {
        try await withCatalog { store, runner in
            let fm = FileManager.default
            let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: root) }
            let media = root.appending(path: "media")
            try fm.createDirectory(at: media, withIntermediateDirectories: true)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42"], ["postId": "43"]]]
            _ = try await runner(["media-folder", media.path])
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let original = root.appending(path: "clip.mov ")
            let replacement = root.appending(path: "clip.mov")
            try Data([42]).write(to: original)
            try Data([7]).write(to: replacement)
            func attach(_ url: URL) async throws {
                _ = try await runner(["attach-movie", "42", url.path])
            }
            try await attach(original)
            try await store.reload()
            let video = try require(store.library.videos.first { $0.postId == "42" })
            let actual = try require(video.localMedia.fileURL)
            try expectEqual(actual.lastPathComponent, "clip.mov ")
            try expectEqual(try Data(contentsOf: actual), Data([42]))
            let analysis = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["Original transcript"], speech: CreativeSpeech())
            let lesson = root.appending(path: "lesson.json")
            let initial = try JSONSerialization.data(withJSONObject: ["recordingId": "tiktok:42", "movie": "clip.mov"])
            try initial.write(to: lesson)
            try await attach(replacement)
            do {
                try await store.tagVideo(video, brand: nil, format: nil, hook: "Wrong tag", cta: nil, deconstruction: analysis)
                throw TestFailure(description: "Saved analysis from the replaced attachment")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }
            try await store.reload()
            let rejected = try require(store.library.videos.first { $0.id == video.id })
            try expectEqual(rejected.deconstruction, nil)
            try expectEqual(rejected.hookType, nil)
            try expectEqual(try Data(contentsOf: lesson), initial)

            try await attach(original)
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let relinking = CatalogStore(cliRunner: { args in
                let result = try await runner(args)
                if args.first == "tag-video" { _ = try await runner(["attach-movie", "42", replacement.path]) }
                return result
            }, defaults: defaults)
            let receipt = try await relinking.tagVideo(video, brand: nil, format: nil, hook: nil, cta: nil, deconstruction: analysis)
            try expect(receipt.warning?.contains("attachment changed") == true, "Did not report relink after commit")
            let changed = try require(relinking.library.videos.first { $0.id == video.id })
            try expectEqual(changed.deconstruction, analysis)
            try expect(!CreativeDeconstructor.needsLessonPublication(changed), "Offered old analysis to the replacement lesson")
            do {
                try await relinking.reconcileLesson(for: video.id)
                throw TestFailure(description: "Published the old transcript on retry")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }
            try expectEqual(try Data(contentsOf: lesson), initial)

            try Data([43]).write(to: media.appending(path: "43.mp4"))
            try await store.reload()
            let discovered = try require(store.library.videos.first { $0.postId == "43" })
            try expectEqual(discovered.localMedia.fileURL?.lastPathComponent, "43.mp4")
            let accepted = try await store.tagVideo(discovered, brand: nil, format: nil, hook: "Demo", cta: nil, deconstruction: analysis)
            try expectEqual(accepted.warning, nil)
            try expectEqual(store.library.videos.first { $0.id == discovered.id }?.hookType, "Demo")
        }
    }
}

extension CatalogTests {
    @MainActor static func testCreativeMovieRevisionGuards() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "clip.mp4")
            let original = try Data(contentsOf: URL(fileURLWithPath: "fixtures/role-study.mp4"))
            try original.write(to: movie)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42", "moviePath": movie.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let selected = try require(store.library.videos.first)
            let firstRevision = try require(selected.movieIdentity)
            let prior = CreativeDeconstructor.deterministicFallback(video: selected, ocrLines: ["First footage"], speech: CreativeSpeech())
            var changed = original
            changed[11] ^= 1 // Change the minor version in the MP4 file type box, preserving its length and tracks.
            let replacement = changed
            do {
                _ = try await CreativeDeconstructor.deconstruct(video: selected, openingText: { _ in ["First footage"] },
                    analysis: { _, _, _ in
                        try replacement.write(to: movie, options: .atomic)
                        return prior
                    })
                throw TestFailure(description: "Inference returned an analysis of the replaced movie")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }

            _ = try await runner(["attach-movie", "42", movie.path])
            do {
                try await store.tagVideo(selected, brand: "Wrong", format: nil, hook: nil, cta: nil, deconstruction: prior)
                throw TestFailure(description: "Accepted stale same-path analysis")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }
            try await store.reload()
            let current = try require(store.library.videos.first)
            try expectEqual(current.moviePath, selected.moviePath)
            try expect(try require(current.movieIdentity) != firstRevision, "Replacement retained the old stamp")
            try expectEqual(current.brand, nil)
            try expectEqual(current.deconstruction, nil)
            let fresh = try await CreativeDeconstructor.deconstruct(video: current, openingText: { _ in ["Second footage"] },
                analysis: CreativeDeconstructor.deterministicFallback)
            let receipt = try await store.tagVideo(current, brand: nil, format: nil, hook: nil, cta: nil, deconstruction: fresh)
            try expectEqual(receipt.warning, nil)
            try expectEqual(store.library.videos.first?.analysisForCurrentMovie, fresh)
        }
    }

    @MainActor static func testCreativeMovieRevisionPublication() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "clip.mov")
            let lesson = root.appending(path: "lesson.json")
            let initial = try JSONSerialization.data(withJSONObject: ["recordingId": "tiktok:42", "movie": "clip.mov"])
            try Data([1,2]).write(to: movie)
            try initial.write(to: lesson)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42", "moviePath": movie.path, "title": "Post title", "views": 10]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let selected = try require(store.library.videos.first)
            let analysis = CreativeDeconstructor.deterministicFallback(video: selected, ocrLines: ["First footage"], speech: CreativeSpeech())
            let saved = try await store.tagVideo(selected, brand: "Manual brand", format: nil, hook: nil, cta: nil, deconstruction: analysis)
            try expectEqual(saved.warning, nil)
            let snapshot = try require(store.library.videos.first)
            let portable = try JSONSerialization.jsonObject(with: Data(contentsOf: lesson)) as? [String: Any]
            let fields = try require(portable?["deconstruction"] as? [String: Any])
            try expect(fields["sourceMovieIdentity"] == nil && fields["sourceMoviePath"] == nil, "Lesson exposed local file metadata")
            try expectEqual(fields["onScreenHookText"] as? [String], ["First footage"])
            try expectEqual(HookBankHook(snapshot, topic: nil)?.openingText, "First footage")

            try initial.write(to: lesson)
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let replacing = CatalogStore(cliRunner: { args in
                let output = try await runner(args)
                if args.first == "tag-video" {
                    try Data([3,4]).write(to: movie, options: .atomic)
                    _ = try await runner(["attach-movie", "42", movie.path])
                }
                return output
            }, defaults: defaults)
            let receipt = try await replacing.tagVideo(selected, brand: nil, format: nil, hook: nil, cta: nil, deconstruction: analysis)
            try expect(receipt.warning?.contains("attachment changed") == true, "Missing post-commit warning")
            do {
                try CreativeDeconstructor.persistIntoLessonJSON(for: snapshot, deconstruction: analysis)
                throw TestFailure(description: "Stale snapshot published to the replacement lesson")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }
            do {
                try await replacing.reconcileLesson(for: selected.id)
                throw TestFailure(description: "Retry published stale analysis")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("attachment changed"), error.localizedDescription) }
            try expectEqual(try Data(contentsOf: lesson), initial)
            let current = try require(replacing.library.videos.first)
            try expectEqual(current.deconstruction, analysis)
            try expectEqual(current.analysisForCurrentMovie, nil)
            let row = try require(HookBankHook(current, topic: nil))
            try expectEqual(row.brand, "Manual brand")
            try expectEqual(row.openingText, nil)
            try expectEqual(row.teaserCopy, "Post title")
            let creator = try require(replacing.library.creators.first)
            try expectEqual(OutreachEvidence(creator: creator, library: replacing.library).post?.hook, nil)
        }
    }

    @MainActor static func testCreativeMovieRevisionCompatibility() async throws {
        try await withCatalog { store, _ in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "actual.mp4"), alias = root.appending(path: "linked.mp4")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "fixtures/role-study.mp4"), to: movie)
            try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: movie)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42", "moviePath": alias.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            try expectEqual(video.localMedia.fileURL?.lastPathComponent, "linked.mp4")
            _ = try require(video.movieIdentity)
            let analysis = try await CreativeDeconstructor.deconstruct(video: video, openingText: { _ in ["Linked footage"] },
                analysis: CreativeDeconstructor.deterministicFallback)
            let saved = try await store.tagVideo(video, brand: nil, format: nil, hook: nil, cta: nil, deconstruction: analysis)
            try expectEqual(saved.warning, nil)
            try expectEqual(store.library.videos.first?.analysisForCurrentMovie, analysis)

            var old = try require(JSONSerialization.jsonObject(with: JSONEncoder().encode(analysis)) as? [String: Any])
            old["sourceMoviePath"] = alias.path
            let json = String(decoding: try JSONSerialization.data(withJSONObject: old), as: UTF8.self)
            let legacy = try metricVideo("42", ["deconstructionJson": json, "moviePath": alias.path, "downloaded": true])
            try expectEqual(legacy.analysisForCurrentMovie, analysis)
            let relinked = try metricVideo("42", ["deconstructionJson": json, "moviePath": movie.path, "downloaded": true])
            try expectEqual(relinked.parsedDeconstruction, nil)
        }
    }
}

extension CatalogTests {
    @MainActor static func testContactCommitAfterCopy() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "alice"])
            let calls = RecordingBox<String>()
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let failing = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                if args.first == "library" { throw CocoaError(.fileReadCorruptFile) }
                return try await runner(args)
            }, defaults: defaults)
            var copies: [String] = []
            let outcome = await OutreachClipboard.copy("My message", subject: "Summer", write: { copies.append($0); return true }) {
                try await failing.markCreatorContacted("alice", subject: $0)
            }
            try expectEqual(outcome, .contacted)
            try expectEqual(copies, ["My message"])
            try expect(failing.error?.contains("marked as contacted") == true, "Committed contact lost its refresh warning")
            try await store.reload()
            let creator = try require(store.library.creators.first)
            try expectEqual(creator.effectiveOutreach, .contacted)
            try expectEqual(creator.outreachNotes, "DM drafted: Summer")
            failing.error = nil
            do {
                try await failing.markCreatorContacted("missing", subject: "Rejected")
                throw TestFailure(description: "Rejected contact was reported as committed")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("unknown creator"), error.localizedDescription) }
            try expectEqual(failing.error, nil)
            let commands = await calls.snapshot()
            try expectEqual(commands, ["edit-outreach", "library", "edit-outreach"])
        }
    }

    @MainActor static func testBatchAnalysisAnnotations() async throws {
        try await withCatalog { store, runner in
            let movie = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".mp4")
            defer { try? FileManager.default.removeItem(at: movie) }
            try Data([1]).write(to: movie)
            let check: [String: Any] = ["platform": "youtube", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "clip", "moviePath": movie.path, "title": "A demo #ad", "views": 10,
                                                  "creativeFormat": "YouTube Short", "formatConfirmed": true]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let selected = try require(store.library.videos.first)
            _ = try await runner(["tag-video", "clip", "--platform", "youtube", "--cta=Ask Alice"])
            let analysis = CreativeDeconstructor.deterministicFallback(video: selected, ocrLines: ["How to use our app demo. Download now."],
                                                                      speech: CreativeSpeech())
            let batch = store.batchDeconstruction(in: .anonymous, download: { _ in throw TestFailure(description: "Unexpected download") })
            let receipt = try await batch.tagVideo(selected, analysis)
            try expectEqual(receipt.warning, nil)
            let current = try require(store.library.videos.first)
            try expectEqual(current.hookType, nil)
            try expectEqual(current.creativeFormat, "YouTube Short")
            try expectEqual(current.creativeStyle, nil)
            try expectEqual(current.resolvedCTA, "Ask Alice")
            let creator = try require(store.library.creators.first)
            try expectEqual(OutreachEvidence(creator: creator, library: store.library).post?.hook, "Tutorial")
            @MainActor func rows() -> AdExplorerRows {
                AdExplorerRows(videos: store.library.videos, platform: .youtube, scope: .anonymous, topic: nil, now: Date(timeIntervalSince1970: 200))
            }
            try expect(rows().formats.choices.contains("App screen demo"), "Missing current inferred format")
            try Data([2]).write(to: movie, options: .atomic)
            _ = try await runner(["attach-movie", "--platform", "youtube", "clip", movie.path])
            try await store.reload()
            let replacement = try require(store.library.videos.first)
            try expectEqual(replacement.analysisForCurrentMovie, nil)
            try expectEqual(OutreachEvidence(creator: creator, library: store.library).post?.hook, nil)
            try expectEqual(replacement.resolvedCTA, "Ask Alice")
            try expectEqual(replacement.creativeFormat, "YouTube Short")
            try expect(!rows().formats.choices.contains("App screen demo"), "Replacement kept the old format filter")
        }
    }

    static func testOutreachObservedTitles() throws {
        let creator = try decodeCreator(id: "alice", displayName: "Alice", accounts: [])
        for (raw, title): (String, String?) in [("  ", nil), (" Post 42\n", nil), ("Post 42 in review", "Post 42 in review")] {
            let post = try metricVideo("42", ["creatorId": "alice", "title": raw, "views": 7])
            let evidence = OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: [post]))
            let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence)
            let prompt = try CreatorOutreachDrafter.RefinementInput(id: UUID(), draft: draft, message: draft.message).prompt()
            let fields = try require(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
            try expectEqual(fields["bestVideoTitle"] as? String, title)
            try expectEqual(fields["bestViews"] as? Int, 7)
            try expect(draft.message.contains(title ?? "your video"), "Pitch lost the video reference")
            try expectEqual(draft.message.contains("Post 42"), title != nil)
        }
    }

    static func testOutreachSpecificHooks() throws {
        let creator = try decodeCreator(id: "alice", displayName: "Alice", accounts: [])
        let source = try metricVideo("42", ["creatorId": "alice", "views": 3])
        let fallback = CreativeDeconstructor.deterministicFallback(video: source, ocrLines: [], speech: CreativeSpeech())
        let json = String(decoding: try JSONEncoder().encode(fallback), as: UTF8.self)
        for (label, expected): (String, String?) in [("", nil), (" OTHER ", nil), ("Cold open", "Cold open")] {
            let post = try metricVideo("42", ["creatorId": "alice", "views": 3, "hookType": label, "deconstructionJson": json])
            let evidence = OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: [post]))
            for tone in OutreachPitchTone.allCases {
                let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence, settings: OutreachSettings(tone: tone))
                let prompt = try CreatorOutreachDrafter.RefinementInput(id: UUID(), draft: draft, message: draft.message).prompt()
                let fields = try require(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
                try expectEqual(fields["topHookStyle"] as? String, expected)
                try expectEqual(draft.message.contains("opening could work well"), expected != nil)
                if let expected { try expect(draft.message.contains(expected.lowercased()), "Specific hook missing") }
            }
        }
    }

    @MainActor static func testOutreachDeadline() async throws {
        let creator = try decodeCreator(id: "alice", displayName: "Alice", accounts: [])
        for cancel in [false, true] {
            var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library()))
            editor.editMessage("Keep this pitch")
            editor.startRefinement()
            let first = try require(editor.refinement)
            let timer = AsyncGate(), provider = AsyncGate()
            let trace = RecordingBox<String>()
            let (events, signal) = AsyncStream<Void>.makeStream()
            var iterator = events.makeAsyncIterator()
            let held = Task { try await provider.signalStartedAndWait() }
            let watchdog = Task {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await trace.append("waited for provider")
                await provider.releaseAll()
            }
            var notes: [String?] = []
            let job = Task {
                await CreatorOutreachDrafter.refine(first, current: { editor.refinement }, enhance: { input in
                    await CreatorOutreachDrafter.enhanceWithAI(input, generate: { _ in
                        signal.yield(())
                        try await held.value
                        await trace.append(Task.isCancelled ? "cancelled" : "live")
                        signal.finish()
                        return ("Late", "Stale pitch")
                    }, waitUntil: { _ in try await timer.signalStartedAndWait() })
                }, publish: { result, note in
                    notes.append(note)
                    editor.finishRefinement(result)
                })
            }
            await provider.waitUntilStarted()
            _ = await iterator.next()
            await timer.waitUntilStarted()
            if cancel { editor.cancelRefinement(); job.cancel() } else { await timer.releaseAll() }
            await job.value
            watchdog.cancel()
            await trace.append("settled")
            try expectEqual(notes, cancel ? [] : ["Apple Intelligence timed out. Your draft was kept."])
            try expectEqual(editor.refinement, nil)
            try expectEqual(editor.editableMessage, "Keep this pitch")
            editor.startRefinement()
            let retry = try require(editor.refinement)
            await provider.releaseAll()
            _ = await iterator.next()
            try expectEqual(await trace.snapshot(), ["settled", "cancelled"])
            try expectEqual(editor.refinement, retry)
            await CreatorOutreachDrafter.refine(retry, current: { editor.refinement }, enhance: { input in
                await CreatorOutreachDrafter.enhanceWithAI(input, generate: { _ in ("Fresh", "New pitch") })
            }, publish: { result, _ in editor.finishRefinement(result) })
            try expectEqual(editor.editableMessage, "New pitch")
            try expectEqual(editor.refinement, nil)
        }
    }
}

extension CatalogTests {
    @MainActor static func testCreatorTrackingAfterAccountRelink() async throws {
        try await withCatalog { store, runner in
            try await store.saveCreatorAccount(.track("first"))
            let selected = try require(store.library.creators.first)
            try await store.saveCreatorAccount(.track("second"))
            _ = try await runner(CreatorAccountCommand.link(creatorID: "second", handle: "first", platform: .tiktok).arguments)
            // The header still displays the snapshot from before the relink.
            await store.run(CreatorAccountCommand.setCreatorTracking(id: selected.id, edit: .set(content: false, ads: false)).arguments)?.value
            try expectEqual(store.error, nil)
            let former = try require(store.library.creators.first { $0.id == selected.id })
            try expect(former.accounts.isEmpty && !former.isTracked, "Stop must apply to the selected, now accountless profile")
            let current = try require(store.library.creators.first { $0.id == "second" })
            try expectEqual(current.accounts.count, 2)
            try expectEqual(current.trackingSummary, "Content + Ads")
            try expectEqual(CreatorPipelineSnapshot(library: store.library, search: "", stage: nil).rows.map(\.id), ["second"])
            try await store.saveCreatorAccount(.setCreatorTracking(id: selected.id, edit: .ads(true)))
            try expectEqual(store.library.creators.first { $0.id == selected.id }?.trackingSummary, "Ads")
            do {
                try await store.saveCreatorAccount(.setCreatorTracking(id: "missing", edit: .content(true)))
                throw TestFailure(description: "Unknown creator was accepted")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("unknown creator ID"), error.localizedDescription) }
            try await store.reload()
            try expectEqual(store.library.creators.count, 2)
        }
    }

    @MainActor static func testManualCheckPreservesTracking() async throws {
        try await withCatalog { store, _ in
            try await store.saveCreatorAccount(.setTracking(CreatorHandle("stopped"), .tiktok, .set(content: false, ads: false)))
            try await store.saveCreatorAccount(.setTracking(CreatorHandle("ads"), .tiktok, .ads(true)))
            for (id, content, ads) in [("stopped", false, false), ("ads", false, true), ("new", true, true)] {
                try await store.saveCreatorAccount(.markChecked(CreatorHandle(id), .tiktok))
                let creator = try require(store.library.creators.first { $0.id == id })
                try expect(creator.primaryAccount?.lastAccountCheck != nil, "The requested account needs its check")
                try expectEqual(creator.tracksContent, content)
                try expectEqual(creator.tracksAds, ads)
            }
        }
    }

    @MainActor static func testIndependentCreatorTrackingChoices() async throws {
        try await withCatalog { store, runner in
            let owner = CreatorHandle("one")
            func flags() async throws -> [Bool] {
                let raw = try JSONSerialization.jsonObject(with: try await runner(["library"])) as? [String: Any]
                let row = try require((raw?["creators"] as? [[String: Any]])?.first)
                return try ["trackContent", "trackAds", "tracked"].map { try require(row[$0] as? Bool) }
            }
            let content = CreatorAccountCommand.setTracking(owner, .youtube, .content(true))
            let ads = CreatorAccountCommand.setCreatorTracking(id: "one", edit: .ads(true))
            for commands in [[content, ads], [ads, content]] {
                try await store.saveCreatorAccount(.setTracking(owner, .youtube, .set(content: false, ads: false)))
                try expectEqual(try await flags(), [false, false, false])
                for command in commands { try await store.saveCreatorAccount(command) }
                try await store.saveCreatorAccount(commands[0])
                try expectEqual(try await flags(), [true, true, true])
                try await store.saveCreatorAccount(.setCreatorTracking(id: "one", edit: .content(false)))
                try expectEqual(try await flags(), [false, true, true])
                try await store.saveCreatorAccount(.setTracking(owner, .youtube, .ads(false)))
                try expectEqual(try await flags(), [false, false, false])
                try await store.saveCreatorAccount(.setCreatorTracking(id: "one", edit: .set(content: true, ads: true)))
                try expectEqual(try await flags(), [true, true, true])
            }
        }
    }

    @MainActor static func testCRMPostCommitWarnings() async throws {
        try await withCatalog { reader, runner in
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let calls = RecordingBox<String>()
            let unavailable = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                if args == ["library"] { throw URLError(.cannotDecodeContentData) }
                return try await runner(args)
            }, defaults: defaults)
            try await unavailable.saveCreatorAccount(.setTracking(CreatorHandle("maker"), .tiktok, .content(true)))
            try expect(unavailable.error?.contains("Catalog change saved") == true, "Missing tracking acknowledgement")
            unavailable.error = nil
            var refreshed = false
            await unavailable.updateOutreach(.stage(.negotiating), for: "maker") { refreshed = true }?.value
            try expectEqual(refreshed, false)
            try expect(unavailable.error?.contains("Catalog change saved") == true, "Missing stage acknowledgement")
            await unavailable.updateOutreach(.notes("rate"), for: "missing")?.value
            try expect(unavailable.error?.contains("unknown creator") == true, "Expected a write rejection")
            try expectEqual(await calls.snapshot(), ["set-tracking", "library", "edit-outreach", "library", "edit-outreach"])
            try await reader.reload()
            let creator = try require(reader.library.creators.first)
            try expectEqual(creator.trackingSummary, "Content")
            try expectEqual(creator.effectiveOutreach, .negotiating)

            let malformed = CatalogStore(cliRunner: { args in
                let receipt = try await runner(args)
                return args.first == "link-account" ? Data("unreadable".utf8) : receipt
            }, defaults: defaults)
            try await malformed.saveCreatorAccount(.link(creatorID: creator.id, handle: "channel", platform: .youtube)) { refreshed = true }
            try expectEqual(refreshed, true)
            try expectEqual(malformed.library.creators.first?.accounts.count, 2)
            try expect(malformed.error?.contains("publication result") == true, "A committed link lost its receipt warning")
        }
    }

    @MainActor static func testUnresolvedTrackingAdmission() async throws {
        try await withCatalog { _, runner in
            let calls = RecordingBox<String>()
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                return try await runner(args)
            }, defaults: defaults)
            for raw in ["", " @Unknown ", "youtube_creator", "YOUTUBE_SHORTS"] {
                do {
                    try await store.saveCreatorAccount(.setTracking(CreatorHandle(raw), .youtube, .ads(true)))
                    throw TestFailure(description: "Unresolved owner admitted")
                } catch is CreatorTrackingEdit.UnresolvedHandle {}
            }
            try expectEqual(await calls.snapshot(), [])
            for raw in ["known", "youtube_creator_reviews"] {
                try await store.saveCreatorAccount(.setTracking(CreatorHandle(raw), .youtube, .ads(true)))
            }
            try expectEqual(store.library.creators.filter(\.isTracked).count, 2)
            try expectEqual(await calls.snapshot(), ["set-tracking", "library", "set-tracking", "library"])
        }
    }

    @MainActor static func testCreatorAccountFormRecovery() async throws {
        try await withCatalog { store, _ in
            let track = CreatorAccountDraft()
            var dismissals = 0
            func submit(_ draft: CreatorAccountDraft) async {
                await draft.submit(save: { try await store.saveCreatorAccount($0) }) { dismissals += 1 }
            }
            track.handle = "two words"
            await submit(track)
            try expectEqual(dismissals, 0)
            try expectEqual(track.handle, "two words")
            try expect(track.canSubmit && track.error?.contains("expected a creator handle") == true, "Track must permit correction")
            track.handle = "maker"
            await submit(track)
            let owner = try require(store.library.creators.first)
            try expectEqual(dismissals, 1)
            let link = CreatorAccountDraft(creator: owner)
            try expectEqual(link.platform, .youtube)
            link.handle = "@"
            await submit(link)
            try expectEqual(dismissals, 1)
            try expectEqual(link.handle, "@")
            try expect(link.canSubmit && link.error != nil, "Link must retain its rejected draft")
            link.handle = "-channel"
            let gate = AsyncGate()
            let saving = Task {
                await link.submit(save: { command in
                    try await gate.signalStartedAndWait()
                    try await store.saveCreatorAccount(command)
                }) { dismissals += 1 }
            }
            await gate.waitUntilStarted()
            try expectEqual(link.canSubmit, false)
            await submit(link)
            await gate.releaseAll()
            await saving.value
            try expectEqual(link.error, nil)
            try expectEqual(dismissals, 2)
            try expectEqual(store.library.creators.first?.accounts.map(\.handle), [CreatorHandle("maker"), CreatorHandle("-channel")])
        }
    }
}
