import Foundation

extension CatalogTests {
    @MainActor static func testCatalogArgumentRoundTrip() async throws {
        try await withCatalog { store, runner in
            let check: [String: Any] = ["platform": "tiktok", "creator": "maker", "checkedAt": 100,
                "singlePost": true, "source": "fixture", "status": "complete", "videos": [["postId": "42"]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            for text in ["--help=caf\u{e9}\0尾", "--help=cafe\u{301}\0尾", String(repeating: "a", count: 300_000)] {
                try await store.tagVideo(video, brand: text, format: nil, hook: nil, cta: nil, deconstruction: nil)
                let saved = try require(store.library.videos.first?.brand)
                try expect(Data(saved.utf8) == Data(text.utf8), "Catalog argument changed during transport")
            }
            do {
                _ = try await runner(["track", "--", "invalid\0handle"])
                throw TestFailure(description: "Invalid handle passed command validation")
            } catch let failure as TestFailure { throw failure }
            catch { try expect(error.localizedDescription.contains("expected a creator handle"), error.localizedDescription) }
            try await store.reload()
            try expectEqual(store.library.creators.map(\.id), ["maker"])
        }
    }

    static func testAdTagExactAcknowledgement() throws {
        let forms = ["caf\u{e9}", "cafe\u{301}"]
        for (before, after) in zip(forms, forms.reversed()) {
            let original = AdTagDraft(video: try metricVideo("42", ["brand": before]))
            let saved = AdTagDraft(video: try metricVideo("42", ["brand": after]))
            try expect(original != saved, "A spelling change must notify the inspector")
            var draft = original
            draft.brand = after
            var pending = draft.pendingFields(from: original)
            try expectEqual(Data(try require(pending[\.brand]).utf8), Data(after.utf8))
            var rebased = draft.rebased(from: original, onto: original, pending: &pending)
            try expectEqual(Data(rebased.brand.utf8), Data(after.utf8))
            try expect(pending[\.brand] != nil, "Stale spelling acknowledged the write")
            draft.brand = before
            rebased = draft.rebased(from: original, onto: saved, pending: &pending)
            try expect(pending.isEmpty, "Correct spelling failed to acknowledge the write")
            try expectEqual(Data(rebased.brand.utf8), Data(before.utf8))
            try expectEqual(Data(try require(rebased.pendingFields(from: saved)[\.brand]).utf8), Data(before.utf8))
        }
    }

    @MainActor static func testAdTagUnicodeWhitespace() async throws {
        try await withCatalog { store, _ in
            let check: [String: Any] = ["platform": "tiktok", "creator": "maker", "checkedAt": 100,
                "singlePost": true, "source": "fixture", "status": "complete", "videos": [["postId": "42"]]]
            try await store.recordRawCheck(JSONSerialization.data(withJSONObject: check))
            let video = try require(store.library.videos.first)
            let original = AdTagDraft(video: video)
            var draft = original
            let edge = "\u{200B}"
            let fields: [AdTagDraft.Field] = [\.brand, \.format, \.hook, \.cta]
            for field in fields { draft[keyPath: field] = "\u{2003}" + edge + "\t" }
            let changes = draft.pendingFields(from: original)
            try expectEqual(changes.count, 4)
            try await store.tagVideo(video, brand: changes[\.brand], format: changes[\.format],
                                     hook: changes[\.hook], cta: changes[\.cta], deconstruction: nil)
            let reopened = AdTagDraft(video: try require(store.library.videos.first))
            for field in fields { try expectEqual(reopened[keyPath: field], edge) }
            try expectEqual(AdTagDraft.choices(["Demo"], saved: reopened.hook, current: edge), ["Demo", edge])
            try await store.tagVideo(video, brand: nil, format: nil, hook: nil, cta: " \t", deconstruction: nil)
            let final = try require(store.library.videos.first)
            try expectEqual(final.ctaText, nil)
            try expectEqual(final.brand, edge)
        }
    }
}
