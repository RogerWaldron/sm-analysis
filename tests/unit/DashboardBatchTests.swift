import SwiftUI
import Synchronization
import Vision

@MainActor private final class DashboardHost {
    let window: NSWindow
    let host: NSView
    let headerOnly: Bool

    init(_ dashboard: SearchTermDashboardView, headerOnly: Bool = false) {
        self.headerOnly = headerOnly
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 1400, height: 2200),
                          styleMask: .borderless, backing: .buffered, defer: false)
        // Offscreen windows can keep a fading section in the cached bitmap.
        let content = NSHostingView(rootView: dashboard.transaction {
            $0.animation = nil
            $0.disablesAnimations = true
        })
        content.sizingOptions = []
        host = content
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderFront(nil)
    }

    func snapshot() throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    // Only capture the window on the main actor. Reading a bitmap can take
    // longer than the UI transition whose completion we are waiting for.
    @concurrent private static func buttons(in image: CGImage, size: CGSize, headerOnly: Bool) async throws -> [String: NSPoint] {
        let scale = CGFloat(image.width) / size.width
        var positions: [String: NSPoint] = [:]
        let tiles = [0, 700].flatMap { x in
            stride(from: 0, to: headerOnly ? 1080 : (x == 0 ? 1440 : Int(size.height)), by: 360).map {
                CGRect(x: x, y: $0, width: 700, height: 400)
            }
        }
        for tile in tiles {
            // The platform tabs are on the left. The right also mentions platforms
            // in a menu and the left includes instructions naming the comment button.
            let titles = tile.minX == 0
                ? ["YouTube", "TikTok", "Favorites (0)", "30d", "No saved YouTube", "Turn off Favorites",
                   "Show all dates", "Tea on TikTok", "Analyzing video", "Stopped early",
                   "Deconstruction complete", "Lesson unavailable", "Stats for Tea on YouTube", "Comments for Tea on TikTok",
                   "Stats warning", "Comment warning", "Updated 1 video", "Saved 1 processable", "Stats unavailable",
                   "No saved TikTok", "YouTube Long-Form", "Anonymous"]
                : ["Scrape Top Comments", "Analyze or Sync", "Stop Deconstruct", "Scraping", "Stopping",
                   "Sync Stats", "Syncing stats", "Studio (1)", "Anonymous (2)", "Dismiss", "Stats warning", "Stats unavailable", "Updated 1 video"]
            let crop = try require(image.cropping(to: tile.applying(.init(scaleX: scale, y: scale))))
            let request = VNRecognizeTextRequest()
            request.customWords = titles
            try VNImageRequestHandler(cgImage: crop).perform([request])
            for label in request.results ?? [] {
                guard let line = label.topCandidates(1).first else { continue }
                // Vision can group adjacent buttons into one line or include a spinner.
                for title in titles {
                    guard let range = line.string.range(of: title, options: .caseInsensitive),
                          let box = try line.boundingBox(for: range)?.boundingBox else { continue }
                    let point = NSPoint(x: tile.minX + box.midX * tile.width,
                        y: size.height - tile.minY - (1 - box.midY) * CGFloat(crop.height) / scale)
                    if positions.contains(where: { $0.key.hasPrefix(title) && abs($0.value.y - point.y) < 5 }) { continue }
                    positions["\(title) at \(point.y)"] = point
                }
            }
        }
        return positions
    }

    // In the light appearance the disabled style fades the label. Compare each
    // button with its own enabled rendering, independently of handler refusal.
    func labelBrightness(at point: NSPoint) throws -> CGFloat {
        let bitmap = try snapshot()
        let x = Int(point.x * CGFloat(bitmap.pixelsWide) / host.bounds.width)
        let y = Int((host.bounds.height - point.y) * CGFloat(bitmap.pixelsHigh) / host.bounds.height)
        var darkest: CGFloat = 1
        for row in (y - 6)...(y + 6) {
            for column in (x - 25)...(x + 25) {
                let color = try require(bitmap.colorAt(x: column, y: row)?.usingColorSpace(.deviceRGB))
                darkest = min(darkest, color.brightnessComponent)
            }
        }
        return darkest
    }

    func commentButtons(in positions: [String: NSPoint]) throws -> [NSPoint] {
        let labels = positions.filter { $0.key.hasPrefix("Scrape Top Comments") }
        let buttons = labels.values.sorted { $0.y > $1.y }
        try expectEqual(buttons.count, 2, "Expected both comment buttons in \(positions.keys.sorted())")
        return buttons
    }

    func showing(_ text: String, without absent: String? = nil) async throws -> [String: NSPoint] {
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            // Judge freshness at capture. A slow read of an earlier frame must
            // still allow a final snapshot after the dashboard has settled.
            let captured = ContinuousClock.now
            let image = try require(snapshot().cgImage)
            let positions = try await Self.buttons(in: image, size: host.bounds.size, headerOnly: headerOnly)
            let oldContentVisible = absent.map { prefix in positions.keys.contains { $0.hasPrefix(prefix) } } ?? false
            if !oldContentVisible, positions.keys.contains(where: { $0.hasPrefix(text) }) { return positions }
            try expect(captured < deadline, "Missing \(text) in \(positions.keys.sorted())")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func press(_ prefix: String, in positions: [String: NSPoint]) throws {
        try press(require(positions.filter { $0.key.hasPrefix(prefix) }.values.max(by: { $0.y < $1.y })))
    }

    func press(_ point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }
}

@MainActor private func waitForBatch(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        try expect(ContinuousClock.now < deadline, "Dashboard batch did not reach the expected state")
        try await Task.sleep(for: .milliseconds(10))
    }
}

extension CatalogTests {
    @MainActor static func testDashboardFeedbackControls() async throws {
        let youtube = try metricVideo("abcdefghijk", ["platform": "youtube", "topic": "Tea", "views": 100, "handle": "alice"])
        let tiktok = try metricVideo("42", ["topic": "Tea", "views": 90, "handle": "bob"])
        let other = try metricVideo("other123456", ["platform": "youtube", "topic": "Tea", "sessionMode": "authenticated", "sessionLabel": "Studio"])
        let loader = try fixtureLoader(search: "<p data-e2e='comment-level-1'>Please add offline mode</p>")
        enum StatsReply { case partial, failed, saved }
        for (reply, statsFirst) in [(StatsReply.partial, true), (.failed, false), (.saved, false)] {
            let stats = AsyncStream<Void>.makeStream()
            let comments = AsyncStream<Void>.makeStream()
            defer { stats.continuation.finish(); comments.continuation.finish() }
            var syncs: [[PostKey]] = []
            var scopes: [SessionDataScope] = []
            var writes: [PostKey] = []
            let dashboard = SearchTermDashboardView(term: "Tea",
                dashboardEntry: DashboardEntry(scope: .anonymous, platform: .youtube, youtube: .longForm),
                isSavedNiche: true, isArchived: false, library: Library(videos: [youtube, tiktok, other]),
                onToggleSavedNiche: {}, onArchive: {}, onRestore: {}, onDelete: { _ in },
                onOpenNicheExplorer: { _, _ in }, onOpenAdExplorer: { _, _ in }, onSetTracking: { _, _, _ in nil },
                onResolveYouTubeCreators: { _, _ in 0 }, onFetchFollowers: { _, _ in 0 },
                batchDeconstruction: { _ in analysisDependencies(latest: { _ in nil }) },
                onDownloadVideo: { _ in throw CancellationError() }, onTagVideo: { _, _, _, _, _, _ in throw CancellationError() },
                onReconcileLesson: { _ in }, onSaveComments: { video, items in
                    writes.append(video.postKey)
                    for await _ in comments.stream {}
                    return .init(saved: items.count, refresh: .unavailable("Comment warning"))
                }, commentSource: { _, _ in .init(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: loader) },
                onSyncStats: { videos, _, scope in
                    syncs.append(videos.map(\.postKey))
                    scopes.append(scope)
                    for await _ in stats.stream {}
                    switch reply {
                    case .partial: throw StatSyncIssues(videos: 1, followers: 0, issues: ["Stats warning"])
                    case .failed: throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Stats unavailable"])
                    case .saved: return (1, 0)
                    }
                }, favoriteStore: CatalogStore())
            let host = DashboardHost(dashboard, headerOnly: true)
            defer { host.window.orderOut(nil) }
            try host.press("Sync Stats", in: await host.showing("Sync Stats"))
            try await waitForBatch { !syncs.isEmpty }
            try host.press("TikTok", in: await host.showing("Syncing stats"))
            try host.press("Scrape Top Comments", in: await host.showing("Scrape Top Comments"))
            try await waitForBatch { !writes.isEmpty }
            try host.press("Studio (1)", in: await host.showing("Studio (1)"))
            let pending = try await host.showing("No saved TikTok", without: "Scraping")
            for title in ["Stats for Tea on YouTube", "Comments for Tea on TikTok"] {
                try expect(pending.keys.contains { $0.hasPrefix(title) }, "Missing submitted scope while viewing Studio")
            }
            try host.press("Anonymous (2)", in: pending)
            try host.press("YouTube", in: await host.showing("Scraping"))
            if statsFirst {
                stats.continuation.finish()
                let active = try await host.showing("Sync Stats", without: "Syncing stats")
                try expect(active.keys.contains { $0.hasPrefix("Scraping") }, "Stats released comments")
                comments.continuation.finish()
            } else {
                comments.continuation.finish()
                let active = try await host.showing("Comment warning")
                try expect(active.keys.contains { $0.hasPrefix("Syncing stats") }, "Comments released stats")
                stats.continuation.finish()
            }
            let statsText = reply == .failed ? "Stats unavailable" : "Updated 1 video"
            let labels = try await host.showing(statsFirst ? "Comment warning" : statsText)
            try expectEqual(syncs, [[youtube.postKey]])
            try expectEqual(scopes, [.anonymous])
            try expectEqual(writes, [tiktok.postKey])
            func height(_ title: String) throws -> CGFloat {
                let matches = labels.filter { $0.key.hasPrefix(title) }
                try expectEqual(matches.count, 1, "Expected one \(title) in \(labels.keys.sorted())")
                return try require(matches.values.first).y
            }
            let rows = try ["Comments for Tea on TikTok", "Saved 1 processable", "Comment warning",
                            "Stats for Tea on YouTube", statsText].map(height)
            try expectEqual(rows, rows.sorted(by: >), "Count or warning appeared under the wrong action")
            if reply == .partial {
                try expect(try height("Stats warning") < height(statsText), "Lost partial stats warning")
            }
            try host.press("Dismiss", in: labels)
            _ = try await host.showing("Stats for Tea on YouTube", without: "Comment warning")
        }
    }

    @MainActor static func testDashboardAnalysisFilters() async throws {
        for (filter, empty, restore, stop) in [
            ("YouTube", "No saved YouTube", "TikTok", true),
            ("Favorites (0)", "Turn off Favorites", "Turn off Favorites", true),
            ("30d", "Show all dates", "Show all dates", true),
            ("YouTube", "No saved YouTube", "TikTok", false)
        ] {
            let videos = try ["41", "42"].map { id in
                try metricVideo(id, ["topic": "Tea", "views": id == "41" ? 100 : 50, "handle": "alice",
                                     "downloaded": true, "moviePath": "/fixture/\(id).mov"])
            }
            let release = AsyncStream<Void>.makeStream()
            let wait = Task { for await _ in release.stream {} }
            let cancellations = Mutex(0)
            var writes: [PostKey] = []
            var collections = 0
            let dashboard = SearchTermDashboardView(term: "Tea", isSavedNiche: true, isArchived: false,
                library: Library(videos: videos), onToggleSavedNiche: {}, onArchive: {}, onRestore: {},
                onDelete: { _ in }, onOpenNicheExplorer: { _, _ in }, onOpenAdExplorer: { _, _ in },
                onSetTracking: { _, _, _ in nil }, onResolveYouTubeCreators: { _, _ in 0 }, onFetchFollowers: { _, _ in 0 },
                batchDeconstruction: { _ in
                    analysisDependencies(latest: { key in videos.first { $0.postKey == key } }, tag: { video in
                        writes.append(video.postKey)
                        await withTaskCancellationHandler { await wait.value } onCancel: {
                            cancellations.withLock { $0 += 1 }
                        }
                        return .init(warning: "Lesson unavailable")
                    })
                }, onDownloadVideo: { _ in throw CancellationError() }, onTagVideo: { _, _, _, _, _, _ in throw CancellationError() },
                onReconcileLesson: { _ in }, onSaveComments: { _, _ in throw CancellationError() },
                commentSource: { _, _ in
                    collections += 1
                    return .init(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: { _ in throw CancellationError() })
                }, favoriteStore: CatalogStore())
            let host = DashboardHost(dashboard)
            defer { release.continuation.finish(); host.window.orderOut(nil) }
            try host.press("Analyze or Sync", in: await host.showing("Analyze or Sync"))
            try await waitForBatch { writes.count == 1 }
            try host.press(filter, in: await host.showing("Stop Deconstruct"))
            // Wait for the old ranked section to leave the animated platform transition.
            let active = try await host.showing(empty, without: "Scrape Top Comments")
            func count(_ label: String, in positions: [String: NSPoint]) -> Int {
                positions.keys.filter { $0.hasPrefix(label) }.count
            }
            try expectEqual(count("Stop Deconstruct", in: active), 1, "Stop disappeared after \(filter)")
            try expectEqual(count("Tea on TikTok", in: active), 1)
            try expectEqual(count("Analyzing video", in: active), 1)
            if stop {
                try host.press("Stop Deconstruct", in: active)
                let stopping = try await host.showing("Stopping")
                try expectEqual(count("Stop Deconstruct", in: stopping), 0)
                try expectEqual(count("Tea on TikTok", in: stopping), 1)
            }
            try expectEqual(cancellations.withLock { $0 }, stop ? 1 : 0)
            release.continuation.finish()
            let outcome = stop ? "Stopped early" : "Deconstruction complete"
            let settled = try await host.showing(outcome)
            try expectEqual(writes, videos.prefix(stop ? 1 : 2).map(\.postKey))
            try expectEqual(count("Tea on TikTok", in: settled), 1)
            try expect(count("Lesson unavailable", in: settled) > 0, "Lost save warning")
            try host.press(restore, in: settled)
            let restored = try await host.showing("Analyze or Sync", without: empty)
            try expectEqual(count(outcome, in: restored), 1)
            try host.press("Scrape Top Comments", in: restored)
            try expectEqual(collections, 1)
            try expectEqual(count(outcome, in: await host.showing("Analyze or Sync")), 1)
        }
    }

    @MainActor static func testDashboardBatchControls() async throws {
        let video = try metricVideo("1234567890123456789", ["topic": "Tea", "views": 100, "handle": "alice"])
        let library = Library(videos: [video])
        let analysis = AsyncGate()
        let comments = AsyncStream<Void>.makeStream()
        defer {
            comments.continuation.finish()
            Task { await analysis.releaseAll() }
        }
        var starts = 0
        var downloads: [PostKey] = []
        var collections: [String] = []
        let dashboard = SearchTermDashboardView(term: "Tea", isSavedNiche: true, isArchived: false,
            library: library, onToggleSavedNiche: {}, onArchive: {}, onRestore: {}, onDelete: { _ in },
            onOpenNicheExplorer: { _, _ in }, onOpenAdExplorer: { _, _ in }, onSetTracking: { _, _, _ in nil },
            onResolveYouTubeCreators: { _, _ in 0 }, onFetchFollowers: { _, _ in 0 },
            batchDeconstruction: { _ in
                starts += 1
                return .init(downloadVideo: { post in
                    downloads.append(post.postKey)
                    try await analysis.signalStartedAndWait()
                    throw DownloadPickerDismissed()
                }, latestVideo: { _ in video }, deconstruct: { _ in throw CancellationError() },
                reconcileLesson: { _ in }, tagVideo: { _, _ in throw CancellationError() })
            },
            onDownloadVideo: { _ in throw CancellationError() }, onTagVideo: { _, _, _, _, _, _ in throw CancellationError() },
            onReconcileLesson: { _ in }, onSaveComments: { _, _ in throw CancellationError() },
            commentSource: { _, term in
                collections.append(term)
                return .init(baseURL: "http://localhost:3002", authHeader: nil, httpLoader: { _ in
                    for await _ in comments.stream {}
                    throw URLError(.notConnectedToInternet)
                })
            }, favoriteStore: CatalogStore())
        let host = DashboardHost(dashboard)
        defer { host.window.orderOut(nil) }
        let initial = try await host.showing("Analyze or Sync")
        let enabled = try host.commentButtons(in: initial).map { try host.labelBrightness(at: $0) }
        try host.press("Analyze or Sync", in: initial)
        try await waitForBatch { !downloads.isEmpty }
        let active = try await host.showing("Stop Deconstruct")
        let buttons = try host.commentButtons(in: active)
        try host.press(buttons[0])
        try expectEqual(collections, [], "Upper button started comments during analysis")
        try host.press(buttons[1])
        try expectEqual(collections, [], "Opportunity Signals started comments during analysis")
        for (button, original) in zip(buttons, enabled) {
            try expect(try host.labelBrightness(at: button) > original + 0.1, "Comment button still looks enabled")
        }
        await analysis.releaseAll()
        let idle = try await host.showing("Analyze or Sync")
        try host.press(host.commentButtons(in: idle)[1])
        try expectEqual(collections, ["Tea"])
        try host.press("Analyze or Sync", in: await host.showing("Scraping"))
        try expectEqual(starts, 1)
        try expectEqual(downloads, [video.postKey])
        comments.continuation.finish()
        let ready = try await host.showing("Scrape Top Comments")
        try host.press(host.commentButtons(in: ready)[0])
        try expectEqual(collections, ["Tea", "Tea"])
    }
}

@MainActor private func analysisDependencies(
    latest: @escaping @MainActor (PostKey) -> Video?,
    tag: @escaping @MainActor (Video) async throws -> CreativeTagReceipt = { _ in .init() }
) -> BatchDeconstructionDependencies {
    .init(downloadVideo: { _ in throw TestFailure(description: "Unexpected download") },
          latestVideo: latest,
          deconstruct: { CreativeDeconstructor.deterministicFallback(video: $0, ocrLines: [], speech: .init()) },
          reconcileLesson: { _ in throw TestFailure(description: "Unexpected lesson") },
          tagVideo: { video, _ in try await tag(video) })
}

extension CatalogTests {
    @MainActor static func testDashboardFinalSave() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            let movie = root.appending(path: "source.mp4")
            try Data([42]).write(to: movie)
            let check: [String: Any] = ["platform": "tiktok", "creator": "alice", "source": "fixture", "checkedAt": 100,
                "status": "complete", "videos": [["postId": "42", "topic": "Tea", "moviePath": movie.path]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            let expected = CreativeDeconstructor.deterministicFallback(video: video, ocrLines: ["Intro"], speech: .init())
            let owner = DashboardBatches()
            let request = DashboardBatchRequest(selection: reportSelection("Tea"), scope: .anonymous, ranked: [video])
            let release = AsyncStream<Void>.makeStream()
            defer { release.continuation.finish() }
            let wait = Task { for await _ in release.stream {} }
            var saves = 0
            let start = owner.analyze(request) { scope in
                var deps = store.batchDeconstruction(in: scope) { _ in throw TestFailure(description: "Unexpected download") }
                deps.deconstruct = { _ in expected }
                let save = deps.tagVideo
                deps.tagVideo = { post, analysis in
                    let receipt = try await save(post, analysis)
                    saves += 1
                    await wait.value
                    return receipt
                }
                return deps
            }
            guard case .started(let task) = start else { throw TestFailure(description: "Missing analysis task") }
            try await waitForBatch { saves == 1 }
            let id = try require(owner.analysisID)
            owner.stop(id)
            try expectEqual(owner.analysis?.state, .stopping(.init(total: 1, completed: 0, failed: 0)))
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first?.deconstruction, expected)
            release.continuation.finish()
            await task.value
            guard case .finished(1, 0, 0, let summary) = owner.analysis?.state else {
                throw TestFailure(description: "Final save was reported as interrupted")
            }
            try expect(summary.hasPrefix("Deconstruction complete"), summary)
            try expectEqual(owner.analysis?.context.id, id)
            try expectEqual(saves, 1)
            try expect(owner.canStart([video]), "Final save stranded admission")
        }
    }

    @MainActor static func testDashboardAnalysisLifetime() async throws {
        let videos = try (1...6).reversed().map {
            try metricVideo("short00000\($0)", ["platform": "youtube", "topic": "Tea", "favorite": true,
                "sessionMode": "authenticated", "sessionLabel": "Studio", "downloaded": true, "moviePath": "/fixture/\($0).mov"])
        }
        let saved = CreativeDeconstructor.deterministicFallback(video: videos[0], ocrLines: [], speech: .init())
        let current = try metricVideo("short000000", ["platform": "youtube", "downloaded": true, "moviePath": "/fixture/current.mov",
            "deconstructionJson": String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)])
        let selection = DashboardVideoSelection(term: " Tea ", window: .youtubeShorts, sort: .newest,
                                                recency: .last30Days, favoritesOnly: true)
        let request = DashboardBatchRequest(selection: selection, scope: .allAccounts, ranked: [current] + videos)
        var owner: DashboardBatches? = DashboardBatches()
        weak let departed = owner
        var reads: [PostKey] = []
        let start = owner?.analyze(request) { _ in
            analysisDependencies(latest: { key in
                reads.append(key)
                return videos.first { $0.postKey == key }
            })
        }
        guard case .started(let task) = start else { throw TestFailure(description: "Missing analysis task") }
        let context = try require(owner?.analysis?.context)
        try expectEqual(context.targets, videos.prefix(5).map(\.postKey))
        try expectEqual(context.normalizedTopic, "tea")
        try expectEqual(context.selection, selection)
        try expectEqual(context.scope, .allAccounts)
        for detail in ["Tea", "YouTube Shorts", "All Accounts", "30d", "Favorites", "Newest"] {
            try expect(context.label.contains(detail), context.label)
        }
        owner = nil
        try expect(departed == nil, "Analysis retained its dashboard")
        let replacement = DashboardBatches()
        await task.value
        try expectEqual(reads, context.targets)
        try expectEqual(replacement.analysis, nil)
    }

    @MainActor static func testDashboardAnalysisAdmission() async throws {
        let owner = DashboardBatches()
        let selection = reportSelection("Tea")
        let first = try metricVideo("41", ["downloaded": true, "moviePath": "/fixture/41.mov"])
        let second = try metricVideo("42", ["downloaded": true, "moviePath": "/fixture/42.mov"])
        func request(_ ranked: [Video]) -> DashboardBatchRequest {
            .init(selection: selection, scope: .account("A"), ranked: ranked)
        }
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        var scopes: [SessionDataScope] = []
        var reads: [PostKey] = []
        var writes: [PostKey] = []
        var cancelled = false
        func dependencies(_ scope: SessionDataScope) -> BatchDeconstructionDependencies {
            scopes.append(scope)
            return analysisDependencies(latest: { key in
                reads.append(key)
                return key == first.postKey ? first : nil
            }, tag: { video in
                writes.append(video.postKey)
                // A save may acknowledge even after Stop. Keep it suspended until explicitly released.
                await Task.detached { for await _ in release.stream {} }.value
                cancelled = Task.isCancelled
                return .init(warning: "Lesson unavailable")
            })
        }
        guard case .refused = owner.analyze(request([]), dependencies: dependencies) else {
            throw TestFailure(description: "Empty ranking admitted")
        }
        let analysis = CreativeDeconstructor.deterministicFallback(video: first, ocrLines: [], speech: .init())
        let saved = try metricVideo("41", ["downloaded": true, "moviePath": "/fixture/41.mov",
            "deconstructionJson": String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)])
        guard case .noWork = owner.analyze(request([saved]), dependencies: dependencies) else {
            throw TestFailure(description: "Expected synchronous no-work receipt")
        }
        try expectEqual(owner.analysis?.context.targets, [])
        try expectEqual(owner.analysis?.state, .finished(completed: 0, failed: 0, skipped: 0,
            summary: "All top breakout videos are already deconstructed."))
        try expectEqual(owner.analysisID, nil)
        try expectEqual(reads, [])
        let both = request([first, second])
        guard case .started(let task) = owner.analyze(both, dependencies: dependencies),
              case .refused = owner.analyze(both, dependencies: dependencies) else {
            throw TestFailure(description: "Duplicate analysis admission")
        }
        let id = try require(owner.analysisID)
        var sources = 0
        func tryComments() throws {
            let work = owner.collect(both, source: { _, _ in
                sources += 1
                return .init(baseURL: "", authHeader: nil, httpLoader: { _ in throw CancellationError() })
            }, save: { _, _ in throw CancellationError() })
            try expect(work == nil, "Competing comments admitted")
        }
        try tryComments()
        try await waitForBatch { !writes.isEmpty }
        let context = try require(owner.analysis?.context)
        try expectEqual(context, DashboardAnalysisContext(id: id, selection: selection, scope: .account("A"),
                                                          targets: [first.postKey, second.postKey]))
        try expectEqual(context.normalizedTopic, "tea")
        let progress = BatchDeconstructionProgress(total: 2, completed: 0, failed: 0)
        try expectEqual(owner.analysis?.state, .running(progress))
        owner.stop(id)
        try expectEqual(owner.analysis?.state, .stopping(progress))
        owner.stop(id)
        owner.finishAnalysis(id)
        try tryComments()
        try expectEqual(owner.analysisID, id)
        try expectEqual(owner.analysis, DashboardAnalysis(context: context, state: .stopping(progress)))
        guard case .refused = owner.analyze(both, dependencies: dependencies) else {
            throw TestFailure(description: "Stopping reopened analysis")
        }
        try expectEqual(sources, 0)
        release.continuation.finish()
        await task.value
        try expect(cancelled, "Stop did not reach the pending save")
        try expectEqual(reads, [first.postKey])
        try expectEqual(writes, [first.postKey])
        try expectEqual(owner.analysis?.context, context)
        guard case .finished(1, 0, 1, let summary) = owner.analysis?.state else {
            throw TestFailure(description: "Lost acknowledged save on Stop")
        }
        try expect(summary.contains("Lesson unavailable"), summary)
        guard case .started(let next) = owner.analyze(request([second]), dependencies: dependencies) else {
            throw TestFailure(description: "Stop did not settle")
        }
        let nextID = try require(owner.analysisID)
        try expect(id != nextID, "Reused analysis attempt")
        owner.stop(id)
        owner.finishAnalysis(id)
        try expectEqual(owner.analysisID, nextID)
        await next.value
        guard case .finished(0, 1, 0, let failure) = owner.analysis?.state else {
            throw TestFailure(description: "Stale Stop or missing failed receipt")
        }
        try expect(failure.contains(second.postKey.description), failure)
        try expectEqual(scopes, Array(repeating: .account("A"), count: 3))
        try expectEqual(reads, [first.postKey, second.postKey])
        try expect(owner.canStart([first]), "Failure stranded admission")
        guard case .started(let success) = owner.analyze(request([first]), dependencies: dependencies) else {
            throw TestFailure(description: "Could not restart after failure")
        }
        await success.value
        let receipt = try require(owner.analysis)
        guard case .finished(1, 0, 0, _) = receipt.state else { throw TestFailure(description: "\(receipt)") }
        let collection = try require(owner.collect(request([first]), source: { _, _ in
            .init(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: { _ in throw CancellationError() })
        }, save: { _, _ in throw CancellationError() }))
        await collection.value
        try expectEqual(owner.analysis, receipt)
        try expectEqual(writes, [first.postKey, first.postKey])
    }

    @MainActor static func testDashboardCommentAdmission() async throws {
        let owner = DashboardBatches()
        let videos = try ["42", "41"].map { try metricVideo($0, ["handle": "alice"]) }
        let request = DashboardBatchRequest(selection: reportSelection("Tea"), scope: .anonymous, ranked: videos)
        let loader = try fixtureLoader(search: "<p data-e2e='comment-level-1'>Please add offline mode</p>")
        var sources: [String] = []
        var writes: [PostKey] = []
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        func source(_ platform: Platform, _ term: String) -> DashboardCommentSource {
            sources.append(platform.rawValue + "/" + term)
            return .init(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: loader)
        }
        let save: CommentWriter = { post, items in
            writes.append(post.postKey)
            for await _ in release.stream {}
            if post.postId == "41" { throw CancellationError() }
            return .init(saved: items.count, refresh: .unavailable("Refresh failed"))
        }
        let empty = DashboardBatchRequest(selection: request.selection, scope: .anonymous, ranked: [])
        try expect(owner.collect(empty, source: source, save: save) == nil, "Empty comments admitted")
        let first = try require(owner.collect(request, source: source, save: save))
        let id = try require(owner.collectionID)
        try expect(owner.collect(request, source: source, save: save) == nil, "Duplicate comments admitted")
        var starts = 0
        guard case .refused = owner.analyze(request, dependencies: { _ in
            starts += 1
            return analysisDependencies(latest: { _ in nil })
        }) else { throw TestFailure(description: "Analysis displaced comments") }
        try expectEqual(starts, 0)
        try await waitForBatch { !writes.isEmpty }
        try expectEqual(writes, [videos[0].postKey])
        release.continuation.finish()
        await first.value
        let result = try require(owner.comments)
        try expectEqual(result.selection, request.selection)
        try expectEqual(result.scope, .anonymous)
        try expectEqual(result.targets, videos.map(\.postKey))
        try expectEqual(result.report.extractedComments, 2)
        try expectEqual(result.report.savedComments, 1)
        try expectEqual(result.report.savedPosts, 1)
        try expectEqual(result.report.failures.count, 2)
        try expect(result.report.failures[0].contains("Refresh failed"), "Lost reload warning")
        try expect(result.report.failures[1].contains("41"), "Lost failed target")
        try expect(result.summary.contains("1/2"), result.summary)
        owner.finishComments(id, report: .init())
        try expectEqual(owner.comments?.summary, result.summary)
        let next = try require(owner.collect(request, source: source, save: save))
        let nextID = try require(owner.collectionID)
        try expect(nextID != id, "Reused comment attempt")
        owner.finishComments(id, report: .init())
        try expectEqual(owner.collectionID, nextID)
        try expect(owner.comments == nil, "Stale result published")
        await next.value
        owner.dismissComments(id)
        try expectEqual(owner.comments?.id, nextID)
        owner.dismissComments(nextID)
        try expect(owner.comments == nil, "Matching dismissal left the result visible")
        try expectEqual(sources, ["tiktok/Tea", "tiktok/Tea"])
        try expectEqual(writes, result.targets + result.targets)
        try expect(owner.canStart(videos), "Partial result stranded admission")
    }

    @MainActor static func testDashboardBatchDeparture() async throws {
        try await withCatalog { store, runner in
            let video = try await seedCommentPost(.tiktok, runner: runner)
            let request = DashboardBatchRequest(selection: reportSelection("coffee"), scope: .anonymous, ranked: [video])
            let loader = try fixtureLoader(search: "<p data-e2e='comment-level-1'>Please add offline mode</p>")
            let source = DashboardCommentSource(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: loader)
            var old: DashboardBatches? = DashboardBatches()
            weak let departed = old
            let task = try require(old?.collect(request, source: { _, _ in source }, save: store.saveVideoComments))
            old = nil
            try expect(departed == nil, "Submitted work retained its presentation owner")
            let replacement = DashboardBatches()
            let next = try require(replacement.collect(request, source: { _, _ in
                .init(baseURL: "http://fixture.invalid", authHeader: nil, httpLoader: { _ in throw CancellationError() })
            }, save: store.saveVideoComments))
            await next.value
            await task.value
            let current = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(current.videos.first?.usableComments.map(\.text), ["Please add offline mode"])
            let result = try require(replacement.comments)
            try expectEqual(result.report.savedComments, 0)
            try expectEqual(result.report.failures.count, 1)
            try expect(replacement.canStart([video]), "Failed collection stranded replacement")
        }
    }
}
