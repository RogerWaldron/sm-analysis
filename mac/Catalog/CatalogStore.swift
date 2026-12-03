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

struct BatchTopicRefresh: Sendable {
    let revision: String
    let baseURL: String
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
        didSet {
            topics = CatalogTopics(library: library)
            favoriteValues = Dictionary(library.videos.map { ($0.postKey, $0.favorite) }, uniquingKeysWith: { first, _ in first })
        }
    }
    private(set) var favoriteValues: [PostKey: Bool] = [:]
    private(set) var favoriteChanges: [PostKey: FavoriteChange] = [:]
    private(set) var topics = CatalogTopics(library: Library())
    private var foregroundActivity: CatalogLoadState?
    private var quietRefresh: (id: UUID, label: String)?
    var loadState: CatalogLoadState {
        if let foregroundActivity { return foregroundActivity }
        if let quietRefresh { return .backgroundRefreshing(quietRefresh.label) }
        return publishedRevision > 0 ? .ready : .uninitialized
    }
    var error: String?
    var localFirecrawlOnline: Bool? = nil
    private(set) var lastBatchRefresh: Date?

    @ObservationIgnored private let cliRunner: CLICommandRunner
    @ObservationIgnored private let httpLoader: HTTPDataLoader
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var healthTask: Task<Void, Never>?

    @ObservationIgnored private var topicWrites: [String: (id: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var reloadRevision = 0
    private var publishedRevision = 0

    private enum ExplorerImport {
        case available, saving, needsReload(after: Int, reason: String)
    }
    private var explorerImport: ExplorerImport = .available
    var explorerImportBlock: String? {
        switch explorerImport {
        case .available: nil
        case .saving: "An earlier Explorer import is still finishing."
        case .needsReload(_, let reason): "Use Reload before importing again. " + reason
        }
    }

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
        try await publishLibrary(revision: revision)
    }

    private func publishLibrary(revision: Int) async throws {
        let decoded = try await CatalogClient.fetchLibrary(runner: cliRunner)
        guard revision > publishedRevision else { return }
        publishedRevision = revision
        library = decoded
        for key in favoriteChanges.keys {
            favoriteChanges[key]?.published(revision: revision)
        }
        if case .needsReload(let previous, _) = explorerImport, revision > previous {
            explorerImport = .available
        }
    }

    @discardableResult
    func run(_ command: [String] = [], onReloaded: (@MainActor () -> Void)? = nil) -> Task<Void, Never>? {
        startCatalogTask { store in
            if command.isEmpty {
                try await store.reload()
                onReloaded?()
            } else {
                let warning = try await store.performCatalogChange(command) { onReloaded?() }
                store.reportCatalogWarning(warning)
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
        foregroundActivity = loadState.isLoaded ? .busy(nil) : .initialLoading
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.foregroundActivity = nil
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

    private func performCatalogChange(_ command: [String], onReloaded: @MainActor () -> Void = {}) async throws -> String? {
        let data = try await cliRunner(command)
        var warning: String?
        if let name = command.first, ["delete-topic", "link-account", "media-folder"].contains(name) {
            warning = publicationWarning(data)
        }
        return await catalogWriteWarning(warning: warning, onReloaded: onReloaded)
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

    private func reportCatalogWarning(_ warning: String?) {
        if let warning { error = "Catalog change saved. " + warning }
    }

    private func reloadAfterCatalogWrite(warning: String? = nil, onReloaded: @MainActor () -> Void) async {
        let detail = await catalogWriteWarning(warning: warning, onReloaded: onReloaded)
        reportCatalogWarning(detail)
    }

    private func catalogWriteWarning(warning: String?, onReloaded: @MainActor () -> Void) async -> String? {
        var issues = [warning].compactMap { $0 }
        do {
            try await Task { try await reload() }.value
            onReloaded()
        } catch {
            issues.append("Could not reload the catalog. " + error.localizedDescription)
        }
        return issues.isEmpty ? nil : issues.joined(separator: "\n")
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
        foregroundActivity = .busy("Reading playlist metadata…")
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.foregroundActivity = nil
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
        foregroundActivity = .busy("Starting downloads…")
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.activeTask = nil
                self.foregroundActivity = nil
            }
            var issues = [String]()
            var attempted = 0
            var saved = 0
            for video in posts {
                if Task.isCancelled { break }
                attempted += 1
                self.foregroundActivity = .busy("Downloading \(attempted) of \(posts.count) · \(video.name)")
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

    private func batchSession(platform: Platform, term: String? = nil, creatorID: String? = nil,
                              creatorTopics: [String] = []) throws -> ResolvedResearchSession {
        let resolved = ResearchSessionStore.resolveSession(forPlatform: platform, term: term, creatorID: creatorID,
            creatorTopics: creatorTopics, defaults: defaults, now: now())
        if case let .needsSignIn(profile, _) = resolved {
            throw FirecrawlError.apiError("Sign in to \(profile.name) to refresh \(platform.displayName).")
        }
        return resolved
    }

    func batchRefreshDependencies(snapshot: Library, baseURL: String) -> BatchRefreshDependencies {
        let revisions = snapshot.batchTopicRevisions
        let clock = now
        let loader = httpLoader
        func target(for term: String) throws -> BatchTopicRefresh {
            guard let value = revisions[AnalyticsCore.normalizedTerm(term)], !value.isEmpty else {
                throw FirecrawlError.apiError("Missing refresh revision for \(term). Reload the catalog and retry.")
            }
            return BatchTopicRefresh(revision: value, baseURL: baseURL)
        }
        return BatchRefreshDependencies(
            scrapeTikTok: { term, baseURL, resolved in
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: resolved.authHeader,
                    observedAt: clock(),
                    httpLoader: loader
                )
                await MainActor.run { outcome.sessionHealth.apply(to: resolved, defaults: self.defaults) }
                return try BatchTopicCollection(tikTok: outcome)
            },
            scrapeYouTube: { term, baseURL, resolved in
                let observedAt = clock()
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: resolved.authHeader,
                    now: observedAt,
                    httpLoader: loader
                )
                return BatchTopicCollection(posts: posts, observedAt: observedAt)
            },
            importPosts: { collection, term, source, session in
                try await self.importNichePosts(collection.posts, topic: term, source: source, session: session,
                                                observedAt: collection.observedAt, batch: target(for: term))
            },
            syncWindow: { scrape, term, window, source, session in
                try await self.syncWindowPosts(scrape, topic: term, window: window, source: source, session: session, batch: target(for: term))
            },
            scrapeWindow: { term, window, baseURL, skipIDs, resolved in
                switch window {
                case .tiktok:
                    let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                        topic: term,
                        targetCount: RankingWindow.trackedLimit,
                        includeRelated: false,
                        localBaseURL: baseURL,
                        authHeader: resolved.authHeader,
                        skipEnrichmentIDs: skipIDs,
                        observedAt: clock(),
                        httpLoader: loader
                    )
                    await MainActor.run { outcome.sessionHealth.apply(to: resolved, defaults: self.defaults) }
                    return try outcome.windowScrape
                case .youtubeShorts, .youtubeLong:
                    return try await YouTubeLocalScraper.scrapeWindowVideos(
                        topic: term,
                        window: window,
                        targetCount: RankingWindow.trackedLimit,
                        localBaseURL: baseURL,
                        authHeader: resolved.authHeader,
                        skipEnrichmentIDs: skipIDs,
                        now: clock(),
                        httpLoader: loader
                    )
                }
            },
            fetchFollowers: { platform, handles in
                try await self.fetchAndSaveFollowers(platform: platform, handles: handles, localBaseURL: baseURL)
            },
            latestLibrary: { self.library },
            recordRefreshNow: self.recordBatchRefresh,
            resolveSession: { platform, term in
                _ = try target(for: term)
                return try self.batchSession(platform: platform, term: term)
            }
        )
    }

    func runQuietBackgroundRefresh(baseURL: String) async {
        let terms = keptNiches.map { term in
            (term, library.savedTopicRevisions[AnalyticsCore.normalizedTerm(term)])
        }
        guard !Task.isCancelled, !terms.isEmpty, !loadState.isBusy else { return }
        let id = UUID()
        quietRefresh = (id, "Auto-refreshing \(terms.count) kept niche(s)…")
        func isCurrent() -> Bool { quietRefresh?.id == id && !Task.isCancelled }
        defer {
            if quietRefresh?.id == id { quietRefresh = nil }
        }
        var failures: [String] = []
        for (term, revision) in terms {
            guard isCurrent() else { return }
            guard let revision, !revision.isEmpty else {
                failures.append("Missing saved topic revision for \(term). Reload the catalog and retry.")
                continue
            }
            let batch = BatchTopicRefresh(revision: revision, baseURL: baseURL)
            do {
                let ttResolved = try batchSession(platform: .tiktok, term: term)
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ttResolved.authHeader,
                    observedAt: now(),
                    httpLoader: httpLoader
                )
                guard isCurrent() else { return }
                outcome.sessionHealth.apply(to: ttResolved, defaults: defaults)
                let collection = try BatchTopicCollection(tikTok: outcome)
                _ = try await collection.save(for: .tiktok) {
                    try await importNichePosts(collection.posts, topic: term, source: "Auto refresh TikTok",
                        session: ttResolved.context, observedAt: collection.observedAt, skipDroppedFavorites: true, batch: batch)
                }
            } catch {
                failures.append("TikTok (\(term)): \(error.localizedDescription)")
            }
            guard isCurrent() else { return }
            do {
                let ytResolved = try batchSession(platform: .youtube, term: term)
                let observedAt = now()
                let ytPosts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: ytResolved.authHeader,
                    now: observedAt,
                    httpLoader: httpLoader
                )
                guard isCurrent() else { return }
                _ = try await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", session: ytResolved.context, observedAt: observedAt, skipDroppedFavorites: true, batch: batch)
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

    private func attributingOwners(_ posts: [NichePost]) -> [NichePost] {
        let owners = Dictionary(library.videos.map { ($0.postKey, $0.handle) }, uniquingKeysWith: { _, latest in latest })
        return posts.map { post in
            guard post.handle.isPlaceholder, let owner = owners[post.postKey], !owner.isPlaceholder else { return post }
            return post.updating(handle: owner)
        }
    }

    // The window outlives Explorer visits. A lost reply requires a fresh read even if the
    // originating task was cancelled. An older in-flight read cannot discharge that obligation.
    func importExplorerSelection(_ posts: [NichePost], topic: String, source: String, session: SessionContext) async throws -> Int {
        struct Blocked: LocalizedError {
            let reason: String
            var errorDescription: String? { reason }
        }
        try Task.checkCancellation()
        if let reason = explorerImportBlock { throw Blocked(reason: reason) }
        explorerImport = .saving
        let attributed = attributingOwners(posts)
        let report: BatchRecordReport
        do {
            report = try await CatalogClient.recordChecks(posts: attributed, topic: topic, source: source,
                                                        session: session, now: now(), runner: cliRunner)
        } catch {
            explorerImport = .needsReload(after: reloadRevision, reason: "The import for “\(topic)” could not be confirmed.")
            do { try await Task { try await reload() }.value }
            catch let readError {
                throw Blocked(reason: error.localizedDescription + " Library reload: " + readError.localizedDescription)
            }
            throw error
        }
        defer { explorerImport = .available }
        try await Task { try await reloadAfterSave(report.saved, unit: .videos, issues: report.issues, preserveZero: true) }.value
        if report.saved > 0 && !Task.isCancelled {
            await backfillMissingFollowers(for: attributed, session: session, baseURL: nil)
        }
        return report.saved
    }

    func importNichePosts(_ posts: [NichePost], topic: String, source: String, session: SessionContext, observedAt: Date? = nil, skipDroppedFavorites: Bool = false, batch: BatchTopicRefresh? = nil) async throws -> Int {
        let attributedPosts = attributingOwners(posts)
        let report = try await CatalogClient.recordChecks(
            posts: attributedPosts,
            topic: topic,
            source: source,
            session: session,
            now: observedAt ?? now(),
            skipDroppedFavorites: skipDroppedFavorites,
            topicRevision: batch?.revision,
            runner: cliRunner
        )
        if batch != nil && posts.isEmpty && report.issues.isEmpty { return report.saved }
        try await reloadAfterSave(report.saved, unit: .videos, issues: report.issues)

        // Automatically backfill missing follower/subscriber counts for newly scraped creators
        // so Views ÷ Followers (V÷FOL) populates immediately without requiring a separate manual click.
        if report.saved > 0 && !Task.isCancelled { await backfillMissingFollowers(for: attributedPosts, session: session, baseURL: batch?.baseURL) }
        return report.saved
    }

    private func reloadAfterSave(_ saved: Int, unit: CatalogSaveIssues.Unit, issues: [String] = [], preserveZero: Bool = false) async throws {
        do {
            try await reload()
        } catch {
            guard preserveZero || saved > 0 || !issues.isEmpty else { throw error }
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
        allowPruning: Bool = true,
        batch: BatchTopicRefresh? = nil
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
            topicRevision: batch?.revision,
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
            await backfillMissingFollowers(for: Array(scrape.posts.prefix(RankingWindow.visibleLimit)), session: session, baseURL: batch?.baseURL)
        }
        return report
    }

    func favoriteStar(_ key: PostKey) -> FavoriteStar {
        let current = favoriteValues[key]
        let change = favoriteChanges[key]
        let value = if let change { change.displayedValue(current: current) } else { current }
        return FavoriteStar(key: key, value: value, canToggle: current != nil && (change?.allowsChange ?? true),
                            changeID: change?.id, libraryRevision: publishedRevision)
    }

    @discardableResult
    func toggleFavorite(_ star: FavoriteStar, context: DashboardScope? = nil) -> Task<Void, Never>? {
        let key = star.key
        guard star == favoriteStar(key), star.canToggle, let value = star.value else { return nil }
        let change = FavoriteChange(id: UUID(), key: key, target: !value, context: context)
        favoriteChanges[key] = change
        return Task {
            guard favoriteChanges[key] == change else { return }
            guard !Task.isCancelled else {
                favoriteChanges[key]?.cancelBeforeDispatch()
                return
            }
            let outcome: FavoriteChange.Outcome
            do {
                switch try await CatalogClient.setFavorite(post: key, favorite: change.target, runner: cliRunner) {
                case .saved: outcome = .saved
                case .missing: outcome = .rejected("Post was missing when saving.")
                }
            } catch {
                outcome = .uncertain(error.localizedDescription)
            }
            guard favoriteChanges[key] == change else { return }
            let readID = UUID()
            favoriteChanges[key]?.received(outcome, after: reloadRevision, readID: readID)
            // A cancelled waiter can still have committed. Give reconciliation its own task.
            await readFavorite(key, readID: readID).value
        }
    }

    @discardableResult
    func retryFavoriteRead(_ change: FavoriteChange) -> Task<Void, Never>? {
        guard favoriteChanges[change.key] == change, change.needsReload else { return nil }
        let id = UUID()
        favoriteChanges[change.key]?.retry(id: id)
        return readFavorite(change.key, readID: id)
    }

    private func readFavorite(_ key: PostKey, readID: UUID) -> Task<Void, Never> {
        Task {
            guard case .reading(let read) = favoriteChanges[key]?.phase, read.id == readID else { return }
            // Recovery is read-only, including when legacy topic migration is pending.
            reloadRevision += 1
            do { try await publishLibrary(revision: reloadRevision) }
            catch { favoriteChanges[key]?.failed(readID: readID, reason: error.localizedDescription) }
        }
    }

    func dismissFavorite(_ change: FavoriteChange) {
        guard change.allowsChange, favoriteChanges[change.key] == change else { return }
        favoriteChanges[change.key] = nil
    }

    private func backfillMissingFollowers(for posts: [NichePost], session: SessionContext, baseURL: String?) async {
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
                _ = try? await fetchAndSaveFollowers(platform: platform, handles: Array(missingHandles), localBaseURL: baseURL)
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
        let details = await YouTubeLocalScraper.enrichVideoDetails(for: ytVideos.map(\.postId), observedAt: observedAt, httpLoader: httpLoader)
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

    func fetchAndSaveFollowers(platform: Platform, handles: [CreatorHandle], localBaseURL: String? = nil) async throws -> Int {
        let baseURL = localBaseURL ?? FirecrawlKeyStore.loadLocalURL(defaults: defaults)
        var issues: [String] = []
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
                let resolved: ResolvedResearchSession
                do {
                    resolved = try batchSession(platform: .tiktok, creatorID: creator?.id, creatorTopics: creatorTopics)
                } catch {
                    issues.append("@\(handle): \(error.localizedDescription)")
                    continue
                }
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
        if saved > 0 { try await reloadAfterSave(saved, unit: .creators, issues: issues) }
        else if !issues.isEmpty { throw CatalogSaveIssues(saved: 0, errors: issues, unit: .creators) }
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
        let warning = try await saveCreatorAccountReportingWarning(command, onReloaded: onReloaded)
        reportCatalogWarning(warning)
    }

    // A dashboard owns its receipt, including any warning from the post-write read.
    func saveCreatorAccountReportingWarning(_ command: CreatorAccountCommand, onReloaded: @MainActor () -> Void = {}) async throws -> String? {
        if case .setTracking(let handle, _, _) = command, handle.isPlaceholder {
            throw CreatorTrackingEdit.UnresolvedHandle()
        }
        return try await performCatalogChange(command.arguments, onReloaded: onReloaded)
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

    func saveVideoComments(_ video: Video, comments: [ScrapedCommentItem]) async throws -> CommentSaveReceipt {
        let saved = try await CatalogClient.saveComments(video: video, comments: comments, runner: cliRunner)
        do {
            try await Task { try await reload() }.value
            guard let current = library.videos.first(where: { $0.postKey == video.postKey }) else {
                return .init(saved: saved, refresh: .unavailable("The post is no longer in the catalog."))
            }
            return .init(saved: saved, refresh: .available(current.usableComments.map(\.text)))
        } catch {
            return .init(saved: saved, refresh: .unavailable("Could not reload the catalog. " + error.localizedDescription))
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
