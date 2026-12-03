import AppKit
import Charts
import SwiftUI

enum CreativeToolStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String)
    case savedWithWarnings(String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { true } else { false }
    }
}

struct DownloadPickerDismissed: Error {}

enum CatalogMovieDownload {
    private static let tiktokAuthKey = "SMAnalysis.tiktokAuthFile"

    @MainActor
    static func command(for video: Video, defaults: UserDefaults = .standard,
                        pickCookie: @MainActor () -> String? = pickCookieFile) throws -> MediaDownloadCommand {
        guard let url = MediaDownloadCommand.url(for: video) else {
            throw URLError(.badURL, userInfo: [
                NSLocalizedDescriptionKey: "Cannot construct a download URL for \(video.postKey)."
            ])
        }
        let session = ResearchSessionStore.resolveSession(forPlatform: video.platform, term: video.topic,
                                                          creatorID: video.creatorId, defaults: defaults)
        let credential = try MediaDownloadCredential.credential(for: session, platform: video.platform) {
            if let saved = defaults.string(forKey: tiktokAuthKey), !saved.isEmpty,
               FileManager.default.isReadableFile(atPath: saved) { return saved }
            guard let path = pickCookie() else { throw DownloadPickerDismissed() }
            defaults.set(path, forKey: tiktokAuthKey)
            return path
        }
        return MediaDownloadCommand(bucket: video.isLikelyAd ? .ad : .content, url: url, topic: video.topic,
                                    handle: video.handle, credential: credential)
    }

    @MainActor
    private static func pickCookieFile() -> String? {
        let panel = NSOpenPanel()
        panel.title = "Select TikTok Cookie File"
        panel.message = "TikTok downloads require a session cookie file (.txt or .json). Videos save automatically into your configured media folder."
        panel.prompt = "Use Cookie File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let picked = panel.url {
            return picked.path
        }
        return nil
    }
}

struct RankHistoryPresentation {
    let membership: WindowMembership?
    let term: String
    let window: RankingWindow
    let session: SessionContext
    let points: [RankSnapshot]
    let daysSeen: Int
    let droppedLabel: String?

    init?(video: Video, selection: (term: String, window: RankingWindow)? = nil) {
        if let selection {
            membership = video.membership(forTerm: selection.term, window: selection.window)
        } else {
            membership = video.topic.flatMap { video.membership(forTerm: $0, window: video.rankingWindow) }
                ?? video.windowMemberships.first
        }

        if let membership {
            term = membership.term
            window = membership.window
            session = membership.session
            points = video.rankHistory(for: membership)
            daysSeen = max(1, membership.daysSeen)
        } else {
            // Older payloads can carry observations without a membership summary.
            let termKey = selection.map { AnalyticsCore.normalizedTerm($0.term) }
            let latest = video.rankHistory.lazy.filter { point in
                guard let selection else { return true }
                return point.window == selection.window && AnalyticsCore.normalizedTerm(point.term) == termKey
            }.max { lhs, rhs in
                (lhs.scrapedAt, lhs.term, lhs.window.rawValue, lhs.session.modeKey, lhs.session.label ?? "") <
                (rhs.scrapedAt, rhs.term, rhs.window.rawValue, rhs.session.modeKey, rhs.session.label ?? "")
            }
            guard let latest else { return nil }
            term = latest.term
            window = latest.window
            session = latest.session
            points = video.rankHistory(forTerm: term, window: window, scope: SessionDataScope(session: session))
            daysSeen = RankSnapshot.dayCount(in: points)
        }
        droppedLabel = membership?.status == .dropped ? (video.favorite ? "DROPPED · FROZEN" : "DROPPED") : nil
    }

    var emptyHistoryMessage: String? {
        points.isEmpty ? "No rank observations recorded for this series." : nil
    }
}

struct VideoRankHistoryCard: View {
    let video: Video
    var selection: (term: String, window: RankingWindow)? = nil

    var body: some View {
        if let history = RankHistoryPresentation(video: video, selection: selection) {
            let points = history.points
            let maxRank = max(RankingWindow.visibleLimit, points.map(\.rank).max() ?? RankingWindow.visibleLimit)
            let days = history.daysSeen

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SwissKicker("Rank Movement · \(history.window.shortLabel)")
                    SwissTag("\(days)d seen", tone: .ink)
                    if let dropped = history.droppedLabel {
                        SwissTag(dropped, tone: .caution)
                    } else if let current = history.membership?.currentRank {
                        SwissTag("#\(current)", tone: current <= RankingWindow.visibleLimit ? .positive : .neutral)
                    }
                    Spacer()
                    if let best = history.membership?.bestRank {
                        Text("Best #\(best)")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    if let delta = history.membership?.rankDelta, delta != 0 {
                        Text(delta > 0 ? "↑\(delta)" : "↓\(abs(delta))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(delta > 0 ? SwissColor.positive : SwissColor.accent)
                    }
                }

                Text("\(history.term) · \(history.session.badgeLabel)")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)

                if points.count >= 2 {
                    Chart {
                        RuleMark(y: .value("Top 50", RankingWindow.visibleLimit))
                            .foregroundStyle(SwissColor.hairline)
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))

                        ForEach(points) { pt in
                            LineMark(
                                x: .value("Date", pt.date),
                                y: .value("Rank", pt.rank)
                            )
                            .foregroundStyle(SwissColor.ink)
                            .lineStyle(StrokeStyle(lineWidth: 1.75))

                            PointMark(
                                x: .value("Date", pt.date),
                                y: .value("Rank", pt.rank)
                            )
                            .foregroundStyle(pt.rank <= RankingWindow.visibleLimit ? SwissColor.accent : SwissColor.inkTertiary)
                            .symbolSize(26)
                        }
                    }
                    .chartYScale(domain: .automatic(includesZero: false, reversed: true))
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                            AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                                .font(.system(size: 9))
                        }
                    }
                    .chartYAxis {
                        AxisMarks(position: .leading, values: [1, 25, 50, maxRank].uniqued()) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                .foregroundStyle(SwissColor.hairlineSubtle)
                            if let r = value.as(Int.self) {
                                AxisValueLabel {
                                    Text("#\(r)")
                                        .font(.system(size: 9).monospacedDigit())
                                }
                            }
                        }
                    }
                    .frame(height: 118)

                    VStack(spacing: 3) {
                        ForEach(points.suffix(4).reversed()) { pt in
                            HStack {
                                Text(pt.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                Spacer()
                                Text("Rank #\(pt.rank)")
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(pt.rank <= RankingWindow.visibleLimit ? SwissColor.ink : SwissColor.inkTertiary)
                            }
                        }
                    }
                } else if let only = points.first {
                    Text("Ranked #\(only.rank) on \(only.date.formatted(date: .abbreviated, time: .shortened)) (\(days)d seen). Run another scrape to graph rank movement over time.")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkTertiary)
                } else if let message = history.emptyHistoryMessage {
                    Text(message)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkTertiary)
                }
            }
        }
    }
}

struct SnapshotViewHistory {
    let points: [DatedCount]

    init(video: Video) {
        var viewsByTime: [Double: Int] = [:]
        video.forEachViewMeasurement { views, time in viewsByTime[time] = views }
        points = viewsByTime.map { DatedCount(value: $0.value, checkedAt: $0.key) }
            .sorted { $0.checkedAt < $1.checkedAt }
    }

    var netChange: ViewCountChange? {
        guard points.count >= 2 else { return nil }
        return ViewCountChange(from: points.first?.value, to: points.last?.value)
    }

    var insufficientHistoryMessage: String? {
        guard points.count < 2 else { return nil }
        if let point = points.first {
            return "One view measurement on \(checkDate(point.checkedAt)). A later measurement will show the change."
        }
        return "No view measurements recorded."
    }
}

struct VideoSnapshotTimelineCard: View {
    let video: Video

    var body: some View {
        let history = SnapshotViewHistory(video: video)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SwissKicker("View History (\(history.points.count))")
                Spacer()
                if let net = history.netChange {
                    Text(SwissNumber.changeLabel(net))
                        .font(SwissFont.microTabular)
                        .foregroundStyle(net.views > 0 ? SwissColor.positive : SwissColor.inkSecondary)
                }
            }

            if let message = history.insufficientHistoryMessage {
                Text(message)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            } else {
                Chart(history.points, id: \.checkedAt) { point in
                    AreaMark(
                        x: .value("Date", Date(timeIntervalSince1970: point.checkedAt)),
                        y: .value("Views", point.value)
                    )
                    .foregroundStyle(SwissColor.ink.opacity(0.08))

                    LineMark(
                        x: .value("Date", Date(timeIntervalSince1970: point.checkedAt)),
                        y: .value("Views", point.value)
                    )
                    .foregroundStyle(SwissColor.ink)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))

                    PointMark(
                        x: .value("Date", Date(timeIntervalSince1970: point.checkedAt)),
                        y: .value("Views", point.value)
                    )
                    .foregroundStyle(SwissColor.accent)
                    .symbolSize(24)
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 3)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                            .font(.system(size: 9))
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(SwissColor.hairline)
                        if let v = value.as(Int.self) {
                            AxisValueLabel {
                                Text(SwissNumber.compact(v))
                                    .font(.system(size: 9).monospacedDigit())
                            }
                        }
                    }
                }
                .frame(height: 112)

                VStack(spacing: 3) {
                    ForEach(history.points.suffix(4).reversed(), id: \.checkedAt) { point in
                        HStack {
                            Text(checkDate(point.checkedAt))
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.inkSecondary)
                            Spacer()
                            Text("\(SwissNumber.compact(point.value)) views")
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.ink)
                        }
                    }
                }
            }
        }
    }
}

struct VoCReport {
    let post: PostKey
    let topic: String?
    let texts: [String]
    let saved: Int?
    let insights: VoCInsights

    func current(for video: Video) -> Self? {
        guard post == video.postKey, topic == video.topic, texts == video.usableComments.map(\.text) else { return nil }
        return self
    }

    var message: String {
        let prefix = saved.map { "Saved \($0) comment(s). " } ?? ""
        let count = insights.generatedByModel ? min(texts.count, CommentMiner.modelCommentLimit) : texts.count
        return prefix + "Extracted VoC from \(count) saved comment(s)."
    }
}

struct VoCReportView: View {
    let report: VoCReport

    var body: some View {
        Text(report.message).font(SwissFont.micro).foregroundStyle(SwissColor.positive)
        lines("Objections", report.insights.objections)
        lines("Feature requests", report.insights.featureRequests)
        lines("Verbatim phrases", report.insights.verbatimPhrases, quoted: true)
    }

    @ViewBuilder private func lines(_ title: String, _ values: [String], quoted: Bool = false) -> some View {
        if !values.isEmpty {
            Text(title).font(SwissFont.microStrong)
            ForEach(values, id: \.self) { value in
                Text(quoted ? "“\(value)”" : "— \(value)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
            }
        }
    }
}

struct CreativeToolResult {
    @MainActor
    static func mine(
        video: Video,
        scrape: @MainActor () async throws -> [ScrapedCommentItem],
        save: CommentWriter,
        analyze: @MainActor ([String], String?) async -> VoCInsights = { await CommentMiner.analyzeVoC(comments: $0, topic: $1) }
    ) async throws -> Self {
        var texts = video.usableComments.map(\.text)
        var saved: Int?
        if texts.isEmpty {
            let items = try await scrape()
            guard !items.isEmpty else { return .init(status: .failed("No processable comments found on the page.")) }
            let receipt = try await save(video, items)
            func unavailable(_ reason: String) -> Self {
                .init(status: receipt.saved > 0
                    ? .savedWithWarnings("Saved \(receipt.saved) comment(s). " + reason)
                    : .failed("No comments were saved. " + reason))
            }
            switch receipt.refresh {
            case .unavailable(let reason): return unavailable(reason)
            case .available(let current):
                guard !current.isEmpty else { return unavailable("No processable comments are available in the catalog.") }
                texts = current
                saved = receipt.saved
            }
        }
        let insights = await analyze(texts, video.topic)
        let report = VoCReport(post: video.postKey, topic: video.topic, texts: texts, saved: saved, insights: insights)
        return .init(status: .idle, report: report)
    }

    @MainActor
    static func download(_ work: () async throws -> MediaDownloadReceipt) async throws -> Self {
        do {
            let receipt = try await work()
            let saved = "Saved to " + receipt.savedPath
            let warnings = receipt.warnings
            return Self(status: warnings.isEmpty ? .succeeded(saved) :
                .savedWithWarnings(([saved] + warnings).joined(separator: "\n")))
        } catch is DownloadPickerDismissed {
            return Self(status: .idle)
        }
    }

    let status: CreativeToolStatus
    var report: VoCReport? = nil
}

struct CreativeToolActivity {
    private var operation: UUID?
    private(set) var status: CreativeToolStatus = .idle
    private(set) var report: VoCReport?

    mutating func start(_ activity: String) -> UUID? {
        guard operation == nil else { return nil }
        let id = UUID()
        operation = id
        status = .busy(activity)
        return id
    }

    mutating func finish(_ id: UUID, with result: CreativeToolResult) {
        guard operation == id else { return }
        operation = nil
        status = result.status
        if let value = result.report { report = value }
    }
}

/// Shared Download + 0-3s OCR/AI Deconstruction + VoC Comment Mining section for ANY organic or ad video.
struct VideoCreativeToolsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let video: Video
    let onDownloadVideo: (Video) async throws -> MediaDownloadReceipt
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> CreativeTagReceipt
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: CommentWriter

    @State private var activity = CreativeToolActivity()
    private var status: CreativeToolStatus { activity.status }

    private var busy: Bool { status.isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissKicker("Creative Intelligence")

            HStack(spacing: 8) {
                if !video.downloaded {
                    Button(video.platform == .youtube ? "Download YouTube" : "Download TikTok") {
                        runDownload()
                    }
                    .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                    .disabled(busy)
                }
                Button("Deconstruct AI") {
                    runDeconstruction()
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(busy || !video.downloaded)
                .help(video.downloaded ? "Run 0–3s Vision OCR + Speech transcription + AI hook breakdown" : "Download or link the local video file first")

                Button("Mine VoC") {
                    runMineVoC()
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(busy)
                .help("Scrape comments via Firecrawl Local and extract objections & verbatim phrases")
            }

            Group {
                switch status {
                case .idle:
                    EmptyView()
                case .busy(let message):
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text(message)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                case .succeeded(let message):
                    Text(message)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.positive)
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                case .savedWithWarnings(let message), .failed(let message):
                    Text(message)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.accent)
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                }
            }
            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: status)

            if let decon = video.analysisForCurrentMovie {
                VStack(alignment: .leading, spacing: 5) {
                    SwissKicker(decon.generatedByModel ? "Deconstruction (AI)" : "Deconstruction")
                    Text(decon.hookSummary)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.ink)
                    HStack {
                        Text("Hook: \(decon.hookType)")
                        Text("·")
                        Text("Format: \(decon.creativeFormat)")
                    }
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)
                    Text("Angle: \(decon.marketingAngle)")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                    if !decon.onScreenHookText.isEmpty {
                        Text("0–3s OCR: \(decon.onScreenHookText.prefix(4).joined(separator: " · "))")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkTertiary)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }

            if let report = activity.report?.current(for: video) {
                VStack(alignment: .leading, spacing: 5) {
                    SwissKicker("Voice of Customer")
                    VoCReportView(report: report)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            } else if !video.usableComments.isEmpty {
                let comments = video.usableComments
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("Saved Comments (\(comments.count))")
                    ForEach(comments.prefix(4)) { comment in
                        Text("— \(comment.text)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
            }
        }
        .onChange(of: video.id) { _, _ in
            activity = CreativeToolActivity()
        }
    }

    private func runAction(activity: String, work: @escaping () async throws -> CreativeToolResult) {
        guard let operation = self.activity.start(activity) else { return }
        Task {
            do {
                let result = try await work()
                self.activity.finish(operation, with: result)
            } catch {
                self.activity.finish(operation, with: .init(status: .failed(error.localizedDescription)))
            }
        }
    }

    private func runDownload() {
        runAction(activity: "Downloading \(video.platformLabel) video…") {
            try await CreativeToolResult.download { try await onDownloadVideo(video) }
        }
    }

    private func runDeconstruction() {
        runAction(activity: "Running 0–3s OCR & transcript analysis…") {
            if CreativeDeconstructor.needsLessonPublication(video) {
                try await onReconcileLesson(video.postKey)
                return .init(status: .succeeded("Saved the existing analysis to lesson.json."))
            }
            let decon = try await CreativeDeconstructor.deconstruct(video: video)
            let receipt = try await onTagVideo(
                video,
                nil,
                nil, nil, nil,
                decon
            )
            return .init(status: receipt.analysisStatus(generatedByModel: decon.generatedByModel))
        }
    }

    private func runMineVoC() {
        runAction(activity: "Mining comments & VoC…") {
            try await CreativeToolResult.mine(video: video, scrape: {
                let session = ResearchSessionStore.resolveSession(
                    forPlatform: video.platform, term: video.topic, creatorID: video.creatorId
                )
                return try await CommentMiner.scrapeComments(
                    for: video, localBaseURL: FirecrawlKeyStore.loadLocalURL(), authHeader: session.authHeader
                )
            }, save: onSaveComments)
        }
    }
}
