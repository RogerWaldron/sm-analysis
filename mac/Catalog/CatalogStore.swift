import Foundation

struct StatSyncIssues: LocalizedError {
    let videos: Int
    let followers: Int
    let issues: [String]

    var summary: String { "Updated \(videos) video(s) and \(followers) creator follower count(s)." }
    var errorDescription: String? { summary + " " + issues.joined(separator: " · ") }
}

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

struct CatalogTopics {
    let savedKeys: Set<String>
    let archivedKeys: Set<String>
    let all: [String]
    let active: [String]
    let kept: [String]
    let research: [String]
    let archived: [String]

    init(library: Library) {
        let saved = library.savedNiches ?? []
        let archived = library.archivedTopics ?? []
        let savedKeys = Set(saved.map(AnalyticsCore.normalizedTerm))
        let archivedKeys = Set(archived.map(AnalyticsCore.normalizedTerm))
        let evidence = library.videos.flatMap(\.searchTerms)
            + library.nicheSuggestions.map(\.query)
            + library.nicheCreators.map(\.query)
        let all = (evidence + library.activeTopics + saved + archived)
            .map(\.trimmingUnicodeWhitespace)
            .filter { !$0.isEmpty }
            .uniqued(by: AnalyticsCore.normalizedTerm)
            .sorted { lhs, rhs in
                let order = lhs.localizedCaseInsensitiveCompare(rhs)
                if order == .orderedSame { return AnalyticsCore.normalizedTerm(lhs) < AnalyticsCore.normalizedTerm(rhs) }
                return order == .orderedAscending
            }
        let active = all.filter { !archivedKeys.contains(AnalyticsCore.normalizedTerm($0)) }
        self.savedKeys = savedKeys
        self.archivedKeys = archivedKeys
        self.all = all
        self.active = active
        self.kept = active.filter { savedKeys.contains(AnalyticsCore.normalizedTerm($0)) }
        self.research = active.filter { !savedKeys.contains(AnalyticsCore.normalizedTerm($0)) }
        self.archived = all.filter { archivedKeys.contains(AnalyticsCore.normalizedTerm($0)) }
    }
}

/// Testable `@MainActor` store that owns `Library`, `CatalogLoadState`, CLI/HTTP orchestration,
/// legacy UserDefaults migration, and quiet background auto-refresh.
@MainActor
@Observable
final class CatalogStore {
    var library = Library() {
        didSet { topics = CatalogTopics(library: library) }
    }
    private(set) var topics = CatalogTopics(library: Library())
    var loadState: CatalogLoadState = .uninitialized
    var error: String?
    var localFirecrawlOnline: Bool? = nil
    private(set) var lastBatchRefresh: Date?

    @ObservationIgnored private let cliRunner: CLICommandRunner
    @ObservationIgnored private let httpLoader: HTTPDataLoader
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var quietRefreshID: UUID?
    @ObservationIgnored private var healthTask: Task<Void, Never>?

    @ObservationIgnored private var topicWrites: [String: (id: UUID, task: Task<Void, Never>)] = [:]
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
        lastBatchRefresh = BatchRefreshStore.lastRefreshDate(defaults: defaults)
    }

    func recordBatchRefresh() {
        BatchRefreshStore.recordRefreshNow(now: now(), defaults: defaults)
        lastBatchRefresh = BatchRefreshStore.lastRefreshDate(defaults: defaults)
    }

    var savedNiches: Set<String> { topics.savedKeys }
    var archivedTopics: Set<String> { topics.archivedKeys }
    var allSearchTerms: [String] { topics.all }
    var keptNiches: [String] { topics.kept }
    var researchSearchTerms: [String] { topics.research }
    var archivedSearchTerms: [String] { topics.archived }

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
        startCatalogTask { store in
            if command.isEmpty {
                try await store.reload()
                onReloaded?()
            } else {
                try await store.performCatalogChange(command) { onReloaded?() }
            }
        }
    }

    @discardableResult
    func updateOutreach(_ edit: CreatorOutreachEdit, for creatorID: String,
                        onReloaded: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        startCatalogTask { store in
            try await CatalogClient.updateOutreach(edit, for: creatorID, runner: store.cliRunner)
            await store.reloadAfterCatalogWrite(onReloaded: onReloaded)
        }
    }

    private func startCatalogTask(_ operation: @escaping @MainActor (CatalogStore) async throws -> Void) -> Task<Void, Never>? {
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
                try await operation(self)
            } catch {
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
        activeTask = task
        return task
    }

    private func performCatalogChange(_ command: [String], onReloaded: @MainActor () -> Void = {}) async throws {
        let data = try await cliRunner(command)
        var warning: String?
        if let name = command.first, ["delete-topic", "link-account", "media-folder"].contains(name) {
            warning = publicationWarning(data)
        }
        await reloadAfterCatalogWrite(warning: warning, onReloaded: onReloaded)
    }

    private func publicationWarning(_ receipt: Data) -> String? {
        do { return try CatalogClient.publicationWarning(receipt) }
        catch { return "Could not read the publication result. " + error.localizedDescription }
    }

    @discardableResult
    func updateTopicState(_ term: String, to state: TopicWorkspaceState,
                          onReloaded: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        enqueueTopicWrite(term) { store, key in
            try await CatalogClient.setTopicState(term: key, state: state, runner: store.cliRunner)
            await store.reloadAfterCatalogWrite(onReloaded: onReloaded)
        }
    }

    @discardableResult
    func deleteTopic(_ term: String, onReloaded: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        enqueueTopicWrite(term) { store, key in
            let data = try await store.cliRunner(["delete-topic", "--", key])
            let warning: String?
            do {
                warning = try CatalogClient.publicationWarning(data)
            } catch {
                warning = "Could not read the media cleanup result. " + error.localizedDescription
            }
            await store.reloadAfterCatalogWrite(warning: warning, onReloaded: onReloaded)
        }
    }

    private func reloadAfterCatalogWrite(warning: String? = nil, onReloaded: @MainActor () -> Void) async {
        var issues = [warning].compactMap { $0 }
        do {
            try await Task { try await reload() }.value
            onReloaded()
        } catch {
            issues.append("Could not reload the catalog. " + error.localizedDescription)
        }
        if !issues.isEmpty { error = "Catalog change saved. " + issues.joined(separator: "\n") }
    }

    private func enqueueTopicWrite(_ term: String, write: @escaping @MainActor (CatalogStore, String) async throws -> Void) -> Task<Void, Never>? {
        let key = AnalyticsCore.normalizedTerm(term)
        guard !key.isEmpty else { return nil }
        let previous = topicWrites[key]?.task
        let id = UUID()
        let task = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if self.topicWrites[key]?.id == id { self.topicWrites[key] = nil }
            }
            do {
                try await write(self, key)
            } catch {
                self.error = error.localizedDescription
            }
        }
        topicWrites[key] = (id, task)
        return task
    }

    @discardableResult
    func importPlaylist(
        link: String,
        onImported: @escaping @MainActor (String) -> Void
    ) -> Task<Void, Never>? {
        guard !loadState.isBusy else { return nil }
        let wasLoaded = loadState.isLoaded
        let previousRevision = publishedRevision
        loadState = .busy("Reading playlist metadata…")
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.loadState = wasLoaded || self.publishedRevision > previousRevision ? .ready : .uninitialized
            }
            guard !Task.isCancelled else { return }
            let data: Data
            do {
                data = try await self.cliRunner(["import-playlist", "--report", "--", link])
            } catch is CancellationError where Task.isCancelled {
                // The child process may have committed before its caller observed cancellation.
                do { try await Task { try await self.reload() }.value }
                catch { self.error = "Could not reload the catalog. " + error.localizedDescription }
                return
            } catch {
                self.error = error.localizedDescription
                return
            }
            struct ImportReport: Decodable {
                let id: String
                let publicationError: String?
            }
            var issues: [String] = []
            let report: ImportReport?
            do {
                report = try JSONDecoder().decode(ImportReport.self, from: data)
                if let warning = report?.publicationError { issues.append(warning) }
            } catch {
                report = nil
                issues.append("Could not read the import result. " + error.localizedDescription)
            }
            do {
                try await Task { try await self.reload() }.value
                if let id = report?.id, !Task.isCancelled {
                    if self.library.playlists.contains(where: { $0.id == id }) { onImported(id) }
                    else { issues.append("The playlist is absent from the refreshed catalog.") }
                }
            } catch {
                issues.append("Could not reload the catalog. " + error.localizedDescription)
            }
            if !issues.isEmpty { self.error = "Playlist saved. " + issues.joined(separator: "\n") }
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
            var issues = [String]()
            var attempted = 0
            var saved = 0
            for video in posts {
                if Task.isCancelled { break }
                attempted += 1
                self.loadState = .busy("Downloading \(attempted) of \(posts.count) · \(video.name)")
                do {
                    let data = try await self.cliRunner(["download", playlistID, video.postId, "--report"])
                    saved += 1
                    onVideoDownloaded(video.postKey)
                    do {
                        if let warning = try CatalogClient.publicationWarning(data) {
                            issues.append("\(video.name): \(warning)")
                        }
                    } catch {
                        issues.append("\(video.name): Could not read the offline index report. \(error.localizedDescription)")
                    }
                } catch is CancellationError where Task.isCancelled {
                    break
                } catch {
                    issues.append("\(video.name): \(error.localizedDescription)")
                }
            }
            guard attempted > 0 else { return }
            // A cancelled command can still have committed. Finish reading the catalog independently.
            do { try await Task { try await self.reload() }.value }
            catch { issues.append("Could not reload the catalog. " + error.localizedDescription) }
            if !issues.isEmpty {
                self.error = (["Confirmed downloads: \(saved) of \(posts.count)."] + issues).joined(separator: "\n")
            }
        }
        activeTask = task
        return task
    }

    @discardableResult
    func openWorkspace(baseURL: String, onReloaded: @escaping @MainActor () -> Void = {}) -> Task<Void, Never> {
        if loadState == .uninitialized { run(onReloaded: onReloaded) }
        return checkFirecrawlHealth(baseURL: baseURL)
    }

    @discardableResult
    func checkFirecrawlHealth(baseURL: String? = nil) -> Task<Void, Never> {
        let resolvedURL = baseURL ?? FirecrawlKeyStore.loadLocalURL(defaults: defaults)
        healthTask?.cancel()
        localFirecrawlOnline = nil
        let task = Task { [weak self] in
            guard let self else { return }
            let online = await FirecrawlHealthChecker.checkLocal(baseURL: resolvedURL, httpLoader: self.httpLoader)
            guard !Task.isCancelled else { return }
            self.localFirecrawlOnline = online
            guard online, BatchRefreshStore.isDueForBackgroundRefresh(now: self.now(), defaults: self.defaults) else { return }
            while self.loadState.isBusy, let loading = self.activeTask {
                await loading.value
                guard !Task.isCancelled else { return }
            }
            guard self.loadState.isLoaded,
                  BatchRefreshStore.isDueForBackgroundRefresh(now: self.now(), defaults: self.defaults) else { return }
            await self.runQuietBackgroundRefresh(baseURL: resolvedURL)
        }
        healthTask = task
        return task
    }

    func runQuietBackgroundRefresh(baseURL: String) async {
        let terms = keptNiches.map { term in
            (term, library.savedTopicRevisions[AnalyticsCore.normalizedTerm(term)])
        }
        guard !Task.isCancelled, !terms.isEmpty, !loadState.isBusy else { return }
        let id = UUID()
        quietRefreshID = id
        func isCurrent() -> Bool { quietRefreshID == id && !Task.isCancelled }
        loadState = .backgroundRefreshing("Auto-refreshing \(terms.count) kept niche(s)…")
        defer {
            if quietRefreshID == id {
                quietRefreshID = nil
                if case .backgroundRefreshing = loadState { loadState = .ready }
            }
        }
        var failures: [String] = []
        for (term, revision) in terms {
            guard isCurrent() else { return }
            guard let revision, !revision.isEmpty else {
                failures.append("Missing saved topic revision for \(term). Reload the catalog and retry.")
                continue
            }
            let ttResolved = ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: term, defaults: defaults)
            do {
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ttResolved.authHeader,
                    httpLoader: httpLoader
                )
                guard isCurrent() else { return }
                outcome.sessionHealth.apply(to: ttResolved, defaults: defaults)
                try outcome.requireSessionForResults()
                if !outcome.posts.isEmpty {
                    _ = try await importNichePosts(outcome.posts, topic: term, source: "Auto refresh TikTok", session: ttResolved.context, skipDroppedFavorites: true, savedTopicRevision: revision)
                }
                if !outcome.collectionSucceeded { failures.append("TikTok (\(term)): incomplete collection") }
            } catch {
                failures.append("TikTok (\(term)): \(error.localizedDescription)")
            }
            guard isCurrent() else { return }
            let ytResolved = ResearchSessionStore.resolveSession(forPlatform: .youtube, term: term, defaults: defaults)
            do {
                let ytPosts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ytResolved.authHeader,
                    httpLoader: httpLoader
                )
                guard isCurrent() else { return }
                if !ytPosts.isEmpty {
                    _ = try await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", session: ytResolved.context, skipDroppedFavorites: true, savedTopicRevision: revision)
                }
            } catch {
                failures.append("YouTube (\(term)): \(error.localizedDescription)")
            }
        }
        guard isCurrent() else { return }
        if failures.isEmpty {
            recordBatchRefresh()
        } else {
            error = "Auto-refresh completed with errors:\n" + failures.prefix(3).joined(separator: "\n")
        }
    }

    private func mutateAndReload<T>(_ mutation: () async throws -> T) async throws -> T {
        let result = try await mutation()
        try await reload()
        return result
    }

    func downloadVideo(_ command: MediaDownloadCommand) async throws -> MediaDownloadReceipt {
        var receipt = try await CatalogClient.downloadVideo(command, runner: cliRunner)
        do {
            // The CLI has committed. Reconcile the catalog even if the originating view has gone away.
            try await Task { try await reload() }.value
        } catch {
            receipt.reloadError = error.localizedDescription
        }
        return receipt
    }

    func importNichePosts(_ posts: [NichePost], topic: String, source: String, session: SessionContext, skipDroppedFavorites: Bool = false, savedTopicRevision: String? = nil) async throws -> Int {
        let owners = Dictionary(library.videos.map { ($0.postKey, $0.handle) }, uniquingKeysWith: { _, latest in latest })
        let attributedPosts = posts.map { post in
            guard post.handle.isPlaceholder, let owner = owners[post.postKey], !owner.isPlaceholder else { return post }
            return post.updating(handle: owner)
        }
        let report = try await CatalogClient.recordChecks(
            posts: attributedPosts,
            topic: topic,
            source: source,
            session: session,
            now: now(),
            skipDroppedFavorites: skipDroppedFavorites,
            savedTopicRevision: savedTopicRevision,
            runner: cliRunner
        )
        try await reloadAfterSave(report.saved, unit: .videos, issues: report.issues)

        // Automatically backfill missing follower/subscriber counts for newly scraped creators
        // so Views ÷ Followers (V÷FOL) populates immediately without requiring a separate manual click.
        if report.saved > 0 && !Task.isCancelled { await backfillMissingFollowers(for: attributedPosts, session: session) }
        return report.saved
    }

    private func reloadAfterSave(_ saved: Int, unit: CatalogSaveIssues.Unit, issues: [String] = []) async throws {
        do {
            try await reload()
        } catch {
            guard saved > 0 || !issues.isEmpty else { throw error }
            let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled
            throw CatalogSaveIssues(saved: saved, errors: issues + ["Library reload: " + error.localizedDescription],
                                    unit: unit, reloadCancelled: cancelled)
        }
        if !issues.isEmpty { throw CatalogSaveIssues(saved: saved, errors: issues, unit: unit) }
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
        // A ranked observation and its retries must be derived from the captured scrape.
        var report = try await CatalogClient.syncWindow(
            term: topic,
            window: window,
            posts: scrape.posts,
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
            await backfillMissingFollowers(for: Array(scrape.posts.prefix(RankingWindow.visibleLimit)), session: session)
        }
        return report
    }

    func setFavorite(_ video: Video, favorite: Bool) async throws {
        try await mutateAndReload {
            try await CatalogClient.setFavorite(video: video, favorite: favorite, runner: cliRunner)
        }
    }

    private func backfillMissingFollowers(for posts: [NichePost], session: SessionContext) async {
        let scope = SessionDataScope(session: session)
        let platforms = Set(posts.map(\.platform))
        for platform in platforms {
            let missingHandles = posts
                .filter { $0.platform == platform && !$0.handle.isPlaceholder }
                .map(\.handle)
                .uniqued()
                .filter { library.followerCount(platform: platform, handle: $0, in: scope) == nil }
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
        topic: String,
        scope: SessionDataScope? = nil
    ) async throws -> (videosUpdated: Int, followersUpdated: Int) {
        // Frozen rule: dropped favorite videos outside Top 50 must not have stats updated.
        let eligible = videos.filter { !$0.isDroppedFavorite() }
        guard !eligible.isEmpty else { return (0, 0) }
        let observedAt = now()
        var checks: [AccountCheckPayload] = []
        var resolvedOwners: [String: CreatorHandle] = [:]
        let ttVideos = eligible.filter { $0.platform == .tiktok }
        let ttResolved: ResolvedResearchSession = ttVideos.isEmpty ? .anonymous :
            ResearchSessionStore.resolveSession(forPlatform: .tiktok, term: topic, defaults: defaults, now: observedAt)
        func appendMeasurement(_ video: Video, handle: CreatorHandle, session: SessionContext, title: String?,
                               published: Date?, tags: [String]?, views: Int?, likes: Int?, comments: Int?, shares: Int?) throws {
            let at = try CatalogClient.observationTimestamp(observedAt)
            let publishedAt = CatalogClient.publicationTimestamp(published, observedAt: at)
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
            try appendMeasurement(video, handle: handle, session: .anonymous, title: d.title, published: d.publishedAt,
                              tags: nil, views: d.views, likes: d.likes, comments: nil, shares: nil)
        }
        let stats = await FirecrawlLocalScraper.enrichTikTokVideoStats(for: ttVideos, authHeader: ttResolved.authHeader,
                                                                    observedAt: observedAt, now: now, httpLoader: httpLoader)
        for video in ttVideos {
            guard let d = stats[video.postKey], d.hasAnyValue else { continue }
            // A selected credential yields a detail result only if the request sent a login.
            try appendMeasurement(video, handle: video.handle, session: ttResolved.context, title: d.caption, published: d.publishedAt,
                              tags: d.observedHashtags, views: d.views, likes: d.likes, comments: d.comments, shares: d.shares)
        }
        let measuredIDs = Set(checks.filter { $0.platform == "youtube" }.compactMap { $0.videos.first?.postId })
        let ownersOnly = resolvedOwners.filter { !measuredIDs.contains($0.key) }
        var videosUpdated = 0
        var followersUpdated = 0
        do {
            try Task.checkCancellation()
            videosUpdated = try await saveYouTubeOwners(ownersOnly)
            try Task.checkCancellation()
            let report = try await CatalogClient.recordChecks(checks, skipDroppedFavorites: true, runner: cliRunner)
            if report.saved > 0 {
                try await reloadAfterSave(report.saved, unit: .videos, issues: report.issues)
            } else if !report.issues.isEmpty {
                throw CatalogSaveIssues(saved: 0, errors: report.issues)
            }
            videosUpdated += report.saved

            let platforms = Set(eligible.map(\.platform))

            for platform in Platform.allCases where platforms.contains(platform) {
                try Task.checkCancellation()
                let handles = (eligible.filter { $0.platform == platform }.map(\.handle)
                    + (platform == .youtube ? Array(resolvedOwners.values) : []))
                    .filter { !$0.isPlaceholder }
                    .uniqued()
                    .filter { library.followerCount(platform: platform, handle: $0, in: scope) == nil }
                if !handles.isEmpty {
                    let auth = platform == .tiktok ? ttResolved.authHeader : nil
                    let counts = await YouTubeLocalScraper.fetchCreatorFollowers(
                        platform: platform,
                        handles: handles,
                        localBaseURL: FirecrawlKeyStore.loadLocalURL(defaults: defaults),
                        authHeader: auth,
                        httpLoader: httpLoader
                    )
                    try Task.checkCancellation()
                    followersUpdated += try await CatalogClient.setFollowersBatch(
                        platform: platform,
                        counts: counts,
                        runner: cliRunner
                    )
                }
            }

            if followersUpdated > 0 {
                try await reloadAfterSave(followersUpdated, unit: .creators)
            }
            return (videosUpdated, followersUpdated)
        } catch let issues as CatalogSaveIssues {
            // Video counts enter the running total after their reload. Follower writes are already counted.
            let videos = videosUpdated + (issues.unit == .videos ? issues.saved : 0)
            throw StatSyncIssues(videos: videos, followers: followersUpdated, issues: issues.errors)
        } catch {
            guard videosUpdated > 0 || followersUpdated > 0 else { throw error }
            throw StatSyncIssues(videos: videosUpdated, followers: followersUpdated, issues: [error.localizedDescription])
        }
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
            if Task.isCancelled {
                if saved == 0 { throw CancellationError() }
                errors.append(CancellationError().localizedDescription)
                break
            }
            do {
                let data = try await cliRunner(["resolve-youtube-owner", "--", id, handle.rawValue])
                saved += 1
                if let warning = try CatalogClient.publicationWarning(data) { errors.append(warning) }
            } catch { errors.append(error.localizedDescription) }
        }
        if saved > 0 { try await reloadAfterSave(saved, unit: .videos, issues: errors) }
        else if !errors.isEmpty { throw CatalogSaveIssues(saved: 0, errors: errors) }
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
        try Task.checkCancellation()
        let saved = try await CatalogClient.setFollowersBatch(platform: platform, counts: allCounts, runner: cliRunner)
        if saved > 0 { try await reloadAfterSave(saved, unit: .creators) }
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
        try await CatalogClient.saveNicheMetadata(query: query, platform: platform, session: session,
                                                  suggestions: suggestions, users: users, runner: cliRunner)
        let lists = (suggestions == nil ? 0 : 1) + (users == nil ? 0 : 1)
        try await reloadAfterSave(lists, unit: .metadata)
    }

    func markCreatorContacted(_ id: String, subject: String) async throws {
        try await CatalogClient.updateOutreach(.contacted(subject: subject), for: id, runner: cliRunner)
        do {
            try await Task { try await reload() }.value
        } catch {
            self.error = "Creator marked as contacted. Reload the library to see the update. " + error.localizedDescription
        }
    }

    func saveCreatorAccount(_ command: CreatorAccountCommand, onReloaded: @MainActor () -> Void = {}) async throws {
        if case .setTracking(let handle, _, _) = command, handle.isPlaceholder {
            throw CreatorTrackingEdit.UnresolvedHandle()
        }
        try await performCatalogChange(command.arguments, onReloaded: onReloaded)
    }

    func batchDeconstruction(in scope: SessionDataScope,
                             download: @escaping @MainActor (Video) async throws -> MediaDownloadReceipt) -> BatchDeconstructionDependencies {
        BatchDeconstructionDependencies(
            downloadVideo: download,
            latestVideo: { key in self.library.video(key, in: scope) },
            deconstruct: { try await CreativeDeconstructor.deconstruct(video: $0) },
            reconcileLesson: { try await self.reconcileLesson(for: $0) },
            tagVideo: { video, analysis in
                try await self.tagVideo(video, brand: nil, format: nil, hook: nil, cta: nil,
                                        deconstruction: analysis)
            }
        )
    }

    @discardableResult
    func tagVideo(
        _ video: Video,
        brand: String?,
        format: String?,
        hook: String?,
        cta: String?,
        deconstruction: CreativeDeconstruction?
    ) async throws -> CreativeTagReceipt {
        try await CatalogClient.tagVideo(video, brand: brand, format: format, hook: hook, cta: cta,
                                         deconstruction: deconstruction, runner: cliRunner)
        do {
            try await Task { try await reload() }.value
        } catch {
            return CreativeTagReceipt(warning: "Library refresh failed. " + error.localizedDescription)
        }
        if deconstruction != nil {
            do {
                _ = try publishSavedLesson(for: video.postKey, expectedMovie: video.moviePath)
            } catch {
                return CreativeTagReceipt(warning: error.localizedDescription)
            }
        }
        return CreativeTagReceipt()
    }

    func reconcileLesson(for post: PostKey) async throws {
        try await reload()
        guard try publishSavedLesson(for: post) else {
            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [NSLocalizedDescriptionKey: "The original lesson file is no longer available for this post."])
        }
    }

    private func publishSavedLesson(for post: PostKey, expectedMovie: String? = nil) throws -> Bool {
        guard let current = library.videos.first(where: { $0.postKey == post }), let saved = current.deconstruction else {
            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [NSLocalizedDescriptionKey: "No saved analysis is available for this post."])
        }
        guard current.analysisForCurrentMovie != nil, expectedMovie == nil || expectedMovie == current.moviePath else {
            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "The attachment changed. The lesson file was left untouched."])
        }
        do { return try CreativeDeconstructor.persistIntoLessonJSON(for: current, deconstruction: saved) }
        catch {
            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [NSLocalizedDescriptionKey:
                "Could not update lesson.json: " + error.localizedDescription])
        }
    }

    func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> Int {
        try await mutateAndReload {
            try await CatalogClient.saveComments(video: video, comments: comments, runner: cliRunner)
        }
    }

    func recordRawCheck(_ data: Data, onReloaded: @MainActor () -> Void = {}) async throws {
        let receipt = try await CatalogClient.recordRawCheck(data, runner: cliRunner)
        await reloadAfterCatalogWrite(warning: publicationWarning(receipt), onReloaded: onReloaded)
    }

    func addOpportunityKeyword(term: String, category: OpportunityCategory, phrase: String) async throws {
        try await CatalogClient.addOpportunityKeyword(term: term, category: category, phrase: phrase, runner: cliRunner)
        await reloadAfterCatalogWrite(onReloaded: {})
    }

    func removeOpportunityKeyword(term: String, category: OpportunityCategory, phrase: String) async throws {
        try await CatalogClient.removeOpportunityKeyword(term: term, category: category, phrase: phrase, runner: cliRunner)
        await reloadAfterCatalogWrite(onReloaded: {})
    }
}
