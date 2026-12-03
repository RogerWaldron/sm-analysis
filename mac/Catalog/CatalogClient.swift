import Foundation

struct VideoCheckPayload: Encodable, Sendable {
    let postId: String
    let publishedAt: Int64?
    let title: String?
    let topic: String?
    let creativeFormat: String?
    var formatConfirmed: Bool? = nil
    var thumbnailPath: String? = nil
    let thumbnailUrl: String?
    let hashtags: [String]?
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
    let commentId: String?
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
    var exportError: String? = nil

    var issues: [String] {
        errors + (exportError.map { ["Hashtag export failed after saving observations. " + $0] } ?? [])
    }
}

struct SyncWindowEntryPayload: Encodable, Sendable {
    let formatConfirmed: Bool
    let rank: Int
    let creator: String
    let video: VideoCheckPayload
}

struct SyncWindowPayload: Encodable, Sendable {
    let term: String
    let topicRevision: String?
    let window: RankingWindow
    let scrapedAt: Int64
    let source: String
    let sessionMode: String
    let sessionLabel: String?
    let prune: Bool
    let complete: Bool
    let entries: [SyncWindowEntryPayload]
}

struct CatalogSaveIssues: LocalizedError {
    enum Unit: String {
        case videos = "video snapshot(s)"
        case creators = "creator count(s)"
        case metadata = "metadata list(s)"
    }

    let saved: Int
    let errors: [String]

    var unit: Unit = .videos
    var reloadCancelled = false

    var errorDescription: String? {
        "Saved \(saved) \(unit.rawValue). " + errors.joined(separator: " · ")
    }
}

struct SyncWindowReport: Decodable, Equatable, Sendable {
    let saved: Int
    let skippedFrozenFavorites: Int
    let prunedCount: Int
    let droppedFavorites: Int
    let top50Count: Int
    let top100Count: Int
    let errors: [String]
    var exportError: String? = nil
    var reloadError: String? = nil
    var reloadCancelled = false

    private enum CodingKeys: String, CodingKey {
        case saved, skippedFrozenFavorites, prunedCount, droppedFavorites, top50Count, top100Count, errors, exportError, reloadError
    }

    var issues: [String] {
        var messages = errors
        if let exportError { messages.append("Hashtag export failed after saving rankings (\(prunedCount) pruned). " + exportError) }
        if let reloadError { messages.append("Library reload failed after saving rankings (\(prunedCount) pruned). " + reloadError) }
        return messages
    }
}

enum MediaDownloadBucket: Equatable, Sendable {
    case ad
    case content
}

enum CreatorTrackingEdit: Equatable, Sendable {
    struct UnresolvedHandle: LocalizedError {
        var errorDescription: String? { "Resolve the creator handle before changing tracking." }
    }

    case content(Bool)
    case ads(Bool)
    case set(content: Bool, ads: Bool)

    var arguments: [String] {
        switch self {
        case .content(let value): ["--content", String(value)]
        case .ads(let value): ["--ads", String(value)]
        case .set(let content, let ads): ["--content", String(content), "--ads", String(ads)]
        }
    }

    func confirmation(for handle: CreatorHandle) -> String {
        switch self {
        case .content(let enabled): "Content tracking \(enabled ? "on" : "off") for \(handle.display)."
        case .ads(let enabled): "Ad tracking \(enabled ? "on" : "off") for \(handle.display)."
        case .set(false, false): "Stopped tracking \(handle.display)."
        case .set: "Updated tracking for \(handle.display)."
        }
    }
}

enum CreatorAccountCommand {
    case track(String)
    case setTracking(CreatorHandle, Platform, CreatorTrackingEdit)
    case setCreatorTracking(id: String, edit: CreatorTrackingEdit)
    case markChecked(CreatorHandle, Platform)
    case link(creatorID: String, handle: String, platform: Platform)

    var arguments: [String] {
        switch self {
        case .track(let handle):
            ["track", "--", handle]
        case let .setTracking(handle, platform, edit):
            ["set-tracking", "--platform", platform.rawValue] + edit.arguments + ["--", handle.rawValue]
        case let .setCreatorTracking(id, edit):
            ["set-tracking", "--creator-id=" + id] + edit.arguments
        case let .markChecked(handle, platform):
            ["mark-checked", "--platform", platform.rawValue, "--", handle.rawValue]
        case let .link(creatorID, handle, platform):
            ["link-account", "--platform", platform.rawValue, "--", creatorID, handle]
        }
    }
}

enum CreatorOutreachEdit: Sendable {
    case stage(CreatorOutreachStatus)
    case notes(String)
    case contacted(subject: String)
}

/// Imperative shell boundary for all typed Rust CLI & temp-file JSON operations.
enum CatalogClient {
    static func observationTimestamp(_ date: Date) throws -> Int64 {
        // Both catalog commands store Unix seconds through 9999-12-31 23:59:59 UTC.
        guard let seconds = ObservationTime.unixSeconds(date.timeIntervalSince1970) else {
            throw CocoaError(.coderInvalidValue, userInfo: [NSLocalizedDescriptionKey: "Invalid observation time."])
        }
        return seconds
    }

    static func publicationTimestamp(_ date: Date?, observedAt: Int64) -> Int64? {
        guard let date, let seconds = Int64(exactly: date.timeIntervalSince1970.rounded(.towardZero)),
              seconds > 0, seconds <= observedAt else { return nil }
        return seconds
    }

    static func withTempJSONFile<T: Encodable, R>(
        _ payload: T,
        operation: (URL) async throws -> R
    ) async throws -> R {
        let data = try JSONEncoder().encode(payload)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try await operation(file)
    }

    static func updateOutreach(_ edit: CreatorOutreachEdit, for creatorID: String, runner: CLICommandRunner) async throws {
        struct Update: Encodable {
            let creatorID: String
            var status: String?
            var notes: String?
            var notesIfEmpty: String?
        }
        var update = Update(creatorID: creatorID)
        switch edit {
        case .stage(let status): update.status = status.rawValue
        case .notes(let text): update.notes = text
        case .contacted(let subject):
            update.status = CreatorOutreachStatus.contacted.rawValue
            update.notesIfEmpty = "DM drafted: \(subject)"
        }
        try await withTempJSONFile(update) { file in
            _ = try await runner(["edit-outreach", file.path])
        }
    }

    static func fetchLibrary(
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> Library {
        let data = try await runner(["library"])
        return try JSONDecoder().decode(Library.self, from: data)
    }

    static func recordChecks(
        posts: [NichePost],
        topic: String,
        source: String,
        session: SessionContext,
        now: Date = Date(),
        skipDroppedFavorites: Bool = false,
        topicRevision: String? = nil,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> BatchRecordReport {
        guard !posts.isEmpty || topicRevision != nil else { return BatchRecordReport(saved: 0, errors: []) }
        let tsNow = try observationTimestamp(now)

        let checks: [AccountCheckPayload] = posts.map { post in
            let format: String? = post.platform == .youtube
                ? (post.isYouTubeShort ? "YouTube Short" : "YouTube Long-Form")
                : nil
            let pubTs = publicationTimestamp(post.publishedAt, observedAt: tsNow)
            let thumb: String? = post.thumbnailUrl.flatMap { $0.hasPrefix("https://") ? $0 : nil }
            let video = VideoCheckPayload(
                postId: post.postId,
                publishedAt: pubTs,
                title: post.hasObservedCaption ? post.caption : nil,
                topic: topic,
                creativeFormat: format,
                formatConfirmed: post.platform == .youtube && post.knownYouTubeShort != nil ? true : nil,
                thumbnailUrl: thumb,
                hashtags: post.observedHashtags,
                likes: post.likes.flatMap { $0 >= 0 ? $0 : nil },
                comments: post.comments.flatMap { $0 >= 0 ? $0 : nil },
                shares: post.shares.flatMap { $0 >= 0 ? $0 : nil },
                views: post.views.flatMap { $0 >= 0 ? $0 : nil }
            )
            return AccountCheckPayload(
                platform: post.platform.rawValue,
                creator: post.handle.rawValue,
                checkedAt: tsNow,
                singlePost: true,
                status: "complete",
                source: source,
                sessionMode: session.modeKey,
                sessionLabel: session.label,
                videos: [video]
            )
        }

        return try await recordChecks(checks, skipDroppedFavorites: skipDroppedFavorites, refreshTopic: topicRevision.map { (topic, $0) }, runner: runner)
    }

    static func recordChecks(_ checks: [AccountCheckPayload], skipDroppedFavorites: Bool = false, refreshTopic: (term: String, revision: String)? = nil, runner: CLICommandRunner) async throws -> BatchRecordReport {
        guard !checks.isEmpty || refreshTopic != nil else { return BatchRecordReport(saved: 0, errors: []) }
        return try await withTempJSONFile(checks) { file in
            var arguments = ["record-checks", file.path]
            if skipDroppedFavorites { arguments.append("--skip-dropped-favorites") }
            if let refreshTopic { arguments += ["--refresh-topic", refreshTopic.term, refreshTopic.revision] }
            let data = try await runner(arguments)
            if let report = try? JSONDecoder().decode(BatchRecordReport.self, from: data),
               (0...checks.count).contains(report.saved) {
                return report
            }
            let count = try savedCount(data, submitted: checks.count, command: "record-checks")
            return BatchRecordReport(saved: count, errors: [])
        }
    }

    static func importTopicStates(saved: Set<String>, archived: Set<String>, runner: CLICommandRunner) async throws {
        try await withTempJSONFile(["saved": saved.sorted(), "archived": archived.sorted()]) { file in
            _ = try await runner(["import-topic-states", file.path])
        }
    }

    static func saveNicheMetadata(
        query: String,
        platform: Platform,
        session: SessionContext,
        suggestions: [String]?,
        users: [ScrapedNicheUser]?,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws {
        let payload = NicheSavePayload(
            platform: platform.rawValue,
            query: query,
            sessionMode: session.modeKey,
            sessionLabel: session.label,
            suggestions: suggestions,
            creators: users?.map {
                NicheCreatorPayload(handle: $0.handle, displayName: $0.displayName, followers: $0.followers, bio: $0.bio)
            }
        )
        try await withTempJSONFile(payload) { file in
            _ = try await runner(["niche-save", file.path])
        }
    }

    private static func savedCount(_ data: Data, submitted: Int, command: String) throws -> Int {
        let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let count = Int(text), (0...submitted).contains(count) else {
            throw CocoaError(.coderReadCorrupt, userInfo: [NSLocalizedDescriptionKey: "Unrecognized \(command) result."])
        }
        return count
    }

    static func setFollowersBatch(
        platform: Platform,
        counts: [CreatorHandle: Int],
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> Int {
        guard !counts.isEmpty else { return 0 }
        let payload = FollowersBatchPayload(
            platform: platform.rawValue,
            entries: counts.map { FollowerEntryPayload(handle: $0.key.canonical, followers: $0.value) }
        )
        return try await withTempJSONFile(payload) { file in
            let out = try await runner(["set-followers-batch", file.path])
            return try savedCount(out, submitted: counts.count, command: "set-followers-batch")
        }
    }

    static func saveComments(
        video: Video,
        comments: [ScrapedCommentItem],
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> Int {
        let payload = SaveCommentsPayload(
            platform: video.platform.rawValue,
            postId: video.postId,
            comments: comments.map { CommentItemPayload(commentId: $0.commentID, author: $0.author, text: $0.text, likes: $0.likes) }
        )
        return try await withTempJSONFile(payload) { file in
            let out = try await runner(["save-comments", file.path])
            return try savedCount(out, submitted: comments.count, command: "save-comments")
        }
    }

    static func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws {
        var args = ["tag-video", "--platform", video.platform.rawValue]
        if let brand { args.append("--brand=" + brand.trimmingUnicodeWhitespace) }
        if let format {
            let flag = video.platform == .youtube ? "--creative-style=" : "--format="
            args.append(flag + format.trimmingUnicodeWhitespace)
        }
        if let hook { args.append("--hook=" + hook.trimmingUnicodeWhitespace) }
        if let cta { args.append("--cta=" + cta.trimmingUnicodeWhitespace) }
        let post = ["--", video.postId]
        if let deconstruction {
            if let path = video.moviePath {
                args.append("--expected-movie=" + path)
                if let identity = video.movieIdentity { args.append("--expected-movie-identity=" + identity) }
            }
            try await withTempJSONFile(deconstruction) { file in
                _ = try await runner(args + ["--deconstruction-file", file.path] + post)
            }
        } else {
            _ = try await runner(args + post)
        }
    }

    static func attachMovieArguments(to post: PostKey, file: URL) -> [String] {
        ["attach-movie", "--platform", post.platform.rawValue, "--", post.postId, file.path]
    }

    static func publicationWarning(_ data: Data) throws -> String? {
        struct Report: Decodable { let exportError: String?; let publicationError: String? }
        if data.isEmpty || Int(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
            return nil // Earlier CLI versions returned an empty response or a deletion count.
        }
        let report = try JSONDecoder().decode(Report.self, from: data)
        return report.publicationError ?? report.exportError
    }

    static func setAdOverride(
        video: Video,
        state: AdOverrideState,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> String? {
        let data = try await runner([
            "set-ad-override",
            "--platform", video.platform.rawValue,
            "--state", state.rawValue, "--", video.postId,
        ])
        return try publicationWarning(data)
    }

    enum FavoriteReply: String, Decodable { case saved, missing }

    static func setFavorite(
        post: PostKey,
        favorite: Bool,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> FavoriteReply {
        let data = try await runner([
            "set-favorite", "--report",
            "--platform", post.platform.rawValue,
            "--favorite", String(favorite), "--", post.postId,
        ])
        return try JSONDecoder().decode(FavoriteReply.self, from: data)
    }

    static func syncWindow(
        term: String,
        window: RankingWindow,
        posts: [NichePost],
        source: String,
        session: SessionContext,
        prune: Bool = true,
        complete: Bool = false,
        topicRevision: String? = nil,
        now: Date = Date(),
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> SyncWindowReport {
        let tsNow = try observationTimestamp(now)
        let formatDefault: String? = switch window {
        case .tiktok: nil
        case .youtubeShorts: "YouTube Short"
        case .youtubeLong: "YouTube Long-Form"
        }
        let entries: [SyncWindowEntryPayload] = try posts
            .filter { $0.platform == window.platform }
            .prefix(RankingWindow.trackedLimit)
            .map { post in
                let pubTs = publicationTimestamp(post.publishedAt, observedAt: tsNow)
                let thumb: String? = post.thumbnailUrl.flatMap { $0.hasPrefix("https://") ? $0 : nil }
                guard let rankValue = post.rank, RankingWindow.positions.contains(rankValue) else {
                    throw CocoaError(.coderInvalidValue, userInfo: [NSLocalizedDescriptionKey: "Window sync requires a rank from 1 through 100."])
                }
                let videoPayload = VideoCheckPayload(
                    postId: post.postId,
                    publishedAt: pubTs,
                    title: post.hasObservedCaption ? post.caption : nil,
                    topic: term,
                    creativeFormat: formatDefault,
                    thumbnailUrl: thumb,
                    hashtags: post.observedHashtags,
                    likes: post.likes.flatMap { $0 >= 0 ? $0 : nil },
                    comments: post.comments.flatMap { $0 >= 0 ? $0 : nil },
                    shares: post.shares.flatMap { $0 >= 0 ? $0 : nil },
                    views: post.views.flatMap { $0 >= 0 ? $0 : nil }
                )
                return SyncWindowEntryPayload(
                    formatConfirmed: post.knownYouTubeShort.map { $0 == (window == .youtubeShorts) } == true && window.platform == .youtube,
                    rank: rankValue,
                    creator: post.handle.rawValue,
                    video: videoPayload
                )
            }
        let payload = SyncWindowPayload(
            term: term,
            topicRevision: topicRevision,
            window: window,
            scrapedAt: tsNow,
            source: source,
            sessionMode: session.modeKey,
            sessionLabel: session.label,
            prune: prune && complete,
            complete: complete && entries.count == RankingWindow.trackedLimit,
            entries: entries
        )
        return try await withTempJSONFile(payload) { file in
            let data = try await runner(["sync-window", file.path])
            return try JSONDecoder().decode(SyncWindowReport.self, from: data)
        }
    }

    static func setTopicState(
        term: String,
        state: TopicWorkspaceState,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws {
        _ = try await runner([
            "set-topic-state", "--state", state.rawValue, "--", term,
        ])
    }

    private enum KeywordAction: String, Encodable { case add, remove }

    private static func editKeyword(_ action: KeywordAction, term: String, category: OpportunityCategory,
                                    phrase: String, runner: CLICommandRunner) async throws {
        struct Edit: Encodable {
            let action: KeywordAction
            let term, category, phrase: String
        }
        // Foundation Process normalizes argv on macOS. SQLite's phrase key is byte-exact.
        let edit = Edit(action: action, term: term, category: category.cliKey, phrase: phrase)
        try await withTempJSONFile(edit) { file in
            _ = try await runner(["edit-opportunity-keyword", file.path])
        }
    }

    static func addOpportunityKeyword(
        term: String,
        category: OpportunityCategory,
        phrase: String,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws {
        try await editKeyword(.add, term: term, category: category, phrase: phrase, runner: runner)
    }

    static func removeOpportunityKeyword(
        term: String,
        category: OpportunityCategory,
        phrase: String,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws {
        try await editKeyword(.remove, term: term, category: category, phrase: phrase, runner: runner)
    }

    static func downloadVideo(_ command: MediaDownloadCommand, runner: CLICommandRunner) async throws -> MediaDownloadReceipt {
        var args = ["download-url"]
        var snapshot: URL?
        defer { if let snapshot { try? FileManager.default.removeItem(at: snapshot) } }
        switch command.credential {
        case .account(_, let cookies):
            let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".cookie")
            try PrivateFile.write(cookies, to: file)
            snapshot = file
            args.append("--cookie-file=" + file.path)
        case .file(let path):
            args.append("--cookie-file=" + path)
        case nil: break
        }
        if let handle = command.handle, !handle.isPlaceholder { args.append("--handle=" + handle.rawValue) }
        if let topic = CreativeDeconstruction.nonblank(command.topic) { args.append("--topic=" + topic) }
        switch command.bucket {
        case .ad: args.append("--ad")
        case .content: args.append("--content")
        }
        if let label = command.credential?.label { args.append("--session-label=" + label) }
        let data = try await runner(args + ["--report", "--", command.url])
        return try JSONDecoder().decode(MediaDownloadReceipt.self, from: data)
    }

    static func recordRawCheck(
        _ data: Data,
        runner: CLICommandRunner = DefaultAsyncDependencies.cliRunner
    ) async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try data.write(to: file)
        return try await runner(["record-check", file.path, "--report"])
    }
}
