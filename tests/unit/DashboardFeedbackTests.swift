import Foundation

extension CatalogTests {
    @MainActor static func testDashboardTrackingReceipts() async throws {
        let owner = DashboardFeedback()
        let context = DashboardScope(selection: reportSelection("Tea"), scope: .anonymous)
        let alice = AccountKey(platform: .tiktok, handle: CreatorHandle("Alice"))
        let bob = AccountKey(platform: .tiktok, handle: CreatorHandle("Bob"))
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        var calls: [AccountKey] = []
        let first = try require(owner.track(alice, edit: .content(true), in: context) { handle, platform, _ in
            calls.append(AccountKey(platform: platform, handle: handle))
            for await _ in release.stream {}
            return "Reload failed"
        })
        let original = try require(owner.entries.first?.submission)
        owner.dismiss(original.id)
        let alias = AccountKey(platform: .tiktok, handle: CreatorHandle("@ALICE"))
        try expect(owner.track(alias, edit: .ads(true), in: context) { _, _, _ in
            throw TestFailure(description: "Repeated tracking")
        } == nil, "Admitted a second change for the same account")
        let second = try require(owner.track(bob, edit: .ads(true), in: context) { handle, platform, _ in
            calls.append(AccountKey(platform: platform, handle: handle))
            throw CancellationError()
        })
        await second.value
        try expect(!owner.canTrack(alice) && owner.canTrack(bob), "Bob released Alice")
        let bobReceipt = try require(owner.entries.first)
        try expect(bobReceipt.submission.title.contains("@Bob"), bobReceipt.submission.title)
        try expectEqual(bobReceipt.phase, .reported(.issue(CancellationError().localizedDescription)))
        release.continuation.finish()
        await first.value
        try expectEqual(Set(calls), [alice, bob])
        try expectEqual(calls.count, 2)
        try expectEqual(owner.entries.last?.phase, .reported(.saved("Content tracking on for @Alice.", issues: ["Reload failed"])))
        let settled = owner.entries
        owner.finish(original, .issue("duplicate"))
        try expectEqual(owner.entries, settled)

        let changed = DashboardScope(selection: reportSelection("Tea", favoritesOnly: true), scope: .account("Studio"))
        let next = try require(owner.track(alice, edit: .content(false), in: changed) { _, _, _ in nil })
        let pending = owner.entries
        owner.finish(original, .issue("late failure"))
        owner.finish(.init(id: pending[0].id, context: changed, action: bobReceipt.submission.action), .saved("foreign"))
        owner.finish(.init(id: pending[0].id, context: context, action: pending[0].submission.action), .issue("wrong scope"))
        try expectEqual(owner.entries, pending)
        await next.value
        owner.dismiss(original.id)
        try expectEqual(owner.entries.count, 2)
        try expectEqual(owner.entries.first?.phase, .reported(.saved("Content tracking off for @Alice.")))
        owner.dismiss(bobReceipt.id)
        try expectEqual(owner.entries.map(\.id), [pending[0].id])
    }

    @MainActor static func testDashboardIndependentFeedback() async throws {
        let owner = DashboardFeedback()
        let selection = DashboardVideoSelection(term: "Tea", window: .youtubeLong, sort: .newest, recency: .allTime, favoritesOnly: false)
        let context = DashboardScope(selection: selection, scope: .anonymous)
        let post = try metricVideo("abcdefghijk", ["platform": "youtube", "topic": "Tea", "handle": "youtube_creator"])
        let topic = DashboardTopic(selection: selection, library: Library(videos: [post]), scope: context.scope, now: Date())
        let handle = CreatorHandle("Alice")
        let release = AsyncStream<Void>.makeStream()
        defer { release.continuation.finish() }
        var targets: [AccountKey] = []
        var resolved: [PostKey] = []
        let fetch = try require(owner.fetch([handle], in: context) { platform, handles in
            targets = handles.map { AccountKey(platform: platform, handle: $0) }
            for await _ in release.stream {}
            throw CatalogSaveIssues(saved: 1, errors: ["Follower warning"], unit: .creators)
        })
        let resolve = try require(owner.resolve([post], in: context) { videos, term in
            try expectEqual(term, "Tea")
            resolved = videos.map(\.postKey)
            return 0
        })
        try expect(owner.fetching && owner.resolving && !owner.canFetch, "Missing independent pending actions")
        try expect(owner.resolve([post], in: context) { _, _ in 9 } == nil, "Duplicate resolution")
        let stats = try require(owner.sync([post], in: context, analysisID: nil) { _, _, _ in (1, 2) })
        try expect(owner.sync([post], in: context, analysisID: nil) { _, _, _ in (9, 9) } == nil, "Duplicate sync")
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "tea.md")
        owner.export(topic.cohort, to: directory)
        guard case .reported(.issue) = owner.entries.first?.phase else { throw TestFailure(description: "Missing export failure") }
        owner.export(topic.cohort, to: file)
        try expectEqual(try String(contentsOf: file, encoding: .utf8), topic.cohort.researchReport())
        let empty = DashboardTopic(selection: selection, library: Library(videos: []), scope: context.scope, now: Date())
        try expect(owner.brief(.init(topic: empty), format: .longForm) == nil, "Empty brief")
        try expectEqual(owner.entries.first?.phase, .reported(.issue("No matching videos saved yet.")))
        try expect(owner.brief(.init(topic: topic), format: .longForm) != nil, "Missing brief")
        try expectEqual(owner.entries.first?.phase, .reported(.saved("Exported tea.md.")))
        await resolve.value
        await stats.value
        try expect(owner.fetching && !owner.resolving && !owner.syncing, "A sibling cleared followers")
        try expect(owner.sync([post], in: context, analysisID: UUID()) { _, _, _ in (0, 0) } == nil, "Sync started during analysis")
        release.continuation.finish()
        await fetch.value
        try expectEqual(targets, [AccountKey(platform: .youtube, handle: handle)])
        try expectEqual(resolved, [post.postKey])
        try expectEqual(owner.entries.map(\.phase), [
            .reported(.saved("Exported tea.md.")),
            .reported(.stats(videos: 1, followers: 2, issues: [])),
            .reported(.issue("Could not resolve creator handles right now.")),
            .reported(.saved("Saved 1 creator count(s).", issues: ["Follower warning"]))
        ])
        let resolving = try require(owner.resolve([post], in: context) { _, _ in 1 })
        try expect(owner.fetch([handle], in: context) { _, _ in 1 } == nil, "Fetch started during resolution")
        await resolving.value
        try expect(owner.canFetch, "Resolution did not release follower admission")
    }

    @MainActor static func testDashboardFeedbackDeparture() async throws {
        try await withCatalog { _, runner in
            let calls = RecordingBox<String>()
            let store = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                if args == ["library"] { throw URLError(.cannotLoadFromNetwork) }
                return try await runner(args)
            }, defaults: UserDefaults(suiteName: UUID().uuidString)!)
            let key = AccountKey(platform: .tiktok, handle: CreatorHandle("maker"))
            let context = DashboardScope(selection: reportSelection("Tea"), scope: .anonymous)
            var owner: DashboardFeedback? = DashboardFeedback()
            weak let departed = owner
            let task = try require(owner?.track(key, edit: .content(true), in: context) { handle, platform, edit in
                try await store.saveCreatorAccountReportingWarning(.setTracking(handle, platform, edit))
            })
            owner = nil
            try expect(departed == nil, "A submitted write retained its dashboard")
            let replacement = DashboardFeedback()
            await task.value
            try expectEqual(await calls.snapshot(), ["set-tracking", "library"])
            try expectEqual(replacement.entries, [])
            try expectEqual(store.error, nil, "A departed visit posted an unscoped window error")
            let library = try await CatalogClient.fetchLibrary(runner: runner)
            try expect(library.trackingState(platform: key.platform, handle: key.handle).content, "Lost submitted tracking change")

            let live = try require(replacement.track(key, edit: .ads(true), in: context) { handle, platform, edit in
                try await store.saveCreatorAccountReportingWarning(.setTracking(handle, platform, edit))
            })
            await live.value
            guard case .reported(.saved(let text, let issues)) = replacement.entries.first?.phase else {
                throw TestFailure(description: "Lost tracking acknowledgement")
            }
            try expect(text.contains("@maker") && issues.count == 1 && issues[0].contains("reload"), "Wrong tracking receipt")
            try expectEqual(store.error, nil)
            try expectEqual(await calls.snapshot(), ["set-tracking", "library", "set-tracking", "library"])
        }
    }
}
