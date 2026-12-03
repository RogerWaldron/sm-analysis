import Foundation

private func commentVideo(_ texts: [String], topic: String = "coffee", views: Int = 1) throws -> Video {
    let comments: [[String: Any]] = texts.enumerated().map {
        ["commentId": String($0.offset), "text": $0.element, "scrapedAt": 1000]
    }
    let row: [String: Any] = [
        "platform": "tiktok", "postId": "123", "creatorId": "alice", "handle": "alice", "topic": topic,
        "checkedAt": 1000, "views": views, "hashtags": [], "downloaded": false, "savedComments": comments
    ]
    return try JSONDecoder().decode(Video.self, from: JSONSerialization.data(withJSONObject: row))
}

extension CatalogTests {
    @MainActor static func testCommentRefreshFailure() async throws {
        try await withCatalog { _, runner in
            let post = try await seedCommentPost(.tiktok, runner: runner)
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = CatalogStore(cliRunner: { args in
                if args.first == "library" { throw URLError(.cannotLoadFromNetwork) }
                return try await runner(args)
            }, defaults: defaults)
            let items = [ScrapedCommentItem(commentID: "one", author: nil, text: "A saved quote", likes: 3)]
            let batch = await CommentMiner.saveBatch(videos: [post], results: [post.postKey: .success(items)], save: store.saveVideoComments)
            try expectEqual(batch.savedComments, 1)
            try expectEqual(batch.savedPosts, 1)
            try expectEqual(batch.failures.count, 1)
            try expect(batch.failures[0].contains("reload"), "Missing refresh warning")
            let committed = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            try expectEqual(committed.usableComments.map(\.text), ["A saved quote"])
            var analyzed = false
            let result = try await CreativeToolResult.mine(video: post, scrape: {
                [.init(commentID: "two", author: nil, text: "Another quote", likes: 1)]
            }, save: store.saveVideoComments) { _, _ in
                analyzed = true
                return .init(objections: [], featureRequests: [], verbatimPhrases: [], generatedByModel: false)
            }
            guard case .savedWithWarnings(let message) = result.status else { throw TestFailure(description: "Lost committed save") }
            try expect(message.contains("Saved 1") && message.contains("reload"), message)
            try expect(!analyzed && result.report == nil, "Used unconfirmed comments")
            let fresh = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            try expectEqual(fresh.usableComments.map(\.text), ["A saved quote", "Another quote"])
        }
    }

    @MainActor static func testVoCDemand() async throws {
        for stage in ["saved", "empty", "skipped", "new"] {
            let video = try commentVideo(stage == "saved" ? ["Stored words"] : [], topic: "selected topic")
            var calls: [String] = []
            let result = try await CreativeToolResult.mine(video: video, scrape: {
                calls.append("scrape")
                return stage == "empty" ? [] : [.init(author: nil, text: "Fetched words", likes: nil)]
            }, save: { _, _ in
                calls.append("save")
                return stage == "skipped" ? .init(saved: 0, refresh: .available([])) : .init(saved: 1, refresh: .available(["Fetched words"]))
            }, analyze: { texts, topic in
                calls.append(topic ?? "")
                return .init(objections: [], featureRequests: [], verbatimPhrases: texts, generatedByModel: false)
            })
            let expected = ["saved": ["selected topic"], "empty": ["scrape"], "skipped": ["scrape", "save"],
                            "new": ["scrape", "save", "selected topic"]]
            try expectEqual(calls, expected[stage], stage)
            if stage == "skipped" || stage == "empty" {
                guard case .failed = result.status else { throw TestFailure(description: "Unexpected success for " + stage) }
            }
        }
    }

    static func testVoCQuotes() async throws {
        let source = "Cafe\u{301} stays open"
        let comments = [source, "all night"] + (3...25).map { "Response \($0)" } + ["Outside sample"]
        let seen = RecordingBox<[String]>()
        let result = await CommentMiner.analyzeVoC(comments: comments, topic: nil) { sample, _ in
            await seen.append(sample)
            return .init(objections: [], featureRequests: [], verbatimPhrases: [
                "Invented", "Open", "open all night", "Outside sample", " Café stays ", "Response 25"
            ])
        }
        try expectEqual(await seen.snapshot(), [Array(comments.prefix(25))])
        try expect(result.generatedByModel, "Valid excerpts should survive")
        try expectEqual(result.verbatimPhrases, ["Café stays", "Response 25"])
        try expectEqual(Array(result.verbatimPhrases[0].utf8), Array("Cafe\u{301} stays".utf8))
        let rejected = await CommentMiner.analyzeVoC(comments: [source], topic: nil) { _, _ in
            .init(objections: [" "], featureRequests: [], verbatimPhrases: ["never said"])
        }
        try expect(!rejected.generatedByModel, "Empty checked response suppressed fallback")
        try expectEqual(rejected.verbatimPhrases, [source])
    }

    static func testVoCDistinctLines() async throws {
        let distinct = (1...6).map { "Please add free option \($0)" }
        let repeated = Array(repeating: " " + distinct[0] + " ", count: 6) + ["\n"] + distinct
        for useModel in [false, true] {
            let result = await CommentMiner.analyzeVoC(comments: repeated, topic: nil) { _, _ in
                useModel ? .init(objections: repeated, featureRequests: repeated, verbatimPhrases: repeated) : nil
            }
            try expectEqual(result.generatedByModel, useModel)
            try expectEqual(result.objections, Array(distinct.prefix(4)))
            try expectEqual(result.featureRequests, Array(distinct.prefix(4)))
            try expectEqual(result.verbatimPhrases, Array(distinct.prefix(5)))
        }
    }

    static func testVoCFallback() async throws {
        let noise = ["The preview freezes when I open the wishlist", "My shoulder hurts", "The payload is ready"]
        let pricing = ["It freezes even when free!", "Subscriptions cost too much", "I paid twice", "Overpriced!"]
        let requests = ["I wish it worked", "Please ADD!", "Does\t it sync", "Offline?"]
        let result = await CommentMiner.analyzeVoC(comments: noise + pricing + requests + ["Should it be expensive?"], topic: nil) { _, _ in
            throw URLError(.cannotDecodeContentData)
        }
        try expectEqual(result.objections, pricing)
        try expectEqual(result.featureRequests, requests)
    }

    @MainActor static func testVoCSavedSample() async throws {
        try await withCatalog { store, runner in
            let post = try await seedCommentPost(.tiktok, runner: runner)
            let items = (1...26).map { ScrapedCommentItem(commentID: String($0), author: nil, text: "Saved reply \($0)", likes: $0) }
                + [ScrapedCommentItem(author: nil, text: "pc_web_noise", likes: 100)]
            let seen = RecordingBox<[String]>()
            let analyze: @MainActor ([String], String?) async -> VoCInsights = { comments, topic in
                await CommentMiner.analyzeVoC(comments: comments, topic: topic) { sample, _ in
                    await seen.append(sample)
                    return .init(objections: [], featureRequests: [], verbatimPhrases: ["Saved reply 26"])
                }
            }
            let first = try await CreativeToolResult.mine(video: post, scrape: { items }, save: store.saveVideoComments, analyze: analyze)
            let fresh = try require(try await CatalogClient.fetchLibrary(runner: runner).videos.first)
            let report = try require(first.report?.current(for: fresh))
            try expectEqual(report.saved, 26)
            try expect(report.message.contains("25 saved"), "The message overstated the model sample")
            let again = try await CreativeToolResult.mine(video: fresh, scrape: { throw URLError(.badURL) },
                save: store.saveVideoComments, analyze: analyze)
            try expectEqual(again.report?.insights.verbatimPhrases, ["Saved reply 26"])
            let expected = (2...26).reversed().map { "Saved reply \($0)" }
            try expectEqual(await seen.snapshot(), [expected, expected])
        }
    }

    @MainActor static func testVoCCurrentEvidence() async throws {
        let texts = ["First comment", "Second comment"]
        let original = try commentVideo(texts)
        let gate = AsyncGate()
        let task = Task {
            try await CreativeToolResult.mine(video: original, scrape: { [] }, save: { _, _ in throw URLError(.badURL) }) { input, _ in
                try? await gate.signalStartedAndWait()
                return .init(objections: [], featureRequests: [], verbatimPhrases: input, generatedByModel: false)
            }
        }
        await gate.waitUntilStarted()
        let replacement = try commentVideo(["Changed wording", texts[1]])
        await gate.releaseAll()
        let report = try require(try await task.value.report)
        try expectEqual(report.current(for: try commentVideo(texts, views: 99))?.insights.verbatimPhrases, texts)
        for changed in [replacement, try commentVideo(texts.reversed()), try commentVideo(texts, topic: "tea"), try commentVideo([])] {
            try expect(report.current(for: changed) == nil, "Stale quotes or success message remained visible")
        }
    }
}
