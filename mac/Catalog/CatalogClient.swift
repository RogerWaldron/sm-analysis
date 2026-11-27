import Foundation

struct VideoCheckPayload: Encodable, Sendable {
    let postId: String
    let publishedAt: Int64?
    let title: String?
    let topic: String?
    let creativeFormat: String?
    let thumbnailUrl: String?
    let hashtags: [String]
    let likes: Int?
    let comments: Int?
    let shares: Int?
    let views: Int?
}

struct AccountCheckPayload: Encodable, Sendable {
    let platform: String
    let creator: String
    let checkedAt: Int64
    let singlePost: Bool
    let status: String
    let source: String
    let sessionMode: String
    let sessionLabel: String?
    let videos: [VideoCheckPayload]
}

struct NicheCreatorPayload: Encodable, Sendable {
    let handle: String
    let displayName: String?
    let followers: String?
    let bio: String?
}

struct NicheSavePayload: Encodable, Sendable {
    let platform: String
    let query: String
    let sessionMode: String
    let sessionLabel: String?
    let suggestions: [String]?
    let creators: [NicheCreatorPayload]?
}

struct CommentItemPayload: Encodable, Sendable {
    let author: String?
    let text: String
    let likes: Int?
}

struct SaveCommentsPayload: Encodable, Sendable {
    let platform: String
    let postId: String
    let comments: [CommentItemPayload]
}

struct FollowerEntryPayload: Encodable, Sendable {
    let handle: String
    let followers: Int
}

struct FollowersBatchPayload: Encodable, Sendable {
    let platform: String
    let entries: [FollowerEntryPayload]
}

struct BatchRecordReport: Decodable, Sendable {
    let saved: Int
    let errors: [String]
}

/// Imperative shell boundary for all typed Rust CLI & temp-file JSON operations.
enum CatalogClient {
    private static func withTempJSONFile<T: Encodable, R>(
        _ payload: T,
        operation: (URL) async throws -> R
    ) async throws -> R {
        let data = try JSONEncoder().encode(payload)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try await operation(file)
    }

    static func fetchLibrary() async throws -> Library {
        let data = try await CatalogTool.run(["library"])
        return try JSONDecoder().decode(Library.self, from: data)
    }

    static func recordChecks(
        posts: [NichePost],
        topic: String,
        source: String,
        sessionMode: String,
        sessionLabel: String?,
        now: Date = Date()
    ) async throws -> BatchRecordReport {
        guard !posts.isEmpty else { return BatchRecordReport(saved: 0, errors: []) }
        let tsNow = Int64(now.timeIntervalSince1970)
        let cleanLabel = sessionLabel.flatMap { $0.isEmpty ? nil : $0 }

        let checks: [AccountCheckPayload] = posts.map { post in
            let format: String? = post.platform == "youtube"
                ? (post.isYouTubeShort ? "YouTube Short" : "YouTube Long-Form")
                : nil
            let pubTs: Int64? = post.publishedAt.flatMap { date in
                let ts = Int64(date.timeIntervalSince1970)
                return (ts > 0 && ts <= tsNow) ? ts : nil
            }
            let thumb: String? = post.thumbnailUrl.flatMap { $0.hasPrefix("https://") ? $0 : nil }
            let video = VideoCheckPayload(
                postId: post.postId,
                publishedAt: pubTs,
                title: post.displayTitle,
                topic: topic,
                creativeFormat: format,
                thumbnailUrl: thumb,
                hashtags: post.hashtags,
                likes: post.likes.flatMap { $0 >= 0 ? $0 : nil },
                comments: post.comments.flatMap { $0 >= 0 ? $0 : nil },
                shares: post.shares.flatMap { $0 >= 0 ? $0 : nil },
                views: post.views.flatMap { $0 >= 0 ? $0 : nil }
            )
            return AccountCheckPayload(
                platform: post.platform,
                creator: post.handle,
                checkedAt: tsNow,
                singlePost: true,
                status: "complete",
                source: source,
                sessionMode: sessionMode,
                sessionLabel: cleanLabel,
                videos: [video]
            )
        }

        return try await withTempJSONFile(checks) { file in
            let data = try await CatalogTool.run(["record-checks", file.path])
            if let report = try? JSONDecoder().decode(BatchRecordReport.self, from: data) {
                return report
            }
            let fallback = Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? checks.count
            return BatchRecordReport(saved: fallback, errors: [])
        }
    }

    static func saveNicheMetadata(
        query: String,
        platform: String,
        sessionMode: String,
        sessionLabel: String?,
        suggestions: [String]?,
        users: [ScrapedNicheUser]?
    ) async throws {
        let payload = NicheSavePayload(
            platform: platform,
            query: query,
            sessionMode: sessionMode,
            sessionLabel: sessionLabel.flatMap { $0.isEmpty ? nil : $0 },
            suggestions: suggestions,
            creators: users?.map {
                NicheCreatorPayload(handle: $0.handle, displayName: $0.displayName, followers: $0.followers, bio: $0.bio)
            }
        )
        try await withTempJSONFile(payload) { file in
            _ = try await CatalogTool.run(["niche-save", file.path])
        }
    }

    static func setFollowersBatch(platform: String, counts: [String: Int]) async throws -> Int {
        guard !counts.isEmpty else { return 0 }
        let payload = FollowersBatchPayload(
            platform: platform,
            entries: counts.map { FollowerEntryPayload(handle: $0.key, followers: $0.value) }
        )
        return try await withTempJSONFile(payload) { file in
            let out = try await CatalogTool.run(["set-followers-batch", file.path])
            return Int(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? counts.count
        }
    }

    static func saveComments(video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        let payload = SaveCommentsPayload(
            platform: video.platform,
            postId: video.postId,
            comments: comments.map { CommentItemPayload(author: $0.author, text: $0.text, likes: $0.likes) }
        )
        return try await withTempJSONFile(payload) { file in
            let out = try await CatalogTool.run(["save-comments", file.path])
            return Int(String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? comments.count
        }
    }

    static func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?
    ) async throws {
        var args = ["tag-video", video.postId, "--platform", video.platform]
        if let brand = brand?.trimmingCharacters(in: .whitespacesAndNewlines), !brand.isEmpty { args += ["--brand", brand] }
        if let format = format?.trimmingCharacters(in: .whitespacesAndNewlines), !format.isEmpty { args += ["--format", format] }
        if let hook = hook?.trimmingCharacters(in: .whitespacesAndNewlines), !hook.isEmpty { args += ["--hook", hook] }
        if let cta = cta?.trimmingCharacters(in: .whitespacesAndNewlines), !cta.isEmpty { args += ["--cta", cta] }
        if let deconstruction {
            try await withTempJSONFile(deconstruction) { file in
                _ = try await CatalogTool.run(args + ["--deconstruction-file", file.path])
            }
        } else {
            _ = try await CatalogTool.run(args)
        }
    }

    static func setTracking(handle: String, platform: String, content: Bool, ads: Bool) async throws {
        _ = try await CatalogTool.run([
            "set-tracking", handle,
            "--platform", platform,
            "--content", content ? "true" : "false",
            "--ads", ads ? "true" : "false",
        ])
    }

    static func setAdOverride(video: Video, state: AdOverrideState) async throws {
        _ = try await CatalogTool.run([
            "set-ad-override", video.postId,
            "--platform", video.platform,
            "--state", state.rawValue,
        ])
    }

    static func setTopicState(term: String, state: TopicWorkspaceState) async throws {
        _ = try await CatalogTool.run([
            "set-topic-state", term,
            "--state", state.rawValue,
        ])
    }

    static func downloadAd(url: String, topic: String?, cookieFile: String) async throws -> String {
        var args = ["download-url", url, "--cookie-file", cookieFile, "--ad"]
        if let topic = topic?.trimmingCharacters(in: .whitespacesAndNewlines), !topic.isEmpty {
            args += ["--topic", topic]
        }
        let data = try await CatalogTool.run(args)
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func recordRawCheck(_ data: Data) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        _ = try await CatalogTool.run(["record-check", file.path])
    }
}
