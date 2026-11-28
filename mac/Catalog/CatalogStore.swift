import Foundation

enum CatalogLoadState: Equatable, Sendable {
    case uninitialized
    case initialLoading
    case ready
    case busy(String?)
    case backgroundRefreshing(String)

    var isLoaded: Bool {
        switch self {
        case .uninitialized, .initialLoading: false
        case .ready, .busy, .backgroundRefreshing: true
        }
    }

    var isInitialLoading: Bool {
        if case .initialLoading = self { true } else { false }
    }

    var isBusy: Bool {
        switch self {
        case .initialLoading, .busy: true
        case .uninitialized, .ready, .backgroundRefreshing: false
        }
    }

    var activityLabel: String? {
        switch self {
        case .busy(let label): label
        case .backgroundRefreshing(let label): label
        case .uninitialized, .initialLoading, .ready: nil
        }
    }
}

/// Testable `@MainActor` store that owns `Library`, `CatalogLoadState`, CLI/HTTP orchestration,
/// legacy UserDefaults migration, and quiet background auto-refresh.
@MainActor
@Observable
final class CatalogStore {
    var library = Library()
    var loadState: CatalogLoadState = .uninitialized
    var error: String?
    var localFirecrawlOnline: Bool? = nil

    @ObservationIgnored private let cliRunner: CLICommandRunner
    @ObservationIgnored private let httpLoader: HTTPDataLoader
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var healthTask: Task<Void, Never>?

    init(
        cliRunner: @escaping CLICommandRunner = DefaultAsyncDependencies.cliRunner,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader,
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.cliRunner = cliRunner
        self.httpLoader = httpLoader
        self.defaults = defaults
        self.now = now
    }

    /// Single source of truth derived directly from SQLite (`library.savedNiches` / `library.archivedTopics`).
    var savedNiches: Set<String> {
        Set((library.savedNiches ?? []).map(AnalyticsCore.normalizedTerm))
    }

    var archivedTopics: Set<String> {
        Set((library.archivedTopics ?? []).map(AnalyticsCore.normalizedTerm))
    }

    var allSearchTerms: [String] {
        let candidates = GalleryFilter().searchTerms(in: library)
            + library.nicheSuggestions.map(\.query)
            + library.nicheCreators.map(\.query)
        return candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .uniqued { $0.lowercased() }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    var keptNiches: [String] {
        allSearchTerms.filter {
            let key = AnalyticsCore.normalizedTerm($0)
            return savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }

    var researchSearchTerms: [String] {
        allSearchTerms.filter {
            let key = AnalyticsCore.normalizedTerm($0)
            return !savedNiches.contains(key) && !archivedTopics.contains(key)
        }
    }

    var archivedSearchTerms: [String] {
        allSearchTerms.filter { archivedTopics.contains(AnalyticsCore.normalizedTerm($0)) }
    }

    func cancelAll() {
        activeTask?.cancel()
        activeTask = nil
        healthTask?.cancel()
        healthTask = nil
    }

    func reload() async throws {
        var decoded = try await CatalogClient.fetchLibrary(runner: cliRunner)

        // One-time migration of legacy UserDefaults saved/archived state into SQLite.
        let dbSaved = Set((decoded.savedNiches ?? []).map(AnalyticsCore.normalizedTerm))
        let dbArchived = Set((decoded.archivedTopics ?? []).map(AnalyticsCore.normalizedTerm))
        if !loadState.isLoaded && dbSaved.isEmpty && dbArchived.isEmpty {
            let legacySaved = SavedNicheStore.load(defaults: defaults)
            let legacyArchived = ArchivedTopicStore.load(defaults: defaults)
            if !legacySaved.isEmpty || !legacyArchived.isEmpty {
                for term in legacySaved.sorted() {
                    try await CatalogClient.setTopicState(term: term, state: .saved, runner: cliRunner)
                }
                for term in legacyArchived.sorted() {
                    try await CatalogClient.setTopicState(term: term, state: .archived, runner: cliRunner)
                }
                SavedNicheStore.save([], defaults: defaults)
                ArchivedTopicStore.save([], defaults: defaults)
                decoded = try await CatalogClient.fetchLibrary(runner: cliRunner)
            }
        }

        library = decoded
        if !loadState.isLoaded {
            loadState = .ready
        }
    }

    @discardableResult
    func run(_ command: [String] = [], onReloaded: (@MainActor () -> Void)? = nil) -> Task<Void, Never>? {
        guard !loadState.isBusy else { return nil }
        loadState = loadState.isLoaded ? .busy(nil) : .initialLoading
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                switch self.loadState {
                case .initialLoading:
                    self.loadState = .uninitialized
                case .busy:
                    self.loadState = .ready
                case .uninitialized, .ready, .backgroundRefreshing:
                    break
                }
            }
            do {
                if !command.isEmpty { _ = try await self.cliRunner(command) }
                try await self.reload()
                onReloaded?()
            } catch {
                if !(error is CancellationError) {
                    self.error = error.localizedDescription
                }
            }
        }
        activeTask = task
        return task
    }

    @discardableResult
    func updateTopicState(_ term: String, to state: TopicWorkspaceState) -> Task<Void, Never>? {
        let key = AnalyticsCore.normalizedTerm(term)
        guard !key.isEmpty else { return nil }
        return Task { [weak self] in
            guard let self else { return }
            do {
                try await CatalogClient.setTopicState(term: key, state: state, runner: self.cliRunner)
                try await self.reload()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    @discardableResult
    func importPlaylist(
        link: String,
        onImported: @escaping @MainActor (String) -> Void
    ) -> Task<Void, Never>? {
        guard !loadState.isBusy else { return nil }
        loadState = .busy("Reading playlist metadata…")
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.loadState = .ready
            }
            do {
                let data = try await self.cliRunner(["import-playlist", link])
                let id = try JSONDecoder().decode(String.self, from: data)
                try await self.reload()
                onImported(id)
            } catch {
                if !(error is CancellationError) {
                    self.error = error.localizedDescription
                }
            }
        }
        activeTask = task
        return task
    }

    @discardableResult
    func downloadSelection(
        playlistID: String,
        posts: [Video],
        onVideoDownloaded: @escaping @MainActor (PostKey) -> Void = { _ in }
    ) -> Task<Void, Never>? {
        guard !posts.isEmpty, !loadState.isBusy else { return nil }
        loadState = .busy("Starting downloads…")
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.loadState = .ready
            }
            var errors = [String]()
            for (i, video) in posts.enumerated() {
                if Task.isCancelled { break }
                self.loadState = .busy("Downloading \(i + 1) of \(posts.count) · \(video.name)")
                do {
                    _ = try await self.cliRunner(["download", playlistID, video.postId])
                    onVideoDownloaded(video.postKey)
                } catch {
                    errors.append("\(video.name): \(error.localizedDescription)")
                }
            }
            do { try await self.reload() } catch { errors.append(error.localizedDescription) }
            if !errors.isEmpty { self.error = errors.joined(separator: "\n") }
        }
        activeTask = task
        return task
    }

    @discardableResult
    func checkFirecrawlHealth(baseURL: String? = nil) -> Task<Void, Never> {
        let resolvedURL = baseURL ?? FirecrawlKeyStore.loadLocalURL(defaults: defaults)
        healthTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let online = await FirecrawlHealthChecker.checkLocal(baseURL: resolvedURL, httpLoader: self.httpLoader)
            guard !Task.isCancelled else { return }
            self.localFirecrawlOnline = online
            if online
                && BatchRefreshStore.isDueForBackgroundRefresh(now: self.now(), defaults: self.defaults)
                && !self.keptNiches.isEmpty {
                await self.runQuietBackgroundRefresh(baseURL: resolvedURL)
            }
        }
        healthTask = task
        return task
    }

    func runQuietBackgroundRefresh(baseURL: String) async {
        let terms = keptNiches
        guard !terms.isEmpty, !loadState.isBusy else { return }
        loadState = .backgroundRefreshing("Auto-refreshing \(terms.count) kept niche(s)…")
        defer {
            if case .backgroundRefreshing = loadState {
                loadState = .ready
            }
        }
        var failures: [String] = []
        for term in terms {
            if Task.isCancelled { break }
            let ttResolved = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: term, defaults: defaults)
            do {
                let ttPosts = try await FirecrawlLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ttResolved.authHeader,
                    sessionProfileID: ttResolved.profile?.id,
                    httpLoader: httpLoader
                )
                if !ttPosts.isEmpty {
                    _ = try await importNichePosts(ttPosts, topic: term, source: "Auto refresh TikTok", session: ttResolved.context)
                }
            } catch {
                failures.append("TikTok (\(term)): \(error.localizedDescription)")
            }
            if Task.isCancelled { break }
            let ytResolved = ResearchSessionStore.resolveSession(forPlatform: .youtube, term: term, defaults: defaults)
            do {
                let ytPosts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ytResolved.authHeader,
                    httpLoader: httpLoader
                )
                if !ytPosts.isEmpty {
                    _ = try await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", session: ytResolved.context)
                }
            } catch {
                failures.append("YouTube (\(term)): \(error.localizedDescription)")
            }
        }
        BatchRefreshStore.recordRefreshNow(now: now(), defaults: defaults)
        if !failures.isEmpty {
            error = "Auto-refresh completed with errors:\n" + failures.prefix(3).joined(separator: "\n")
        }
    }

    private func mutateAndReload<T>(_ mutation: () async throws -> T) async throws -> T {
        let result = try await mutation()
        try await reload()
        return result
    }

    func downloadVideo(
        url: String,
        topic: String?,
        handle: CreatorHandle? = nil,
        cookieFile: String? = nil,
        bucket: MediaDownloadBucket = .auto
    ) async throws -> String {
        try await mutateAndReload {
            try await CatalogClient.downloadVideo(
                url: url,
                topic: topic,
                handle: handle,
                cookieFile: cookieFile,
                bucket: bucket,
                runner: cliRunner
            )
        }
    }

    func downloadAd(url: String, topic: String?, cookieFile: String?, handle: CreatorHandle? = nil) async throws -> String {
        try await downloadVideo(url: url, topic: topic, handle: handle, cookieFile: cookieFile, bucket: .ad)
    }

    func importNichePosts(_ posts: [NichePost], topic: String, source: String, session: SessionContext) async throws -> Int {
        // Carry forward already-known stats when a newer search-card scrape omits them
        // so re-scraping never blanks out previously synced likes, views, or publish dates.
        let existingByKey = Dictionary(library.videos.map { ($0.postKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let mergedPosts: [NichePost] = mergeWithExistingStats(posts, existingByKey: existingByKey)

        let saved = try await mutateAndReload {
            try await CatalogClient.recordChecks(
                posts: mergedPosts,
                topic: topic,
                source: source,
                session: session,
                now: now(),
                runner: cliRunner
            ).saved
        }

        // Automatically backfill missing follower/subscriber counts for newly scraped creators
        // so Views ÷ Followers (V÷FOL) populates immediately without requiring a separate manual click.
        await backfillMissingFollowers(for: mergedPosts)
        return saved
    }

    /// Atomically syncs a Top-100 ranking window (`tiktok`, `youtube_shorts`, `youtube_long`),
    /// updates Top-50 visible + `#51–100` background stats & rank history,
    /// prunes non-favorites that dropped out of Top 100 (when scrape is sufficiently large),
    /// and preserves dropped favorites frozen unless back in Top 50.
    func syncWindowPosts(
        _ posts: [NichePost],
        topic: String,
        window: RankingWindow,
        source: String,
        session: SessionContext,
        pruneIfSufficient: Bool = true
    ) async throws -> SyncWindowReport {
        let existingByKey = Dictionary(library.videos.map { ($0.postKey, $0) }, uniquingKeysWith: { _, latest in latest })
        let scoped = posts.filter { $0.platform == window.platform }
            .uniqued(by: \.postId)
            .prefix(RankingWindow.trackedLimit)
            .enumerated()
            .map { idx, post in
                NichePost(
                    rank: idx + 1,
                    platform: post.platform,
                    postId: post.postId,
                    handle: post.handle,
                    session: post.session,
                    caption: post.caption,
                    postUrl: post.postUrl,
                    thumbnailUrl: post.thumbnailUrl,
                    publishedAt: post.publishedAt,
                    hashtags: post.hashtags,
                    views: post.views,
                    likes: post.likes,
                    comments: post.comments,
                    shares: post.shares,
                    adOverride: post.adOverride
                )
            }
        let merged = mergeWithExistingStats(Array(scoped), existingByKey: existingByKey)
        let shouldPrune = pruneIfSufficient && merged.count >= 10

        let report = try await mutateAndReload {
            try await CatalogClient.syncWindow(
                term: topic,
                window: window,
                posts: merged,
                source: source,
                session: session,
                prune: shouldPrune,
                now: now(),
                runner: cliRunner
            )
        }

        await backfillMissingFollowers(for: Array(merged.prefix(RankingWindow.visibleLimit)))
        return report
    }

    func setFavorite(_ video: Video, favorite: Bool) async throws {
        try await mutateAndReload {
            try await CatalogClient.setFavorite(video: video, favorite: favorite, runner: cliRunner)
        }
    }

    private func mergeWithExistingStats(_ posts: [NichePost], existingByKey: [PostKey: Video]) -> [NichePost] {
        posts.map { post in
            guard let existing = existingByKey[post.postKey] else { return post }
            let resolvedHandle = post.handle.isPlaceholder && !existing.handle.isPlaceholder ? existing.handle : post.handle
            return NichePost(
                rank: post.rank,
                platform: post.platform,
                postId: post.postId,
                handle: resolvedHandle,
                session: post.session,
                caption: (post.caption.isEmpty || post.caption == "Post \(post.postId)") ? (existing.title ?? post.caption) : post.caption,
                postUrl: post.postUrl,
                thumbnailUrl: post.thumbnailUrl ?? existing.thumbnailUrl,
                publishedAt: post.publishedAt ?? existing.publishedAt.map { Date(timeIntervalSince1970: $0) },
                hashtags: post.hashtags.isEmpty ? existing.hashtags : post.hashtags,
                views: post.views ?? existing.views,
                likes: post.likes ?? existing.likes,
                comments: post.comments ?? existing.comments,
                shares: post.shares ?? existing.shares,
                adOverride: post.adOverride ?? existing.adOverride
            )
        }
    }

    private func backfillMissingFollowers(for posts: [NichePost]) async {
        let platforms = Set(posts.map(\.platform))
        for platform in platforms {
            let missingHandles = posts
                .filter { $0.platform == platform && !$0.handle.isPlaceholder }
                .map(\.handle)
                .uniqued()
                .filter { library.followerCount(platform: platform, handle: $0) == nil }
                .prefix(12)
            if !missingHandles.isEmpty {
                _ = try? await fetchAndSaveFollowers(platform: platform, handles: Array(missingHandles))
            }
        }
    }

    /// Backfills exact views, likes, publish timestamps, real handles, and missing creator follower counts
    /// for existing videos in a dashboard slice (respecting frozen dropped favorites).
    func enrichVideoStats(
        videos: [Video],
        topic: String
    ) async throws -> (videosUpdated: Int, followersUpdated: Int) {
        // Frozen rule: dropped favorite videos outside Top 50 must not have stats updated.
        let eligible = videos.filter { !$0.isDroppedFavorite() }
        guard !eligible.isEmpty else { return (0, 0) }
        var updatedPosts: [NichePost] = []

        let ytVideos = eligible.filter { $0.platform == .youtube }
        if !ytVideos.isEmpty {
            let detailsMap = await YouTubeLocalScraper.enrichVideoDetails(
                for: ytVideos.map(\.postId),
                httpLoader: httpLoader
            )
            for (idx, video) in ytVideos.enumerated() {
                guard let details = detailsMap[video.postId], details.hasAnyValue else { continue }
                let resolvedHandle = (video.handle.isPlaceholder && details.handle != nil) ? (details.handle ?? video.handle) : video.handle
                let resolvedTitle: String = {
                    let existing = (video.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if (existing.isEmpty || existing == "Post \(video.postId)"), let t = details.title, !t.isEmpty {
                        return t
                    }
                    return video.title ?? details.title ?? video.name
                }()
                let url = AnalyticsCore.postURL(for: video)?.absoluteString
                    ?? (video.isYouTubeShort ? "https://www.youtube.com/shorts/\(video.postId)" : "https://www.youtube.com/watch?v=\(video.postId)")
                updatedPosts.append(NichePost(
                    rank: idx + 1,
                    platform: .youtube,
                    postId: video.postId,
                    handle: resolvedHandle,
                    session: video.session,
                    caption: resolvedTitle,
                    postUrl: url,
                    thumbnailUrl: video.thumbnailUrl,
                    publishedAt: details.publishedAt ?? video.publishedAt.map { Date(timeIntervalSince1970: $0) },
                    hashtags: video.hashtags,
                    views: details.views ?? video.views,
                    likes: details.likes ?? video.likes,
                    comments: video.comments,
                    shares: video.shares
                ))
            }
        }

        let ttResolved = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: topic, defaults: defaults)
        let ttVideos = eligible.filter { $0.platform == .tiktok }
        if !ttVideos.isEmpty {
            let statsMap = await FirecrawlLocalScraper.enrichTikTokVideoStats(
                for: ttVideos,
                authHeader: ttResolved.authHeader,
                httpLoader: httpLoader
            )
            for (idx, video) in ttVideos.enumerated() {
                guard let stats = statsMap[video.postKey], stats.hasAnyValue else { continue }
                let url = AnalyticsCore.postURL(for: video)?.absoluteString ?? "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
                let resolvedTitle: String = {
                    if let cap = stats.caption, !cap.isEmpty { return cap }
                    return video.title ?? video.name
                }()
                let mergedTags = Array(Set(video.hashtags + stats.hashtags)).sorted()
                updatedPosts.append(NichePost(
                    rank: idx + 1,
                    platform: .tiktok,
                    postId: video.postId,
                    handle: video.handle,
                    session: video.session,
                    caption: resolvedTitle,
                    postUrl: url,
                    thumbnailUrl: video.thumbnailUrl,
                    publishedAt: stats.publishedAt ?? video.publishedAt.map { Date(timeIntervalSince1970: $0) },
                    hashtags: mergedTags,
                    views: stats.views ?? video.views,
                    likes: stats.likes ?? video.likes,
                    comments: stats.comments ?? video.comments,
                    shares: stats.shares ?? video.shares
                ))
            }
        }

        var videosUpdated = 0
        if !updatedPosts.isEmpty {
            let syncSession: SessionContext = ttVideos.isEmpty ? .anonymous : ttResolved.context
            videosUpdated = try await CatalogClient.recordChecks(
                posts: updatedPosts,
                topic: topic,
                source: "Video stat sync",
                session: syncSession,
                now: now(),
                runner: cliRunner
            ).saved
        }

        var followersUpdated = 0
        let platforms = Set(eligible.map(\.platform))
        for platform in platforms {
            let handles = (eligible.filter { $0.platform == platform }.map(\.handle)
                + updatedPosts.filter { $0.platform == platform }.map(\.handle))
                .filter { !$0.isPlaceholder }
                .uniqued()
                .filter { library.followerCount(platform: platform, handle: $0) == nil }
            if !handles.isEmpty {
                let auth = platform == .tiktok ? ttResolved.authHeader : nil
                let counts = await YouTubeLocalScraper.fetchCreatorFollowers(
                    platform: platform,
                    handles: handles,
                    localBaseURL: FirecrawlKeyStore.loadLocalURL(defaults: defaults),
                    authHeader: auth,
                    httpLoader: httpLoader
                )
                followersUpdated += try await CatalogClient.setFollowersBatch(
                    platform: platform,
                    counts: counts,
                    runner: cliRunner
                )
            }
        }

        if videosUpdated > 0 || followersUpdated > 0 {
            try await reload()
        }
        return (videosUpdated, followersUpdated)
    }

    func resolveYouTubeCreators(_ videos: [Video], topic: String) async throws -> Int {
        let resolved = await YouTubeLocalScraper.resolveCreatorHandles(for: videos.map(\.postId), httpLoader: httpLoader)
        guard !resolved.isEmpty else { return 0 }
        let posts: [NichePost] = videos.enumerated().compactMap { idx, video in
            guard let realHandle = resolved[video.postId] else { return nil }
            let url = AnalyticsCore.postURL(for: video)?.absoluteString ?? "https://www.youtube.com/watch?v=\(video.postId)"
            return NichePost(
                rank: idx + 1,
                platform: .youtube,
                postId: video.postId,
                handle: realHandle,
                session: video.session,
                caption: video.title ?? video.name,
                postUrl: url,
                thumbnailUrl: video.thumbnailUrl,
                publishedAt: video.publishedAt.map { Date(timeIntervalSince1970: $0) },
                hashtags: video.hashtags,
                views: video.views,
                likes: video.likes,
                comments: video.comments,
                shares: video.shares
            )
        }
        guard !posts.isEmpty else { return 0 }
        return try await importNichePosts(
            posts,
            topic: topic,
            source: "YouTube oEmbed creator lookup",
            session: .anonymous
        )
    }

    func fetchAndSaveFollowers(platform: Platform, handles: [CreatorHandle]) async throws -> Int {
        let baseURL = FirecrawlKeyStore.loadLocalURL(defaults: defaults)
        var allCounts: [CreatorHandle: Int] = [:]
        if platform == .tiktok {
            // Group tracked handles by their resolved TikTok account (creator assignment -> keyword match -> active/anon).
            var groups: [String: (authHeader: String?, handles: [CreatorHandle])] = [:]
            for handle in handles {
                let creator = library.creators.first { c in
                    c.accounts.contains { $0.platform == .tiktok && $0.handle == handle }
                }
                let creatorTopics: [String] = {
                    if let creator {
                        return library.videos.filter { $0.creatorId == creator.id }.compactMap(\.topic).uniqued()
                    }
                    return library.videos.filter { $0.platform == .tiktok && $0.handle == handle }.compactMap(\.topic).uniqued()
                }()
                let resolved = ResearchSessionStore.resolveSession(
                    forPlatform: .tiktok,
                    creatorID: creator?.id,
                    creatorTopics: creatorTopics,
                    defaults: defaults
                )
                let key = resolved.authHeader ?? ""
                var entry = groups[key] ?? (authHeader: resolved.authHeader, handles: [])
                entry.handles.append(handle)
                groups[key] = entry
            }
            for (_, group) in groups {
                let partial = await YouTubeLocalScraper.fetchCreatorFollowers(
                    platform: .tiktok,
                    handles: group.handles,
                    localBaseURL: baseURL,
                    authHeader: group.authHeader,
                    httpLoader: httpLoader
                )
                for (handle, count) in partial { allCounts[handle] = count }
            }
        } else {
            allCounts = await YouTubeLocalScraper.fetchCreatorFollowers(
                platform: platform,
                handles: handles,
                localBaseURL: baseURL,
                httpLoader: httpLoader
            )
        }
        let saved = try await CatalogClient.setFollowersBatch(platform: platform, counts: allCounts, runner: cliRunner)
        if saved > 0 { try await reload() }
        return saved
    }

    func setAdOverride(_ video: Video, state: AdOverrideState) async throws {
        try await mutateAndReload {
            try await CatalogClient.setAdOverride(video: video, state: state, runner: cliRunner)
        }
    }

    func saveNicheMetadata(
        query: String,
        platform: Platform,
        session: SessionContext,
        suggestions: [String]?,
        users: [ScrapedNicheUser]?
    ) async throws {
        try await mutateAndReload {
            try await CatalogClient.saveNicheMetadata(
                query: query,
                platform: platform,
                session: session,
                suggestions: suggestions,
                users: users,
                runner: cliRunner
            )
        }
    }

    func setTracking(handle: CreatorHandle, platform: Platform, content: Bool, ads: Bool) async throws {
        try await mutateAndReload {
            try await CatalogClient.setTracking(handle: handle, platform: platform, content: content, ads: ads, runner: cliRunner)
        }
    }

    func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?
    ) async throws {
        try await mutateAndReload {
            try await CatalogClient.tagVideo(
                video,
                brand: brand,
                format: format,
                hook: hook,
                cta: cta,
                deconstruction: deconstruction,
                runner: cliRunner
            )
        }
    }

    func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        try await mutateAndReload {
            try await CatalogClient.saveComments(video: video, comments: comments, runner: cliRunner)
        }
    }

    func recordRawCheck(_ data: Data) async throws {
        try await mutateAndReload {
            try await CatalogClient.recordRawCheck(data, runner: cliRunner)
        }
    }

    func addOpportunityKeyword(term: String, category: OpportunityCategory, phrase: String) async throws {
        try await mutateAndReload {
            try await CatalogClient.addOpportunityKeyword(term: term, category: category, phrase: phrase, runner: cliRunner)
        }
    }

    func removeOpportunityKeyword(term: String, category: OpportunityCategory, phrase: String) async throws {
        try await mutateAndReload {
            try await CatalogClient.removeOpportunityKeyword(term: term, category: category, phrase: phrase, runner: cliRunner)
        }
    }
}
