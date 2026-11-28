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
            do {
                let ttPosts = try await FirecrawlLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    httpLoader: httpLoader
                )
                if !ttPosts.isEmpty {
                    _ = try await importNichePosts(ttPosts, topic: term, source: "Auto refresh TikTok", session: .anonymous)
                }
            } catch {
                failures.append("TikTok (\(term)): \(error.localizedDescription)")
            }
            if Task.isCancelled { break }
            do {
                let ytPosts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    httpLoader: httpLoader
                )
                if !ytPosts.isEmpty {
                    _ = try await importNichePosts(ytPosts, topic: term, source: "Auto refresh YouTube", session: .anonymous)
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
        try await mutateAndReload {
            try await CatalogClient.recordChecks(
                posts: posts,
                topic: topic,
                source: source,
                session: session,
                now: now(),
                runner: cliRunner
            ).saved
        }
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
        let counts = await YouTubeLocalScraper.fetchCreatorFollowers(
            platform: platform,
            handles: handles,
            localBaseURL: FirecrawlKeyStore.loadLocalURL(defaults: defaults),
            httpLoader: httpLoader
        )
        let saved = try await CatalogClient.setFollowersBatch(platform: platform, counts: counts, runner: cliRunner)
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
