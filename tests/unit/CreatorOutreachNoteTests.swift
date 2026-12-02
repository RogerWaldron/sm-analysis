import Foundation

extension CatalogTests {
    @MainActor static func testOutreachTextRoundTrip() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "maker"])
            for word in ["café", "cafe\u{301}"] {
                for separator in ["\0", "\n", " — "] {
                    let text = "--notes=" + word + separator + "尾"
                    await store.updateOutreach(.notes(" \t" + text + "\u{a0}"), for: "maker")?.value
                    let stored = try require(store.library.creators.first?.outreachNotes)
                    try expectEqual(Data(stored.utf8), Data(text.utf8))
                    await store.updateOutreach(.notes(""), for: "maker")?.value
                    try await store.markCreatorContacted("maker", subject: text)
                    let creator = try require(store.library.creators.first)
                    let defaultNote = try require(creator.outreachNotes)
                    try expectEqual(Data(defaultNote.utf8), Data(("DM drafted: " + text).utf8))
                    try expectEqual(creator.effectiveOutreach, .contacted)
                }
            }
        }
    }

    @MainActor static func testOutreachDraftExactSpelling() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "maker"])
            let forms = ["café", "cafe\u{301}"]
            for (original, replacement) in zip(forms, forms.reversed()) {
                await store.updateOutreach(.notes(original), for: "maker")?.value
                let saved = try require(store.library.creators.first?.outreachNotes)
                var draft = CreatorNotesDraft()
                draft.change(replacement, saved: saved)
                draft.reconcile(saved: saved)
                let pending = try require(draft.pendingWrite(saved: saved))
                try expectEqual(Data(pending.utf8), Data(replacement.utf8))
                var write: Task<Void, Never>?
                draft.submit(saved: saved) { write = store.updateOutreach($0, for: "maker") }
                await write?.value
                let refreshed = try require(store.library.creators.first?.outreachNotes)
                try expectEqual(Data(refreshed.utf8), Data(replacement.utf8))
                draft.reconcile(saved: refreshed, previous: Data(saved.utf8))
                try expectEqual(draft.edit, nil)
            }
        }
    }

    @MainActor static func testOutreachDraftRejectedSuffix() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "maker"])
            await store.updateOutreach(.notes("rate"), for: "maker")?.value
            let saved = try require(store.library.creators.first?.outreachNotes)
            var draft = CreatorNotesDraft()
            let edited = "rate\u{200B}"
            draft.change(edited, saved: saved)
            var write: Task<Void, Never>?
            draft.submit(saved: saved) { write = store.updateOutreach($0, for: "missing") }
            await write?.value
            try expect(store.error?.contains("unknown creator") == true, "Expected a rejected note update")
            try expectEqual(draft.edit, edited)
            await store.updateOutreach(.notes("other"), for: "maker")?.value
            let other = try require(store.library.creators.first?.outreachNotes)
            draft.reconcile(saved: other, previous: Data(saved.utf8))
            try expectEqual(draft.edit, edited)
            draft.submit(saved: other) { write = store.updateOutreach($0, for: "maker") }
            await write?.value
            let acknowledged = try require(store.library.creators.first?.outreachNotes)
            try expectEqual(acknowledged, edited)
            draft.reconcile(saved: acknowledged, previous: Data(other.utf8))
            try expectEqual(draft.edit, nil)
        }
    }

    @MainActor static func testOutreachPaddingPreservesConcurrentNote() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "maker"])
            await store.updateOutreach(.notes("old rate"), for: "maker")?.value
            let saved = try require(store.library.creators.first?.outreachNotes)
            var draft = CreatorNotesDraft()
            let padded = "\u{a0}" + saved + " \t"
            draft.change(padded, saved: saved)
            try expectEqual(draft.text(saved: saved), padded)
            _ = try await runner(["set-outreach", "maker", "--notes=new rate"])
            var writes = 0
            var write: Task<Void, Never>?
            draft.submit(saved: saved) { edit in
                writes += 1
                write = store.updateOutreach(edit, for: "maker")
            }
            await write?.value
            try expectEqual(writes, 0)
            try await store.reload()
            let refreshed = try require(store.library.creators.first?.outreachNotes)
            try expectEqual(refreshed, "new rate")
            // A refresh can also arrive before the user presses Return.
            draft.change(padded, saved: saved)
            draft.reconcile(saved: refreshed, previous: Data(saved.utf8))
            try expectEqual(draft.text(saved: refreshed), refreshed)
            for text in [" revised ", "\u{a0}"] {
                let before = store.library.creators.first?.outreachNotes
                draft.change(text, saved: before)
                draft.submit(saved: before) { write = store.updateOutreach($0, for: "maker") }
                await write?.value
                try expectEqual(store.library.creators.first?.outreachNotes, text == " revised " ? "revised" : nil)
            }
        }
    }
}
