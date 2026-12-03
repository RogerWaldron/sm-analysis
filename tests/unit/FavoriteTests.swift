import SwiftUI
import Vision

@MainActor private func seedFavorites(_ store: CatalogStore) async throws -> [PostKey] {
    for id in ["first000001", "second00002"] {
        try await store.recordRawCheck(Data(#"{"platform":"youtube","creator":"alice","checkedAt":1000,"source":"fixture","singlePost":true,"status":"complete","videos":[{"postId":"\#(id)","views":12}]}"#.utf8))
    }
    return store.library.videos.map(\.postKey).sorted { $0.description < $1.description }
}

@MainActor private func favoriteStore(_ library: Library, runner: @escaping CLICommandRunner) -> CatalogStore {
    let store = CatalogStore(cliRunner: runner, defaults: UserDefaults(suiteName: UUID().uuidString)!)
    store.library = library
    return store
}

@MainActor private func waitForFavorite(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        try expect(ContinuousClock.now < deadline, "Favorite control did not settle")
        try await Task.sleep(for: .milliseconds(10))
    }
}

// Deliver events only to this host. No global cursor movement or accessibility permission.
@MainActor private final class FavoriteHost {
    let window: NSWindow
    let host: NSHostingView<AnyView>

    init() {
        _ = NSApplication.shared
        window = NSWindow(contentRect: NSRect(x: -4000, y: 0, width: 800, height: 160),
                          styleMask: .borderless, backing: .buffered, defer: false)
        host = NSHostingView(rootView: AnyView(EmptyView()))
        host.sizingOptions = []
        window.contentView = host
        window.orderFront(nil)
    }

    func show(_ content: some View) {
        host.rootView = AnyView(content.frame(width: 800, height: 160))
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }

    func pressStar() throws { try click(NSPoint(x: 400, y: 80)) }

    private func click(_ point: NSPoint) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try require(NSEvent.mouseEvent(with: type, location: point,
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            window.sendEvent(event)
        }
    }

    func press(_ title: String) throws {
        let label = try require(labels().first { $0.topCandidates(1).first?.string == title })
        let box = label.boundingBox
        try click(NSPoint(x: box.midX * host.bounds.width, y: box.midY * host.bounds.height))
    }

    func text() throws -> String {
        try labels().compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    private func labels() throws -> [VNRecognizedTextObservation] {
        host.layoutSubtreeIfNeeded()
        let bitmap = try require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: try require(bitmap.cgImage)).perform([request])
        return request.results ?? []
    }
}

extension CatalogTests {
    @MainActor static func testDashboardFavoriteScope() async throws {
        try await withCatalog { seed, runner in
            let key = try await seedFavorites(seed)[0]
            let store = favoriteStore(seed.library, runner: runner)
            let host = FavoriteHost()
            defer { host.window.orderOut(nil) }
            let selection = DashboardVideoSelection(term: "Tea", window: .youtubeLong, sort: .newest,
                                                    recency: .allTime, favoritesOnly: false)
            let context = DashboardScope(selection: selection, scope: .anonymous)
            let owner = DashboardFeedback()
            let release = AsyncStream<Void>.makeStream()
            defer { release.continuation.finish() }
            let stats = try require(owner.sync(seed.library.videos, in: context, analysisID: nil) { _, _, _ in
                for await _ in release.stream {}
                return (0, 0)
            })
            for style in [FavoriteButton.Style.row, .labeled] {
                let previous = store.favoriteChanges[key]?.id
                host.show(FavoriteButton(store: store, key: key, style: style, context: context))
                try host.pressStar()
                try await waitForFavorite {
                    store.favoriteChanges[key]?.id != previous && store.favoriteChanges[key]?.phase == .finished(.saved)
                }
                let change = try require(store.favoriteChanges[key])
                try expectEqual(change.context, context)
                host.show(FavoriteFeedback(store: store))
                let text = try host.text()
                try expect(text.contains("Tea on YouTube") && text.contains("Saved favorite"), text)
                try expect(owner.syncing, "Favorite settlement released stats")
            }
            release.continuation.finish()
            await stats.value
            try expectEqual(owner.entries.first?.phase, .reported(.stats(videos: 0, followers: 0, issues: [])))
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.postKey == key }?.favorite, false)
        }
    }

    @MainActor static func testFavoriteRecovery() async throws {
        try await withCatalog { seed, runner in
            let keys = try await seedFavorites(seed), key = keys[0]
            let calls = RecordingBox<[String]>()
            let store = favoriteStore(seed.library) { args in
                await calls.append(args)
                if args.first == "library", await calls.snapshot().count <= 3 { throw URLError(.cannotLoadFromNetwork) }
                return try await runner(args)
            }
            let host = FavoriteHost()
            defer { host.window.orderOut(nil) }
            let original = store.favoriteStar(key)
            host.show(FavoriteButton(store: store, key: key, style: .inspector))
            try host.pressStar()
            try await waitForFavorite { if case .recovery = store.favoriteChanges[key]?.phase { true } else { false } }
            let saved = try await CatalogClient.fetchLibrary(runner: runner)
            try expectEqual(saved.videos.first { $0.postKey == key }?.favorite, true)
            try expectEqual(store.favoriteValues[key], false)
            try expectEqual(store.favoriteStar(key).value, true)
            try expect(!store.favoriteStar(key).canToggle, "Unreconciled star enabled")
            let failed = try require(store.favoriteChanges[key])
            guard case .recovery(let read, _) = failed.phase else { throw TestFailure(description: "Missing recovery") }
            try expectEqual(read.outcome, .saved)
            store.dismissFavorite(failed)
            try expect(store.toggleFavorite(original) == nil, "Stale action admitted")
            for style in [FavoriteButton.Style.row, .labeled, .inspector] {
                host.show(FavoriteButton(store: store, key: key, style: style))
                try host.pressStar()
            }
            // Switch the selected inspector. Window feedback must still identify the first post.
            host.show(VStack {
                FavoriteButton(store: store, key: keys[1], style: .inspector)
                FavoriteFeedback(store: store)
            })
            let text = try host.text()
            try expect(text.contains("first") && text.contains("Saved favorite on") && text.contains("reload failed"),
                       "Committed favorite left a stale star with no recovery message. Rendered \(text)")
            try host.press("Reload Library")
            try await waitForFavorite {
                guard case .recovery(let next, _) = store.favoriteChanges[key]?.phase else { return false }
                return next.id != read.id
            }
            try expect(store.retryFavoriteRead(failed) == nil, "Old retry admitted")
            try host.press("Reload Library")
            try await waitForFavorite { store.favoriteChanges[key]?.phase == .finished(.saved) }
            try expectEqual(store.favoriteValues[key], true)
            try expect(store.favoriteStar(key).canToggle, "Read did not restore admission")
            try expectEqual(await calls.snapshot(), [
                ["set-favorite", "--report", "--platform", "youtube", "--favorite", "true", "--", key.postId],
                ["library"], ["library"], ["library"]
            ])
            let finished = try require(store.favoriteChanges[key])
            try host.press("Dismiss")
            try await waitForFavorite { store.favoriteChanges[key] == nil }
            host.show(FavoriteButton(store: store, key: key, style: .row))
            try host.pressStar()
            try await waitForFavorite { store.favoriteChanges[key]?.phase == .finished(.saved) }
            store.dismissFavorite(finished)
            try expectEqual(store.favoriteChanges[key]?.target, false)
            try expectEqual(store.favoriteStar(key).value, false)
            store.dismissFavorite(try require(store.favoriteChanges[key]))
            try expect(store.toggleFavorite(original) == nil, "An old click survived a round trip and dismissal")
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.postKey == key }?.favorite, false)
            try expectEqual(await calls.snapshot().map { $0[0] }, ["set-favorite", "library", "library", "library", "set-favorite", "library"])
        }
    }

    @MainActor static func testFavoriteOutcomes() async throws {
        try await withCatalog { seed, runner in
            let key = try await seedFavorites(seed)[0]
            let calls = RecordingBox<String>()
            let store = favoriteStore(seed.library) { args in
                await calls.append(args[0])
                let data = try await runner(args)
                switch await calls.snapshot().count {
                case 1: throw CancellationError() // Lost after commit.
                case 2: throw URLError(.timedOut)
                case 4: return Data() // No decodable acknowledgement.
                case 6:
                    // Another writer changes the value between acknowledgement and reconciliation.
                    _ = try await CatalogClient.setFavorite(post: key, favorite: false, runner: runner)
                    return data
                default: return data
                }
            }
            let cancelled = try require(store.toggleFavorite(store.favoriteStar(key)))
            cancelled.cancel()
            await cancelled.value
            try expectEqual(store.favoriteChanges[key]?.phase, .finished(.rejected("Cancelled before saving.")))
            try expectEqual(await calls.snapshot(), [])
            let host = FavoriteHost()
            defer { host.window.orderOut(nil) }
            host.show(FavoriteButton(store: store, key: key, style: .labeled))
            try host.pressStar()
            try await waitForFavorite { if case .recovery = store.favoriteChanges[key]?.phase { true } else { false } }
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.postKey == key }?.favorite, true)
            try expectEqual(store.favoriteStar(key).value, nil)
            try expect(!store.favoriteStar(key).canToggle, "Lost reply permitted replay")
            host.show(FavoriteFeedback(store: store, key: key))
            let text = try host.text()
            try expect(text.contains("Could not confirm") && text.contains("reload failed"), "Missing uncertainty warning. \(text)")
            try await store.reload()
            let lost = try require(store.favoriteChanges[key])
            guard case .finished(.uncertain) = lost.phase else { throw TestFailure(description: "Matching state invented a receipt") }
            try expectEqual(store.favoriteStar(key).value, true)
            await store.toggleFavorite(store.favoriteStar(key))?.value
            guard case .finished(.uncertain) = store.favoriteChanges[key]?.phase else { throw TestFailure(description: "Empty reply confirmed") }
            try expectEqual(store.favoriteStar(key).value, false)
            await store.toggleFavorite(store.favoriteStar(key))?.value
            let conflict = try require(store.favoriteChanges[key])
            try expectEqual(conflict.phase, .finished(.saved))
            try expectEqual(store.favoriteStar(key).value, false)
            try expect(conflict.message(current: store.favoriteValues[key]).contains("Saved favorite on. Library shows favorite off."), "Lost divergence")
            try expectEqual(await calls.snapshot(), ["set-favorite", "library", "library", "set-favorite", "library", "set-favorite", "library"])

            // The displayed library still contains a row absent from this independent catalog.
            try await withCatalog { empty, otherRunner in
                let missing = favoriteStore(seed.library, runner: otherRunner)
                await missing.toggleFavorite(missing.favoriteStar(key))?.value
                let rejected = try require(missing.favoriteChanges[key])
                try expectEqual(rejected.phase, .finished(.rejected("Post was missing when saving.")))
                try expect(!missing.favoriteStar(key).canToggle && missing.favoriteStar(key).value == nil, "Missing row writable")
                try expectEqual(try await CatalogClient.fetchLibrary(runner: otherRunner).videos.count, 0)
                host.show(FavoriteFeedback(store: missing))
                let message = try host.text()
                try expect(message.contains("rejected") && message.contains("absent"), "Missing rejection. \(message)")
                _ = try await seedFavorites(empty)
                try await missing.reload()
                try expect(missing.favoriteStar(key).canToggle, "Returning row stayed disabled")
            }
        }
    }
}

extension CatalogTests {
    @MainActor static func testFavoriteOrdering() async throws {
        try await withCatalog { seed, runner in
            let keys = try await seedFavorites(seed), a = keys[0], b = keys[1]
            let old = AsyncGate(), late = AsyncGate(), calls = RecordingBox<String>()
            defer { Task { await old.releaseAll(); await late.releaseAll() } }
            let store = favoriteStore(seed.library) { args in
                await calls.append(args[0])
                let data = try await runner(args)
                if args.first == "library" {
                    switch await calls.snapshot().filter({ $0 == "library" }).count {
                    case 1: try await old.signalStartedAndWait()
                    case 2:
                        try await late.signalStartedAndWait()
                        throw URLError(.timedOut)
                    default: break
                    }
                }
                return data
            }
            let prior = Task { try await store.reload() }
            await old.waitUntilStarted()
            let star = store.favoriteStar(a)
            let first = try require(store.toggleFavorite(star))
            try expect(store.toggleFavorite(star) == nil, "Duplicate start before suspension")
            await late.waitUntilStarted()
            let reading = try require(store.favoriteChanges[a])
            guard case .reading(let read) = reading.phase else { throw TestFailure(description: "Expected pending read") }
            await old.releaseAll()
            try await prior.value
            try expectEqual(store.favoriteValues[a], false)
            try expectEqual(store.favoriteChanges[a], reading)
            try expectEqual(store.favoriteStar(a).value, true)
            try expect(!store.favoriteStar(a).canToggle, "Pre-write read released the post")
            let second = try require(store.toggleFavorite(store.favoriteStar(b)))
            await second.value
            try expectEqual(store.favoriteChanges[a]?.phase, .finished(.saved))
            try expectEqual(store.favoriteChanges[b]?.phase, .finished(.saved))
            try expectEqual(store.favoriteValues, [a: true, b: true])
            let newer = try require(store.toggleFavorite(store.favoriteStar(a)))
            await newer.value
            let latest = try require(store.favoriteChanges[a])
            await late.releaseAll()
            await first.value
            try expectEqual(store.favoriteChanges[a], latest)
            try expectEqual(latest.phase, .finished(.saved))
            try expectEqual(store.favoriteValues, [a: false, b: true])
            try expectEqual(await calls.snapshot(), ["library", "set-favorite", "library", "set-favorite", "library", "set-favorite", "library"])
            var duplicate = reading
            duplicate.received(.uncertain("duplicate"), after: 999, readID: UUID())
            duplicate.failed(readID: UUID(), reason: "foreign")
            duplicate.published(revision: read.afterRevision)
            try expectEqual(duplicate, reading)
        }
    }

    @MainActor static func testFavoriteCancelledWaiter() async throws {
        try await withCatalog { seed, runner in
            let key = try await seedFavorites(seed)[0]
            let gate = AsyncGate(), calls = RecordingBox<String>()
            let store = favoriteStore(seed.library) { args in
                await calls.append(args[0])
                if args.first == "set-favorite" {
                    let reply = try await runner(args)
                    try await Task.detached { try await gate.signalStartedAndWait() }.value
                    return reply
                }
                try Task.checkCancellation()
                if await calls.snapshot().count == 2 { return Data(#"{"videos":[],"creators":[],"playlists":[],"outliers":[]}"#.utf8) }
                return try await runner(args)
            }
            let task = try require(store.toggleFavorite(store.favoriteStar(key)))
            await gate.waitUntilStarted()
            task.cancel()
            await gate.releaseAll()
            await task.value
            try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.first { $0.postKey == key }?.favorite, true)
            let receipt = try require(store.favoriteChanges[key])
            try expectEqual(receipt.phase, .finished(.saved))
            try expect(!store.favoriteStar(key).canToggle, "Absent post allowed another write")
            try expect(receipt.message(current: store.favoriteValues[key]).contains("Post absent"), "Missing disappearance")
            try await store.reload()
            try expectEqual(store.favoriteStar(key).value, true)
            try expect(store.favoriteStar(key).canToggle, "Returning post did not regain its star")
            try expectEqual(store.favoriteChanges[key], receipt)
            try expectEqual(await calls.snapshot(), ["set-favorite", "library", "library"])
        }
    }
}
