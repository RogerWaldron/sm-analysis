import AppKit
import Charts
import SwiftUI

enum MediaDownloadAuthHelper {
    private static let tiktokAuthKey = "SMAnalysis.tiktokAuthFile"

    static func isYouTubeURL(_ rawURL: String) -> Bool {
        let lower = rawURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("youtube.com/") || lower.contains("youtu.be/")
    }

    static func savedTikTokCookiePath(defaults: UserDefaults = .standard) -> String? {
        if let activeID = ResearchSessionStore.activeProfileID(for: .tiktok, defaults: defaults),
           let profile = ResearchSessionStore.loadProfiles(defaults: defaults).first(where: { $0.id == activeID && $0.platform == .tiktok && $0.isReadable }) {
            return profile.authFilePath
        }
        if let saved = defaults.string(forKey: tiktokAuthKey),
           !saved.isEmpty,
           FileManager.default.isReadableFile(atPath: saved) {
            return saved
        }
        return nil
    }

    @MainActor
    static func resolveCookiePathIfNeeded(for url: String, defaults: UserDefaults = .standard) -> String? {
        if isYouTubeURL(url) {
            return nil
        }
        if let existing = savedTikTokCookiePath(defaults: defaults) {
            return existing
        }
        let panel = NSOpenPanel()
        panel.title = "Select TikTok Cookie File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let picked = panel.url {
            defaults.set(picked.path, forKey: tiktokAuthKey)
            return picked.path
        }
        return nil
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

/// Shared Download + 0-3s OCR/AI Deconstruction + VoC Comment Mining section for ANY organic or ad video.
struct VideoCreativeToolsSection: View {
    let video: Video
    let onDownloadVideo: (Video) async throws -> String
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int

    @State private var busy = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var vocInsights: VoCInsights?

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

            if busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(statusMessage ?? "Working…")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
            } else if let statusMessage {
                Text(statusMessage)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.positive)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.accent)
            }

            if let decon = video.parsedDeconstruction {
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
            } else if let comments = video.savedComments, !comments.isEmpty {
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
            statusMessage = nil
            errorMessage = nil
            vocInsights = nil
        }
    }

    private func runDownload() {
        busy = true
        statusMessage = "Downloading \(video.platformLabel) video…"
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let path = try await onDownloadVideo(video)
                statusMessage = "Saved to \(URL(fileURLWithPath: path).lastPathComponent)."
            } catch {
                statusMessage = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runDeconstruction() {
        busy = true
        statusMessage = "Running 0–3s OCR & transcript analysis…"
        errorMessage = nil
        Task {
            defer { busy = false }
            do {
                let decon = try await CreativeDeconstructor.deconstruct(video: video)
                try await onTagVideo(
                    video,
                    video.brand,
                    decon.creativeFormat,
                    decon.hookType,
                    decon.cta,
                    decon
                )
                statusMessage = decon.generatedByModel
                    ? "Deconstructed with Apple Intelligence."
                    : "Deconstructed locally."
            } catch {
                statusMessage = nil
                errorMessage = error.localizedDescription
            }
        }
    }

    private func runMineVoC() {
        busy = true
        statusMessage = "Mining comments & VoC…"
        errorMessage = nil
        let baseURL = FirecrawlKeyStore.loadLocalURL()
        let authHeader: String? = {
            guard let id = ResearchSessionStore.activeProfileID(for: video.platform) else { return nil }
            return ResearchSessionStore.loadProfiles().first { $0.id == id && $0.platform == video.platform }?.loadHeaderValue()
        }()
        Task {
            defer { busy = false }
            do {
                var texts = (video.savedComments ?? []).map(\.text)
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
                    statusMessage = nil
                    errorMessage = "No comments extracted. Try a logged-in session or verify Firecrawl Local is running."
                } else {
                    vocInsights = await CommentMiner.analyzeVoC(comments: texts, topic: video.topic)
                    if let savedCount {
                        statusMessage = "Saved \(savedCount) comment(s) and extracted VoC."
                    } else {
                        statusMessage = "Extracted VoC from \(texts.count) saved comment(s)."
                    }
                }
            } catch {
                statusMessage = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
