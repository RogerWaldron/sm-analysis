import Foundation
import Speech
import SwiftUI
import Synchronization

extension CatalogTests {
    static func testExactBeatCopy() throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for (before, after) in [("café", "cafe\u{301}"), ("cafe\u{301}", "café")] {
            var board = HyperframesStoryboardGenerator.deterministicStoryboard(
                script: "Open now\nBrew tea\nChoose coffee\nFinish here", prompt: "6s punch-ins"
            )
            let cue = try require(board.punchIns.first { $0.reason.hasPrefix("Keyword emphasis") })
            let beat = try require(board.beats.first { $0.punchInID == cue.id })
            let fields: [TeaserBeat.CopyField] = [.headline, .keyword, .subtitle]
            for field in fields {
                _ = board.editBeat(beat.id, from: board, field: field, to: before)
                try expect(board.editBeat(beat.id, from: board, field: field, to: after), "Spelling edit dropped")
                try expect(!board.editBeat(beat.id, from: board, field: field, to: after), "Exact repeat changed the board")
            }
            VideoCreatorWorkspaceIO.saveDraft(.init(prompt: board.prompt, script: board.script, aspect: board.aspect,
                                                   style: board.style, storyboard: board), defaults: defaults)
            let saved = try require(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults)?.storyboard)
            let edited = try require(saved.beats.first { $0.id == beat.id })
            for field in fields {
                try expectEqual(Data(edited[keyPath: field.keyPath].utf8), Data(after.utf8))
            }
            let reason = try require(saved.punchIns.first { $0.id == cue.id }).reason
            try expectEqual(Data(reason.utf8), Data("Keyword emphasis: \(after)".utf8))
            let bundle = HyperframesHTMLCompiler.compile(saved)
            for html in [bundle.previewHTML, bundle.exportHTML] {
                try expect(Data(html.utf8).range(of: Data(">\(after)</p>".utf8)) != nil, "Subtitle spelling changed")
            }
        }
    }

    @MainActor static func testDraftEditAdmission() async throws {
        for phase in ["recognize", "generate", "unchanged"] {
            let coordinator = VideoCreatorCoordinator()
            let gate = AsyncGate()
            var script = "café"
            let field = coordinator.draftText(Binding(get: { script }, set: { script = $0 }), save: {})
            let submitted = script
            var generated = false, applied = false
            let task = try require(coordinator.runOperation(activity: "Sync", dependsOnDraft: true) {
                await VideoCreatorCoordinator.transcribe(script: submitted, duration: 6, isCurrent: { script == submitted },
                    recognize: {
                        if phase == "recognize" { try? await gate.signalStartedAndWait() }
                        return [TimedWord(word: "coffee", start: 0, duration: 1)]
                    }, generate: { copy, words in
                        generated = true
                        if phase != "recognize" { try? await gate.signalStartedAndWait() }
                        return HyperframesStoryboardGenerator.deterministicStoryboard(script: copy, prompt: "6s", transcribedWords: words)
                    }, apply: { _, _, _ in applied = true })
            })
            await gate.waitUntilStarted()
            field.wrappedValue = phase == "unchanged" ? submitted : "cafe\u{301}"
            if phase == "generate" { field.wrappedValue = submitted }
            await gate.releaseAll()
            await task.value
            try expectEqual(generated, phase != "recognize")
            try expectEqual(applied, phase == "unchanged")
            try expectEqual(task.isCancelled, phase != "unchanged")
            coordinator.finishEditing()
        }
    }

    @MainActor static func testDraftFieldSaves() async throws {
        let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let coordinator = VideoCreatorCoordinator()
        defer { coordinator.finishEditing() }
        var draft = VideoCreatorWorkspaceIO.DraftState(prompt: "café", script: "café", aspect: .square1x1,
                                                       style: .studioClean, storyboard: nil)
        var saves = 0
        func save() {
            VideoCreatorWorkspaceIO.saveDraft(draft, defaults: defaults)
            saves += 1
        }
        let changed = "cafe\u{301}"
        let prompt = coordinator.draftText(Binding(get: { draft.prompt }, set: { draft.prompt = $0 }), save: save)
        let script = coordinator.draftText(Binding(get: { draft.script }, set: { draft.script = $0 }), save: save)
        let topic = coordinator.draftTopic(Binding(get: { draft.topic }, set: { draft.topic = $0 }), save: save)
        for count in 1...4 {
            switch count {
            case 1: prompt.wrappedValue = changed
            case 2: script.wrappedValue = changed
            case 3: topic.wrappedValue = "Tea"
            default: topic.wrappedValue = nil
            }
            let deadline = ContinuousClock.now + .seconds(3)
            while saves < count && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try expectEqual(saves, count)
            let saved = try require(VideoCreatorWorkspaceIO.loadDraft(defaults: defaults))
            try expectEqual(Data(saved.prompt.utf8), Data(changed.utf8))
            try expectEqual(Data(saved.script.utf8), Data((count == 1 ? "café" : changed).utf8))
            try expectEqual(saved.topic, count == 3 ? "Tea" : nil)
        }
    }

    static func testSpeechWait() async throws {
        typealias Reply = @Sendable (Result<Int, Error>) -> Void
        let starts = Mutex(0)
        let cancelled = Mutex(0)
        let immediate: Int = try await VideoWordTranscriber.firstResult { finish in
            finish(.success(1))
            finish(.failure(CocoaError(.fileReadUnknown)))
            return { cancelled.withLock { $0 += 1 } }
        }
        try expectEqual(immediate, 1)
        try expectEqual(cancelled.withLock { $0 }, 0)
        for phase in ["before", "during", "waiting"] {
            let (registered, signal) = AsyncStream<Reply>.makeStream()
            let task = Task<Int, Error> {
                if phase == "before" { withUnsafeCurrentTask { $0?.cancel() } }
                return try await VideoWordTranscriber.firstResult { finish in
                    starts.withLock { $0 += 1 }
                    if phase == "during" { withUnsafeCurrentTask { $0?.cancel() } }
                    signal.yield(finish)
                    return { cancelled.withLock { $0 += 1 } }
                }
            }
            var iterator = registered.makeAsyncIterator()
            let late: Reply? = phase == "before" ? nil : await iterator.next()
            if phase == "waiting" { task.cancel() }
            // A broken waiter must fail instead of hanging the suite waiting for Speech.
            let watchdog = Task {
                try await Task.sleep(for: .seconds(3))
                late?(.success(-1))
                return true
            }
            defer { watchdog.cancel(); signal.finish() }
            do {
                _ = try await task.value
                throw TestFailure(description: "Cancelled speech returned a result during \(phase)")
            } catch is CancellationError {}
            watchdog.cancel()
            try expect((try? await watchdog.value) == nil, "Cancellation depended on a provider callback")
            late?(.success(2))
            late?(.failure(CocoaError(.fileReadUnknown)))
        }
        try expectEqual(starts.withLock { $0 }, 2)
        try expectEqual(cancelled.withLock { $0 }, 2)
    }

    @MainActor static func testPlayableSpeech() async throws {
        let early = TimedWord(word: "first", start: 0, duration: 1)
        let crossing = TimedWord(word: "last", start: 5.75, duration: 1)
        let outside = [TimedWord(word: "later", start: 7, duration: 1),
                       TimedWord(word: "endpoint", start: 6, duration: 1),
                       TimedWord(word: " ", start: 3, duration: 1)]
        for supplied in ["  ", "Keep my script"] {
            let source = outside + [crossing, early]
            var saved: [TimedWord] = []
            var board: HyperframesStoryboard?
            let status = await VideoCreatorCoordinator.transcribe(script: supplied, duration: 6, isCurrent: { true },
                recognize: { source }, generate: { copy, words in
                    HyperframesStoryboardGenerator.deterministicStoryboard(script: copy, prompt: "6s", transcribedWords: words)
                }, apply: { _, words, result in saved = words; board = result })
            let applied = try require(board)
            try expectEqual(applied.script, supplied == "  " ? "first last" : supplied)
            try expectEqual(applied.timedWords.map(\.word), ["first", "last"])
            try expectEqual(applied.timedWords.last?.end, 6)
            try expectEqual(saved, source, "A longer draft needs the original observations")
            try expectEqual(status, .succeeded("Synced 2 spoken words across \(applied.beats.count) beats."))
        }
        var effects = 0
        let rejected = await VideoCreatorCoordinator.transcribe(script: "", duration: 6, isCurrent: { true },
            recognize: { outside }, generate: { _, _ in
                effects += 1
                return HyperframesStoryboardGenerator.deterministicStoryboard(script: "", prompt: "")
            }, apply: { _, _, _ in effects += 1 })
        guard case .failed = rejected else { throw TestFailure(description: "Lookahead alone admitted a sync") }
        try expectEqual(effects, 0)
    }

    @MainActor static func testSpeechFailures() async throws {
        try VideoWordTranscriber.requireAuthorization(.authorized)
        for status in [SFSpeechRecognizerAuthorizationStatus.denied, .restricted, .notDetermined] {
            do {
                try VideoWordTranscriber.requireAuthorization(status)
                throw TestFailure(description: "Missing permission passed")
            } catch VideoWordTranscriber.LocalSpeechError.permission {}
        }
        let error = CocoaError(.fileReadCorruptFile)
        var effects = 0
        var messages = Set<String>()
        for reason in ["permission", "unavailable", "provider", "silence"] {
            let outcome = await VideoCreatorCoordinator.transcribe(script: "", duration: 6, isCurrent: { true },
                recognize: {
                    switch reason {
                    case "permission": try VideoWordTranscriber.requireAuthorization(.denied)
                    case "unavailable": throw VideoWordTranscriber.LocalSpeechError.unavailable
                    case "provider": return try await VideoWordTranscriber.firstResult { finish in
                        finish(.failure(error))
                        finish(.success([]))
                        return nil
                    }
                    default: break
                    }
                    return []
                }, generate: { _, _ in
                    effects += 1
                    return HyperframesStoryboardGenerator.deterministicStoryboard(script: "", prompt: "")
                }, apply: { _, _, _ in effects += 1 })
            guard case .failed(let message) = outcome else { throw TestFailure(description: reason) }
            if reason == "provider" { try expectEqual(message, error.localizedDescription) }
            messages.insert(message)
        }
        try expectEqual(messages.count, 4)
        try expectEqual(effects, 0)
    }

    @MainActor static func testCreatorOperationOwnership() async throws {
        let coordinator = VideoCreatorCoordinator()
        let receipt = VideoCreatorStatus.succeeded("Rendered", artifact: URL(fileURLWithPath: "/tmp/movie.mp4"))
        var drafts = 0
        var writes: [Data] = []
        let html = "<p>cafe\u{301}</p>"
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(script: "Tea", prompt: "")
        let stage = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
        for cancel in [true, false] {
            let gate = AsyncGate()
            let render = try require(coordinator.runOperation(activity: "Render") {
                try? await gate.signalStartedAndWait()
                return receipt
            })
            await gate.waitUntilStarted()
            coordinator.draftChanged()
            await coordinator.preparePreview { throw CocoaError(.fileWriteOutOfSpace) }.value
            try expect(coordinator.preview == nil, "A failed stage must retire its predecessor")
            coordinator.dismissStatus()
            coordinator.autoDraft { drafts += 1 }
            coordinator.copyHTML(html) { writes.append(Data($0.utf8)); return true }
            try expectEqual(coordinator.status, .busy("Render"))
            try expect(coordinator.previewFailure != nil && !render.isCancelled, "Lost preview error or cancelled render")
            if cancel { coordinator.cancelActive() }
            await gate.releaseAll()
            await render.value
            try expectEqual(render.isCancelled, cancel)
            try expectEqual(coordinator.status, cancel ? .idle : receipt)
            try expect(coordinator.previewFailure != nil, "Operation completion hid the preview failure")
            await coordinator.preparePreview { stage }.value
            try expect(coordinator.preview === stage, "Successful retry did not publish its preview")
            try expectEqual(coordinator.previewFailure, nil)
            try expectEqual(coordinator.status, cancel ? .idle : receipt)
        }
        try expectEqual(drafts, 0)
        coordinator.autoDraft { drafts += 1 }
        try expectEqual(drafts, 1)
        coordinator.copyHTML(nil) { writes.append(Data($0.utf8)); return true }
        try expectEqual(writes, [])
        try expectEqual(coordinator.status, receipt)
        coordinator.copyHTML(html) { writes.append(Data($0.utf8)); return false }
        guard case .failed = coordinator.status else { throw TestFailure(description: "Clipboard refusal reported success") }
        coordinator.copyHTML(html) { writes.append(Data($0.utf8)); return true }
        guard case .succeeded(_, nil) = coordinator.status else { throw TestFailure(description: "Missing copy receipt") }
        try expectEqual(writes, [Data(html.utf8), Data(html.utf8)])
        let queued = try require(coordinator.runOperation(activity: "Queued") {
            drafts += 1
            return .succeeded("Unexpected")
        })
        queued.cancel()
        await queued.value
        try expectEqual(drafts, 1)
        try expectEqual(coordinator.status, .idle)
    }

    @MainActor static func testSourceChoiceLifetime() throws {
        let coordinator = VideoCreatorCoordinator()
        var attached: [String] = []
        func deliver(_ id: UUID, _ path: String? = "obsolete") {
            coordinator.finishSourceChoice(id, path: path) { attached.append($0) }
        }
        let old = coordinator.beginSourceChoice()
        let newer = coordinator.beginSourceChoice()
        deliver(old)
        deliver(newer, "selected")
        deliver(newer)
        let dismissed = coordinator.beginSourceChoice()
        deliver(dismissed, nil)
        deliver(dismissed)
        let replaced = coordinator.beginSourceChoice()
        coordinator.discardSourceChoice()
        deliver(replaced)
        let closed = coordinator.beginSourceChoice()
        coordinator.finishEditing()
        let reopened = coordinator.beginSourceChoice()
        deliver(closed)
        deliver(reopened, "fresh")
        try expectEqual(attached, ["selected", "fresh"])
    }

    @MainActor static func testSourceChoiceOrder() throws {
        let ids = (100...120).map(String.init)
        let tied = try ids.map { try metricVideo($0, ["views": 0, "downloaded": true, "moviePath": "/\($0).mov"]) }
        let missing = try metricVideo("001", ["downloaded": true, "moviePath": "/unknown.mov"])
        let absent = try metricVideo("002", ["views": 200])
        let first = try metricVideo("999", ["views": 1, "downloaded": true, "moviePath": "/first.mov"])
        let rows = tied + [missing, absent, first]
        for order in [rows, Array(rows.reversed())] {
            let choices = VideoCreatorView.sourceChoices(in: Library(videos: order))
            try expectEqual(choices.map(\.postId), ["999"] + Array(ids.prefix(19)))
        }
        try expectEqual(VideoCreatorView.sourceChoices(in: Library(videos: [missing, absent])).map(\.postId), ["001"])
    }
}
