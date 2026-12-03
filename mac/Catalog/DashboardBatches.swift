import Foundation
import Observation

struct DashboardBatchRequest {
    let selection: DashboardVideoSelection
    let scope: SessionDataScope
    let ranked: [Video]
}

struct DashboardCommentResult {
    let id: UUID
    let selection: DashboardVideoSelection
    let scope: SessionDataScope
    let targets: [PostKey]
    let report: CommentMiner.BatchSaveReport

    var summary: String { report.summary(targetCount: targets.count) }
}

/// One dashboard visit owns admission. Work already handed to the catalog can
/// finish after departure, but its reply cannot reach the next visit.
@MainActor @Observable
final class DashboardBatches {
    enum AnalysisStart {
        case refused
        case noWork
        case started(Task<Void, Never>)
    }

    private enum Phase {
        case idle
        case collecting(UUID, DashboardBatchRequest)
        case analyzing(UUID, BatchDeconstructionRunner)
    }

    private var phase: Phase = .idle
    @ObservationIgnored private var commentTask: Task<Void, Never>?
    private var lastAnalysis: BatchDeconstructionState = .idle
    private(set) var comments: DashboardCommentResult?

    func canStart(_ ranked: [Video]) -> Bool {
        guard case .idle = phase else { return false }
        return !ranked.isEmpty
    }

    var collectionID: UUID? {
        guard case .collecting(let id, _) = phase else { return nil }
        return id
    }

    var analysisID: UUID? {
        guard case .analyzing(let id, _) = phase else { return nil }
        return id
    }

    var analysis: BatchDeconstructionState {
        guard case .analyzing(_, let runner) = phase else { return lastAnalysis }
        return runner.state
    }

    @discardableResult
    func analyze(_ request: DashboardBatchRequest,
                 dependencies: (SessionDataScope) -> BatchDeconstructionDependencies) -> AnalysisStart {
        guard canStart(request.ranked) else { return .refused }
        let id = UUID()
        let runner = BatchDeconstructionRunner()
        phase = .analyzing(id, runner)
        let task = runner.start(videos: request.ranked, dependencies: dependencies(request.scope)) { [weak self] in
            self?.finishAnalysis(id)
        }
        // A fresh runner cannot refuse a start. An empty work list settles inline.
        return task.map(AnalysisStart.started) ?? .noWork
    }

    func stop(_ id: UUID) {
        guard case .analyzing(id, let runner) = phase else { return }
        runner.cancel()
    }

    func finishAnalysis(_ id: UUID) {
        guard case .analyzing(id, let runner) = phase, case .finished = runner.state else { return }
        lastAnalysis = runner.state
        phase = .idle
    }

    @discardableResult
    func collect(_ request: DashboardBatchRequest, source: (Platform, String) -> DashboardCommentSource,
                 save: @escaping CommentWriter) -> Task<Void, Never>? {
        guard canStart(request.ranked) else { return nil }
        let id = UUID()
        phase = .collecting(id, request)
        comments = nil
        let input = source(request.selection.platform, request.selection.term)
        let batch = DashboardCommentBatch(videos: request.ranked)
        let task = Task { [weak self] in
            let report = await batch.collect(localBaseURL: input.baseURL, authHeader: input.authHeader,
                                             httpLoader: input.httpLoader, save: save)
            self?.finishComments(id, report: report)
        }
        commentTask = task
        return task
    }

    func finishComments(_ id: UUID, report: CommentMiner.BatchSaveReport) {
        guard case .collecting(id, let request) = phase else { return }
        comments = DashboardCommentResult(id: id, selection: request.selection, scope: request.scope,
                                          targets: request.ranked.map(\.postKey), report: report)
        commentTask = nil
        phase = .idle
    }

    func dismissComments(_ id: UUID) {
        guard comments?.id == id else { return }
        comments = nil
    }
}
