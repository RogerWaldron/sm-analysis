import Foundation

private func draft(_ format: BriefFormat = .shortForm, count: Int = 1) throws -> CreativeBrief {
    let refs = try (0..<count).map { index in
        let short = format == .shortForm || (format == .mixed && index == 8)
        let video = try CatalogTests.metricVideo("v\(index)", ["platform": "youtube", "title": short ? "Tea #shorts" : "Tea guide"])
        return BriefReferenceItem(video: video, outlierNote: nil)
    }
    return CreativeBrief(topic: "Tea", title: "Original brief", platform: "YouTube", format: format,
        targetAudience: "Readers", coreAngle: "Brewing", painPointsAddressed: ["Original request"],
        hookVariations: ["Start"], shotList: ["Pour"], ctaOptions: ["Join"], references: refs, generatedByModel: false)
}

private func generatedBrief() -> GeneratedCreativeBrief {
    .init(title: " New brief ", targetAudience: " Beginners ", coreAngle: " Tea at home ",
          painPointsAddressed: [" "], hookVariations: ["First", " First ", "", "Second", "Third", "Extra"],
          shotList: ["One", "Two", "Three", "Four", "Five", "Six", "Seven"], ctaOptions: ["Join", " Save "])
}

private func generatedAnalysis(_ cta: String = "None detected") -> GeneratedDeconstruction {
    .init(hookType: " Demo ", hookSummary: " Opening ", creativeFormat: " Tutorial ", marketingAngle: " Tea ", cta: cta)
}

extension CatalogTests {
    static func testBriefSettlement() async throws {
        let base = try draft()
        for cancel in [false, true] {
            let provider = AsyncGate()
            let timer = AsyncGate()
            let events = RecordingBox<String>()
            let (signals, signal) = AsyncStream<Void>.makeStream()
            var next = signals.makeAsyncIterator()
            // This independent task deliberately ignores cancellation of the caller waiting on its value.
            let held = Task { try await provider.signalStartedAndWait() }
            let watchdog = Task {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                await events.append("watchdog")
                await provider.releaseAll()
            }
            let request = Task {
                await CreativeBriefGenerator.enhanceWithAI(base: base, generate: { _ in
                    signal.yield(())
                    try await held.value
                    await events.append(Task.isCancelled ? "cancelled provider" : "live provider")
                    signal.finish()
                    return generatedBrief()
                }, waitUntil: { _ in try await timer.signalStartedAndWait() })
            }
            await provider.waitUntilStarted()
            _ = await next.next()
            await timer.waitUntilStarted()
            if cancel { request.cancel() } else { await timer.releaseAll() }
            let result = await request.value
            watchdog.cancel()
            await events.append("settled")
            await provider.releaseAll()
            switch result {
            case .cancelled where cancel: break
            case .retained(let note) where !cancel && note.contains("timed out"): break
            default: throw TestFailure(description: "Unexpected result while the provider was suspended")
            }
            _ = await next.next()
            try expectEqual(await events.snapshot(), ["settled", "cancelled provider"])
        }
        let failed = await CreativeBriefGenerator.enhanceWithAI(base: base, generate: { _ in throw URLError(.badServerResponse) })
        guard case .retained(let note) = failed, note.contains("skipped") else { throw TestFailure(description: "Lost provider error") }
        let empty = await CreativeBriefGenerator.enhanceWithAI(base: try draft(count: 0), generate: { _ in
            throw TestFailure(description: "Unexpected request")
        })
        guard case .retained(let reason) = empty, reason.contains("No references") else { throw TestFailure(description: "Empty brief sent") }
    }

    static func testBriefResponseChecks() async throws {
        for format in [BriefFormat.shortForm, .mixed, .longForm] {
            let base = try draft(format)
            let result = await CreativeBriefGenerator.enhanceWithAI(base: base, generate: { _ in generatedBrief() })
            guard case .enhanced(let brief) = result else { throw TestFailure(description: "Usable response lost") }
            try expectEqual(brief.id, base.id)
            try expectEqual([brief.title, brief.targetAudience, brief.coreAngle], ["New brief", "Beginners", "Tea at home"])
            try expectEqual(brief.painPointsAddressed, base.painPointsAddressed)
            try expectEqual(brief.hookVariations, ["First", "Second", "Third"])
            try expectEqual(brief.shotList, ["One", "Two", "Three", "Four", "Five", "Six"])
            try expectEqual(brief.ctaOptions, ["Join", "Save"])
            for key in [\GeneratedCreativeBrief.title, \.targetAudience, \.coreAngle] {
                var invalid = generatedBrief()
                invalid[keyPath: key] = " \n "
                try expect(invalid.checked(for: base) == nil, "Blank required text accepted")
            }
            var response = generatedBrief()
            response.shotList = ["a", "b", "c", "d"]
            try expectEqual(response.checked(for: base) != nil, format != .longForm)
            response.shotList = ["a", "b", "c", " c "]
            try expect(response.checked(for: base) == nil, "Repeated shots counted")
            response = generatedBrief()
            response.ctaOptions = ["Join", " Join "]
            try expect(response.checked(for: base) == nil, "Repeated CTA counted")
            let incomplete = await CreativeBriefGenerator.enhanceWithAI(base: base, generate: { _ in
                var invalid = generatedBrief()
                invalid.hookVariations = ["", "One", "Two"]
                return invalid
            })
            guard case .retained(let note) = incomplete, note.contains("incomplete") else {
                throw TestFailure(description: "Incomplete response replaced the structured brief")
            }
        }
    }

    static func testBriefActions() throws {
        let base = try draft()
        let original = BriefDocument(base)
        let enhanced = BriefDocument(try require(generatedBrief().checked(for: base)))
        var actions = BriefActions()
        var writes: [String] = []
        actions.copyDocument(original) { writes.append($0); return true }
        let first = try require(actions.copy)
        try expect(!first.failed, "Accepted copy lost")
        actions.copyDocument(original) { writes.append($0); return true }
        actions.expireCopy(first.id)
        try expect(actions.copy != nil, "Old timer cleared a repeated copy")
        actions.changedDocument()
        try expect(actions.copy == nil, "Replacement inherited copy confirmation")
        actions.copyDocument(enhanced) { writes.append($0); return false }
        try expect(actions.copy?.failed == true, "Rejected write reported as copied")
        try expectEqual(writes, [base.markdown, base.markdown, enhanced.markdown])

        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var displayed = original
        var suggestion = ""
        actions.export = displayed.export { name in
            suggestion = name
            displayed = enhanced
            return url
        } write: { try $0.write(to: $1, options: .atomic) }
        let saved = try require(actions.export)
        try expect(!saved.failed && saved.message.contains("structured"), saved.message)
        try expectEqual(suggestion, "original-brief.md")
        try expectEqual(try Data(contentsOf: url), Data(base.markdown.utf8))
        try expect(displayed.markdown != base.markdown, "Fixture never enhanced")
        actions.export = original.export(pick: { _ in url }, write: { _, _ in })
        actions.expireExport(saved.id)
        let repeated = try require(actions.export)
        try expectEqual(repeated.message, saved.message)
        actions.expireExport(repeated.id)
        try expect(actions.export == nil, "Current export did not expire")
        let failed = enhanced.export(pick: { _ in url }, write: { _, _ in throw CocoaError(.fileWriteUnknown) })
        try expect(failed?.failed == true, "Write error lost")
        var attempted = false
        let cancelled = enhanced.export(pick: { _ in nil }, write: { _, _ in attempted = true })
        try expect(cancelled == nil && !attempted, "Cancelled picker dispatched a write")
    }

    static func testBriefCommentDemand() throws {
        let accepted = (1...6).map { "Viewer request number \($0)" }
        let texts = ["", accepted[0], " ", accepted[1], accepted[2], accepted[3], " "] + accepted.suffix(2)
        var visits = 0
        let sample = BriefReferenceItem.commentSample(texts.lazy.map { visits += 1; return $0 })
        try expectEqual(visits, 6)
        try expectEqual(sample, Array(accepted.prefix(4)))
        let comments: [[String: Any]] = texts.enumerated().map { ["commentId": String($0.offset), "text": $0.element, "scrapedAt": 1] }
        let videos = try [metricVideo("a", [:]), metricVideo("b", ["savedComments": comments, "hookType": "Tutorial", "ctaText": "Join today"])]
        let refs = videos.map { BriefReferenceItem(video: $0, outlierNote: nil) }
        try expectEqual(refs[1].sampleComments, sample)
        let brief = CreativeBriefGenerator.instantBrief(topic: "Tea", platform: "TikTok", items: refs)
        try expect(brief.markdown.contains(accepted[0]) && brief.markdown.contains("Tutorial") && brief.markdown.contains("Join today"),
                   "First available evidence lost")
        let prompt = try CreativeBriefGenerator.modelPrompt(for: brief)
        let json = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        let rows = try require(json?["references"] as? [[String: Any]])
        try expectEqual(rows.last?["comments"] as? [String], sample)
    }

    static func testBriefAttribution() throws {
        for format in [BriefFormat.shortForm, .mixed, .longForm] {
            for count in [1, 8, 10] {
                let base = try draft(format, count: count)
                let enhanced = try require(generatedBrief().checked(for: base))
                let prompt = try CreativeBriefGenerator.modelPrompt(for: base)
                let json = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
                let rows = try require(json?["references"] as? [[String: Any]])
                var expected = (0..<min(count, 8)).map { "@v\($0)" }
                if format == .mixed && count == 10 { expected[7] = "@v8" }
                try expectEqual(rows.compactMap { $0["creator"] as? String }, expected)
                try expect(enhanced.referenceSummary.contains("\(expected.count) of \(count)"), "Wrong sample count")
                let lines = enhanced.markdown.components(separatedBy: "\n").filter { $0.hasPrefix("- **@") }
                try expectEqual(lines.count, count)
                try expectEqual(lines.filter { $0.contains("Supplied to model") }.map { $0.components(separatedBy: "**")[1] }, expected)
                try expect(!base.markdown.contains("Supplied to model"), "Instant brief claims inference")
            }
        }
    }

    static func testAnalysisQuotes() async throws {
        let video = try metricVideo("clip", ["title": "Tea with friends"])
        let source = "Visit Cafe\u{301} today"
        for candidate in ["Invented", "today online", "Visit the Café", " "] {
            let result = try await CreativeDeconstructor.analyze(video: video, ocrLines: [source, "online"], speech: .init()) { _ in
                generatedAnalysis(candidate)
            }
            try expectEqual(result.cta, "None detected", candidate)
        }
        let accepted = try await CreativeDeconstructor.analyze(video: video, ocrLines: [source], speech: .init()) { _ in
            generatedAnalysis(" Visit Café ")
        }
        try expectEqual(Array(accepted.cta.utf8), Array("Visit Cafe\u{301}".utf8))
        let fallback = try await CreativeDeconstructor.analyze(video: video, ocrLines: [], speech: .init(transcript: "Try it today!")) { _ in
            generatedAnalysis("Sign up now")
        }
        try expectEqual(fallback.cta, "Try it today")
        let encoded = String(decoding: try JSONEncoder().encode(fallback), as: UTF8.self)
        for manual in ["", "Book a tour"] {
            let saved = try metricVideo("clip", ["deconstructionJson": encoded, "ctaText": manual])
            let ref = BriefReferenceItem(video: saved, outlierNote: nil)
            try expectEqual(ref.cta, manual.isEmpty ? "Try it today" : manual)
            let brief = CreativeBriefGenerator.instantBrief(topic: "Tea", platform: "TikTok", items: [ref])
            try expect(brief.markdown.contains(ref.cta ?? "missing") && !brief.markdown.contains("Sign up now")
                       && !brief.markdown.contains("Proven"), "Brief misrepresented CTA evidence")
        }
    }

    static func testAnalysisTiming() async throws {
        let video = try metricVideo("clip", ["title": "Our app is shown at the end"])
        for (lines, start, expected) in [([], 3.0, false), ([], 2.999, true), ([], -1.0, false),
                                         (["Try our APP"], 12.0, true), (["Happy"], 12.0, false)] {
            let speech = CreativeSpeech(transcript: "Try our app", segments: [(start, "app")])
            let result = try await CreativeDeconstructor.analyze(video: video, ocrLines: lines, speech: speech) { _ in generatedAnalysis() }
            try expect(result.generatedByModel, "Did not reach the model branch")
            try expectEqual(result.appRevealTiming, expected ? "Mentioned in opening" : "Not explicitly detected")
        }
    }

    static func testAnalysisResponseChecks() async throws {
        let video = try metricVideo("clip", ["title": "Demo"])
        for field in [\GeneratedDeconstruction.hookType, \.hookSummary, \.creativeFormat, \.marketingAngle] {
            let result = try await CreativeDeconstructor.analyze(video: video, ocrLines: ["Try it today"], speech: .init()) { _ in
                var response = generatedAnalysis()
                response[keyPath: field] = " \n "
                return response
            }
            try expect(!result.generatedByModel && result.hookSummary.contains("Try it today"), "Incomplete analysis replaced usable local evidence")
            try expectEqual(result.cta, "Try it today")
        }
        let metadata = try await CreativeDeconstructor.analyze(video: video, ocrLines: [], speech: .init()) { _ in
            var response = generatedAnalysis()
            response.hookSummary = ""
            return response
        }
        try expect(metadata.generatedByModel, "Missing opening should use the local summary")
        try expectEqual(metadata.hookSummary, CreativeDeconstruction.metadataOnlySummary)
        try expectEqual([metadata.hookType, metadata.creativeFormat, metadata.marketingAngle], ["Demo", "Tutorial", "Tea"])
        let failed = try await CreativeDeconstructor.analyze(video: video, ocrLines: [], speech: .init()) { _ in throw URLError(.unknown) }
        try expect(!failed.generatedByModel, "Failed generation did not fall back")
    }

    @MainActor static func checkBatchAnalysisWindow(_ listed: Video) async throws {
        let attached = try metricVideo(listed.postId, ["platform": "youtube", "title": "Updated caption",
                                                      "downloaded": true, "moviePath": "/unused/fresh.mov"])
        try expectEqual(attached.resultWindow, .youtubeLong)
        for download in [true, false] {
            var current = download ? listed : attached
            let runner = BatchDeconstructionRunner()
            let dependencies = BatchDeconstructionDependencies(downloadVideo: { _ in
                current = attached
                return MediaDownloadReceipt(savedPath: "/unused/fresh.mov")
            }, latestVideo: { _ in current }, deconstruct: { video in
                try expectEqual(video.moviePath, "/unused/fresh.mov")
                try expectEqual(video.title, "Updated caption")
                try await checkAnalysisWindow(video, expected: .youtubeShorts)
                return CreativeDeconstructor.deterministicFallback(video: video, ocrLines: [], speech: .init())
            }, reconcileLesson: { _ in throw TestFailure(description: "Unexpected lesson") },
               tagVideo: { _, _ in CreativeTagReceipt() })
            await runner.start(videos: [listed], dependencies: dependencies)?.value
            guard case .finished(1, 0, false, _) = runner.state else { throw TestFailure(description: "\(runner.state)") }
        }
    }

    static func checkAnalysisWindow(_ video: Video, expected: RankingWindow) async throws {
        let prompts = RecordingBox<String>()
        let result = try await CreativeDeconstructor.analyze(video: video, ocrLines: [], speech: .init()) { prompt in
            await prompts.append(prompt)
            return generatedAnalysis()
        }
        try expect(result.generatedByModel, "Request failed before analysis")
        let prompt = try require(await prompts.snapshot().first)
        let json = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        try expectEqual(json?["rankingWindow"] as? String, expected.rawValue)
        try expectEqual(json?["platform"] as? String, expected.platform.displayName)
    }
}
