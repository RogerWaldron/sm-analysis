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

    func load(htmlURL: URL, readAccessURL: URL, duration: Double, revision: Int) {
        self.duration = max(1, duration)
        guard let webView else { return }
        guard revision != loadedRevision else { return }
        loadedRevision = revision
        isReady = false
        isPlaying = false
        currentTime = 0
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
        Task { @MainActor [weak webView] in
            _ = try? await webView?.evaluateJavaScript("window.hfPlayer && window.hfPlayer.setMuted(\(mutedFlag));")
        }
    }
}

private struct HyperframesStageWebView: NSViewRepresentable {
    let controller: HyperframesStageController
    let htmlURL: URL?
    let readAccessURL: URL?
    let duration: Double
    let revision: Int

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
            controller.load(htmlURL: htmlURL, readAccessURL: readAccessURL, duration: duration, revision: revision)
        }
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.webView = webView
        if let htmlURL, let readAccessURL {
            controller.load(htmlURL: htmlURL, readAccessURL: readAccessURL, duration: duration, revision: revision)
        }
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: ()) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "hfPlayer")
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

// MARK: - Video Creator Workspace View

private enum StageInspectorTab: String, CaseIterable, Identifiable {
    case timeline = "Timeline Beats"
    case code = "HyperFrames HTML"

    var id: String { rawValue }
}

private enum VideoCreatorStatus: Equatable {
    case idle
    case busy(String)
    case succeeded(String)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }
}

struct VideoCreatorView: View {
    let library: Library
    @Binding var incomingSeed: VideoCreatorSeed?

    @State private var prompt: String = HyperframesPromptDirectives.defaultOpenerPrompt
    @State private var script: String = ""
    @State private var selectedTopic: String? = nil
    @State private var copyFilterKind: DiscoveredCopyKind = .hook
    @State private var copySearchText: String = ""
    @State private var aspect: VideoAspectRatio = .vertical9x16
    @State private var style: TeaserVisualStyle = .swissEditorial
    @State private var sourceVideoPath: String? = nil
    @State private var transcribedWords: [TimedWord] = []

    @State private var storyboard: HyperframesStoryboard? = nil
    @State private var compiledBundle: HyperframesBundle? = nil
    @State private var stagedHTMLURL: URL? = nil
    @State private var stagedAccessURL: URL? = nil
    @State private var stageRevision: Int = 0
    @State private var stageController = HyperframesStageController()

    @State private var inspectorTab: StageInspectorTab = .timeline
    @State private var status: VideoCreatorStatus = .idle
    @State private var lastExportedFolder: URL? = nil
    @State private var showDiscoveredDrawer: Bool = true
    @State private var didBootstrap: Bool = false

    private var allTopics: [String] {
        DiscoveredCopyCollector.topics(in: library)
    }

    private var discoveredSnippets: [DiscoveredCopySnippet] {
        let all = DiscoveredCopyCollector.collect(from: library, topic: selectedTopic)
            .filter { $0.kind == copyFilterKind }
        let q = copySearchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.lowercased().contains(q)
                || $0.body.lowercased().contains(q)
                || $0.sourceLabel.lowercased().contains(q)
        }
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
            applyIncomingSeedIfPresent()
        }
        .onChange(of: incomingSeed) { _, _ in
            applyIncomingSeedIfPresent()
        }
        .onChange(of: aspect) { _, newAspect in
            guard var current = storyboard else { return }
            current.aspect = newAspect
            commitStoryboard(current)
        }
        .onChange(of: style) { _, newStyle in
            guard var current = storyboard else { return }
            current.style = newStyle
            commitStoryboard(current)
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
                    .disabled(storyboard == nil || status.isBusy)

                    Button("Render MP4") {
                        renderMP4ViaCLI()
                    }
                    .buttonStyle(SwissOutlineButtonStyle())
                    .disabled(storyboard == nil || status.isBusy)
                    .help("Optional: exports project and runs `npx hyperframes render` (only runs when clicked).")

                    Button(status.isBusy ? "Building…" : "Generate Teaser") {
                        generateTeaser()
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .disabled(status.isBusy)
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
        switch status {
        case .idle:
            EmptyView()
        case .busy(let message):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(message).font(SwissFont.microStrong).foregroundStyle(SwissColor.ink)
                Spacer()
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
                if let folder = lastExportedFolder {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
                Button("Dismiss") { status = .idle }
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
                Button("Dismiss") { status = .idle }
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
                    persistDraft()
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

                if discoveredSnippets.isEmpty {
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
                            ForEach(discoveredSnippets.prefix(18)) { snippet in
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
                                            persistDraft()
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
                            persistDraft()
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
                .onChange(of: prompt) { _, _ in persistDraft() }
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
                .onChange(of: script) { _, _ in persistDraft() }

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
                        persistDraft()
                        if var board = storyboard {
                            board.sourceVideoPath = nil
                            commitStoryboard(board)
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
                                persistDraft()
                                if var board = storyboard {
                                    board.sourceVideoPath = video.moviePath
                                    commitStoryboard(board)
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
                    .disabled(status.isBusy)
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
            // Stage Preview Frame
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
                                revision: stageRevision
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

                transportAndTimelineBar
            }
            .padding(16)
            .background(SwissColor.canvas)

            SwissHairline(strong: true)

            // Inspector Tabs (Beats Editor / HyperFrames HTML)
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
                        status = .succeeded("Copied HyperFrames index.html to clipboard.")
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

    private var transportAndTimelineBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    stageController.togglePlay()
                } label: {
                    Image(systemName: stageController.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 14)
                }
                .buttonStyle(SwissPrimaryButtonStyle())
                .disabled(stagedHTMLURL == nil)

                Button {
                    stageController.restart()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
                .disabled(stagedHTMLURL == nil)
                .help("Restart from 00:00")

                if sourceVideoPath != nil {
                    Button {
                        stageController.toggleMute()
                    } label: {
                        Image(systemName: stageController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .help(stageController.isMuted ? "Unmute source video" : "Mute source video")
                }

                Slider(
                    value: Binding(
                        get: { stageController.currentTime },
                        set: { stageController.seek(to: $0) }
                    ),
                    in: 0...max(1, stageController.duration)
                )
                .disabled(stagedHTMLURL == nil)

                Text("\(formatTimecode(stageController.currentTime)) / \(formatTimecode(stageController.duration))")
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
                            stageController.seek(to: seg.start + 0.15)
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
                    // Playhead indicator
                    let playX = (stageController.currentTime / total) * width
                    Rectangle()
                        .fill(SwissColor.accent)
                        .frame(width: 1.5, height: 18)
                        .offset(x: playX)
                }
            }
            .frame(height: 18)
        }
    }

    private var beatsInspectorList: some View {
        ScrollView {
            if let board = storyboard {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(board.beats.enumerated()), id: \.element.id) { idx, beat in
                        beatRow(index: idx, beat: beat)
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

    private func beatRow(index: Int, beat: TeaserBeat) -> some View {
        let isActive = stageController.currentTime >= beat.start && stageController.currentTime < beat.end
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    stageController.seek(to: beat.start + 0.15)
                } label: {
                    Text("\(formatTimecode(beat.start))–\(formatTimecode(beat.end))")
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
                    text: Binding(
                        get: { beat.headline },
                        set: { newValue in updateBeat(at: index) { $0.headline = newValue } }
                    )
                )
                .textFieldStyle(.plain)
                .font(SwissFont.bodyStrong)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }

                TextField(
                    "Keyword",
                    text: Binding(
                        get: { beat.keyword },
                        set: { newValue in updateBeat(at: index) { $0.keyword = newValue } }
                    )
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
                    text: Binding(
                        get: { beat.subtitle },
                        set: { newValue in updateBeat(at: index) { $0.subtitle = newValue } }
                    )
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
                commitStoryboard(board, saveDraft: false)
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
        commitStoryboard(initial)
    }

    private func applyIncomingSeedIfPresent() {
        guard let seed = incomingSeed else { return }
        incomingSeed = nil
        if let t = seed.topic { selectedTopic = t }
        if let v = seed.sourceVideoPath { sourceVideoPath = v }
        if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            script = seed.copy
        } else {
            script = seed.copy
        }
        persistDraft()
        generateTeaser()
    }

    private func appendCopy(_ snippet: String) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        script = trimmed.isEmpty ? snippet : "\(trimmed)\n\(snippet)"
        persistDraft()
    }

    private func generateTeaser() {
        guard !status.isBusy else { return }
        status = .busy("Building HyperFrames opener composition…")
        let currentScript = script
        let currentPrompt = prompt
        let currentTopic = selectedTopic
        let currentAspect = aspect
        let currentStyle = style
        let currentSource = sourceVideoPath
        let currentWords = transcribedWords

        Task {
            let board = await HyperframesStoryboardGenerator.generate(
                script: currentScript,
                prompt: currentPrompt,
                topic: currentTopic,
                aspect: currentAspect,
                style: currentStyle,
                sourceVideoPath: currentSource,
                transcribedWords: currentWords
            )
            await MainActor.run {
                commitStoryboard(board)
                let modeLabel = board.generatedByModel ? "Apple Intelligence" : "deterministic HyperFrames"
                let terminalNote = board.directives.noTerminalMode ? " (no terminal commands run)" : ""
                status = .succeeded("Generated \(board.beats.count) beats + \(board.punchIns.count) punch-ins via \(modeLabel)\(terminalNote).")
            }
        }
    }

    private func updateBeat(at index: Int, mutate: (inout TeaserBeat) -> Void) {
        guard var board = storyboard, board.beats.indices.contains(index) else { return }
        mutate(&board.beats[index])
        commitStoryboard(board)
    }

    private func commitStoryboard(_ board: HyperframesStoryboard, saveDraft: Bool = true) {
        storyboard = board
        do {
            let staged = try VideoCreatorWorkspaceIO.stagePreview(storyboard: board)
            compiledBundle = staged.bundle
            stagedHTMLURL = staged.htmlURL
            stagedAccessURL = staged.readAccessURL
            stageRevision += 1
        } catch {
            status = .failed("Failed to stage HyperFrames preview: \(error.localizedDescription)")
        }
        if saveDraft {
            persistDraft()
        }
    }

    private func persistDraft() {
        VideoCreatorWorkspaceIO.saveDraft(
            VideoCreatorWorkspaceIO.DraftState(
                prompt: prompt,
                script: script,
                topic: selectedTopic,
                aspect: aspect,
                style: style,
                sourceVideoPath: sourceVideoPath,
                storyboard: storyboard
            )
        )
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
                persistDraft()
                if var board = storyboard {
                    board.sourceVideoPath = url.path
                    commitStoryboard(board)
                }
            }
        }
    }

    private func transcribeAttachedFootage() {
        guard let path = sourceVideoPath, !status.isBusy else { return }
        let maxDuration = parsedDirectives.targetDurationSeconds + 2.0
        status = .busy("Transcribing spoken words on-device for timing sync…")
        Task {
            let words = await VideoWordTranscriber.transcribeWords(
                from: URL(fileURLWithPath: path),
                maxDuration: maxDuration
            )
            await MainActor.run {
                if words.isEmpty {
                    status = .failed("Could not transcribe speech from this clip. Check macOS Speech Recognition permission or paste your script directly.")
                    return
                }
                transcribedWords = words
                if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    script = words.map(\.word).joined(separator: " ")
                }
                status = .idle
                generateTeaser()
            }
        }
    }

    private func exportHyperframesFolder() {
        guard let board = storyboard else { return }
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)
        do {
            let projectDir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: parentDir)
            lastExportedFolder = projectDir
            status = .succeeded("Exported HyperFrames project to \(projectDir.path)")
        } catch {
            status = .failed("Export failed: \(error.localizedDescription)")
        }
    }

    private func renderMP4ViaCLI() {
        guard let board = storyboard, !status.isBusy else { return }
        status = .busy("Exporting & running `npx hyperframes render`…")
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)
        let outputName = "\(HyperframesHTMLCompiler.slugify(board.title)).mp4"
        Task {
            do {
                let projectDir = try VideoCreatorWorkspaceIO.exportProject(storyboard: board, to: parentDir)
                let mp4URL = try await VideoCreatorWorkspaceIO.renderMP4(projectDir: projectDir, outputFilename: outputName)
                await MainActor.run {
                    lastExportedFolder = mp4URL
                    status = .succeeded("Rendered MP4 to \(mp4URL.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    status = .failed(error.localizedDescription)
                }
            }
        }
    }

    // MARK: - Formatting Helpers

    private func fitAspectSize(container: CGSize, ratio: Double) -> CGSize {
        let padW = max(120, container.width - 24)
        let padH = max(120, container.height - 20)
        if padW / padH > ratio {
            return CGSize(width: padH * ratio, height: padH)
        } else {
            return CGSize(width: padW, height: padW / ratio)
        }
    }

    private func formatTimecode(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped.truncatingRemainder(dividingBy: 60)
        return String(format: "%02d:%04.1f", mins, secs)
    }
}
