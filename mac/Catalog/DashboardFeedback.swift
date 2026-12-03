import Foundation
import Observation

struct DashboardScope: Equatable {
    let selection: DashboardVideoSelection
    let scope: SessionDataScope

    var source: String {
        if case .account(let name) = scope { return "\(name) (Account)" }
        return scope.displayName
    }

    var label: String {
        let dates = selection.recency == .allTime ? "All dates" : "Last \(selection.recency.rawValue)"
        let rows = selection.favoritesOnly ? "Favorites" : "All videos"
        return "\(selection.term) on \(selection.sliceLabel) · \(source) · \(dates) · \(rows) · \(selection.sort.rawValue)"
    }

    var platformLabel: String { "\(selection.term) on \(selection.platform.displayName) · \(source)" }
}

/// One instance per navigation visit. Only the submitted effect outlives the visit.
@MainActor @Observable
final class DashboardFeedback {
    enum Action: Equatable {
        case stats([PostKey])
        case followers([AccountKey])
        case resolution([PostKey])
        case tracking(AccountKey, CreatorTrackingEdit)
        case export([PostKey])
        case brief(BriefFormat)

        var trackingAccount: AccountKey? {
            guard case .tracking(let account, _) = self else { return nil }
            return account
        }
    }

    struct Submission: Equatable, Identifiable {
        let id: UUID
        let context: DashboardScope
        let action: Action

        var title: String {
            switch action {
            case .stats: "Stats for \(context.label)"
            case .followers: "Followers for \(context.label)"
            case .resolution: "Creator handles for \(context.platformLabel) · All formats"
            case .tracking(let account, let edit):
                "\(edit.requestLabel) · \(account.handle.display) · \(context.platformLabel)"
            case .export: "Report for \(context.label)"
            case .brief(let format): "\(format.rawValue) brief for \(context.platformLabel)"
            }
        }

        func replaces(_ previous: Submission) -> Bool {
            // Tracking applies to the account across all evidence filters.
            if let account = action.trackingAccount { return previous.action.trackingAccount == account }
            return context == previous.context && action == previous.action
        }
    }

    enum Outcome: Equatable {
        case stats(videos: Int, followers: Int, issues: [String])
        case saved(String, issues: [String] = [])
        case issue(String)

        var summary: String {
            switch self {
            case .stats(0, 0, let issues) where issues.isEmpty:
                "No additional stats could be extracted right now."
            case let .stats(videos, followers, _):
                "Updated \(videos) video(s) and \(followers) creator follower count(s)."
            case .saved(let text, _), .issue(let text): text
            }
        }

        var issues: [String] {
            switch self {
            case .stats(_, _, let issues), .saved(_, let issues): issues
            case .issue: []
            }
        }

        var hasSavedWork: Bool {
            switch self {
            case .stats(let videos, let followers, _): videos > 0 || followers > 0
            case .saved: true
            case .issue: false
            }
        }

        static func failure(_ error: any Error) -> Self {
            switch error {
            case let stats as StatSyncIssues:
                .stats(videos: stats.videos, followers: stats.followers, issues: stats.issues)
            case let partial as CatalogSaveIssues where partial.saved > 0:
                .saved("Saved \(partial.saved) \(partial.unit.rawValue).", issues: partial.errors)
            default: .issue(error.localizedDescription)
            }
        }
    }

    struct Entry: Identifiable, Equatable {
        enum Phase: Equatable {
            case pending
            case reported(Outcome)
        }
        let submission: Submission
        let phase: Phase
        var id: UUID { submission.id }
    }

    private(set) var entries: [Entry] = []

    private var pending: [Action] {
        entries.compactMap { $0.phase == .pending ? $0.submission.action : nil }
    }

    var syncing: Bool { pending.contains { if case .stats = $0 { true } else { false } } }
    var fetching: Bool { pending.contains { if case .followers = $0 { true } else { false } } }
    var resolving: Bool { pending.contains { if case .resolution = $0 { true } else { false } } }
    var canFetch: Bool { !fetching && !resolving }
    func canTrack(_ key: AccountKey) -> Bool {
        !key.handle.isPlaceholder && !pending.contains { $0.trackingAccount == key }
    }
    func canSync(analysisID: UUID?) -> Bool { !syncing && analysisID == nil }

    private func replace(_ submission: Submission, with phase: Entry.Phase?) {
        entries.removeAll { submission.replaces($0.submission) }
        if let phase { entries.insert(Entry(submission: submission, phase: phase), at: 0) }
    }

    private func start(_ action: Action, in context: DashboardScope,
                       work: @escaping @MainActor () async throws -> Outcome) -> Task<Void, Never> {
        let submission = Submission(id: UUID(), context: context, action: action)
        replace(submission, with: .pending)
        return Task { [weak self] in
            let outcome: Outcome
            do { outcome = try await work() }
            catch { outcome = .failure(error) }
            self?.finish(submission, outcome)
        }
    }

    func finish(_ submission: Submission, _ outcome: Outcome) {
        guard let index = entries.firstIndex(where: { $0.submission == submission && $0.phase == .pending }) else { return }
        entries[index] = Entry(submission: submission, phase: .reported(outcome))
    }

    func dismiss(_ id: UUID) {
        entries.removeAll { $0.id == id && $0.phase != .pending }
    }

    @discardableResult
    func sync(_ videos: [Video], in context: DashboardScope, analysisID: UUID?,
              run: @escaping @MainActor ([Video], String, SessionDataScope) async throws -> (videosUpdated: Int, followersUpdated: Int)) -> Task<Void, Never>? {
        guard !videos.isEmpty, canSync(analysisID: analysisID) else { return nil }
        return start(.stats(videos.map(\.postKey)), in: context) {
            let counts = try await run(videos, context.selection.term, context.scope)
            return .stats(videos: counts.videosUpdated, followers: counts.followersUpdated, issues: [])
        }
    }

    @discardableResult
    func fetch(_ handles: [CreatorHandle], in context: DashboardScope,
               run: @escaping @MainActor (Platform, [CreatorHandle]) async throws -> Int) -> Task<Void, Never>? {
        guard !handles.isEmpty, canFetch else { return nil }
        let platform = context.selection.platform
        return start(.followers(handles.map { AccountKey(platform: platform, handle: $0) }), in: context) {
            let saved = try await run(platform, handles)
            return saved > 0 ? .saved("Saved follower counts for \(saved) creator(s).")
                             : .issue("Could not fetch follower counts right now.")
        }
    }

    @discardableResult
    func resolve(_ videos: [Video], in context: DashboardScope,
                 run: @escaping @MainActor ([Video], String) async throws -> Int) -> Task<Void, Never>? {
        guard !videos.isEmpty, !resolving else { return nil }
        return start(.resolution(videos.map(\.postKey)), in: context) {
            let updated = try await run(videos, context.selection.term)
            return updated > 0 ? .saved("Resolved YouTube creator handles for \(updated) video(s).")
                               : .issue("Could not resolve creator handles right now.")
        }
    }

    @discardableResult
    func track(_ key: AccountKey, edit: CreatorTrackingEdit, in context: DashboardScope,
               run: @escaping @MainActor (CreatorHandle, Platform, CreatorTrackingEdit) async throws -> String?) -> Task<Void, Never>? {
        guard canTrack(key) else { return nil }
        return start(.tracking(key, edit), in: context) {
            let warning = try await run(key.handle, key.platform, edit)
            return .saved(edit.confirmation(for: key.handle), issues: [warning].compactMap { $0 })
        }
    }

    func brief(_ candidates: DashboardBriefCandidates, format: BriefFormat) -> CreativeBrief? {
        let submission = Submission(id: UUID(), context: candidates.context, action: .brief(format))
        let brief = candidates.brief(format: format)
        replace(submission, with: brief == nil ? .reported(.issue("No matching videos saved yet.")) : nil)
        return brief
    }

    func export(_ cohort: DashboardCohort, to url: URL) {
        let context = DashboardScope(selection: cohort.selection, scope: cohort.scope)
        let submission = Submission(id: UUID(), context: context, action: .export(cohort.videos.map(\.postKey)))
        let outcome: Outcome
        do {
            let name = try ResearchExporter.writeText(cohort.researchReport(), to: url)
            outcome = .saved("Exported \(name).")
        } catch {
            outcome = .issue(error.localizedDescription)
        }
        replace(submission, with: .reported(outcome))
    }
}

private extension CreatorTrackingEdit {
    var requestLabel: String {
        switch self {
        case .content(let enabled): enabled ? "Enable content tracking" : "Disable content tracking"
        case .ads(let enabled): enabled ? "Enable ad tracking" : "Disable ad tracking"
        case .set(false, false): "Stop tracking"
        case .set(true, true): "Track content and ads"
        case .set(true, false): "Track content only"
        case .set(false, true): "Track ads only"
        }
    }
}
