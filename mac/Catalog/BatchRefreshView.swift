import SwiftUI

enum BatchRefreshScope: String, CaseIterable, Identifiable {
    case keptNiches = "Kept Niches"
    case allActive = "All Active Terms"

    var id: String { rawValue }
}

struct BatchRefreshLogItem: Identifiable {
    let id = UUID()
    let label: String
    let detail: String
    let succeeded: Bool
}

struct MomentumDeltaItem: Identifiable {
    let id: PostKey
    let handle: CreatorHandle
    let title: String
    let change: ViewCountChange

    static func gains(before: [PostKey: Int], after: [Video]) -> [Self] {
        after.compactMap { video -> Self? in
            guard let change = ViewCountChange(from: before[video.postKey], to: video.views), change.views > 0 else { return nil }
            return Self(id: video.postKey, handle: video.handle, title: video.name, change: change)
        }.sorted { lhs, rhs in
            if lhs.change.views != rhs.change.views { return lhs.change.views > rhs.change.views }
            return (lhs.id.platform.rawValue, lhs.id.postId) < (rhs.id.platform.rawValue, rhs.id.postId)
        }
    }
}

enum AutoRefreshSchedule: Int, CaseIterable, Identifiable {
    case off = 0
    case daily = 1
    case everyThreeDays = 3
    case weekly = 7

    var id: Int { rawValue }
    var label: String {
        switch self {
        case .off: "Off"
        case .daily: "Daily"
        case .everyThreeDays: "Every 3d"
        case .weekly: "Weekly"
        }
    }
}

enum BatchRefreshStore {
    private static let lastRefreshKey = "SMAnalysis.lastBatchRefreshAt"
    private static let scheduleDaysKey = "SMAnalysis.autoRefreshDays"

    static func lastRefreshDate(defaults: UserDefaults) -> Date? {
        guard let seconds = number(forKey: lastRefreshKey, defaults: defaults) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func recordRefreshNow(now: Date = Date(), defaults: UserDefaults = .standard) {
        guard now.timeIntervalSince1970.isFinite else { return }
        defaults.set(now.timeIntervalSince1970, forKey: lastRefreshKey)
    }

    private static func number(forKey key: String, defaults: UserDefaults) -> Double? {
        let stored = defaults.object(forKey: key)
        let value: Double?
        if let number = stored as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            value = number.doubleValue
        } else {
            value = (stored as? String).flatMap(Double.init)
        }
        return value.flatMap { $0.isFinite ? $0 : nil }
    }

    static var schedule: AutoRefreshSchedule {
        get { loadSchedule(defaults: .standard) }
        set { saveSchedule(newValue, defaults: .standard) }
    }

    static func loadSchedule(defaults: UserDefaults = .standard) -> AutoRefreshSchedule {
        guard let value = number(forKey: scheduleDaysKey, defaults: defaults),
              let days = Int(exactly: value) else { return .off }
        return AutoRefreshSchedule(rawValue: days) ?? .off
    }

    static func saveSchedule(_ schedule: AutoRefreshSchedule, defaults: UserDefaults = .standard) {
        defaults.set(schedule.rawValue, forKey: scheduleDaysKey)
    }

    static var isDueForBackgroundRefresh: Bool {
        isDueForBackgroundRefresh(now: Date(), defaults: .standard)
    }

    static func isDueForBackgroundRefresh(now: Date, defaults: UserDefaults = .standard) -> Bool {
        let interval = loadSchedule(defaults: defaults).rawValue
        guard interval > 0, now.timeIntervalSince1970.isFinite else { return false }
        guard let last = lastRefreshDate(defaults: defaults) else { return true }
        return now.timeIntervalSince(last) >= Double(interval) * 86_400.0
    }
}

enum BatchRefreshState {
    case idle
    case running(
        step: Int,
        total: Int,
        label: String,
        cancelling: Bool,
        logs: [BatchRefreshLogItem]
    )
    case finished(
        completed: Int,
        total: Int,
        summary: String,
        cancelled: Bool,
        logs: [BatchRefreshLogItem],
        deltas: [MomentumDeltaItem]
    )

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }

    var isCancelling: Bool {
        if case .running(_, _, _, let cancelling, _) = self { cancelling } else { false }
    }

    var logs: [BatchRefreshLogItem] {
        switch self {
        case .idle: []
        case .running(_, _, _, _, let logs): logs
        case .finished(_, _, _, _, let logs, _): logs
        }
    }

    var deltas: [MomentumDeltaItem] {
        switch self {
        case .finished(_, _, _, _, _, let deltas): deltas
        case .idle, .running: []
        }
    }

    mutating func start(total: Int) {
        self = .running(
            step: 0,
            total: total,
            label: "Starting refresh…",
            cancelling: false,
            logs: []
        )
    }

    mutating func setStepLabel(_ newLabel: String) {
        guard case .running(let step, let total, _, let cancelling, let logs) = self else { return }
        self = .running(step: step, total: total, label: newLabel, cancelling: cancelling, logs: logs)
    }

    mutating func recordStep(_ item: BatchRefreshLogItem) {
        guard case .running(let step, let total, let label, let cancelling, var logs) = self else { return }
        logs.append(item)
        self = .running(step: step + 1, total: total, label: label, cancelling: cancelling, logs: logs)
    }

    mutating func requestCancel() {
        guard case .running(let step, let total, let label, _, let logs) = self else { return }
        self = .running(step: step, total: total, label: label, cancelling: true, logs: logs)
    }

    mutating func finish(summary: String, deltas: [MomentumDeltaItem]) {
        guard case .running(let step, let total, _, let cancelling, let logs) = self else { return }
        self = .finished(
            completed: step,
            total: total,
            summary: summary,
            cancelled: cancelling,
            logs: logs,
            deltas: deltas
        )
    }
}

struct BatchRefreshPlan: Sendable {
    let terms: [String]
    let includeTikTok: Bool
    let includeYouTube: Bool
    let followerGroups: [(platform: Platform, handles: [CreatorHandle])]
    let eligibleCreatorCount: Int
    let localBaseURL: String

    init(terms: [String], includeTikTok: Bool, includeYouTube: Bool, includeTrackedCreators: Bool,
         trackedCreators: [Creator], localBaseURL: String) {
        self.terms = terms
        self.includeTikTok = includeTikTok
        self.includeYouTube = includeYouTube
        self.localBaseURL = localBaseURL
        let accounts = trackedCreators.map { $0.accounts.filter { $0.handle.canFetchFollowerCount } }
        eligibleCreatorCount = accounts.count(where: { !$0.isEmpty })
        followerGroups = includeTrackedCreators ? Platform.allCases.compactMap { platform in
            let handles = accounts.joined().filter { $0.platform == platform }.map(\.handle).uniqued()
            return handles.isEmpty ? nil : (platform, handles)
        } : []
    }

    var plannedStepsCount: Int {
        let perTopic = (includeTikTok ? 1 : 0) + (includeYouTube ? 1 : 0)
        return terms.count * perTopic + followerGroups.count
    }
}

struct BatchTopicCollection: Sendable {
    let posts: [NichePost]
    let succeeded: Bool

    init(posts: [NichePost], succeeded: Bool = true) {
        self.posts = posts
        self.succeeded = succeeded
    }

    init(tikTok outcome: FirecrawlLocalScraper.TikTokScrapeOutcome) throws {
        try outcome.requireSessionForResults()
        self.init(posts: outcome.posts, succeeded: outcome.collectionSucceeded)
    }
}

struct BatchRefreshDependencies {
    typealias TopicScraper = @Sendable (String, String, ResolvedResearchSession) async throws -> BatchTopicCollection
    var scrapeTikTok: TopicScraper
    var scrapeYouTube: TopicScraper
    var importPosts: @MainActor ([NichePost], String, String, SessionContext) async throws -> Int
    var syncWindow: (@MainActor (RankingWindowScrape, String, RankingWindow, String, SessionContext) async throws -> SyncWindowReport)? = nil
    var scrapeWindow: (@Sendable (String, RankingWindow, String, Set<String>, ResolvedResearchSession) async throws -> RankingWindowScrape)? = nil
    var fetchFollowers: @MainActor (Platform, [CreatorHandle]) async throws -> Int
    var latestLibrary: @MainActor () -> Library
    var recordRefreshNow: @MainActor () -> Void
    var resolveSession: @MainActor (Platform, String) -> ResolvedResearchSession = { _, _ in .anonymous }

    static func live(
        onImportPosts: @escaping @MainActor ([NichePost], String, String, SessionContext) async throws -> Int,
        onSyncWindow: (@MainActor (RankingWindowScrape, String, RankingWindow, String, SessionContext) async throws -> SyncWindowReport)? = nil,
        onFetchFollowers: @escaping @MainActor (Platform, [CreatorHandle]) async throws -> Int,
        latestLibrary: @escaping @MainActor () -> Library,
        recordRefreshNow: @escaping @MainActor () -> Void
    ) -> BatchRefreshDependencies {
        BatchRefreshDependencies(
            scrapeTikTok: { term, baseURL, resolved in
                let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: resolved.authHeader
                )
                await MainActor.run { outcome.sessionHealth.apply(to: resolved) }
                return try BatchTopicCollection(tikTok: outcome)
            },
            scrapeYouTube: { term, baseURL, resolved in
                let posts = try await YouTubeLocalScraper.scrapeTopicVideos(
                    topic: term,
                    localBaseURL: baseURL,
                    authHeader: resolved.authHeader
                )
                return BatchTopicCollection(posts: posts)
            },
            importPosts: onImportPosts,
            syncWindow: onSyncWindow,
            scrapeWindow: { term, window, baseURL, skipIDs, resolved in
                switch window {
                case .tiktok:
                    let outcome = try await FirecrawlLocalScraper.scrapeTopicVideosResult(
                        topic: term,
                        targetCount: RankingWindow.trackedLimit,
                        includeRelated: false,
                        localBaseURL: baseURL,
                        authHeader: resolved.authHeader,
                        skipEnrichmentIDs: skipIDs
                    )
                    await MainActor.run { outcome.sessionHealth.apply(to: resolved) }
                    return try outcome.windowScrape
                case .youtubeShorts, .youtubeLong:
                    return try await YouTubeLocalScraper.scrapeWindowVideos(
                        topic: term,
                        window: window,
                        targetCount: RankingWindow.trackedLimit,
                        localBaseURL: baseURL,
                        authHeader: resolved.authHeader,
                        skipEnrichmentIDs: skipIDs
                    )
                }
            },
            fetchFollowers: onFetchFollowers,
            latestLibrary: latestLibrary,
            recordRefreshNow: recordRefreshNow,
            resolveSession: { platform, term in
                ResearchSessionStore.resolveSession(forPlatform: platform, term: term)
            }
        )
    }
}

/// Testable `@MainActor` runner that owns the structured `Task` lifecycle and `BatchRefreshState` transitions.
@MainActor
@Observable
final class BatchRefreshRunner {
    private(set) var state: BatchRefreshState = .idle
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    private static func isCancellationError(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        return false
    }

    private enum StepOutcome {
        case succeeded(Int)
        case failed(saved: Int)
        case cancelled
    }

    private func runStep(
        label: String,
        activity: String,
        operation: () async throws -> (count: Int, detail: String)
    ) async -> StepOutcome {
        state.setStepLabel(activity)
        do {
            let result = try await operation()
            state.recordStep(BatchRefreshLogItem(label: label, detail: result.detail, succeeded: true))
            return .succeeded(result.count)
        } catch {
            let issues = error as? CatalogSaveIssues
            if Self.isCancellationError(error) || issues?.reloadCancelled == true || Task.isCancelled || state.isCancelling {
                state.requestCancel()
                if issues == nil { return .cancelled }
            }
            state.recordStep(BatchRefreshLogItem(label: label, detail: error.localizedDescription, succeeded: false))
            return .failed(saved: issues?.saved ?? 0)
        }
    }

    @discardableResult
    func start(
        plan: BatchRefreshPlan,
        librarySnapshot: Library,
        dependencies: BatchRefreshDependencies
    ) -> Task<Void, Never>? {
        guard !state.isRunning, plan.plannedStepsCount > 0 else { return nil }
        let beforeViews: [PostKey: Int] = Dictionary(
            librarySnapshot.videos.compactMap { v in v.views.map { (v.postKey, $0) } },
            uniquingKeysWith: { _, latest in latest }
        )

        state.start(total: plan.plannedStepsCount)

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.activeTask = nil }

            var totalVideosSaved = 0
            var totalCreatorsUpdated = 0
            var failedCount = 0

            let topicPlatforms: [(platform: Platform, enabled: Bool, activityPrefix: String, source: String, scrape: BatchRefreshDependencies.TopicScraper)] = [
                (.tiktok, plan.includeTikTok, "Scraping TikTok", "Batch refresh (TikTok)", dependencies.scrapeTikTok),
                (.youtube, plan.includeYouTube, "Scraping YouTube Shorts & Long-Form", "Batch refresh (YouTube)", dependencies.scrapeYouTube),
            ]

            outerLoop: for term in plan.terms {
                for spec in topicPlatforms where spec.enabled {
                    if Task.isCancelled || self.state.isCancelling { break outerLoop }
                    if let syncWindow = dependencies.syncWindow, let scrapeWindow = dependencies.scrapeWindow {
                        let windows: [RankingWindow] = spec.platform == .tiktok ? [.tiktok] : [.youtubeLong, .youtubeShorts]
                        let outcome = await self.runStep(
                            label: "\(spec.platform.displayName) · \(term)",
                            activity: "\(spec.activityPrefix) (Top 100) for \"\(term)\"…"
                        ) {
                            var savedInStep = 0
                            var top50Total = 0
                            var prunedTotal = 0
                            var errors: [String] = []
                            var receipts: [String] = []
                            for win in windows {
                                do {
                                    try Task.checkCancellation()
                                    let resolved = dependencies.resolveSession(spec.platform, term)
                                    let frozen = dependencies.latestLibrary().frozenFavoritePostIDs(forTerm: term, window: win, scope: SessionDataScope(session: resolved.context))
                                    let posts = try await scrapeWindow(term, win, plan.localBaseURL, frozen, resolved)
                                    try Task.checkCancellation()
                                    if !posts.collectionSucceeded {
                                        errors.append("\(win.shortLabel): ranking collection was incomplete.")
                                    }
                                    let report = try await syncWindow(posts, term, win, "\(spec.source) [\(win.shortLabel)]", resolved.context)
                                    savedInStep += report.saved
                                    top50Total += report.top50Count
                                    prunedTotal += report.prunedCount
                                    receipts.append("\(win.shortLabel): \(report.saved) saved, \(report.prunedCount) pruned")
                                    errors += report.issues.map { "\(win.shortLabel): \($0)" }
                                    if report.reloadCancelled { throw CancellationError() }
                                } catch {
                                    if Self.isCancellationError(error) || Task.isCancelled {
                                        guard !receipts.isEmpty || !errors.isEmpty else { throw CancellationError() }
                                        throw CatalogSaveIssues(saved: savedInStep,
                                            errors: receipts + errors + ["Stopped during \(win.shortLabel)."], reloadCancelled: true)
                                    }
                                    errors.append("\(win.shortLabel): \(error.localizedDescription)")
                                }
                            }
                            if !errors.isEmpty { throw CatalogSaveIssues(saved: savedInStep, errors: errors) }
                            return (savedInStep, "Top 50: \(top50Total) · Tracked: \(savedInStep) · Pruned: \(prunedTotal)")
                        }
                        switch outcome {
                        case .succeeded(let saved): totalVideosSaved += saved
                        case .failed(let saved):
                            totalVideosSaved += saved
                            failedCount += 1
                        case .cancelled: break outerLoop
                        }
                    } else {
                        let resolved = dependencies.resolveSession(spec.platform, term)
                        let outcome = await self.runStep(
                            label: "\(spec.platform.displayName) · \(term)",
                            activity: "\(spec.activityPrefix) for \"\(term)\"…"
                        ) {
                            let collection = try await spec.scrape(term, plan.localBaseURL, resolved)
                            try Task.checkCancellation()
                            if !collection.succeeded && collection.posts.isEmpty {
                                throw FirecrawlError.invalidResponse("Could not verify the \(spec.platform.displayName) collection.")
                            }
                            let saved = try await dependencies.importPosts(collection.posts, term, spec.source, resolved.context)
                            guard collection.succeeded else {
                                throw CatalogSaveIssues(saved: saved, errors: ["\(spec.platform.displayName) collection was incomplete."])
                            }
                            let withViews = collection.posts.count { $0.views != nil }
                            return (saved, "Saved \(saved) video(s) · collected \(withViews) with views")
                        }
                        switch outcome {
                        case .succeeded(let saved): totalVideosSaved += saved
                        case .failed(let saved):
                            totalVideosSaved += saved
                            failedCount += 1
                        case .cancelled: break outerLoop
                        }
                    }
                }
            }

            for (platform, handles) in plan.followerGroups {
                if Task.isCancelled || self.state.isCancelling { break }
                let unit = platform == .tiktok ? "follower" : "subscriber"
                let outcome = await self.runStep(
                    label: "Tracked \(platform.displayName) creators",
                    activity: "Refreshing \(unit) counts for \(handles.count) tracked \(platform.displayName) account(s)…"
                ) {
                    let updated = try await dependencies.fetchFollowers(platform, handles)
                    guard updated == handles.count else {
                        throw CatalogSaveIssues(saved: updated, errors: ["Updated \(updated) of \(handles.count) \(platform.displayName) accounts."], unit: .creators)
                    }
                    return (updated, "Updated \(unit) counts for \(updated) account(s)")
                }
                switch outcome {
                case .succeeded(let updated): totalCreatorsUpdated += updated
                case .failed(let saved):
                    totalCreatorsUpdated += saved
                    failedCount += 1
                case .cancelled: break
                }
            }

            let afterLibrary = dependencies.latestLibrary()
            let computedDeltas = MomentumDeltaItem.gains(before: beforeViews, after: afterLibrary.videos)

            let wasCancelled = Task.isCancelled || self.state.isCancelling
            if wasCancelled {
                self.state.requestCancel()
            }
            let statusPrefix: String
            if wasCancelled {
                statusPrefix = "Stopped early"
            } else if failedCount == 0 {
                dependencies.recordRefreshNow()
                statusPrefix = "Refresh complete"
            } else if totalVideosSaved == 0 && totalCreatorsUpdated == 0 && failedCount == self.state.logs.count {
                statusPrefix = "Refresh failed"
            } else {
                statusPrefix = "Partial refresh"
            }
            let creatorNote = totalCreatorsUpdated > 0 ? ", \(totalCreatorsUpdated) account(s) updated" : ""
            let failNote = failedCount > 0 ? " (\(failedCount) warning\(failedCount == 1 ? "" : "s"))" : ""
            let summary = "\(statusPrefix): \(totalVideosSaved) video snapshot(s) saved\(creatorNote)\(failNote)."
            self.state.finish(summary: summary, deltas: computedDeltas)
        }
        activeTask = task
        return task
    }

    func cancel() {
        state.requestCancel()
        activeTask?.cancel()
    }
}

struct BatchRefreshSheet: View {
    let keptNiches: [String]
    let allActiveTerms: [String]
    let trackedCreators: [Creator]
    let librarySnapshot: Library
    let lastRefresh: Date?
    let recordRefreshNow: @MainActor () -> Void
    let onImportPosts: @MainActor ([NichePost], String, String, SessionContext) async throws -> Int
    var onSyncWindow: (@MainActor (RankingWindowScrape, String, RankingWindow, String, SessionContext) async throws -> SyncWindowReport)? = nil
    let onFetchFollowers: @MainActor (Platform, [CreatorHandle]) async throws -> Int
    let latestLibrary: @MainActor () -> Library

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var scope: BatchRefreshScope = .keptNiches
    @State private var includeTikTok = true
    @State private var includeYouTube = true
    @State private var includeTrackedCreators = true
    @State private var runner = BatchRefreshRunner()
    @State private var autoSchedule: AutoRefreshSchedule = BatchRefreshStore.schedule

    private var state: BatchRefreshState { runner.state }

    private var targetTerms: [String] {
        switch scope {
        case .keptNiches: return keptNiches
        case .allActive: return allActiveTerms
        }
    }

    private var currentPlan: BatchRefreshPlan {
        BatchRefreshPlan(
            terms: targetTerms,
            includeTikTok: includeTikTok,
            includeYouTube: includeYouTube,
            includeTrackedCreators: includeTrackedCreators,
            trackedCreators: trackedCreators,
            localBaseURL: FirecrawlKeyStore.loadLocalURL()
        )
    }

    var body: some View {
        let plan = currentPlan
        let plannedStepsCount = plan.plannedStepsCount
        VStack(alignment: .leading, spacing: 0) {
            // Pinned Header (never clipped when results/logs grow)
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("MOMENTUM TRACKING")
                    Text("Batch Refresh")
                        .font(.system(size: 22, weight: .bold))
                        .tracking(-0.4)
                        .foregroundStyle(SwissColor.ink)
                    if let lastRefresh {
                        Text("Last refresh: \(lastRefresh.formatted(date: .abbreviated, time: .shortened))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(state.isRunning)
            }
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 14)

            SwissHairline(strong: true)
                .padding(.horizontal, 24)

            // Scrollable Body (controls + live progress + accelerating videos + run log)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 10) {
                            SwissKicker("Scope")
                            Button("Kept Niches (\(keptNiches.count))") { scope = .keptNiches }
                                .buttonStyle(SwissOutlineButtonStyle(active: scope == .keptNiches, compact: true))
                                .disabled(state.isRunning)
                            Button("All Active (\(allActiveTerms.count))") { scope = .allActive }
                                .buttonStyle(SwissOutlineButtonStyle(active: scope == .allActive, compact: true))
                                .disabled(state.isRunning)
                            Spacer()
                        }

                        HStack(spacing: 18) {
                            Toggle("TikTok videos", isOn: $includeTikTok).disabled(state.isRunning)
                            Toggle("YouTube Shorts + Long-Form", isOn: $includeYouTube).disabled(state.isRunning)
                            Toggle("Tracked creators (\(plan.eligibleCreatorCount))", isOn: $includeTrackedCreators)
                                .disabled(state.isRunning || plan.eligibleCreatorCount == 0)
                            Spacer(minLength: 0)
                        }
                        .toggleStyle(.checkbox)
                        .font(SwissFont.body)

                        HStack(spacing: 8) {
                            SwissKicker("Auto-Refresh")
                            ForEach(AutoRefreshSchedule.allCases) { option in
                                Button(option.label) {
                                    autoSchedule = option
                                    BatchRefreshStore.schedule = option
                                }
                                .buttonStyle(SwissOutlineButtonStyle(active: autoSchedule == option, compact: true))
                                .disabled(state.isRunning)
                            }
                            Spacer()
                        }
                    }

                    Group {
                        switch state {
                        case .idle:
                            EmptyView()
                        case .running(let step, let total, let label, let cancelling, _):
                            VStack(alignment: .leading, spacing: 8) {
                                SwissHairline()
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.mini)
                                    Text(cancelling ? "Stopping… \(label)" : label)
                                        .font(SwissFont.micro)
                                        .foregroundStyle(SwissColor.ink)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(step)/\(max(1, total))")
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .contentTransition(reduceMotion ? .identity : .numericText())
                                }
                                .padding(.top, 4)
                                ProgressView(value: Double(step), total: Double(max(1, total)))
                                    .tint(SwissColor.accent)
                                    .animation(reduceMotion ? nil : SwissMotion.state, value: step)
                            }
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                        case .finished(let completed, let total, let summary, let cancelled, let logs, _):
                            let tint = cancelled || logs.contains(where: { !$0.succeeded }) ? SwissColor.caution : SwissColor.positive
                            VStack(alignment: .leading, spacing: 8) {
                                SwissHairline()
                                HStack(spacing: 8) {
                                    Rectangle()
                                        .fill(tint)
                                        .frame(width: 6, height: 6)
                                    Text(summary)
                                        .font(SwissFont.microStrong)
                                        .foregroundStyle(SwissColor.ink)
                                    Spacer()
                                    Text("\(completed)/\(max(1, total))")
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                }
                                .padding(.top, 4)
                                ProgressView(value: Double(completed), total: Double(max(1, total)))
                                    .tint(tint)
                            }
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                        }
                    }
                    .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: state.isRunning)

                    if !state.deltas.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SwissHairline()
                            SwissKicker("Accelerating Videos", color: SwissColor.positive)
                                .padding(.top, 4)
                            ForEach(state.deltas.prefix(5)) { item in
                                HStack(spacing: 10) {
                                    Text("@\(item.handle)")
                                        .font(SwissFont.microStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .frame(width: 112, alignment: .leading)
                                        .lineLimit(1)
                                    Text(item.title)
                                        .font(SwissFont.micro)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .lineLimit(1)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    Text(SwissNumber.changeLabel(item.change))
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.positive)
                                        .fixedSize()
                                }
                                .padding(.vertical, 3)
                                .swissRowHover(bleed: 6)
                            }
                        }
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }

                    if !state.logs.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            SwissHairline()
                            SwissKicker("Activity Log")
                                .padding(.top, 4)
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(state.logs) { item in
                                    HStack(alignment: .top, spacing: 8) {
                                        Rectangle()
                                            .fill(item.succeeded ? SwissColor.positive : SwissColor.accent)
                                            .frame(width: 5, height: 5)
                                            .padding(.top, 5)
                                        Text(item.label)
                                            .font(SwissFont.microStrong)
                                            .foregroundStyle(SwissColor.ink)
                                            .fixedSize(horizontal: true, vertical: false)
                                        Text(item.detail)
                                            .font(SwissFont.micro)
                                            .foregroundStyle(SwissColor.inkSecondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            SwissHairline()
                .padding(.horizontal, 24)

            // Pinned Footer (always visible, never clipped)
            HStack {
                Text(plannedStepsCount == 0
                    ? "Select at least one niche or platform."
                    : "\(plannedStepsCount) step(s) queued · \(plan.localBaseURL)")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.inkSecondary)
                    .lineLimit(1)
                Spacer()
                if state.isRunning {
                    Button(state.isCancelling ? "Stopping…" : "Stop") { runner.cancel() }
                        .buttonStyle(SwissOutlineButtonStyle(destructive: true))
                        .disabled(state.isCancelling)
                } else {
                    Button("Start Refresh") { runBatchRefresh(plan) }
                        .buttonStyle(SwissPrimaryButtonStyle())
                        .disabled(plannedStepsCount == 0)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 20)
        }
        .frame(width: 640, height: 560)
        .background(SwissColor.surface)
        .onAppear {
            if keptNiches.isEmpty && !allActiveTerms.isEmpty {
                scope = .allActive
            }
        }
        .onDisappear {
            runner.cancel()
        }
    }

    private func runBatchRefresh(_ plan: BatchRefreshPlan) {
        let deps = BatchRefreshDependencies.live(
            onImportPosts: onImportPosts,
            onSyncWindow: onSyncWindow,
            onFetchFollowers: onFetchFollowers,
            latestLibrary: latestLibrary,
            recordRefreshNow: recordRefreshNow
        )
        runner.start(plan: plan, librarySnapshot: librarySnapshot, dependencies: deps)
    }
}
