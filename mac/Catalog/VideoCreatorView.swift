import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Embedded HyperFrames Live Stage (WKWebView)

@MainActor
@Observable
final class HyperframesStageController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    var currentTime: Double = 0
    var duration: Double = 30
    var isPlaying: Bool = false
    var isMuted: Bool = false
    var isReady: Bool = false

    fileprivate weak var webView: WKWebView?
    private var loadedRevision: Int = -1
    private var pendingSeekAfterLoad: Double? = nil

    func load(htmlURL: URL, readAccessURL: URL, duration: Double, revision: Int, preservePlayhead: Bool = false) {
        self.duration = max(1, duration)
        guard let webView else { return }
        guard revision != loadedRevision else { return }
        loadedRevision = revision
        pendingSeekAfterLoad = preservePlayhead ? min(self.duration, max(0, currentTime)) : nil
        isReady = false
        isPlaying = false
        if !preservePlayhead {
            currentTime = 0
        }
        webView.loadFileURL(htmlURL, allowingReadAccessTo: readAccessURL)
    }

    func togglePlay() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.play();")
    }

    func pause() {
        webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.pause();")
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(duration, seconds))
        currentTime = clamped
        webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.seek(\(String(format: "%.3f", clamped)));")
    }

    func restart() {
        seek(to: 0)
        play()
    }

    func toggleMute() {
        isMuted.toggle()
        webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.setMuted(\(isMuted ? "true" : "false"));")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "hfPlayer",
              let body = message.body as? [String: Any] else { return }
        if let time = body["time"] as? Double { self.currentTime = time }
        if let playing = body["playing"] as? Bool { self.isPlaying = playing }
        if let dur = body["duration"] as? Double, dur > 0 { self.duration = dur }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        self.isReady = true
        let mutedFlag = self.isMuted ? "true" : "false"
        let restoreTime = self.pendingSeekAfterLoad
        self.pendingSeekAfterLoad = nil
        Task { @MainActor [weak webView] in
            _ = try? await webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.setMuted(\(mutedFlag));")
            if let restoreTime {
                _ = try? await webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.seek(\(String(format: "%.3f", restoreTime)));")
            }
        }
    }
}

private struct HyperframesStageWebView: NSViewRepresentable {
    let controller: HyperframesStageController
    let htmlURL: URL?
    let readAccessURL: URL?
    let duration: Double
    let revision: Int
    let preservePlayhead: Bool

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let contentController = WKUserContentController()
        contentController.add(controller, name: "hfPlayer")
        config.userContentController = contentController
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = controller
        webView.setValue(false, forKey: "drawsBackground")
        controller.webView = webView
        if let htmlURL, let readAccessURL {
            controller.load(
                htmlURL: htmlURL,
                readAccessURL: readAccessURL,
                duration: duration,
                revision: revision,
                preservePlayhead: preservePlayhead
            )
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        if let htmlURL, let readAccessURL {
            controller.load(
                htmlURL: htmlURL,
                readAccessURL: readAccessURL,
                duration: duration,
                revision: revision,
                preservePlayhead: preservePlayhead
            )
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "hfPlayer")
    }
}

// MARK: - Coordinator (Structured Task Lifecycle + Debounced I/O)

enum VideoCreatorStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }
}

@MainActor
@Observable
final class VideoCreatorCoordinator {
    var status: VideoCreatorStatus = .idle
    var lastExportedFolder: URL? = nil

    private var activeTask: Task<Void, Never>? = nil
    private var activeToken: UUID? = nil
    private var draftSaveTask: Task<Void, Never>? = nil
    private var stageDebounceTask: Task<Void, Never>? = nil

    static func transcribe(
        script: String,
        isCurrent: () -> Bool,
        recognize: () async throws -> [TimedWord],
        generate: (String, [TimedWord]) async -> HyperframesStoryboard,
        apply: (String, [TimedWord], HyperframesStoryboard) -> VideoCreatorStatus
    ) async -> VideoCreatorStatus {
        do {
            let words = try await recognize()
            guard !Task.isCancelled, isCurrent() else { return .idle }
            guard !words.isEmpty else { return .failed("Could not transcribe speech from this clip. Check Speech Recognition permission or paste your script.") }
            let copy = script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? words.map(\.word).joined(separator: " ") : script
            let board = await generate(copy, words)
            guard !Task.isCancelled, isCurrent() else { return .idle }
            return apply(copy, words, board)
        } catch {
            return Task.isCancelled || !isCurrent() ? .idle : .failed(error.localizedDescription)
        }
    }

    func stagePreview(success: VideoCreatorStatus, stage: () throws -> Void, clearPreview: () -> Void) -> VideoCreatorStatus {
        do {
            try stage()
            return success
        } catch {
            clearPreview()
            let failure = VideoCreatorStatus.failed("Failed to stage the edited preview: \(error.localizedDescription)")
            status = failure
            return failure
        }
    }

    func runOperation(
        activity: String,
        replaceExisting: Bool = true,
        work: @escaping @MainActor () async -> VideoCreatorStatus
    ) {
        if !replaceExisting && status.isBusy { return }
        activeTask?.cancel()
        let token = UUID()
        activeToken = token
        status = .busy(activity)
        activeTask = Task { @MainActor [weak self] in
            let outcome = await work()
            guard let self, self.activeToken == token else { return }
            self.activeTask = nil
            self.activeToken = nil
            if Task.isCancelled {
                if case .busy = self.status { self.status = .idle }
                return
            }
            self.status = outcome
        }
    }

    func cancelActive() {
        activeTask?.cancel()
        activeTask = nil
        activeToken = nil
        if case .busy = status {
            status = .idle
        }
    }

    func cancelAll() {
        cancelActive()
        draftSaveTask?.cancel()
        draftSaveTask = nil
        stageDebounceTask?.cancel()
        stageDebounceTask = nil
    }

    func scheduleDraftSave(
        delayNanoseconds: UInt64 = 300_000_000,
        action: @escaping @MainActor () -> Void
    ) {
        draftSaveTask?.cancel()
        draftSaveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            action()
        }
    }

    func schedulePreviewStage(
        delayNanoseconds: UInt64 = 260_000_000,
        currentStoryboard: @escaping @MainActor () -> HyperframesStoryboard?,
        action: @escaping @MainActor (HyperframesStoryboard) -> Void
    ) {
        stageDebounceTask?.cancel()
        stageDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled, let latest = currentStoryboard() else { return }
            action(latest)
        }
    }
}

// MARK: - Seed Payload for Cross-App "Send to Video Creator"

struct VideoCreatorSeed: Equatable, Sendable {
    let id: UUID
    let copy: String
    let topic: String?
    let sourceVideoPath: String?

    init(copy: String, topic: String? = nil, sourceVideoPath: String? = nil) {
        self.id = UUID()
        self.copy = copy
        self.topic = topic
        self.sourceVideoPath = sourceVideoPath
    }
}

// MARK: - Isolated 60Hz Subviews (Preventing Parent Body Recomputation)

private func formatVideoTimecode(_ seconds: Double) -> String {
    let clamped = max(0, seconds)
    let mins = Int(clamped) / 60
    let secs = clamped.truncatingRemainder(dividingBy: 60)
    return String(format: "%02d:%04.1f", mins, secs)
}

private struct StageTransportControlsView: View {
    let controller: HyperframesStageController
    let storyboard: HyperframesStoryboard?
    let hasSourceVideo: Bool
    let hasStagedHTML: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    controller.togglePlay()
                } label: {
                    Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 14)
                }
                .buttonStyle(SwissPrimaryButtonStyle())
                .disabled(!hasStagedHTML)

                Button {
                    controller.restart()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(!hasStagedHTML)
                .help("Restart from 00:00")

                if hasSourceVideo {
                    Button {
                        controller.toggleMute()
                    } label: {
                        Image(systemName: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .help(controller.isMuted ? "Unmute source video" : "Mute source video")
                }

                Slider(
                    value: Binding(
                        get: { controller.currentTime },
                        set: { controller.seek(to: $0) }
                    ),
                    in: 0...max(1, controller.duration)
                )
                .disabled(!hasStagedHTML)

                Text("\(formatVideoTimecode(controller.currentTime)) / \(formatVideoTimecode(controller.duration))")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.ink)
                    .frame(width: 108, alignment: .trailing)
            }

            if let board = storyboard {
                multiTrackStrip(board)
            }
        }
        .padding(12)
        .background(SwissColor.surface)
        .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
    }

    private func multiTrackStrip(_ board: HyperframesStoryboard) -> some View {
        let total = max(1, board.durationSeconds)
        return VStack(alignment: .leading, spacing: 5) {
            timelineTrackRow(label: "T2 TITLES", total: total, color: SwissColor.ink) {
                board.beats.filter { $0.kind != .numberedPoint }.map { ($0.start, $0.duration, $0.keyword) }
            }
            timelineTrackRow(label: "T1 POINTS", total: total, color: SwissColor.accent) {
                board.beats.filter { $0.kind == .numberedPoint }.map { ($0.start, $0.duration, "#\($0.pointNumber ?? 1) \($0.keyword)") }
            }
            timelineTrackRow(label: "T0 PUNCH", total: total, color: SwissColor.positive) {
                board.punchIns.map { ($0.start, $0.duration, String(format: "%.2fx", $0.scale)) }
            }
        }
    }

    private func timelineTrackRow(
        label: String,
        total: Double,
        color: Color,
        segments: () -> [(start: Double, duration: Double, title: String)]
    ) -> some View {
        let items = segments()
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(SwissColor.inkTertiary)
                .frame(width: 62, alignment: .leading)

            GeometryReader { geo in
                let width = max(1, geo.size.width)
                ZStack(alignment: .leading) {
                    Rectangle().fill(SwissColor.canvas)
                    ForEach(Array(items.enumerated()), id: \.offset) { _, seg in
                        let x = (seg.start / total) * width
                        let w = max(14, (seg.duration / total) * width - 2)
                        Button {
                            controller.seek(to: seg.start + 0.15)
                        } label: {
                            Text(seg.title)
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .padding(.horizontal, 4)
                                .frame(width: w, height: 16, alignment: .leading)
                                .background(color.opacity(0.88))
                        }
                        .buttonStyle(.plain)
                        .offset(x: x)
                    }
                    let playX = (controller.currentTime / total) * width
                    Rectangle()
                        .fill(SwissColor.accent)
                        .frame(width: 1.5, height: 18)
                        .offset(x: playX)
                }
            }
            .frame(height: 18)
        }
    }
}

private struct StageBeatRowView: View {
    let beat: TeaserBeat
    let controller: HyperframesStageController
    let onSeek: @MainActor (Double) -> Void
    let onUpdateHeadline: @MainActor (String) -> Void
    let onUpdateKeyword: @MainActor (String) -> Void
    let onUpdateSubtitle: @MainActor (String) -> Void

    var body: some View {
        let isActive = controller.currentTime >= beat.start && controller.currentTime < beat.end
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    onSeek(beat.start + 0.15)
                } label: {
                    Text("\(formatVideoTimecode(beat.start))–\(formatVideoTimecode(beat.end))")
                        .font(SwissFont.microTabular)
                        .foregroundStyle(isActive ? .white : SwissColor.ink)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(isActive ? SwissColor.accent : SwissColor.surfaceMuted)
                }
                .buttonStyle(.plain)

                if let num = beat.pointNumber {
                    SwissTag(String(format: "POINT %02d", num), tone: .accent)
                } else {
                    SwissTag(beat.kind.rawValue)
                }

                Spacer()

                Text("Track \(beat.kind.trackIndex)")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            }

            HStack(spacing: 8) {
                TextField(
                    "Headline",
                    text: Binding(get: { beat.headline }, set: onUpdateHeadline)
                )
                .textFieldStyle(.plain)
                .font(SwissFont.bodyStrong)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }

                TextField(
                    "Keyword",
                    text: Binding(get: { beat.keyword }, set: onUpdateKeyword)
                )
                .textFieldStyle(.plain)
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(width: 130)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }

            if !beat.subtitle.isEmpty || beat.kind == .numberedPoint {
                TextField(
                    "Supporting subtitle (optional)",
                    text: Binding(get: { beat.subtitle }, set: onUpdateSubtitle)
                )
                .textFieldStyle(.plain)
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }
        }
        .padding(10)
        .background(isActive ? SwissColor.accent.opacity(0.08) : SwissColor.surface)
        .overlay {
            Rectangle().strokeBorder(isActive ? SwissColor.accent : SwissColor.hairline, lineWidth: 1)
        }
    }
}

// MARK: - Video Creator Workspace View

private enum StageInspectorTab: String, CaseIterable, Identifiable {
    case timeline = "Timeline Beats"
    case code = "HyperFrames HTML"

    var id: String { rawValue }
}

private struct SnippetQueryKey: Equatable {
    let videoCount: Int
    let topic: String?
    let kind: DiscoveredCopyKind
    let search: String
}

struct VideoCreatorView: View {
    let library: Library
    @Binding var incomingSeed: VideoCreatorSeed?

    @State private var coordinator = VideoCreatorCoordinator()
    @State private var prompt: String = HyperframesPromptDirectives.defaultOpenerPrompt
    @State private var script: String = ""
    @State private var selectedTopic: String? = nil
    @State private var copyFilterKind: DiscoveredCopyKind = .hook
    @State private var copySearchText: String = ""
    @State private var cachedSnippets: [DiscoveredCopySnippet] = []
    @State private var aspect: VideoAspectRatio = .vertical9x16
    @State private var style: TeaserVisualStyle = .swissEditorial
    @State private var sourceVideoPath: String? = nil
    @State private var transcribedWords: [TimedWord] = []

    @State private var storyboard: HyperframesStoryboard? = nil
    @State private var compiledBundle: HyperframesBundle? = nil
    @State private var stagedHTMLURL: URL? = nil
    @State private var stagedAccessURL: URL? = nil
    @State private var stageRevision: Int = 0
    @State private var preservePlayheadOnReload: Bool = false
    @State private var stageController = HyperframesStageController()

    @State private var inspectorTab: StageInspectorTab = .timeline
    @State private var showDiscoveredDrawer: Bool = true
    @State private var didBootstrap: Bool = false

    private var allTopics: [String] {
        DiscoveredCopyCollector.topics(in: library)
    }

    private var snippetQueryKey: SnippetQueryKey {
        SnippetQueryKey(
            videoCount: library.videos.count,
            topic: selectedTopic,
            kind: copyFilterKind,
            search: copySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
    }

    private var downloadedCatalogVideos: [Video] {
        library.videos
            .filter { $0.downloaded && $0.moviePath != nil }
            .sorted { ($0.views ?? -1) > ($1.views ?? -1) }
    }

    private var parsedDirectives: HyperframesPromptDirectives {
        HyperframesPromptParser.parse(prompt)
    }

    private var scriptWordCount: Int {
        script.split(whereSeparator: \.isWhitespace).count
    }

    private var estimatedSpeakingSeconds: Int {
        max(1, Int((Double(scriptWordCount) / 2.7).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            SwissHairline(strong: true)
            statusBanner
            HSplitView {
                leftAuthoringPane
                    .frame(minWidth: 390, idealWidth: 460, maxWidth: 580)
                rightStagePane
                    .frame(minWidth: 460, maxWidth: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(SwissColor.canvas)
        .onAppear {
            bootstrapIfNeeded()
            refreshDiscoveredSnippets()
            applyIncomingSeedIfPresent()
        }
        .onDisappear {
            stageController.pause()
            coordinator.cancelAll()
            persistDraftNow()
        }
        .onChange(of: snippetQueryKey) { _, _ in
            refreshDiscoveredSnippets()
        }
        .onChange(of: incomingSeed) { _, _ in
            applyIncomingSeedIfPresent()
        }
        .onChange(of: aspect) { _, newAspect in
            guard var current = storyboard else { return }
            current.aspect = newAspect
            commitStoryboard(current, preservePlayhead: true)
        }
        .onChange(of: style) { _, newStyle in
            guard var current = storyboard else { return }
            current.style = newStyle
            commitStoryboard(current, preservePlayhead: true)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("STORYTELLING STUDIO · HYPERFRAMES")
                    Text("Video Creator")
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                }

                Spacer()

                HStack(spacing: 8) {
                    Picker("Aspect", selection: $aspect) {
                        ForEach(VideoAspectRatio.allCases) { ratio in
                            Text(ratio.rawValue).tag(ratio)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 158)

                    Picker("Style", selection: $style) {
                        ForEach(TeaserVisualStyle.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 148)

                    Button("Export HyperFrames") {
                        exportHyperframesFolder()
                    }
                    .buttonStyle(SwissOutlineButtonStyle())
                    .disabled(storyboard == nil || coordinator.status.isBusy)

                    Button("Render MP4") {
                        renderMP4ViaCLI()
                    }
                    .buttonStyle(SwissOutlineButtonStyle())
                    .disabled(storyboard == nil || coordinator.status.isBusy)
                    .help("Optional: exports project and runs `npx hyperframes render` (only runs when clicked).")

                    Button(coordinator.status.isBusy ? "Building…" : "Generate Teaser") {
                        generateTeaser()
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .disabled(coordinator.status.isBusy)
                }
            }

            HStack(spacing: 8) {
                ForEach(parsedDirectives.badgeLabels, id: \.self) { badge in
                    SwissTag(badge, tone: badge == "No Terminal" ? .neutral : .accent)
                }
                Spacer()
                if let board = storyboard {
                    Text(board.generatedByModel ? "Apple Intelligence + HyperFrames" : "Deterministic HyperFrames Engine")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(SwissColor.surface)
    }

    @ViewBuilder
    private var statusBanner: some View {
        switch coordinator.status {
        case .idle:
            EmptyView()
        case .busy(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(SwissFont.microStrong).foregroundStyle(SwissColor.ink)
                Spacer()
                Button("Cancel") { coordinator.cancelActive() }
                    .buttonStyle(SwissLinkButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(SwissColor.surfaceMuted)
            SwissHairline()
        case .succeeded(let message):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(SwissColor.positive)
                Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.ink)
                Spacer()
                if let folder = coordinator.lastExportedFolder {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
                Button("Dismiss") { coordinator.status = .idle }
                    .buttonStyle(SwissLinkButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(SwissColor.positive.opacity(0.10))
            SwissHairline()
        case .failed(let message):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(SwissColor.accent)
                Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.ink)
                Spacer()
                Button("Dismiss") { coordinator.status = .idle }
                    .buttonStyle(SwissLinkButtonStyle())
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 8)
            .background(SwissColor.accent.opacity(0.10))
            SwissHairline()
        }
    }

    // MARK: - Left Authoring Pane

    private var leftAuthoringPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                discoveredCopySection
                SwissHairline()
                promptSection
                SwissHairline()
                scriptSection
                SwissHairline()
                sourceFootageSection
            }
            .padding(20)
        }
        .background(SwissColor.surface)
    }

    private var discoveredCopySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    withAnimation(SwissMotion.state) { showDiscoveredDrawer.toggle() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: showDiscoveredDrawer ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                        SwissKicker("DISCOVERED COPY LIBRARY")
                    }
                }
                .buttonStyle(.plain)

                Spacer()

                if !allTopics.isEmpty {
                    Picker("Niche", selection: $selectedTopic) {
                        Text("All niches").tag(String?.none)
                        ForEach(allTopics, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                Button("Auto-Draft Script") {
                    script = DiscoveredCopyCollector.autoDraftScript(from: library, topic: selectedTopic)
                    scheduleDraftSave()
                    generateTeaser()
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .help("Assemble a 30-second 3-point opener script from discovered hooks, opportunities, and VoC quotes.")
            }

            if showDiscoveredDrawer {
                HStack(spacing: 8) {
                    Picker("Source", selection: $copyFilterKind) {
                        ForEach(DiscoveredCopyKind.allCases) { kind in
                            Text(kind.rawValue).tag(kind)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                SwissSearchField(placeholder: "Filter discovered copy…", text: $copySearchText, width: 320)

                if cachedSnippets.isEmpty {
                    Text("No \(copyFilterKind.rawValue.lowercased()) found for this filter yet. Click Auto-Draft Script or paste your own copy below.")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SwissColor.canvas)
                        .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(cachedSnippets.prefix(18)) { snippet in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        SwissTag(snippet.title, tone: snippet.kind == .hook ? .accent : .neutral)
                                        Text(snippet.sourceLabel)
                                            .font(SwissFont.micro)
                                            .foregroundStyle(SwissColor.inkSecondary)
                                        if let badge = snippet.metricBadge {
                                            Text(badge)
                                                .font(SwissFont.microTabular)
                                                .foregroundStyle(SwissColor.inkTertiary)
                                        }
                                        Spacer()
                                        Button("+ Append") {
                                            appendCopy(snippet.body)
                                        }
                                        .buttonStyle(SwissLinkButtonStyle())
                                        Button("Use") {
                                            script = snippet.body
                                            if let t = snippet.topic { selectedTopic = t }
                                            scheduleDraftSave()
                                        }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    }
                                    Text(snippet.body)
                                        .font(SwissFont.micro)
                                        .foregroundStyle(SwissColor.ink)
                                        .lineLimit(3)
                                }
                                .padding(9)
                                .background(SwissColor.canvas)
                                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                            }
                        }
                    }
                    .frame(maxHeight: 195)
                }
            }
        }
    }

    private var promptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SwissKicker("HYPERFRAMES EDIT PROMPT")
                Spacer()
                Menu("Presets") {
                    ForEach(HyperframesPromptPreset.all) { preset in
                        Button(preset.name) {
                            prompt = preset.prompt
                            scheduleDraftSave()
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(SwissFont.microStrong)
            }

            TextEditor(text: $prompt)
                .font(.system(size: 12.5, weight: .regular))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 82)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                .onChange(of: prompt) { _, _ in scheduleDraftSave() }
        }
    }

    private var scriptSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SwissKicker("TEASER SCRIPT / SPOKEN COPY")
                Spacer()
                Text("\(scriptWordCount) words · ~\(estimatedSpeakingSeconds)s read")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(estimatedSpeakingSeconds > Int(parsedDirectives.targetDurationSeconds) + 6 ? SwissColor.accent : SwissColor.inkSecondary)
            }

            TextEditor(text: $script)
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 150, maxHeight: 230)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                .onChange(of: script) { _, _ in scheduleDraftSave() }

            Text("Tip: Use `1.`, `2.`, `3.` lines to trigger bold numbered-point graphic cards automatically.")
                .font(SwissFont.micro)
                .foregroundStyle(SwissColor.inkTertiary)
        }
    }

    private var sourceFootageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SwissKicker("OPTIONAL SOURCE FOOTAGE (TALKING HEAD / CLIP)")
                Spacer()
                if sourceVideoPath != nil {
                    Button("Clear") {
                        sourceVideoPath = nil
                        transcribedWords = []
                        scheduleDraftSave()
                        if var board = storyboard {
                            board.sourceVideoPath = nil
                            commitStoryboard(board, preservePlayhead: true)
                        }
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
            }

            HStack(spacing: 8) {
                Button("Choose Local Video…") {
                    chooseLocalVideoFile()
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))

                if !downloadedCatalogVideos.isEmpty {
                    Menu("From Catalog") {
                        ForEach(downloadedCatalogVideos.prefix(20)) { video in
                            Button("@\(video.handle) · \(String(video.name.prefix(34)))") {
                                sourceVideoPath = video.moviePath
                                transcribedWords = []
                                scheduleDraftSave()
                                if var board = storyboard {
                                    board.sourceVideoPath = video.moviePath
                                    commitStoryboard(board, preservePlayhead: true)
                                }
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .font(SwissFont.microStrong)
                }

                Spacer()

                if sourceVideoPath != nil {
                    Button("Transcribe Words") {
                        transcribeAttachedFootage()
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(coordinator.status.isBusy)
                    .help("Extracts word-level timestamps on-device so keyword titles & punch-ins lock onto your spoken words.")
                }
            }

            if let path = sourceVideoPath {
                HStack(spacing: 8) {
                    Image(systemName: "film").foregroundStyle(SwissColor.accent)
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(SwissFont.microStrong)
                        .foregroundStyle(SwissColor.ink)
                        .lineLimit(1)
                    Spacer()
                    if !transcribedWords.isEmpty {
                        SwissTag("\(transcribedWords.count) timed words", tone: .positive)
                    } else {
                        Text("Ready for punch-in overlay")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                }
                .padding(8)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            } else {
                Text("No clip attached — generating pure kinetic motion-graphics teaser (attach a talking-head clip anytime for CSS punch-in overlays).")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            }
        }
    }

    // MARK: - Right Live Stage & Timeline Inspector

    private var rightStagePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 12) {
                GeometryReader { geo in
                    let stageSize = fitAspectSize(container: geo.size, ratio: aspect.ratio)
                    ZStack {
                        Rectangle().fill(Color(red: 0.06, green: 0.07, blue: 0.09))
                        if stagedHTMLURL != nil {
                            HyperframesStageWebView(
                                controller: stageController,
                                htmlURL: stagedHTMLURL,
                                readAccessURL: stagedAccessURL,
                                duration: storyboard?.durationSeconds ?? parsedDirectives.targetDurationSeconds,
                                revision: stageRevision,
                                preservePlayhead: preservePlayheadOnReload
                            )
                            .frame(width: stageSize.width, height: stageSize.height)
                            .clipped()
                            .overlay {
                                Rectangle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                            }
                            .shadow(color: Color.black.opacity(0.35), radius: 18, y: 8)
                        } else {
                            VStack(spacing: 10) {
                                SwissKicker("HYPERFRAMES STAGE")
                                Text("Click Generate Teaser to preview")
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minHeight: 330, maxHeight: 470)

                StageTransportControlsView(
                    controller: stageController,
                    storyboard: storyboard,
                    hasSourceVideo: sourceVideoPath != nil,
                    hasStagedHTML: stagedHTMLURL != nil
                )
            }
            .padding(16)
            .background(SwissColor.canvas)

            SwissHairline(strong: true)

            HStack {
                SwissUnderlineTabs(
                    items: [
                        SwissUnderlineTabItem(StageInspectorTab.timeline, label: "Timeline Beats", count: storyboard?.beats.count ?? 0),
                        SwissUnderlineTabItem(StageInspectorTab.code, label: "HyperFrames HTML", count: nil),
                    ],
                    selection: $inspectorTab
                )
                Spacer()
                if inspectorTab == .code, let html = compiledBundle?.exportHTML {
                    Button("Copy index.html") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(html, forType: .string)
                        coordinator.status = .succeeded("Copied HyperFrames index.html to clipboard.")
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .padding(.bottom, 4)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 10)
            .background(SwissColor.surface)

            SwissHairline()

            if inspectorTab == .timeline {
                beatsInspectorList
            } else {
                htmlCodeInspector
            }
        }
    }

    private var beatsInspectorList: some View {
        ScrollView {
            if let board = storyboard {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(board.beats.enumerated()), id: \.element.id) { idx, beat in
                        StageBeatRowView(
                            beat: beat,
                            controller: stageController,
                            onSeek: { stageController.seek(to: $0) },
                            onUpdateHeadline: { newVal in updateBeatDebounced(at: idx) { $0.headline = newVal } },
                            onUpdateKeyword: { newVal in updateBeatDebounced(at: idx) { $0.keyword = newVal } },
                            onUpdateSubtitle: { newVal in updateBeatDebounced(at: idx) { $0.subtitle = newVal } }
                        )
                    }
                }
                .padding(16)
            } else {
                Text("Generate a teaser to inspect and edit timeline beats.")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkSecondary)
                    .padding(20)
            }
        }
        .background(SwissColor.surface)
    }

    private var htmlCodeInspector: some View {
        ScrollView {
            Text(compiledBundle?.exportHTML ?? "Generate a teaser to inspect HyperFrames index.html.")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(SwissColor.ink)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
        }
        .background(SwissColor.canvas)
    }

    // MARK: - Actions

    private func refreshDiscoveredSnippets() {
        let key = snippetQueryKey
        let byKind = DiscoveredCopyCollector.collect(from: library, topic: key.topic)
            .filter { $0.kind == key.kind }
        if key.search.isEmpty {
            cachedSnippets = byKind
        } else {
            cachedSnippets = byKind.filter {
                $0.title.lowercased().contains(key.search)
                    || $0.body.lowercased().contains(key.search)
                    || $0.sourceLabel.lowercased().contains(key.search)
            }
        }
    }

    private func bootstrapIfNeeded() {
        guard !didBootstrap else { return }
        didBootstrap = true
        if let saved = VideoCreatorWorkspaceIO.loadDraft() {
            prompt = saved.prompt
            script = saved.script
            selectedTopic = saved.topic
            aspect = saved.aspect
            style = saved.style
            sourceVideoPath = saved.sourceVideoPath
            if let board = saved.storyboard {
                commitStoryboard(board, saveDraft: false, preservePlayhead: false)
                return
            }
        }
        if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            script = DiscoveredCopyCollector.autoDraftScript(from: library, topic: selectedTopic)
        }
        let initial = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: script,
            prompt: prompt,
            topic: selectedTopic,
            aspect: aspect,
            style: style,
            sourceVideoPath: sourceVideoPath
        )
        commitStoryboard(initial, saveDraft: true, preservePlayhead: false)
    }

    private func applyIncomingSeedIfPresent() {
        guard let seed = incomingSeed else { return }
        incomingSeed = nil
        if let t = seed.topic { selectedTopic = t }
        if let v = seed.sourceVideoPath { sourceVideoPath = v }
        script = seed.copy
        persistDraftNow()
        generateTeaser(replaceExisting: true)
    }

    private func appendCopy(_ snippet: String) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        script = trimmed.isEmpty ? snippet : "\(trimmed)\n\(snippet)"
        scheduleDraftSave()
    }

    private func generateTeaser(replaceExisting: Bool = true) {
        let input = draftState
        let words = transcribedWords
        coordinator.runOperation(activity: "Building HyperFrames opener composition…", replaceExisting: replaceExisting) {
            let board = await HyperframesStoryboardGenerator.generate(
                script: input.script, prompt: input.prompt, topic: input.topic, aspect: input.aspect,
                style: input.style, sourceVideoPath: input.sourceVideoPath, transcribedWords: words
            )
            guard !Task.isCancelled, draftState == input, transcribedWords == words else { return .idle }
            let modeLabel = board.generatedByModel ? "Apple Intelligence" : "deterministic HyperFrames"
            let terminalNote = board.directives.noTerminalMode ? " (no terminal commands run)" : ""
            return commitStoryboard(board, success: .succeeded("Generated \(board.beats.count) beats + \(board.punchIns.count) punch-ins via \(modeLabel)\(terminalNote)."))
        }
    }

    /// Mutates in-memory beat immediately for smooth typing, then debounces disk staging + WebView reload
    /// while preserving the current playhead timestamp.
    private func updateBeatDebounced(at index: Int, mutate: (inout TeaserBeat) -> Void) {
        guard var board = storyboard, board.beats.indices.contains(index) else { return }
        mutate(&board.beats[index])
        storyboard = board
        coordinator.schedulePreviewStage(currentStoryboard: { storyboard }) { latest in
            commitStoryboard(latest, saveDraft: true, preservePlayhead: true)
        }
    }

    @discardableResult
    private func commitStoryboard(
        _ board: HyperframesStoryboard,
        saveDraft: Bool = true,
        preservePlayhead: Bool = false,
        success: VideoCreatorStatus = .idle
    ) -> VideoCreatorStatus {
        storyboard = board
        defer { if saveDraft { persistDraftNow() } }
        return coordinator.stagePreview(success: success) {
            let staged = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            compiledBundle = staged.bundle
            stagedHTMLURL = staged.htmlURL
            stagedAccessURL = staged.readAccessURL
            preservePlayheadOnReload = preservePlayhead
            stageRevision += 1
        } clearPreview: {
            compiledBundle = nil
            stagedHTMLURL = nil
            stagedAccessURL = nil
        }
    }

    private var draftState: VideoCreatorWorkspaceIO.DraftState {
        .init(prompt: prompt, script: script, topic: selectedTopic, aspect: aspect,
              style: style, sourceVideoPath: sourceVideoPath, storyboard: storyboard)
    }

    private func scheduleDraftSave() {
        coordinator.scheduleDraftSave { persistDraftNow() }
    }

    private func persistDraftNow() {
        VideoCreatorWorkspaceIO.saveDraft(draftState)
    }

    private func chooseLocalVideoFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose Source Video"
        panel.message = "Select a local talking-head or reference video clip for HyperFrames punch-ins and overlays."
        panel.prompt = "Attach Video"
        if let mediaFolder = library.mediaFolder {
            panel.directoryURL = URL(fileURLWithPath: mediaFolder, isDirectory: true)
        }
        panel.allowedContentTypes = [.movie]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                sourceVideoPath = url.path
                transcribedWords = []
                scheduleDraftSave()
                if var board = storyboard {
                    board.sourceVideoPath = url.path
                    commitStoryboard(board, saveDraft: true, preservePlayhead: true)
                }
            }
        }
    }

    private func transcribeAttachedFootage() {
        guard let path = sourceVideoPath else { return }
        let maxDuration = parsedDirectives.targetDurationSeconds + 2.0
        let input = draftState
        coordinator.runOperation(activity: "Transcribing spoken words on-device for timing sync…") {
            await VideoCreatorCoordinator.transcribe(
                script: input.script, isCurrent: { draftState == input },
                recognize: { try await VideoWordTranscriber.transcribeWords(from: URL(fileURLWithPath: path), maxDuration: maxDuration) },
                generate: { copy, words in
                    await HyperframesStoryboardGenerator.generate(
                        script: copy, prompt: input.prompt, topic: input.topic, aspect: input.aspect,
                        style: input.style, sourceVideoPath: path, transcribedWords: words
                    )
                },
                apply: { copy, words, board in
                    script = copy
                    transcribedWords = words
                    return commitStoryboard(board, success: .succeeded("Synced \(words.count) spoken words across \(board.beats.count) beats."))
                }
            )
        }
    }

    private func exportHyperframesFolder() {
        guard let board = storyboard else { return }
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)
        do {
            let projectDir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: parentDir)
            coordinator.lastExportedFolder = projectDir
            coordinator.status = .succeeded("Exported HyperFrames project to \(projectDir.path)")
        } catch {
            coordinator.status = .failed("Export failed: \(error.localizedDescription)")
        }
    }

    private func renderMP4ViaCLI() {
        guard let board = storyboard else { return }
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)
        let outputName = "\(HyperframesHTMLCompiler.slugify(board.title)).mp4"

        coordinator.runOperation(activity: "Exporting & running `npx hyperframes render`…") {
            do {
                let projectDir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: parentDir)
                let mp4URL = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: projectDir, outputFilename: outputName)
                if Task.isCancelled { return .idle }
                coordinator.lastExportedFolder = mp4URL
                return .succeeded("Rendered MP4 to \(mp4URL.lastPathComponent)")
            } catch is CancellationError {
                return .idle
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Layout Helper

    private func fitAspectSize(container: CGSize, ratio: Double) -> CGSize {
        let padW = max(120, container.width - 24)
        let padH = max(120, container.height - 20)
        if padW / padH > ratio {
            return CGSize(width: padH * ratio, height: padH)
        } else {
            return CGSize(width: padW, height: padW / ratio)
        }
    }
}
