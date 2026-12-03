import SwiftUI
import Vision

@MainActor private final class DashboardHost {
    let window: NSWindow
    let host: NSHostingView<SearchTermDashboardView>

    init(_ dashboard: SearchTermDashboardView) {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 1400, height: 2200),
                          styleMask: .borderless, backing: .buffered, defer: false)
        host = NSHostingView(rootView: dashboard)
        host.sizingOptions = []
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

    func buttons() throws -> [String: NSPoint] {
        let bitmap = try snapshot()
        // Read smaller tiles so Vision preserves the dashboard's compact button labels.
        let image = try require(bitmap.cgImage)
        let scale = CGFloat(image.width) / host.bounds.width
        var positions: [String: NSPoint] = [:]
        for y in stride(from: 0, to: Int(host.bounds.height), by: 360) {
            let tile = CGRect(x: 700, y: CGFloat(y), width: 700, height: 400)
            let crop = try require(image.cropping(to: tile.applying(.init(scaleX: scale, y: scale))))
            let request = VNRecognizeTextRequest()
            let titles = ["Scrape Top Comments", "Analyze or Sync", "Stop Deconstruct", "Scraping"]
            request.customWords = titles
            try VNImageRequestHandler(cgImage: crop).perform([request])
            for label in request.results ?? [] {
                guard let line = label.topCandidates(1).first else { continue }
                // Vision can group adjacent buttons into one line or include a spinner.
                for title in titles {
                    guard let range = line.string.range(of: title, options: .caseInsensitive),
                          let box = try line.boundingBox(for: range)?.boundingBox else { continue }
                    let point = NSPoint(x: tile.minX + box.midX * tile.width,
                        y: host.bounds.height - tile.minY - (1 - box.midY) * CGFloat(crop.height) / scale)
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

    func showing(_ text: String) async throws -> [String: NSPoint] {
        let deadline = ContinuousClock.now + .seconds(10)
        while true {
            let positions = try buttons()
            if positions.keys.contains(where: { $0.contains(text) }) { return positions }
            try expect(ContinuousClock.now < deadline, "Missing \(text) in \(positions.keys.sorted())")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func press(_ prefix: String, in positions: [String: NSPoint]) throws {
        try press(require(positions.first { $0.key.hasPrefix(prefix) }?.value))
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
            onOpenNicheExplorer: { _, _ in }, onOpenAdExplorer: { _, _ in }, onSetTracking: { _, _, _ in },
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
        try expectEqual(owner.analysis, .finished(completed: 0, failed: 0, cancelled: false,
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
        let progress = owner.analysis
        owner.stop(id)
        owner.stop(id)
        owner.finishAnalysis(id)
        try tryComments()
        try expectEqual(owner.analysisID, id)
        try expectEqual(owner.analysis, progress)
        try expectEqual(sources, 0)
        release.continuation.finish()
        await task.value
        try expect(cancelled, "Stop did not reach the pending save")
        try expectEqual(reads, [first.postKey])
        try expectEqual(writes, [first.postKey])
        guard case .finished(1, 0, true, let summary) = owner.analysis else {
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
        guard case .finished(0, 1, false, let failure) = owner.analysis else {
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
        let receipt = owner.analysis
        guard case .finished(1, 0, false, _) = receipt else { throw TestFailure(description: "\(receipt)") }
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
