import AppKit
import Charts
import SwiftUI

enum CreativeToolStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { true } else { false }
    }
}

enum MediaDownloadAuthHelper {
    private static let tiktokAuthKey = "SMAnalysis.tiktokAuthFile"

    static func isYouTubeURL(_ rawURL: String) -> Bool {
        ContentClassifier.isYouTubeURL(rawURL)
    }

    static func savedTikTokCookiePath(
        term: String? = nil,
        creatorID: String? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> String? {
        let resolved = ResearchSessionStore.resolveSession(
            forPlatform: .tiktok,
            term: term,
            creatorID: creatorID,
            defaults: defaults,
            fileManager: fileManager
        )
        if let path = resolved.readableCookieFilePath {
            return path
        }
        if let saved = defaults.string(forKey: tiktokAuthKey),
           !saved.isEmpty,
           fileManager.isReadableFile(atPath: saved) {
            return saved
        }
        return nil
    }

    @MainActor
    static func resolveCookiePathIfNeeded(
        for url: String,
        term: String? = nil,
        creatorID: String? = nil,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> String? {
        if isYouTubeURL(url) {
            return nil
        }
        if let existing = savedTikTokCookiePath(term: term, creatorID: creatorID, defaults: defaults, fileManager: fileManager) {
            return existing
        }
        return pickAndStoreCookieFile(defaults: defaults)
    }

    @MainActor
    private static func pickAndStoreCookieFile(defaults: UserDefaults) -> String? {
        let panel = NSOpenPanel()
        panel.title = "Select TikTok Cookie File"
        panel.message = "TikTok downloads require a session cookie file (.txt or .json). Videos save automatically into your configured media folder."
        panel.prompt = "Use Cookie File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let picked = panel.url {
            defaults.set(picked.path, forKey: tiktokAuthKey)
            return picked.path
        }
        return nil
    }
}

/// Persistent rank-position movement timeline & days-seen badge rendered from SQLite `rank_snapshot` & `window_membership`.
struct VideoRankHistoryCard: View {
    let video: Video
    var term: String? = nil
    var window: RankingWindow? = nil

    private var activeMembership: WindowMembership? {
        if let term, let window, let m = video.membership(forTerm: term, window: window) {
            return m
        }
        return video.windowMemberships.first
    }

    private var points: [RankSnapshot] {
        if let m = activeMembership {
            return video.rankHistory(for: m)
        }
        return []
    }

    var body: some View {
        if let m = activeMembership {
            let maxRank = max(RankingWindow.visibleLimit, points.map(\.rank).max() ?? RankingWindow.visibleLimit)
            let days = max(1, m.daysSeen)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    SwissKicker("Rank Movement · \(m.window.shortLabel)")
                    SwissTag("\(days)d seen", tone: .ink)
                    if let current = m.currentRank {
                        SwissTag("#\(current)", tone: current <= RankingWindow.visibleLimit ? .positive : .neutral)
                    } else if video.favorite {
                        SwissTag("DROPPED · FROZEN", tone: .caution)
                    }
                    Spacer()
                    if let best = m.bestRank {
                        Text("Best #\(best)")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    if let delta = m.rankDelta, delta != 0 {
                        Text(delta > 0 ? "↑\(delta)" : "↓\(abs(delta))")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(delta > 0 ? SwissColor.positive : SwissColor.accent)
                    }
                }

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
                        ForEach(Array(points.suffix(4).reversed().enumerated()), id: \.offset) { _, pt in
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
                } else {
                    Text("Seen for \(days)d in \(m.window.displayName). Currently paused outside Top 100.")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkTertiary)
                }
            }
        }
    }
}

/// Persistent view-growth timeline chart rendered from SQLite `observed_video` snapshots.
struct VideoSnapshotTimelineCard: View {
    let video: Video

    private var datedViews: [VideoSnapshot] {
        (video.snapshots ?? []).filter { $0.views != nil }
    }

    private var netDelta: (views: Int, percent: Double?)? {
        guard datedViews.count >= 2,
              let first = datedViews.first?.views,
              let last = datedViews.last?.views else { return nil }
        let diff = last - first
        let pct = first > 0 ? Double(diff) / Double(first) : nil
        return (diff, pct)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SwissKicker("Snapshot History (\(max(1, video.snapshots?.count ?? video.observationCount ?? 1)))")
                Spacer()
                if let net = netDelta {
                    let sign = net.views >= 0 ? "+" : ""
                    let pctStr = net.percent.map { " (\(sign)\(($0 * 100).formatted(.number.precision(.fractionLength(1))))%)" } ?? ""
                    Text("\(sign)\(SwissNumber.compact(net.views))\(pctStr)")
                        .font(SwissFont.microTabular)
                        .foregroundStyle(net.views > 0 ? SwissColor.positive : SwissColor.inkSecondary)
                }
            }

            if datedViews.count >= 2 {
                Chart(datedViews) { snap in
                    if let views = snap.views {
                        AreaMark(
                            x: .value("Date", snap.date),
                            y: .value("Views", views)
                        )
                        .foregroundStyle(SwissColor.ink.opacity(0.08))

                        LineMark(
                            x: .value("Date", snap.date),
                            y: .value("Views", views)
                        )
                        .foregroundStyle(SwissColor.ink)
                        .lineStyle(StrokeStyle(lineWidth: 1.5))

                        PointMark(
                            x: .value("Date", snap.date),
                            y: .value("Views", views)
                        )
                        .foregroundStyle(SwissColor.accent)
                        .symbolSize(24)
                    }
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
                    ForEach(Array(datedViews.suffix(4).reversed().enumerated()), id: \.offset) { _, snap in
                        HStack {
                            Text(snap.date.formatted(date: .abbreviated, time: .shortened))
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.inkSecondary)
                            Spacer()
                            Text(snap.views.map { "\(SwissNumber.compact($0)) views" } ?? "—")
                                .font(SwissFont.microTabular)
                                .foregroundStyle(SwissColor.ink)
                        }
                    }
                }
            } else {
                Text("1 snapshot recorded (\(checkDate(video.checkedAt))). Run Refresh All on another day to chart view growth over time.")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            }
        }
    }
}

struct CreativeToolResult {
    let status: CreativeToolStatus
    var insights: VoCInsights? = nil
}

struct CreativeToolActivity {
    private var operation: UUID?
    private(set) var status: CreativeToolStatus = .idle
    private(set) var insights: VoCInsights?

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
        if let value = result.insights { insights = value }
    }
}

/// Shared Download + 0-3s OCR/AI Deconstruction + VoC Comment Mining section for ANY organic or ad video.
struct VideoCreativeToolsSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let video: Video
    let onDownloadVideo: (Video) async throws -> String
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onReconcileLesson: @MainActor (PostKey) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int

    @State private var activity = CreativeToolActivity()
    private var status: CreativeToolStatus { activity.status }
    private var vocInsights: VoCInsights? { activity.insights }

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
                case .failed(let message):
                    Text(message)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.accent)
                        .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                }
            }
            .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: status)

            if let decon = video.deconstruction {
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

            if let voc = vocInsights {
                VStack(alignment: .leading, spacing: 5) {
                    SwissKicker("Voice of Customer")
                    if !voc.objections.isEmpty {
                        Text("Objections").font(SwissFont.microStrong)
                        ForEach(voc.objections, id: \.self) {
                            Text("— \($0)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                    if !voc.featureRequests.isEmpty {
                        Text("Feature requests").font(SwissFont.microStrong)
                        ForEach(voc.featureRequests, id: \.self) {
                            Text("— \($0)").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                    if !voc.verbatimPhrases.isEmpty {
                        Text("Verbatim phrases").font(SwissFont.microStrong)
                        ForEach(voc.verbatimPhrases, id: \.self) {
                            Text("“\($0)”").font(SwissFont.micro).foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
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
            let path = try await onDownloadVideo(video)
            return .init(status: .succeeded("Saved to \(URL(fileURLWithPath: path).lastPathComponent)."))
        }
    }

    private func runDeconstruction() {
        runAction(activity: "Running 0–3s OCR & transcript analysis…") {
            if CreativeDeconstructor.needsLessonPublication(video) {
                try await onReconcileLesson(video.postKey)
                return .init(status: .succeeded("Saved the existing analysis to lesson.json."))
            }
            let decon = try await CreativeDeconstructor.deconstruct(video: video)
            try await onTagVideo(
                video,
                nil,
                decon.creativeFormat,
                decon.hookType,
                decon.cta,
                decon
            )
            return .init(status: .succeeded(
                decon.generatedByModel
                    ? "Deconstructed with Apple Intelligence."
                    : "Deconstructed locally."
            ))
        }
    }

    private func runMineVoC() {
        let baseURL = FirecrawlKeyStore.loadLocalURL()
        let authHeader = ResearchSessionStore.resolveSession(
            forPlatform: video.platform,
            term: video.topic,
            creatorID: video.creatorId
        ).authHeader
        runAction(activity: "Mining comments & VoC…") {
            var texts = video.usableComments.map(\.text)
            var savedCount: Int?
            if texts.isEmpty {
                let scraped = try await CommentMiner.scrapeComments(
                    for: video,
                    localBaseURL: baseURL,
                    authHeader: authHeader
                )
                if !scraped.isEmpty {
                    savedCount = try await onSaveComments(video, scraped)
                    texts = scraped.map(\.text)
                }
            }
            if texts.isEmpty {
                return .init(status: .failed("No comments extracted. Try a logged-in session or verify Firecrawl Local is running."))
            }
            let insights = await CommentMiner.analyzeVoC(comments: texts, topic: video.topic)
            if let savedCount {
                return .init(status: .succeeded("Saved \(savedCount) comment(s) and extracted VoC."), insights: insights)
            }
            return .init(status: .succeeded("Extracted VoC from \(texts.count) saved comment(s)."), insights: insights)
        }
    }
}
