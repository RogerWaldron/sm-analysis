import SwiftUI
import UniformTypeIdentifiers

struct ObservationForm: View {
    @Environment(\.dismiss) private var dismiss
    @State private var creatorHandle: String
    @State private var post: String
    @State private var title: String
    @State private var topic: String
    @State private var tags: String
    @State private var likes = ""
    @State private var comments = ""
    @State private var shares = ""
    @State private var views = ""
    @State private var hasDate: Bool
    @State private var published: Date
    @State private var cover: URL?
    @State private var saving = false
    @State private var error: String?
    let save: (Data) async throws -> Void
    private let accounts: [CreatorAccount]
    private let existing: Bool
    @State private var platform: Platform

    init(creatorHandle: String, video: Video?, initialPlatform: Platform = .tiktok, accounts: [CreatorAccount] = [], save: @escaping (Data) async throws -> Void) {
        _creatorHandle = State(initialValue: video?.handle.rawValue ?? creatorHandle)
        _post = State(initialValue: video?.postId ?? "")
        _title = State(initialValue: video?.title ?? "")
        _topic = State(initialValue: video?.topic ?? "")
        _tags = State(initialValue: video?.hashtags.map { "#" + $0 }.joined(separator: " ") ?? "")
        _hasDate = State(initialValue: video?.publishedAt != nil)
        _published = State(initialValue: video?.publishedAt.map(Date.init(timeIntervalSince1970:)) ?? Date())
        self.accounts = accounts
        existing = video != nil
        _platform = State(initialValue: video?.platform ?? initialPlatform)
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing ? "Record new counts" : "Record video").font(.title2.bold())
            Form {
                Picker("Platform", selection: $platform) {
                    ForEach(Platform.allCases) { Text($0.displayName).tag($0) }
                }.disabled(existing)
                .onChange(of: platform) { previous, next in
                    let oldHandle = accounts.first { $0.platform == previous }?.handle
                    if creatorHandle.isEmpty || oldHandle == CreatorHandle(creatorHandle) {
                        creatorHandle = accounts.first { $0.platform == next }?.handle.rawValue ?? ""
                    }
                }
                TextField("Creator handle", text: $creatorHandle).disabled(existing)
                TextField("Post ID", text: $post).disabled(existing)
                TextField("Video title", text: $title)
                TextField("Search term / topic", text: $topic, prompt: Text("e.g. asl"))
                TextField("Hashtags", text: $tags, prompt: Text("#asl #greetings"))
                Toggle("Include posting date", isOn: $hasDate)
                if hasDate { DatePicker("Posted", selection: $published, in: ...Date()) }
                LabeledContent("Cover") {
                    Button(cover?.lastPathComponent ?? "Choose image…") {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        if panel.runModal() == .OK { cover = panel.url }
                    }
                }
                Section("Observed counts") {
                    TextField("Likes", text: $likes)
                    TextField("Comments", text: $comments)
                    TextField("Shares", text: $shares)
                    TextField("Views", text: $views)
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
    }

    private func submit() {
        var video: [String: Any] = ["postId": post.trimmingCharacters(in: .whitespacesAndNewlines),
                                     "hashtags": tags.split { $0.isWhitespace || $0 == "," }.map(String.init)]
        for (key, raw) in [("likes", likes), ("comments", comments), ("shares", shares), ("views", views)] {
            let raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { continue }
            guard let count = Int(raw), count >= 0 else { error = "Enter a whole number of zero or more for \(key)."; return }
            video[key] = count
        }
        if !title.isEmpty { video["title"] = title }
        if !topic.isEmpty { video["topic"] = topic }
        if let cover { video["thumbnailPath"] = cover.path }
        if hasDate { video["publishedAt"] = Int(published.timeIntervalSince1970) }
        let check: [String: Any] = [
            "platform": platform.rawValue,
            "creator": CreatorHandle(creatorHandle).rawValue,
            "singlePost": true,
            "source": "manual",
            "checkedAt": Int(Date().timeIntervalSince1970),
            "status": "complete",
            "videos": [video],
        ]
        saving = true
        Task {
            defer { saving = false }
            do {
                try await save(JSONSerialization.data(withJSONObject: check))
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
