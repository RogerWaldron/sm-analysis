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

    @ObservationIgnored private var reloadRevision = 0
    @ObservationIgnored private var publishedRevision = 0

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
            + library.videos.flatMap(\.observedTopics)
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
        reloadRevision += 1
        let revision = reloadRevision
        let saved = SavedNicheStore.load(defaults: defaults)
        let archived = ArchivedTopicStore.load(defaults: defaults)
        if !saved.isEmpty || !archived.isEmpty {
            try await CatalogClient.importTopicStates(saved: saved, archived: archived, runner: cliRunner)
            SavedNicheStore.save([], defaults: defaults)
            ArchivedTopicStore.save([], defaults: defaults)
        }
        let decoded = try await CatalogClient.fetchLibrary(runner: cliRunner)
        guard revision > publishedRevision else { return }
        publishedRevision = revision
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
            var warning: String?
            do {
                if let name = command.first {
                    let data = try await self.cliRunner(command)
                    if ["delete-topic", "link-account", "media-folder"].contains(name) {
                        warning = try CatalogClient.publicationWarning(data)
                    }
                }
                try await self.reload()
                onReloaded?()
                if let warning { self.error = "Catalog change saved. " + warning }
            } catch {
                if !(error is CancellationError) {
                    self.error = [warning.map { "Catalog change saved. " + $0 }, error.localizedDescription]
                        .compactMap { $0 }.joined(separator: "\n")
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
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ttResolved.authHeader,
                    httpLoader: httpLoader
                )
                if let profileID = ttResolved.profile?.id {
                    outcome.sessionHealth.apply(to: profileID, defaults: defaults)
                }
                if !outcome.posts.isEmpty {
                    _ = try await importNichePosts(outcome.posts, topic: term, source: "Auto refresh TikTok", session: ttResolved.context)
                }
                if !outcome.collectionSucceeded { failures.append("TikTok (\(term)): incomplete collection") }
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
        guard !Task.isCancelled else { return }
        if failures.isEmpty {
            BatchRefreshStore.recordRefreshNow(now: now(), defaults: defaults)
        } else {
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
        let mergedPosts = mergeWithExistingStats(posts, session: session)

        let report = try await mutateAndReload {
            try await CatalogClient.recordChecks(
                posts: mergedPosts,
                topic: topic,
                source: source,
                session: session,
                now: now(),
                runner: cliRunner
            )
        }
        if !report.issues.isEmpty { throw WindowSyncRejections(saved: report.saved, errors: report.issues) }

        // Automatically backfill missing follower/subscriber counts for newly scraped creators
        // so Views ÷ Followers (V÷FOL) populates immediately without requiring a separate manual click.
        await backfillMissingFollowers(for: mergedPosts)
        return report.saved
    }

    /// Atomically syncs a Top-100 ranking window (`tiktok`, `youtube_shorts`, `youtube_long`),
    /// updates Top-50 visible + `#51–100` background stats & rank history,
    /// prunes non-favorites after a complete Top 100 scrape,
    /// and preserves dropped favorites frozen unless back in Top 50.
    func syncWindowPosts(
        _ scrape: RankingWindowScrape,
        topic: String,
        window: RankingWindow,
        source: String,
        session: SessionContext,
        allowPruning: Bool = true
    ) async throws -> SyncWindowReport {
        let merged = mergeWithExistingStats(scrape.posts, session: session, observedAt: scrape.observedAt)
        var report = try await CatalogClient.syncWindow(
            term: topic,
            window: window,
            posts: merged,
            source: source,
            session: session,
            prune: allowPruning,
            complete: scrape.isComplete,
            now: scrape.observedAt,
            runner: cliRunner
        )
        do {
            try await reload()
        } catch {
            report.reloadCancelled = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
            report.reloadError = error.localizedDescription
            return report
        }

        if report.saved > 0 && !Task.isCancelled {
            await backfillMissingFollowers(for: Array(merged.prefix(RankingWindow.visibleLimit)))
        }
        return report
    }

    func setFavorite(_ video: Video, favorite: Bool) async throws {
        try await mutateAndReload {
            try await CatalogClient.setFavorite(video: video, favorite: favorite, runner: cliRunner)
        }
    }

    private func mergeWithExistingStats(_ posts: [NichePost], session: SessionContext, observedAt: Date? = nil) -> [NichePost] {
        let scope = SessionDataScope(session: session)
        let existingByKey = Dictionary(library.videos.map { ($0.postKey, $0) }, uniquingKeysWith: { _, latest in latest })
        return posts.map { post in
            guard let existing = existingByKey[post.postKey] else { return post }
            let previous: Video? = existing.projected(in: scope).flatMap { scoped in
                if let observedAt, scoped.lastObservedAt > observedAt.timeIntervalSince1970 { return nil }
                return scoped
            }
            let resolvedHandle = post.handle.isPlaceholder && !existing.handle.isPlaceholder ? existing.handle : post.handle
            return NichePost(
                rank: post.rank,
                platform: post.platform,
                postId: post.postId,
                handle: resolvedHandle,
                session: post.session,
                caption: (post.caption.isEmpty || post.caption == "Post \(post.postId)") ? (previous?.title ?? post.caption) : post.caption,
                postUrl: post.postUrl,
                thumbnailUrl: post.thumbnailUrl ?? existing.thumbnailUrl,
                publishedAt: post.publishedAt ?? previous?.publishedAt.map { Date(timeIntervalSince1970: $0) },
                hashtags: post.hashtags.isEmpty ? (previous?.hashtags ?? []) : post.hashtags,
                views: post.views ?? previous?.views,
                likes: post.likes ?? previous?.likes,
                comments: post.comments ?? previous?.comments,
                shares: post.shares ?? previous?.shares,
                adOverride: post.adOverride ?? existing.adOverride,
                knownYouTubeShort: post.knownYouTubeShort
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
        var checks: [AccountCheckPayload] = []
        var resolvedOwners: [String: CreatorHandle] = [:]
        let ttResolved = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: topic, defaults: defaults)
        func appendMeasurement(_ video: Video, handle: CreatorHandle, session: SessionContext, title: String?,
                               published: Date?, tags: [String]?, views: Int?, likes: Int?, comments: Int?, shares: Int?) {
            let at = Int64(now().timeIntervalSince1970)
            let publishedAt = published.map { Int64($0.timeIntervalSince1970) }.flatMap { $0 > 0 && $0 <= at ? $0 : nil }
            let measured = VideoCheckPayload(postId: video.postId, publishedAt: publishedAt, title: title,
                topic: nil, creativeFormat: nil, thumbnailUrl: nil, hashtags: tags,
                likes: likes, comments: comments, shares: shares, views: views)
            checks.append(AccountCheckPayload(platform: video.platform.rawValue, creator: handle.rawValue, checkedAt: at,
                singlePost: true, status: "complete", source: "Video stat sync", sessionMode: session.modeKey,
                sessionLabel: session.label, videos: [measured]))
        }

        let ytVideos = eligible.filter { $0.platform == .youtube }
        let details = await YouTubeLocalScraper.enrichVideoDetails(for: ytVideos.map(\.postId), httpLoader: httpLoader)
        for video in ytVideos {
            guard let d = details[video.postId] else { continue }
            let handle = video.handle.isPlaceholder ? d.handle ?? video.handle : video.handle
            if handle != video.handle { resolvedOwners[video.postId] = handle }
            guard d.views != nil || d.likes != nil || d.publishedAt != nil || d.title != nil else { continue }
            appendMeasurement(video, handle: handle, session: .anonymous, title: d.title, published: d.publishedAt,
                              tags: nil, views: d.views, likes: d.likes, comments: nil, shares: nil)
        }
        let ttVideos = eligible.filter { $0.platform == .tiktok }
        let stats = await FirecrawlLocalScraper.enrichTikTokVideoStats(for: ttVideos, authHeader: ttResolved.authHeader, httpLoader: httpLoader)
        for video in ttVideos {
            guard let d = stats[video.postKey], d.hasAnyValue else { continue }
            let requestURL = AnalyticsCore.postURL(for: video)
            let context = ResearchCookies.header(ttResolved.authHeader, for: requestURL) == nil ? .anonymous : ttResolved.context
            appendMeasurement(video, handle: video.handle, session: context, title: d.caption, published: d.publishedAt,
                              tags: d.hashtags.isEmpty ? nil : d.hashtags, views: d.views, likes: d.likes, comments: d.comments, shares: d.shares)
        }
        let measuredIDs = Set(checks.filter { $0.platform == "youtube" }.compactMap { $0.videos.first?.postId })
        let ownersOnly = resolvedOwners.filter { !measuredIDs.contains($0.key) }
        let ownerCount = try await saveYouTubeOwners(ownersOnly)
        let report = try await CatalogClient.recordChecks(checks, runner: cliRunner)
        let videosUpdated = ownerCount + report.saved
        if report.saved > 0 { try await reload() }
        if !report.issues.isEmpty { throw WindowSyncRejections(saved: videosUpdated, errors: report.issues) }

        var followersUpdated = 0
        let platforms = Set(eligible.map(\.platform))
        for platform in platforms {
            let handles = (eligible.filter { $0.platform == platform }.map(\.handle)
                + (platform == .youtube ? Array(resolvedOwners.values) : []))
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

        if followersUpdated > 0 {
            try await reload()
        }
        return (videosUpdated, followersUpdated)
    }

    func resolveYouTubeCreators(_ videos: [Video], topic: String) async throws -> Int {
        let ids = videos.filter { $0.platform == .youtube && $0.handle.isPlaceholder }.map(\.postId)
        let resolved = await YouTubeLocalScraper.resolveCreatorHandles(for: ids, httpLoader: httpLoader)
        return try await saveYouTubeOwners(resolved)
    }

    private func saveYouTubeOwners(_ owners: [String: CreatorHandle]) async throws -> Int {
        var saved = 0
        var errors: [String] = []
        for (id, handle) in owners.sorted(by: { $0.key < $1.key }) {
            do {
                let data = try await cliRunner(["resolve-youtube-owner", id, handle.rawValue])
                saved += 1
                if let warning = try CatalogClient.publicationWarning(data) { errors.append(warning) }
            } catch { errors.append(error.localizedDescription) }
        }
        if saved > 0 { try await reload() }
        if !errors.isEmpty { throw WindowSyncRejections(saved: saved, errors: errors) }
        return saved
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
        let exportError = try await CatalogClient.setAdOverride(video: video, state: state, runner: cliRunner)
        do {
            try await reload()
        } catch {
            let details = [exportError, error.localizedDescription].compactMap { $0 }.joined(separator: " · ")
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "Ad classification saved. " + details])
        }
        if let exportError { error = "Ad classification saved. Hashtag export failed. " + exportError }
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
