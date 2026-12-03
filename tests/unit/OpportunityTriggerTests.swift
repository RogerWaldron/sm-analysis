import AppKit
import SwiftUI
import Vision

extension CatalogTests {
    @MainActor static func testTriggerDraftRetry() async throws {
        let draft = OpportunityTriggerDraft(term: "tea")
        draft.phrase = "  earthy  "
        draft.category = .mention
        await draft.add { _, _, _ in throw URLError(.cannotWriteToFile) }?.value
        try expectEqual(draft.phrase, "  earthy  ")
        try expect(draft.canAdd && draft.error != nil, "Rejected phrase should be editable")
        draft.phrase = "  floral  "
        let gate = AsyncGate()
        var submitted: [CustomOpportunityKeyword] = []
        let task = draft.add { term, category, phrase in
            submitted.append(.init(term: term, category: category, phrase: phrase))
            try await gate.signalStartedAndWait()
        }
        await gate.waitUntilStarted()
        try expectEqual(draft.phrase, "  floral  ")
        try expect(draft.add { _, _, _ in } == nil, "Return and Add cannot duplicate a pending write")
        await gate.releaseAll()
        await task?.value
        try expectEqual(submitted, [.init(term: "tea", category: .mention, phrase: "floral")])
        try expectEqual(draft.phrase, "")
        try expectEqual(draft.error, nil)
    }

    @MainActor static func testTriggerWriteOutcomes() async throws {
        try await withCatalog { reader, runner in
            let suite = UUID().uuidString, defaults = try require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let calls = RecordingBox<String>()
            let writer = CatalogStore(cliRunner: { args in
                await calls.append(args[0])
                if args == ["library"] { throw URLError(.cannotDecodeContentData) }
                return try await runner(args)
            }, defaults: defaults)
            try await writer.addOpportunityKeyword(term: "tea", category: .mention, phrase: "floral")
            try expect(writer.error?.contains("Catalog change saved") == true, "Insert needs saved warning")
            try await reader.reload()
            try expectEqual(reader.library.customKeywords(forTerm: "tea").map(\.phrase), ["floral"])
            writer.error = nil
            try await writer.removeOpportunityKeyword(term: "tea", category: .mention, phrase: "floral")
            try expect(writer.error?.contains("Catalog change saved") == true, "Delete needs saved warning")
            try await reader.reload()
            try expect(reader.library.opportunityKeywords.isEmpty, "Committed removal must survive failed read")
            do {
                try await writer.addOpportunityKeyword(term: "", category: .mention, phrase: "floral")
                throw TestFailure(description: "Blank topic accepted")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("topic term cannot be blank"), error.localizedDescription) }
            try expectEqual(await calls.snapshot(), ["edit-opportunity-keyword", "library", "edit-opportunity-keyword", "library", "edit-opportunity-keyword"])
        }
    }

    @MainActor static func testTriggerRowIdentity() async throws {
        try await withCatalog { store, _ in
            let composed = "café", decomposed = "cafe\u{301}"
            for phrase in [composed, decomposed] {
                try await store.addOpportunityKeyword(term: "tea", category: .request, phrase: phrase)
            }
            let rows = store.library.opportunityKeywords
            try expectEqual(rows.count, 2)
            try expectEqual(Set(rows.map(\.id)).count, 2)
            let draft = OpportunityTriggerDraft(term: "tea")
            for bytes in [composed, decomposed].map({ Data($0.utf8) }) {
                let row = try require(rows.first { Data($0.phrase.utf8) == bytes })
                await draft.remove(row, using: store.removeOpportunityKeyword)?.value
                try expectEqual(draft.error, nil)
                let remaining = store.library.customKeywords(forTerm: "tea")
                if bytes == Data(composed.utf8) {
                    try expectEqual(remaining.map { Data($0.phrase.utf8) }, [Data(decomposed.utf8)])
                } else { try expect(remaining.isEmpty, "Expected both exact rules removed") }
            }
        }
    }

    @MainActor static func testTriggerPhraseAdmission() async throws {
        try await withCatalog { store, _ in
            let draft = OpportunityTriggerDraft(term: "tea")
            for (phrase, allowed) in [(" x ", false), ("猫", false), ("İ", false), ("e\u{301}", false),
                                       ("👩‍💻", false), ("🇦🇺", false), (" 猫咪 ", true), ("e\u{301}x", true), ("👩‍💻!", true)] {
                draft.phrase = phrase
                try expectEqual(draft.canAdd, allowed, phrase)
                do {
                    try await store.addOpportunityKeyword(term: "tea", category: .mention, phrase: phrase)
                    try expect(allowed, "CLI wrongly accepted \(phrase)")
                } catch let failure as TestFailure { throw failure }
                catch { try expect(!allowed && error.localizedDescription.contains("at least 2 characters"), error.localizedDescription) }
            }
            try expectEqual(store.library.opportunityKeywords.count, 3)
        }
    }

    @MainActor static func testTriggerTopicCompletion() async throws {
        let gate = AsyncGate()
        let first = OpportunityTriggerDraft(term: "tea")
        first.phrase = "floral"
        var targets: [String] = []
        let pending = first.add { term, _, _ in
            targets.append(term)
            try await gate.signalStartedAndWait()
            throw URLError(.cannotWriteToFile)
        }
        await gate.waitUntilStarted()
        let second = OpportunityTriggerDraft(term: "coffee")
        second.phrase = "roasted"
        await gate.releaseAll()
        await pending?.value
        try expectEqual(targets, ["tea"])
        try expect(first.error != nil, "Original editor should own its rejection")
        try expectEqual(second.error, nil)
        try expectEqual(second.phrase, "roasted")
        try expect(second.canAdd, "Other topic must remain editable")
    }

    @MainActor static func testEmptyTopicTriggerEditor() async throws {
        try await withCatalog { store, _ in
            let draft = OpportunityTriggerDraft(term: "tea")
            draft.phrase = "floral"
            await draft.add(using: store.addOpportunityKeyword)?.value
            try expect(store.library.videos.isEmpty, "Fixture must reach the empty dashboard")
            let rules = store.library.customKeywords(forTerm: "tea")
            try expectEqual(rules.map(\.phrase), ["floral"])

            let labels = try dashboardLabels(term: "tea", library: store.library,
                                             addKeyword: store.addOpportunityKeyword, removeKeyword: store.removeOpportunityKeyword)
            try expect(labels.contains { $0.localizedCaseInsensitiveContains("Custom Triggers") },
                       "Missing trigger control on empty dashboard. Rendered text: \(labels)")
            await draft.remove(try require(rules.first), using: store.removeOpportunityKeyword)?.value
            try expect(store.library.opportunityKeywords.isEmpty, "An empty topic must permit removal")
        }
    }

    @MainActor static func dashboardLabels(term: String, library: Library, selection: DashboardEntry? = nil,
                                           addKeyword: OpportunityKeywordWrite? = nil, removeKeyword: OpportunityKeywordWrite? = nil) throws -> [String] {
        _ = NSApplication.shared
        let store = CatalogStore()
        store.library = library
        let dashboard = SearchTermDashboardView(term: term, dashboardEntry: selection, isSavedNiche: true, isArchived: false,
            library: library, onToggleSavedNiche: {}, onArchive: {}, onRestore: {}, onDelete: { _ in },
            onOpenNicheExplorer: { _, _ in }, onOpenAdExplorer: { _, _ in }, onSetTracking: { _, _, _ in nil },
            onResolveYouTubeCreators: { _, _ in 0 }, onFetchFollowers: { _, _ in 0 },
            batchDeconstruction: { _ in fatalError("Unexpected deconstruction") },
            onDownloadVideo: { _ in throw CancellationError() }, onTagVideo: { _, _, _, _, _, _ in throw CancellationError() },
            onReconcileLesson: { _ in }, onSaveComments: { _, _ in .init(saved: 0, refresh: .available([])) },
            onAddOpportunityKeyword: addKeyword, onRemoveOpportunityKeyword: removeKeyword, favoriteStore: store)
        let host = NSHostingView(rootView: dashboard)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 1500),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let bitmap = try require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        try VNImageRequestHandler(cgImage: try require(bitmap.cgImage)).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    }
}
