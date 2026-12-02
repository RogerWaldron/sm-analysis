import SwiftUI
import UniformTypeIdentifiers

struct ManualObservationDraft {
    private let original: Video?
    var creatorHandle: String
    var platform: Platform
    var post: String
    var title: String
    var topic: String
    var tags: String
    var likes = ""
    var comments = ""
    var shares = ""
    var views = ""
    var hasDate: Bool
    var published: Date
    var cover: URL?
    var loggedIn = false
    var sessionLabel = ""

    init(creatorHandle: String, video: Video?, initialPlatform: Platform = .tiktok, now: Date) {
        original = video
        self.creatorHandle = video?.handle.rawValue ?? creatorHandle
        platform = video?.platform ?? initialPlatform
        post = video?.postId ?? ""
        title = video?.title ?? ""
        topic = video?.topic ?? ""
        tags = Self.tagText(video?.hashtags ?? [])
        hasDate = video?.publishedAt != nil
        published = video?.publishedAt.map(Date.init(timeIntervalSince1970:)) ?? now
    }

    var existing: Bool { original != nil }

    private static func tagText(_ tags: [String]) -> String {
        tags.map { name in
            var text = "#"
            for scalar in name.unicodeScalars {
                if scalar == "\\" || scalar == "," { text.append("\\") }
                text.unicodeScalars.append(scalar)
            }
            return text
        }.joined(separator: " ")
    }

    private static func parseTags(_ text: String) -> [String] {
        var tags: [String] = []
        var token = ""
        var input = text.unicodeScalars.makeIterator()
        while let scalar = input.next() {
            if scalar.properties.isWhitespace || scalar == "," {
                if !token.isEmpty {
                    tags.append(token)
                    token = ""
                }
            } else if scalar == "\\" {
                // Only the delimiter and the escape itself need escaping.
                var lookahead = input
                if let next = lookahead.next(), next == "\\" || next == "," {
                    token.unicodeScalars.append(next)
                    input = lookahead
                } else {
                    token.unicodeScalars.append(scalar)
                }
            } else {
                token.unicodeScalars.append(scalar)
            }
        }
        if !token.isEmpty { tags.append(token) }
        return tags
    }

    private var changedTags: [String]? {
        let stored = original?.hashtags ?? []
        guard !tags.utf8.elementsEqual(Self.tagText(stored).utf8) else { return nil }
        let tokens = Self.parseTags(tags)
        let names = tokens.compactMap(HashtagText.structuredName).map { $0.lowercased() }
        // Keep invalid tokens for the CLI validator. Reordering the same names adds no evidence.
        if names.count == tokens.count,
           Set(names.map { Array($0.utf8) }) == Set(stored.map { Array($0.utf8) }) { return nil }
        return tokens
    }

    func check(observedAt: Date) throws -> AccountCheckPayload {
        let checkedAt = try CatalogClient.observationTimestamp(observedAt)
        func count(_ text: String, _ field: String) throws -> Int? {
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            guard let value = Int(raw), value >= 0 else {
                throw CocoaError(.coderInvalidValue, userInfo: [
                    NSLocalizedDescriptionKey: "Enter a whole number of zero or more for \(field)."
                ])
            }
            return value
        }
        func changedText(_ value: String, original: String?) -> String? {
            guard !value.utf8.elementsEqual((original ?? "").utf8),
                  !value.trimmingUnicodeWhitespace.isEmpty else { return nil }
            return value
        }
        var publishedAt: Int64?
        if hasDate, published.timeIntervalSince1970.rounded(.towardZero) != original?.publishedAt {
            guard let seconds = CatalogClient.publicationTimestamp(published, observedAt: checkedAt) else {
                throw CocoaError(.coderInvalidValue, userInfo: [
                    NSLocalizedDescriptionKey: "Choose a posting date after 1970-01-01 00:00 UTC and no later than the observation."
                ])
            }
            publishedAt = seconds
        }
        let session = SessionContext(mode: loggedIn ? "authenticated" : "anonymous", label: sessionLabel)
        let video = try VideoCheckPayload(
            postId: post.trimmingCharacters(in: .whitespacesAndNewlines),
            publishedAt: publishedAt,
            title: changedText(title, original: original?.title),
            topic: changedText(topic, original: original?.topic),
            creativeFormat: nil, thumbnailPath: cover?.path, thumbnailUrl: nil,
            hashtags: changedTags,
            likes: count(likes, "likes"), comments: count(comments, "comments"),
            shares: count(shares, "shares"), views: count(views, "views")
        )
        return AccountCheckPayload(platform: platform.rawValue, creator: CreatorHandle(creatorHandle).rawValue,
            checkedAt: checkedAt, singlePost: true, status: "complete", source: "manual",
            sessionMode: session.modeKey, sessionLabel: session.label, videos: [video])
    }
}

struct ObservationForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ManualObservationDraft
    @State private var saving = false
    @State private var error: String?
    let save: (Data) async throws -> Void
    private let accounts: [CreatorAccount]

    init(creatorHandle: String, video: Video?, initialPlatform: Platform = .tiktok, accounts: [CreatorAccount] = [], save: @escaping (Data) async throws -> Void) {
        _draft = State(initialValue: ManualObservationDraft(creatorHandle: creatorHandle, video: video, initialPlatform: initialPlatform, now: Date()))
        self.accounts = accounts
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(draft.existing ? "Record new counts" : "Record video").font(.title2.bold())
            Form {
                Picker("Platform", selection: $draft.platform) {
                    ForEach(Platform.allCases) { Text($0.displayName).tag($0) }
                }.disabled(draft.existing)
                .onChange(of: draft.platform) { previous, next in
                    let oldHandle = accounts.first { $0.platform == previous }?.handle
                    if draft.creatorHandle.isEmpty || oldHandle == CreatorHandle(draft.creatorHandle) {
                        draft.creatorHandle = accounts.first { $0.platform == next }?.handle.rawValue ?? ""
                    }
                }
                TextField("Creator handle", text: $draft.creatorHandle).disabled(draft.existing)
                TextField("Post ID", text: $draft.post).disabled(draft.existing)
                TextField("Video title", text: $draft.title)
                TextField("Search term / topic", text: $draft.topic, prompt: Text("e.g. asl"))
                TextField("Hashtags", text: $draft.tags, prompt: Text("#asl #greetings"))
                    .help(#"Separate tags with spaces or commas. Use \, for a comma inside a tag."#)
                Toggle("Include posting date", isOn: $draft.hasDate)
                if draft.hasDate { DatePicker("Posted", selection: $draft.published, in: ...Date()) }
                LabeledContent("Cover") {
                    Button(draft.cover?.lastPathComponent ?? "Choose image…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        if panel.runModal() == .OK { draft.cover = panel.url }
                    }
                }
                Section("Observed counts") {
                    Picker("Observed while", selection: $draft.loggedIn) {
                        Text("Logged out").tag(false)
                        Text("Logged in").tag(true)
                    }
                    if draft.loggedIn { TextField("Account label (optional)", text: $draft.sessionLabel) }
                    TextField("Likes", text: $draft.likes)
                    TextField("Comments", text: $draft.comments)
                    TextField("Shares", text: $draft.shares)
                    TextField("Views", text: $draft.views)
                    Text("Leave unavailable counts blank.").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save observation") { submit() }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 430).disabled(saving)
            .interactiveDismissDisabled(saving)
    }

    private func submit() {
        guard !saving else { return }
        do {
            let data = try JSONEncoder().encode(draft.check(observedAt: Date()))
            error = nil
            saving = true
            Task {
                do {
                    try await save(data)
                    dismiss()
                } catch {
                    self.error = error.localizedDescription
                    saving = false
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
