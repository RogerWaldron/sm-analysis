import Foundation

private func hookPost(_ id: String, topic: String, comments: [String]) throws -> Video {
    let saved: [[String: Any]] = comments.enumerated().map { index, text in
        ["commentId": String(index), "text": text, "likes": comments.count - index, "scrapedAt": 1000]
    }
    return try CatalogTests.metricVideo(id, ["topic": topic, "title": "Tea", "hookType": "Demo", "savedComments": saved])
}

extension CatalogTests {
    static func testHookDeadline() async throws {
        let sample = HookPatternSample(videos: [try metricVideo("one", ["title": "Guide"])], label: "Tea")
        let input = sample.input
        let previous = ["tiktok:one": HookTitlePattern.povStory]
        for cancel in [false, true] {
            var state = HookPatternRefinement.applied(input, previous)
            state.start(input)
            let request = try require(state.pending(for: input))
            let timer = AsyncGate()
            let provider = AsyncGate()
            let trace = RecordingBox<String>()
            let (events, signal) = AsyncStream<Void>.makeStream()
            var iterator = events.makeAsyncIterator()
            // Waiting on this independent task simulates a provider that cannot stop immediately.
            let held = Task { try await provider.signalStartedAndWait() }
            let watchdog = Task {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await trace.append("waited for provider")
                await provider.releaseAll()
            }
            let job = Task {
                await HookPatternClassifier.refineWithAI(input: input, generate: { _ in
                    signal.yield(())
                    try await held.value
                    await trace.append(Task.isCancelled ? "cancelled" : "live")
                    signal.finish()
                    return [("tiktok:one", HookTitlePattern.songChallenge.rawValue)]
                }, waitUntil: { _ in try await timer.signalStartedAndWait() })
            }
            await provider.waitUntilStarted()
            _ = await iterator.next()
            await timer.waitUntilStarted()
            if cancel { state.cancel(); job.cancel() } else { await timer.releaseAll() }
            let result = await job.value
            watchdog.cancel()
            await trace.append("settled")
            await provider.releaseAll()
            _ = await iterator.next()
            try expectEqual(await trace.snapshot(), ["settled", "cancelled"])
            try expectEqual(result, nil)
            state.finish(request, assignments: result)
            try expectEqual(state.assignments(for: input), previous)
            state.start(input)
            let retry = try require(state.pending(for: input))
            state.finish(request, assignments: ["tiktok:one": .songChallenge])
            try expectEqual(state.pending(for: input), retry)
        }
    }

    static func testHookPromptEvidence() async throws {
        let padding = String(repeating: " ", count: 150)
        let analysis = CreativeDeconstruction(hookType: padding + "Tutorial", hookSummary: "", creativeFormat: "",
            marketingAngle: "", appRevealTiming: "", cta: "", onScreenHookText: [], transcriptExcerpt: "", generatedByModel: false)
        let json = String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)
        func sample(_ topic: String, title: String?, manual: String = " ") throws -> HookPatternSample {
            var data: [String: Any] = ["topic": topic, "hookType": manual, "deconstructionJson": json,
                                        "hashtags": [" ", "", "\n", "  ", " ", " tea "]]
            data["title"] = title
            return HookPatternSample(videos: [try metricVideo("one", data)], label: "TikTok")
        }
        let original = try sample("Top 5 mistakes", title: nil)
        try expectEqual(original.input, try sample("Other", title: "Post one").input)
        try expectEqual(original.input, try sample("Other", title: "  ").input)
        let changed = try sample("Other", title: padding + "Caption", manual: " POV ")
        try expectEqual(changed.input.videos.first?.title, "Caption")
        try expectEqual(changed.input.videos.first?.hook, "POV")
        let prompts = RecordingBox<String>()
        let result = await HookPatternClassifier.refineWithAI(input: original.input) { prompt in
            await prompts.append(prompt)
            return [("tiktok:one", "How-To / Tutorial")]
        }
        try expectEqual(result, ["tiktok:one": .howToTutorial])
        let prompt = try require(await prompts.snapshot().first)
        let object = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        let rows = try require(object?["videos"] as? [[String: Any]])
        try expectEqual(rows.first?["title"] as? String, "")
        try expectEqual(rows.first?["hook"] as? String, "Tutorial")
        try expectEqual(rows.first?["hashtags"] as? [String], ["tea"])
    }

    static func testHookCoverage() async throws {
        let videos = try (0..<26).map { index -> Video in
            var fields: [String: Any] = ["views": 100 - index, "topic": "Demo"]
            if index == 0 { fields["hashtags"] = ["music"] }
            if index >= 19 { fields["title"] = "Guide" }
            return try metricVideo("v\(index)", fields)
        }
        for order in [videos, Array(videos.reversed())] {
            let sample = HookPatternSample(videos: order, label: "Tea")
            try expectEqual(sample.input.videos.map(\.postId), ["tiktok:v0", "tiktok:v19"])
            let values = sample.input.accepted([("tiktok:v19", "POV / Relatable"), ("tiktok:v1", "Song / Challenge"),
                                                ("tiktok:v20", "Song / Challenge")])
            try expectEqual(values, ["tiktok:v19": .povStory])
            try expectEqual(sample.refinementLabel(assignments: values), "AI refined 1 of 25")
            try expectEqual(sample.buckets(assignments: values).first { $0.pattern == .howToTutorial }?.videos.count, 5)
            let single = HookPatternSample(videos: [videos[19]], label: "Tea")
            try expectEqual(single.refinementLabel(assignments: values), "AI refined 1 of 1")
        }
        let empty = HookPatternSample(videos: [videos[1]], label: "Tea")
        var state = HookPatternRefinement.idle
        state.start(empty.input)
        try expectEqual(state.pending(for: empty.input), nil)
        let calls = RecordingBox<String>()
        let result = await HookPatternClassifier.refineWithAI(input: empty.input) { prompt in
            await calls.append(prompt)
            return []
        }
        try expectEqual(result, nil)
        try expectEqual(await calls.snapshot(), [])
    }

    static func testOpportunityPreviews() throws {
        let texts = (0..<121).map { "Please add option \($0)." }
        let video = try hookPost("alice", topic: "Brewing", comments: texts)
        let report = CommentOpportunityAnalyzer.analyze(videos: [video])
        let results = OpportunityResults(report: report, selectedEntity: nil, choiceLimit: 16, category: .request)
        try expectEqual(results.matches.map(\.commentText), texts)
        for limit in [30, 120] {
            for count in [0, limit - 1, limit, limit + 1, 121] {
                let preview = OpportunityPreview(matches: Array(results.matches.prefix(count)), limit: limit)
                try expectEqual(preview.visible(expanded: false).map(\.commentText), Array(texts.prefix(min(count, limit))))
                try expectEqual(preview.visible(expanded: true).map(\.commentText), Array(texts.prefix(count)))
            }
            let filtered = OpportunityResults(report: report, selectedEntity: nil, choiceLimit: 16,
                                              category: .request, search: "option 120.")
            let preview = OpportunityPreview(matches: filtered.matches, limit: limit)
            try expectEqual(preview.visible(expanded: false).map(\.commentText), [texts[120]])
        }
    }

    static func testHookSearchFields() throws {
        let video = try hookPost("alice", topic: "Brewing", comments: ["Wonderful demonstration"])
        let analysis = CreativeDeconstruction(hookType: "Demo", hookSummary: "Film", creativeFormat: "",
            marketingAngle: "", appRevealTiming: "", cta: "", onScreenHookText: ["Fresh", "leaves"], transcriptExcerpt: "", generatedByModel: false)
        let other = try metricVideo("bob", ["deconstructionJson": String(decoding: try JSONEncoder().encode(analysis), as: UTF8.self)])
        func rows(_ query: String) -> HookBankRows {
            HookBankRows(library: Library(videos: [video, other]), topic: nil, selectedHookType: nil, search: query)
        }
        for query in ["tea tea", "tea @alice", "@alice brewing", "brewing demo"] {
            try expect(rows(query).hooks.isEmpty, "Matched across fields for \(query)")
        }
        try expectEqual(rows(" fresh LEAVES ").hooks.map(\.id), [other.postKey])
        for query in [" Brewing ", "@Alice"] {
            try expectEqual(rows(query).hooks.map(\.id), [video.postKey])
            try expectEqual(rows(query).quotes.map(\.video.postKey), [video.postKey])
        }
    }

    static func testOpportunityEmptyEvidence() throws {
        let populated = try hookPost("a", topic: "Coffee", comments: ["Please add labels"])
        let empty = try hookPost("b", topic: "Tea", comments: [])
        let ignored = try hookPost("c", topic: "Water", comments: ["ok"])
        let unmatched = try hookPost("d", topic: "Juice", comments: ["Beautiful colours"])
        func detail(_ videos: [Video], _ topic: String?) -> String? {
            HookBankOpportunities(library: Library(videos: videos), selectedTopic: topic,
                                 selectedEntity: nil, category: nil, search: "").emptyDetail
        }
        let videos = [populated, empty, ignored, unmatched]
        try expectEqual(detail(videos, "Coffee"), nil)
        try expectEqual(detail(videos, nil), nil)
        try expect(try require(detail(videos, "Tea")).contains("All topics"), "Missing topic recovery")
        try expect(try require(detail(videos, "Water")).contains("too short"), "Ignored comments treated as absent")
        try expect(try require(detail(videos, "Juice")).contains("keywords"), "No-match guidance missing")
        try expect(try require(detail([empty], nil)).contains("Scrape Top Comments"), "Missing collection guidance")
    }

    static func testOpportunitySources() throws {
        let first = try metricVideo("123", ["handle": "first", "downloaded": true, "moviePath": "/tmp/first.mov"])
        let duplicate = try metricVideo("123", ["handle": "later"])
        let other = try metricVideo("123", ["platform": "youtube", "handle": "channel"])
        let sources = OpportunitySources([first, other, duplicate])
        for _ in 0..<2 {
            try expectEqual(sources[first.postKey]?.handle.rawValue, "first")
            try expectEqual(sources[first.postKey]?.moviePath, "/tmp/first.mov")
            try expectEqual(sources[other.postKey]?.handle.rawValue, "channel")
            try expectEqual(sources[other.postKey]?.moviePath, nil)
        }
        try expect(sources[PostKey(platform: .youtube, postId: "missing")] == nil, "Missing source resolved to another video")
    }
}
