import SwiftUI

private func explorerPost(_ id: String = "first000001") -> NichePost {
    NichePost(rank: 1, platform: .youtube, postId: id, handle: CreatorHandle("author"),
              session: .anonymous, caption: "Coffee", postUrl: "", thumbnailUrl: nil,
              publishedAt: nil, hashtags: [], views: 1, likes: nil, comments: nil, shares: nil)
}

@MainActor private func menuButtons(in view: NSView) -> [NSPopUpButton] {
    if let button = view as? NSPopUpButton { return [button] }
    return view.subviews.flatMap { menuButtons(in: $0) }
}

extension CatalogTests {
    @MainActor static func testExplorerCommittedImport() async throws {
        try await withCatalog { _, runner in
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let gate = AsyncGate(), calls = RecordingBox<String>()
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                let data = try await runner(args)
                if args.first == "record-checks" {
                    try await Task.detached { try await gate.signalStartedAndWait() }.value
                }
                return data
            }, httpLoader: { _ in throw URLError(.notConnectedToInternet) }, defaults: defaults)
            let post = explorerPost(), owner = NicheExplorerCoordinator()
            owner.selectedIDs = [post.id]
            let task = try require(owner.importSelection([post], query: "coffee") { posts, topic in
                try await store.importExplorerSelection(posts, topic: topic, source: "fixture", session: .anonymous)
            })
            await gate.waitUntilStarted()
            let saved = try await CatalogClient.fetchLibrary(runner: runner)
            // All three row types use this same control. Deliver even a previously captured
            // menu action while the native controls are disabled.
            let menus = ["creator", "user", "author"].map { handle in
                ExplorerTrackingMenu(coordinator: owner, handle: CreatorHandle(handle), platform: .youtube,
                                     tracking: (false, false), save: { handle, platform, edit in
                    try await store.saveCreatorAccount(.setTracking(handle, platform, edit))
                })
            }
            _ = NSApplication.shared
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            let host = NSHostingView(rootView: VStack { menus[0]; menus[1]; menus[2] })
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let enabledDuringImport = menuButtons(in: host).map(\.isEnabled)
            owner.feedbackError = "Independent feedback"
            for menu in menus { menu.menu(for: owner.visit).onChange(.content(true)) }
            let track = owner.runOperation(initialStatus: .tracking) {
                await calls.append("tracking")
                return .succeeded("Tracked")
            }
            await gate.releaseAll()
            await task.value
            await track?.value
            try expectEqual(saved.videos.map(\.postKey), [post.id])
            try expect(track == nil && !task.isCancelled, "Tracking displaced a committed import")
            try expectEqual(enabledDuringImport, [false, false, false])
            try expectEqual(owner.feedbackError, "Independent feedback")
            try expectEqual(await calls.snapshot(), ["record-checks", "library"])
            try expectEqual(owner.selectedIDs, [])
            try expectEqual(store.library.videos.map(\.postKey), [post.id])
            let message = "Imported 1 of 1 selected post(s) for “coffee”."
            try expectEqual(owner.commands.importReceipt, .succeeded(message))
            let actual = ImageRenderer(content: VStack { ExplorerCommandFeedback(commands: owner.commands) })
            let expected = ImageRenderer(content: Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.positive))
            let rendered = try require(actual.nsImage?.tiffRepresentation)
            try expect(rendered == expected.nsImage?.tiffRepresentation, "Expected exactly one visible import receipt")
            host.layoutSubtreeIfNeeded()
            try expectEqual(menuButtons(in: host).map(\.isEnabled), [true, true, true])
            menus[2].menu(for: owner.visit).onChange(.ads(true))
            let tracking = try require(owner.operationTask)
            await tracking.value
            try expectEqual(await calls.snapshot(), ["record-checks", "library", "set-tracking", "library"])
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expect(library.trackingState(platform: .youtube, handle: post.handle).ads, "Tracking did not resume")
            try expectEqual(owner.commands.importReceipt, .succeeded(message))
        }
    }

    @MainActor static func testExplorerImportLifetime() async throws {
        let owner = NicheExplorerCoordinator(), post = explorerPost(), other = explorerPost("second00002")
        let posts = [other, post]
        var writes = 0
        owner.selectedIDs = [post.id, other.id]
        try expect(owner.importSelection([], query: "empty") { _, _ in 0 } == nil, "Empty import admitted")
        let cancelled = try require(owner.importSelection(posts, query: "coffee") { _, _ in writes += 1; return 2 })
        cancelled.cancel()
        await cancelled.value
        try expect(!owner.commands.isBusy && writes == 0, "Prestart cancellation stranded or dispatched the import")

        let gate = AsyncGate()
        let oldVisit = owner.visit
        let old = try require(owner.importSelection(posts, query: "coffee") { submitted, query in
            writes += 1
            try await Task.detached { try await gate.signalStartedAndWait() }.value
            try expectEqual(submitted, posts)
            try expectEqual(query, "coffee")
            return 2
        })
        try expect(owner.importSelection(posts, query: "duplicate") { _, _ in writes += 1; return 2 } == nil, "Duplicate admitted")
        await gate.waitUntilStarted()
        owner.leave()
        try expect(owner.runOperation(initialStatus: .tracking) { .idle } == nil, "Departed visit accepted work")
        owner.appear()
        owner.selectedIDs = [post.id, other.id]
        let staleMenu = ExplorerTrackingMenu(coordinator: owner, handle: post.handle, platform: post.platform,
                                            tracking: (false, false), save: { _, _, _ in writes += 1 })
        staleMenu.menu(for: oldVisit).onChange(.ads(true))
        let nextGate = AsyncGate()
        let next = try require(owner.importSelection(posts, query: "tea") { submitted, query in
            writes += 1
            try expectEqual(submitted, posts)
            try expectEqual(query, "tea")
            try await nextGate.signalStartedAndWait()
            return 2
        })
        owner.selectedIDs.remove(post.id)
        owner.selectedIDs.insert(post.id)
        await nextGate.waitUntilStarted()
        await gate.releaseAll()
        await old.value
        try expect(owner.commands.isImporting && !owner.canTrack, "Late completion released the new visit")
        try expectEqual(owner.commands.importReceipt, .idle)
        try expectEqual(owner.selectedIDs, [post.id, other.id])
        await nextGate.releaseAll()
        await next.value
        try expectEqual(writes, 2)
        try expectEqual(owner.selectedIDs, [post.id])
        try expectEqual(owner.commands.importReceipt, .succeeded("Imported 2 of 2 selected post(s) for “tea”."))
        var settled = owner.commands
        let id = UUID()
        let selection = ExplorerCommands.Selection(query: "coffee", posts: posts, retained: [post.id])
        try expect(settled.begin(.importing(selection), id: id), "New import refused")
        let partial = CatalogSaveIssues(saved: 1, errors: ["owner conflict", "reload failed"])
        try expectEqual(settled.finishImport(.failure(partial), id: id), [])
        try expectEqual(settled.finishImport(.success(2), id: id), [])
        try expectEqual(settled.importReceipt, .partial(message: "Imported 1 of 2 selected post(s) for “coffee”.",
                                                       warning: "owner conflict · reload failed"))
        let search = try require(owner.runOperation(initialStatus: .searching) { .idle })
        let tracking = try require(owner.runOperation(initialStatus: .tracking) { .succeeded("Tracked") })
        await search.value
        await tracking.value
        try expect(search.isCancelled, "Tracking no longer replaces search")
        try expectEqual(owner.commands.status, .succeeded("Tracked"))
    }

    @MainActor static func testExplorerImportRecovery() async throws {
        enum Scenario { case warning, lost, departed }
        for scenario in [Scenario.warning, .lost, .departed] {
            try await withCatalog { _, runner in
                let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                let calls = RecordingBox<String>(), oldRead = AsyncGate(), reply = AsyncGate()
                let store = CatalogStore(cliRunner: { args in
                    await calls.append(args[0])
                    if args.first == "record-checks" {
                        let data = try await runner(args)
                        try await Task.detached { try await reply.holdFirstCall() }.value
                        if scenario == .warning { return data }
                        throw URLError(.networkConnectionLost)
                    }
                    let reads = await calls.snapshot().filter { $0 == "library" }.count
                    if reads == 1 {
                        let before = try await runner(args)
                        try await oldRead.signalStartedAndWait()
                        return before
                    }
                    if reads == 2 && scenario != .departed { throw URLError(.cannotDecodeContentData) }
                    try Task.checkCancellation()
                    return try await runner(args)
                }, httpLoader: { _ in throw URLError(.notConnectedToInternet) }, defaults: defaults)
                let earlier = Task { try await store.reload() }
                await oldRead.waitUntilStarted()
                let owner = NicheExplorerCoordinator(), post = explorerPost()
                owner.selectedIDs = [post.id]
                let task = try require(owner.importSelection([post], query: "coffee") { posts, topic in
                    try await store.importExplorerSelection(posts, topic: topic, source: "fixture", session: .anonymous)
                })
                await reply.waitUntilStarted()
                try expect(!owner.canTrack && store.explorerImportBlock != nil, "Dispatched import lost ownership")
                if scenario == .departed {
                    owner.leave()
                    owner.appear()
                    owner.selectedIDs = [post.id]
                } else if scenario == .warning {
                    task.cancel()
                }
                await reply.releaseAll()
                await task.value
                await oldRead.releaseAll()
                try await earlier.value
                try expectEqual(try await CatalogClient.fetchLibrary(runner: runner).videos.map(\.postKey), [post.id])
                try expect(owner.canTrack, "Settlement stranded tracking")
                switch scenario {
                case .warning:
                    guard case .partial(let message, let warning) = owner.commands.importReceipt else {
                        throw TestFailure(description: "Lost the confirmed count after reload failure")
                    }
                    try expectEqual(message, "Imported 1 of 1 selected post(s) for “coffee”.")
                    try expect(warning.contains("Library reload"), "Missing reload warning")
                    try expectEqual(owner.selectedIDs, [])
                case .lost:
                    guard case .failed(let message, _) = owner.commands.importReceipt else {
                        throw TestFailure(description: "Lost reply presented as confirmed")
                    }
                    try expect(message.contains("unconfirmed") && message.contains("Library reload"), "Missing recovery guidance")
                    try expectEqual(owner.selectedIDs, [post.id])
                    try expect(store.explorerImportBlock != nil, "A pre-write read released the retry guard")
                    var rejection: String?
                    do {
                        _ = try await store.importExplorerSelection([post], topic: "coffee", source: "fixture", session: .anonymous)
                    } catch { rejection = error.localizedDescription }
                    try expect(rejection?.contains("Reload") == true, "Unreconciled write was not refused")
                    try await store.reload()
                    try expectEqual(store.library.videos.map(\.postKey), [post.id])
                case .departed:
                    try expectEqual(owner.commands.importReceipt, .idle)
                    try expectEqual(owner.selectedIDs, [post.id])
                    try expectEqual(store.library.videos.map(\.postKey), [post.id])
                }
                try expectEqual(store.explorerImportBlock, nil)
                try expectEqual(await calls.snapshot(), ["library", "record-checks", "library"] + (scenario == .lost ? ["library"] : []))
            }
        }
    }
}
