import Foundation
import Synchronization

private func pitchFields(_ input: CreatorOutreachDrafter.RefinementInput) throws -> [String: Any] {
    let data = Data(try input.prompt().utf8)
    return try require(JSONSerialization.jsonObject(with: data) as? [String: Any])
}

extension CatalogTests {
    @MainActor static func testPitchSpelling() async throws {
        let creator = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        let forms = ["café", "cafe\u{301}"]
        for (original, replacement) in zip(forms, forms.reversed()) {
            var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library()))
            editor.setSettings(tone: .paidUGC, productContext: original)
            editor.startRefinement()
            let first = try require(editor.refinement)
            editor.setSettings(tone: .paidUGC, productContext: " " + replacement + " ")
            try expectEqual(editor.refinement, nil)
            try expectEqual(Data(editor.draft.settings.product.utf8), Data(replacement.utf8))
            try expect(editor.draft.subject.utf8.suffix(replacement.utf8.count).elementsEqual(replacement.utf8),
                       "Subject retained the original product spelling")
            editor.startRefinement()
            let exact = editor.editableMessage.replacingOccurrences(of: replacement, with: original)
            try expectEqual(exact, editor.draft.message)
            try expect(Data(exact.utf8) != Data(editor.draft.message.utf8), "Fixture needs distinct spellings")
            editor.editMessage(exact)
            try expectEqual(editor.refinement, nil)
            editor.setSettings(tone: .paidUGC, productContext: original)
            try expect(editor.hasPendingSettings, "Equivalent spelling replaced a hand edit")
            editor.keepCurrentDraft()
            editor.startRefinement()
            let request = try require(editor.refinement)
            try expect(request.id != first.id, "Reused an old request")
            let fields = try pitchFields(request)
            try expectEqual(Data(try require(fields["currentDraft"] as? String).utf8), Data(exact.utf8))
            try expectEqual(Data(try require(fields["productContext"] as? String).utf8), Data(replacement.utf8))
            var writes: [Data] = []
            let outcome = await OutreachClipboard.copy(try require(editor.messageForCopy()), subject: editor.draft.subject,
                                                       write: { writes.append(Data($0.utf8)); return true })
            try expectEqual(outcome, .copied)
            try expectEqual(writes, [Data(exact.utf8)])
        }
    }

    static func testPitchCopyFeedback() throws {
        let creator = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library()))
        editor.editMessage("café")
        let message = try require(editor.messageForCopy())
        editor.recordCopy(.copied, message: message)
        let first = try require(editor.copyConfirmation)
        _ = editor.messageForCopy()
        editor.recordCopy(.contactFailed("Unavailable"), message: message)
        let second = try require(editor.copyConfirmation)
        try expect(first != second, "Repeated copy must have its own expiry")
        editor.expireCopy(first)
        try expectEqual(editor.copyConfirmation, second)
        editor.expireCopy(second)
        try expectEqual(editor.copyConfirmation, nil)
        editor.recordCopy(.copied, message: message)
        editor.editMessage("cafe\u{301}")
        try expectEqual(editor.copyConfirmation, nil)
        editor.recordCopy(.copied, message: message)
        try expectEqual(editor.copyConfirmation, nil)
        editor.recordCopy(.copied, message: editor.editableMessage)
        editor.recordCopy(.writeFailed, message: editor.editableMessage)
        try expectEqual(editor.copyConfirmation, nil)
        editor.recordCopy(.copied, message: editor.editableMessage)
        editor.setSettings(tone: .affiliate, productContext: "Tea")
        editor.applySettings()
        try expectEqual(editor.copyConfirmation, nil)
        editor.recordCopy(.copied, message: editor.editableMessage)
        editor.startRefinement()
        editor.finishRefinement(try editor.draft.refined(subject: "New", message: "Changed"))
        try expectEqual(editor.copyConfirmation, nil)
    }

    @MainActor static func testPitchSnapshot() async throws {
        try await withCatalog { store, runner in
            _ = try await runner(["track", "primary"])
            _ = try await runner(["track", "channel", "--platform", "youtube", "--creator", "primary"])
            _ = try await runner(["track", "other"])
            try await store.reload()
            let creator = try require(store.library.creators.first { $0.id == "primary" })
            try expectEqual(creator.displayName, "@primary")
            let video = try metricVideo("winning", ["creatorId": creator.id, "platform": "youtube",
                                                    "handle": "channel", "views": 42, "title": "Original"])
            var library = Library(creators: store.library.creators, videos: [video])
            let selected = OutreachEvidence(creator: creator, library: library)
            library = store.library
            try expectEqual(OutreachEvidence(creator: creator, library: library).post, nil)
            var editor = OutreachEditor(evidence: selected)
            for tone in OutreachPitchTone.allCases {
                editor.setSettings(tone: tone, productContext: "Tea")
                editor.startRefinement()
                let request = try require(editor.refinement)
                let fields = try pitchFields(request)
                try expect(fields["creatorName"] == nil, "Catalog handle leaked into the name")
                try expectEqual(fields["creatorHandle"] as? String, "@channel")
                try expectEqual(fields["bestVideoTitle"] as? String, "Original")
                try expect(editor.editableMessage.contains("@channel"), "Wrong recipient")
                try expect(!(try request.prompt()).contains("@primary"), "Mixed linked accounts")
                editor.cancelRefinement()
            }
            let message = try require(editor.messageForCopy())
            let subject = editor.draft.subject
            let target = editor.draft.evidence.creatorID
            let outcome = await OutreachClipboard.copy(message, subject: subject, write: { $0 == message }) {
                try await store.markCreatorContacted(target, subject: $0)
            }
            try expectEqual(outcome, .contacted)
            let saved = try require(store.library.creators.first { $0.id == "primary" })
            try expectEqual(saved.outreachNotes, "DM drafted: " + subject)
            try expectEqual(store.library.creators.first { $0.id == "other" }?.effectiveOutreach, .prospect)
        }
    }

    static func testPitchUnknownOwners() throws {
        for handle in ["unknown", "youtube_creator", "YOUTUBE_SHORTS", ""] {
            let creator = try decodeCreator(id: "owner", displayName: "@" + handle, accounts: [("youtube", handle, nil)])
            let unresolved = try metricVideo("shared", ["creatorId": "owner", "platform": "youtube", "handle": handle,
                                                       "views": 999, "title": "Unrelated", "hookType": "Foreign"])
            let known = try metricVideo("real", ["creatorId": "owner", "handle": "maker", "views": 0])
            for posts in [[unresolved], [known, unresolved], [unresolved, known]] {
                let evidence = OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: posts))
                let onlyUnknown = posts.count == 1
                try expectEqual(evidence.post?.views, onlyUnknown ? nil : 0)
                try expectEqual(evidence.handle?.display, onlyUnknown ? nil : "@maker")
                try expectEqual(evidence.platform, onlyUnknown ? nil : .tiktok)
                for tone in OutreachPitchTone.allCases {
                    var editor = OutreachEditor(evidence: evidence)
                    editor.setSettings(tone: tone, productContext: "")
                    editor.startRefinement()
                    let fields = try pitchFields(try require(editor.refinement))
                    try expect(fields["creatorName"] == nil && fields["bestVideoTitle"] == nil && fields["topHookStyle"] == nil,
                               "Shared profile supplied personal evidence")
                    try expectEqual(fields["bestViews"] as? Int, onlyUnknown ? nil : 0)
                    try expectEqual(fields["creatorHandle"] as? String, onlyUnknown ? nil : "@maker")
                    let text = editor.draft.subject + editor.editableMessage
                    try expect(!text.contains("Unrelated") && !text.contains("999"), "Unresolved post leaked into outreach")
                    if onlyUnknown {
                        try expect(!text.contains("@") && editor.editableMessage.contains("there"), "Expected a neutral greeting")
                    }
                }
            }
        }
    }

    static func testPitchCompletionCutoff() async throws {
        let creator = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library()))
        editor.startRefinement()
        let request = try require(editor.refinement)
        let start = ContinuousClock.now
        for offset in [-1, 0, 1] {
            let clock = Mutex(start)
            let timer = AsyncGate()
            let (result, note) = await CreatorOutreachDrafter.enhanceWithAI(request, generate: { _ in
                // Keep the timer suspended so the completion itself must enforce the cutoff.
                clock.withLock { $0 = start + .seconds(10) + .nanoseconds(offset) }
                return ("Subject", "Replacement")
            }, now: { clock.withLock { $0 } }, waitUntil: { _ in try await timer.signalStartedAndWait() })
            try expectEqual(result?.message, offset < 0 ? "Replacement" : nil)
            try expectEqual(note, offset < 0 ? nil : "Apple Intelligence timed out. Your draft was kept.")
        }
    }

    static func testPitchRefinement() async throws {
        let creator = try decodeCreator(id: "owner", displayName: "Studio", accounts: [])
        var editor = OutreachEditor(evidence: OutreachEvidence(creator: creator, library: Library()))
        let valid = String(repeating: "e\u{301}", count: 59)
        editor.setSettings(tone: .paidUGC, productContext: "First\n" + valid)
        try expect(editor.draft.subject.hasSuffix("First " + valid), "Long template subject was lost")
        editor.editMessage("Keep this")
        for invalid in [valid + "a", "A\r\nB", "A\u{2028}B", "A\u{2029}B", "A\u{85}B"] {
            editor.startRefinement()
            let request = try require(editor.refinement)
            let (result, note) = await CreatorOutreachDrafter.enhanceWithAI(request, generate: { _ in (invalid, "Replace") })
            editor.finishRefinement(result)
            try expectEqual(result, nil)
            try expect(note != nil, "Missing rejection")
            try expectEqual(editor.editableMessage, "Keep this")
            try expectEqual(editor.draft, request.draft)
        }
        editor.startRefinement()
        let request = try require(editor.refinement)
        let (result, note) = await CreatorOutreachDrafter.enhanceWithAI(request, generate: { _ in (valid, "café") })
        editor.finishRefinement(result)
        try expectEqual(note, nil)
        try expectEqual(editor.draft.subject, valid)
        try expect(editor.showsRefined, "Accepted refinement missing")
        editor.editMessage("cafe\u{301}")
        try expect(!editor.showsRefined, "Hand edit still labelled as model output")
        editor.editMessage("café")
        try expect(editor.showsRefined, "Restored result lost attribution")
        editor.setSettings(tone: .affiliate, productContext: "")
        try expect(editor.hasPendingSettings && editor.showsRefined, "Settings silently replaced a refinement")
        editor.applySettings()
        try expect(!editor.showsRefined, "Template retained attribution")
    }

    static func testPitchReferences() throws {
        let creator = try decodeCreator(id: "owner", displayName: "Studio", accounts: [("tiktok", "owner", nil)])
        for tagged in [false, true] {
            let post = try metricVideo("owner", ["views": 42, "title": tagged ? "Tea guide" : "", "hookType": tagged ? "Demo" : ""])
            let evidence = OutreachEvidence(creator: creator, library: Library(creators: [creator], videos: [post]))
            for tone in OutreachPitchTone.allCases {
                let draft = CreatorOutreachDrafter.instantDraft(evidence: evidence, settings: OutreachSettings(tone: tone))
                let text = (draft.subject + draft.message).lowercased()
                for claim in ["watch", "enjoyed", "loved", "stood out"] {
                    try expect(!text.contains(claim), "Unsupported experience in \(tone)")
                }
                try expect(text.contains(tagged ? "tea guide" : "your video"), "Missing reference")
                try expect(text.contains("42 views"), "Missing measured views")
                try expectEqual(text.contains("demo opening"), tagged)
                if tone == .paidUGC { try expect(draft.message.hasPrefix("Hi Studio,"), "Lost the supplied name") }
            }
        }
    }
}
