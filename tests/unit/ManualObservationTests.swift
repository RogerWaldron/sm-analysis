import Foundation

private func observationDate(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

private func observationDraft(_ video: Video? = nil) -> ManualObservationDraft {
    var draft = ManualObservationDraft(creatorHandle: "maker", video: video, now: observationDate(100))
    if video == nil { draft.post = "42" }
    return draft
}

private func observationData(_ draft: ManualObservationDraft, at seconds: Int) throws -> Data {
    try JSONEncoder().encode(draft.check(observedAt: observationDate(seconds)))
}

extension CatalogTests {
    @MainActor static func testManualObservationRefreshFailure() async throws {
        try await withCatalog { reader, runner in
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let calls = RecordingBox<String>()
            let writer = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                if args == ["library"] { throw URLError(.cannotDecodeContentData) }
                return try await runner(args)
            }, defaults: defaults)
            var callbacks = 0
            var draft = observationDraft()
            draft.views = "12"
            try await writer.recordRawCheck(observationData(draft, at: 100)) { callbacks += 1 }
            try expect(writer.error?.contains("Catalog change saved") == true, "The sheet needs a successful save and a catalog warning")
            draft.post = "invalid"
            do {
                try await writer.recordRawCheck(observationData(draft, at: 101)) { callbacks += 1 }
                throw TestFailure(description: "Invalid TikTok post was accepted")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("invalid postId"), error.localizedDescription) }
            try expectEqual(await calls.snapshot(), ["record-check", "library", "record-check"])
            try expectEqual(callbacks, 0)
            try await reader.reload()
            let video = try require(reader.library.videos.first)
            try expectEqual(video.observationCount, 1)
            try expectEqual(video.views, 12)
        }
    }

    @MainActor static func testManualObservationMetadataChanges() async throws {
        try await withCatalog { store, _ in
            var draft = observationDraft()
            try expectEqual(try draft.check(observedAt: observationDate(100)).videos.first?.hashtags, nil)
            draft.tags = " \t "
            try expectEqual(try draft.check(observedAt: observationDate(100)).videos.first?.hashtags, nil)
            draft.title = "First title"
            draft.topic = "old"
            draft.tags = "#first"
            draft.hasDate = true
            draft.published = observationDate(10)
            try await store.recordRawCheck(observationData(draft, at: 100))
            let initial = try require(store.library.videos.first)
            var counts = observationDraft(initial)
            counts.tags = " #FIRST "
            var correction = observationDraft(initial)
            correction.title = "Corrected title"
            correction.topic = "new"
            correction.tags = "#second"
            correction.published = observationDate(20)
            try await store.recordRawCheck(observationData(correction, at: 110))

            counts.views = " 0 "
            try await store.recordRawCheck(observationData(counts, at: 120))
            let after = try require(store.library.videos.first)
            try expectEqual(after.observationCount, 3)
            try expectEqual(after.views, 0)
            try expectEqual(after.likes, nil)
            try expectEqual(after.title, "Corrected title")
            try expectEqual(after.topic, "new")
            try expectEqual(after.hashtags, ["second"])
            try expectEqual(after.publishedAt, 20)
            var clearTags = observationDraft(after)
            clearTags.tags = ""
            try await store.recordRawCheck(observationData(clearTags, at: 130))
            try expectEqual(store.library.videos.first?.hashtags, [])
        }
    }

    @MainActor static func testManualObservationHashtagRoundTrip() async throws {
        try await withCatalog { store, _ in
            let originals = ["a,b", #"back\slash"#, #"\,"#, "e\u{301}", "é", ",\u{301}"]
            let seed: [String: Any] = ["platform": "tiktok", "creator": "maker", "singlePost": true,
                "source": "fixture", "checkedAt": 100, "status": "complete",
                "videos": [["postId": "42", "hashtags": originals]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: seed))
            var edit = observationDraft(try require(store.library.videos.first))
            edit.tags += " #extra,#another\u{2003}#last"
            try await store.recordRawCheck(observationData(edit, at: 110))
            let tags = try require(store.library.videos.first).hashtags
            try expectEqual(Set(tags.map { Array($0.utf8) }), Set((originals + ["extra", "another", "last"]).map { Array($0.utf8) }))
        }
    }

    @MainActor static func testManualObservationPublication() async throws {
        try await withCatalog { store, runner in
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: root) }
            _ = try await runner(["media-folder", root.path])
            let blocked = root.appending(path: "coffee")
            try Data("occupied".utf8).write(to: blocked)
            var draft = observationDraft()
            draft.views = "42"
            draft.topic = "coffee"
            draft.tags = "#coffee"
            var refreshed = false
            let payload = try observationData(draft, at: 100)
            try await store.recordRawCheck(payload) { refreshed = true }
            try expect(refreshed && store.error?.contains("coffee (tiktok)") == true, "Committed observation must reload and surface the export warning")
            try expectEqual(store.library.videos.first?.observationCount, 1)
            let file = root.appending(path: "replay.json")
            try payload.write(to: file)
            do {
                _ = try await runner(["record-check", file.path])
                throw TestFailure(description: "Legacy CLI lost its publication error")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("coffee (tiktok)"), error.localizedDescription) }
            try FileManager.default.removeItem(at: blocked)
            _ = try await runner(["export-hashtags", "coffee", "--platform", "tiktok"])
            try expect(FileManager.default.fileExists(atPath: root.appending(path: "coffee/tiktok/hashtags.json").path), "Export was not recovered")
            try await store.reload()
            try expectEqual(store.library.videos.first?.observationCount, 1)
        }
    }

    @MainActor static func testManualObservationSessions() async throws {
        try await withCatalog { store, _ in
            var draft = observationDraft()
            draft.loggedIn = true
            draft.sessionLabel = " Work "
            draft.views = "90"
            try await store.recordRawCheck(observationData(draft, at: 100))
            draft.loggedIn = false // The now-hidden Work label must have no effect.
            draft.views = "10"
            try await store.recordRawCheck(observationData(draft, at: 101))
            draft.loggedIn = true
            draft.sessionLabel = " "
            draft.views = "30"
            try await store.recordRawCheck(observationData(draft, at: 102))
            let video = try require(store.library.videos.first)
            try expectEqual(video.observationCount, 3)
            try expectEqual(video.projected(in: .account("Work"))?.views, 90)
            try expectEqual(video.projected(in: .anonymous)?.views, 10)
            try expectEqual(video.projected(in: .account("Logged in"))?.views, 30)
        }
    }

    @MainActor static func testManualObservationBlankTitle() async throws {
        try await withCatalog { store, _ in
            var draft = observationDraft()
            draft.title = "Original interview"
            draft.topic = "coffee"
            try await store.recordRawCheck(observationData(draft, at: 100))
            var edit = observationDraft(try require(store.library.videos.first))
            edit.title = "  \t"
            edit.topic = "\u{2003}"
            edit.likes = "1"
            try await store.recordRawCheck(observationData(edit, at: 110))
            try expectEqual(store.library.videos.first?.title, "Original interview")
            try expectEqual(store.library.videos.first?.topic, "coffee")
            edit.title = "Interview, part two"
            try await store.recordRawCheck(observationData(edit, at: 120))
            try expectEqual(store.library.videos.first?.title, "Interview, part two")
        }
    }
}

extension CatalogTests {
    @MainActor static func testManualObservationTextSpelling() async throws {
        try await withCatalog { store, _ in
            let forms = ["caf\u{e9}", "cafe\u{301}", "caf\u{e9}"]
            var draft = observationDraft()
            for (index, form) in forms.enumerated() {
                let untouched = draft
                draft.title = form
                draft.topic = form
                try await store.recordRawCheck(observationData(draft, at: 100 + index * 2))
                let saved = try require(store.library.videos.first)
                try expectEqual(Data(try require(saved.title).utf8), Data(form.utf8))
                try expectEqual(Data(try require(saved.topic).utf8), Data(form.utf8))
                if index > 0 {
                    var counts = untouched
                    counts.views = "7"
                    try await store.recordRawCheck(observationData(counts, at: 101 + index * 2))
                    let afterCounts = try require(store.library.videos.first)
                    try expectEqual(Data(try require(afterCounts.title).utf8), Data(form.utf8))
                    try expectEqual(Data(try require(afterCounts.topic).utf8), Data(form.utf8))
                }
                draft = observationDraft(saved)
                let payload = try require(try draft.check(observedAt: observationDate(101 + index * 2)).videos.first)
                try expectEqual(payload.title, nil)
                try expectEqual(payload.topic, nil)
            }
        }
    }

    @MainActor static func testManualObservationDatePrecision() async throws {
        try await withCatalog { store, _ in
            var draft = observationDraft()
            draft.hasDate = true
            draft.published = observationDate(10)
            try await store.recordRawCheck(observationData(draft, at: 100))
            var old = observationDraft(try require(store.library.videos.first))
            draft.published = observationDate(20)
            try await store.recordRawCheck(observationData(draft, at: 110))
            old.published = Date(timeIntervalSince1970: 10.5)
            old.views = "11"
            try await store.recordRawCheck(observationData(old, at: 120))
            try expectEqual(store.library.videos.first?.publishedAt, 20)
            old.published = Date(timeIntervalSince1970: 11.5)
            try await store.recordRawCheck(observationData(old, at: 121))
            try expectEqual(store.library.videos.first?.publishedAt, 11)
            old.published = observationDate(123)
            do {
                _ = try old.check(observedAt: observationDate(122))
                throw TestFailure(description: "Accepted a future posting date")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("posting date"), error.localizedDescription) }
        }
    }

    @MainActor static func testDistinctManualAccountLabels() async throws {
        try await withCatalog { store, _ in
            var draft = observationDraft()
            let marked = "Work\u{200B}"
            let samples = [(true, marked, 41), (true, "Work", 42), (true, " ", 43), (false, marked, 44)]
            for (loggedIn, label, views) in samples {
                draft.loggedIn = loggedIn
                draft.sessionLabel = " " + label + " "
                draft.views = String(views)
                try await store.recordRawCheck(observationData(draft, at: 100 + views))
            }
            let video = try require(store.library.videos.first)
            let scopes: [SessionDataScope] = [.account(marked), .account("Work"), .account("Logged in"), .anonymous]
            try expectEqual(Set(SessionDataScope.availableScopes(in: [video]).map(\.scope)), Set(scopes))
            try expectEqual(video.projected(in: .account("\u{2003}"))?.views, 43)
            for (index, scope) in scopes.enumerated() {
                try expectEqual(video.projected(in: scope)?.views, 41 + index)
                try expectEqual(video.projected(in: scope)?.observationCount, 1)
            }
        }
    }

    @MainActor static func testDistinctManualTopics() async throws {
        try await withCatalog { store, _ in
            let marked = "tea\u{200B}"
            for (id, term) in [("42", "tea"), ("43", marked)] {
                var draft = observationDraft()
                draft.post = id
                draft.topic = term
                try await store.recordRawCheck(observationData(draft, at: 100))
                await store.updateTopicState(term, to: .saved)?.value
            }
            try expectEqual(Set(store.allSearchTerms), Set(["tea", marked]))
            try expectEqual(store.savedNiches, ["tea", marked])
            try expectEqual(Set(AdTopics.choices(in: store.library.videos)), Set(["tea", marked]))
            var filter = GalleryFilter()
            filter.searchTerm = marked
            try expectEqual(filter.apply(to: store.library).map(\.postId), ["43"])
            await store.updateTopicState(marked, to: .archived)?.value
            try expectEqual(store.savedNiches, ["tea"])
            try expectEqual(store.archivedTopics, [marked])
            let suite = UUID().uuidString
            let defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            for (key, profile) in [("tea", "A"), (marked, "B")] {
                try ResearchSessionStore.addProfile(ResearchSessionProfile(id: profile, name: profile, platform: .tiktok, authFilePath: ""), defaults: defaults)
                try ResearchSessionStore.setAssignedProfileID(profile, forTopic: key, platform: .tiktok, defaults: defaults)
            }
            try expectEqual(ResearchSessionStore.allTopicAssignments(for: .tiktok, defaults: defaults), ["tea": "A", marked: "B"])
            await store.deleteTopic(marked)?.value
            try expectEqual(store.error, nil)
            try expectEqual(store.allSearchTerms, ["tea"])
            filter.searchTerm = "tea"
            try expectEqual(filter.apply(to: store.library).map(\.postId), ["42"])
        }
    }
}
