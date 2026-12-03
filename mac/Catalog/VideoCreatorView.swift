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
    private(set) var isReady = false
    private(set) var failure: String?

    private weak var webView: WKWebView?
    private var preview: VideoCreatorWorkspaceIO.StagedPreview?
    private var loadedURL: URL?
    private var navigation: WKNavigation?
    private var documentID = UUID()

    func load(in view: WKWebView, preview: VideoCreatorWorkspaceIO.StagedPreview, duration: Double, preservePlayhead: Bool = false) {
        let sameRevision = preview.htmlURL == loadedURL
        guard view !== webView || !sameRevision else { return }
        pause()
        self.duration = max(1, duration)
        currentTime = preservePlayhead || sameRevision ? min(currentTime, self.duration) : 0
        webView = view
        self.preview = preview
        loadedURL = preview.htmlURL
        documentID = UUID()
        failure = nil
        isReady = false
        isPlaying = false
        navigation = view.loadFileURL(preview.htmlURL, allowingReadAccessTo: preview.readAccessURL)
        if navigation == nil { fail("The preview could not start loading.") }
    }

    func detach(_ view: WKWebView) {
        guard view === webView else { return }
        pause()
        webView = nil
        preview = nil
        failure = nil
        navigation = nil
        isReady = false
        isPlaying = false
    }

    private func fail(_ message: String) {
        documentID = UUID()
        navigation = nil
        isReady = false
        isPlaying = false
        failure = message
    }

    private func navigationFailed(_ view: WKWebView, _ load: WKNavigation?, _ error: Error) {
        guard view === webView, let load, load === navigation else { return }
        fail(error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation, error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        navigationFailed(webView, navigation, error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard webView === self.webView, navigation != nil else { return }
        fail("The preview player stopped unexpectedly.")
    }

    func togglePlay() {
        guard isReady else { return }
        webView?.evaluateJavaScript("window.hfPlayer.toggle();")
    }

    func pause() {
        guard isReady else { return }
        webView?.evaluateJavaScript("window.hfPlayer.pause();")
    }

    func seek(to seconds: Double) {
        guard isReady, seconds.isFinite else { return }
        currentTime = max(0, min(duration, seconds))
        webView?.evaluateJavaScript("window.hfPlayer.seek(\(currentTime));")
    }

    func restart() {
        guard isReady else { return }
        webView?.evaluateJavaScript("window.hfPlayer.seek(0); window.hfPlayer.play();")
    }

    func toggleMute() {
        guard isReady else { return }
        isMuted.toggle()
        webView?.evaluateJavaScript("window.hfPlayer.setMuted(\(isMuted));")
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let sender = message.webView, sender === webView, message.frameInfo.isMainFrame,
              message.name == "hfPlayer", let body = message.body as? [String: Any],
              body["documentID"] as? String == documentID.uuidString,
              let time = body["time"] as? Double, time.isFinite,
              let playing = body["playing"] as? Bool else { return }
        currentTime = min(duration, max(0, time))
        if let message = body["failure"] as? String { fail(message); return }
        isPlaying = playing
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView, let navigation, navigation === self.navigation else { return }
        let id = documentID
        let initialize = """
        window.hfDocumentID = '\(id.uuidString)';
        window.hfPlayer.setMuted(\(isMuted));
        window.hfPlayer.seek(\(currentTime));
        """
        webView.evaluateJavaScript(initialize) { [weak self, weak webView] _, error in
            guard let self, let webView, webView === self.webView, id == documentID else { return }
            if let error { fail("The preview player could not start. \(error.localizedDescription)") }
            else { isReady = true }
        }
    }
}

private struct HyperframesStageWebView: NSViewRepresentable {
    let controller: HyperframesStageController
    let preview: VideoCreatorWorkspaceIO.StagedPreview
    let duration: Double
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
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        controller.load(in: webView, preview: preview, duration: duration, preservePlayhead: preservePlayhead)
    }

    func makeCoordinator() -> HyperframesStageController { controller }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: HyperframesStageController) {
        coordinator.detach(nsView)
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "hfPlayer")
    }
}

// MARK: - Coordinator (Structured Task Lifecycle + Debounced I/O)

enum VideoCreatorStatus: Equatable, Sendable {
    case idle
    case busy(String)
    case succeeded(String, artifact: URL? = nil)
    case failed(String)

    var isBusy: Bool {
        if case .busy = self { return true }
        return false
    }
}

@MainActor
@Observable
final class VideoCreatorCoordinator {
    private(set) var status: VideoCreatorStatus = .idle
    private(set) var previewFailure: String?
    private(set) var preview: VideoCreatorWorkspaceIO.StagedPreview?
    private let stager = VideoCreatorWorkspaceIO.PreviewStager()
    private var preparation: Task<Void, Never>?
    var isPreparingPreview: Bool { preparation != nil }

    private struct Operation {
        let token: UUID
        let task: Task<Void, Never>
        let dependsOnDraft: Bool
    }
    private var active: Operation?
    private var sourceChoice: UUID?
    private var draftSaveTask: Task<Void, Never>? = nil
    private var stageDebounceTask: Task<Void, Never>? = nil
    private var pendingPreviewStage: (@MainActor () -> Void)?

    static func transcribe(
        script: String,
        duration: Double,
        isCurrent: () -> Bool,
        recognize: () async throws -> [TimedWord],
        generate: (String, [TimedWord]) async -> HyperframesStoryboard,
        apply: (String, [TimedWord], HyperframesStoryboard) -> Void
    ) async -> VideoCreatorStatus {
        do {
            guard !Task.isCancelled, isCurrent() else { return .idle }
            let words = try await recognize()
            guard !Task.isCancelled, isCurrent() else { return .idle }
            let playable = TimedWord.timeline(words, within: duration)
            guard !playable.isEmpty else { return .failed("No speech was recognized within this teaser. Try a longer duration or paste your script.") }
            let copy = script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? playable.map(\.word).joined(separator: " ") : script
            let board = await generate(copy, playable)
            guard !Task.isCancelled, isCurrent() else { return .idle }
            apply(copy, words, board)
            return .succeeded("Synced \(playable.count) spoken words across \(board.beats.count) beats.")
        } catch {
            return Task.isCancelled || !isCurrent() ? .idle : .failed(error.localizedDescription)
        }
    }

    @discardableResult
    func exportProject(_ board: HyperframesStoryboard, to parentDir: URL) -> Task<Void, Never>? {
        runOperation(activity: "Exporting HyperFrames project…") {
            do {
                let projectDir = try await VideoCreatorWorkspaceIO.exportFolder(storyboard: board, to: parentDir)
                return .succeeded("Exported HyperFrames project to \(projectDir.path)", artifact: projectDir)
            } catch {
                return .failed("Export failed: \(error.localizedDescription)")
            }
        }
    }

    func preparePreview(_ board: HyperframesStoryboard) {
        preparePreview { [stager] in try await stager.stage(board) }
    }

    @discardableResult
    func preparePreview(
        using prepare: @escaping @MainActor () async throws -> VideoCreatorWorkspaceIO.StagedPreview
    ) -> Task<Void, Never> {
        preparation?.cancel()
        preview = nil
        previewFailure = nil
        let task = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            do {
                let stage = try await prepare()
                guard !Task.isCancelled else { return }
                self?.preview = stage
            } catch {
                guard !Task.isCancelled else { return }
                self?.previewFailure = "Preview unavailable. \(error.localizedDescription)"
            }
            self?.preparation = nil
        }
        preparation = task
        return task
    }

    func copyHTML(_ html: String?, write: (String) -> Bool) {
        guard !status.isBusy, let html else { return }
        status = write(html) ? .succeeded("Copied HyperFrames index.html to clipboard.")
                             : .failed("Could not copy index.html to the clipboard.")
    }

    func autoDraft(_ action: () -> Void) {
        guard !status.isBusy else { return }
        action()
    }

    func dismissStatus() {
        guard !status.isBusy else { return }
        status = .idle
    }

    func beginSourceChoice() -> UUID {
        let id = UUID()
        sourceChoice = id
        return id
    }

    func finishSourceChoice(_ id: UUID, path: String?, attach: (String) -> Void) {
        guard sourceChoice == id else { return }
        sourceChoice = nil
        if let path { attach(path) }
    }

    func discardSourceChoice() { sourceChoice = nil }

    func draftChanged() {
        if active?.dependsOnDraft == true { cancelActive() }
    }

    func draftText(_ field: Binding<String>, save: @escaping @MainActor () -> Void) -> Binding<String> {
        draftField(field, equal: { $0.utf8.elementsEqual($1.utf8) }, save: save)
    }

    func draftTopic(_ field: Binding<String?>, save: @escaping @MainActor () -> Void) -> Binding<String?> {
        draftField(field, equal: ==, save: save)
    }

    private func draftField<Value>(_ field: Binding<Value>, equal: @escaping (Value, Value) -> Bool,
                                   save: @escaping @MainActor () -> Void) -> Binding<Value> {
        Binding(get: { field.wrappedValue }, set: { next in
            guard !equal(field.wrappedValue, next) else { return }
            self.draftChanged()
            field.wrappedValue = next
            self.scheduleDraftSave(action: save)
        })
    }

    @discardableResult
    func runOperation(
        activity: String,
        replaceExisting: Bool = false,
        dependsOnDraft: Bool = false,
        work: @escaping @MainActor () async -> VideoCreatorStatus
    ) -> Task<Void, Never>? {
        if !replaceExisting && status.isBusy { return nil }
        active?.task.cancel()
        let token = UUID()
        status = .busy(activity)
        let task = Task { @MainActor [weak self] in
            let outcome: VideoCreatorStatus = Task.isCancelled ? .idle : await work()
            guard let self, self.active?.token == token else { return }
            self.active = nil
            self.status = Task.isCancelled ? .idle : outcome
        }
        active = Operation(token: token, task: task, dependsOnDraft: dependsOnDraft)
        return task
    }

    func cancelActive() {
        active?.task.cancel()
        active = nil
        if case .busy = status {
            status = .idle
        }
    }

    func finishEditing() {
        discardSourceChoice()
        cancelActive()
        draftSaveTask?.cancel()
        draftSaveTask = nil
        flushPreviewStage()
        preparation?.cancel()
        preparation = nil
    }

    func discardPendingPreviewStage() {
        stageDebounceTask?.cancel()
        stageDebounceTask = nil
        pendingPreviewStage = nil
    }

    func flushPreviewStage() {
        let action = pendingPreviewStage
        discardPendingPreviewStage()
        action?()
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
        pendingPreviewStage = {
            if let latest = currentStoryboard() { action(latest) }
        }
        stageDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            self?.flushPreviewStage()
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

    func draft(replacing previous: VideoCreatorWorkspaceIO.DraftState) -> VideoCreatorWorkspaceIO.DraftState {
        let words = sourceVideoPath == previous.sourceVideoPath ? previous.sourceWords : []
        let board = HyperframesStoryboardGenerator.deterministicStoryboard(
            script: copy, prompt: previous.prompt, topic: topic, aspect: previous.aspect, style: previous.style,
            sourceVideoPath: sourceVideoPath, transcribedWords: words, id: id.uuidString
        )
        return .init(prompt: previous.prompt, script: copy, topic: topic, aspect: previous.aspect, style: previous.style,
                     sourceVideoPath: sourceVideoPath, storyboard: board, transcribedWords: words)
    }
}

// MARK: - Isolated 60Hz Subviews (Preventing Parent Body Recomputation)

func formatVideoTimecode(_ seconds: Double) -> String {
    guard seconds.isFinite, let tenths = Int(exactly: (max(0, seconds) * 10).rounded()) else { return "--:--.-" }
    return String(format: "%02lld:%02lld.%lld", tenths / 600, (tenths / 10) % 60, tenths % 10)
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

                Button {
                    controller.restart()
                } label: {
                    Image(systemName: "backward.end.fill")
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))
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

                Text("\(formatVideoTimecode(controller.currentTime)) / \(formatVideoTimecode(controller.duration))")
                    .font(SwissFont.microTabular)
                    .foregroundStyle(SwissColor.ink)
                    .frame(width: 108, alignment: .trailing)
            }

            if let board = storyboard {
                multiTrackStrip(board)
            }
        }
        .disabled(!controller.isReady || !hasStagedHTML)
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

struct StageBeatRowView: View {
    let currentBeat: @MainActor () -> TeaserBeat
    let controller: HyperframesStageController
    let onSeek: @MainActor (Double) -> Void
    let onEdit: @MainActor (TeaserBeat.CopyField, String) -> Void

    var roleBadge: SwissTag {
        let beat = currentBeat()
        return beat.kind == .numberedPoint ? SwissTag("POINT \(beat.pointLabel)", tone: .accent) : SwissTag(beat.kind.rawValue)
    }

    private func text(_ field: TeaserBeat.CopyField) -> Binding<String> {
        Binding(get: { currentBeat()[keyPath: field.keyPath] }, set: { onEdit(field, $0) })
    }

    var body: some View {
        let beat = currentBeat()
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
                .disabled(!controller.isReady)

                roleBadge

                Spacer()

                Text("Track \(beat.kind.trackIndex)")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.inkTertiary)
            }

            HStack(spacing: 8) {
                TextField(
                    "Headline",
                    text: text(.headline)
                )
                .textFieldStyle(.plain)
                .font(SwissFont.bodyStrong)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }

                TextField(
                    "Keyword",
                    text: text(.keyword)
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

            TextField(
                "Supporting subtitle (optional)",
                text: text(.subtitle)
            )
            .textFieldStyle(.plain)
            .font(SwissFont.micro)
            .foregroundStyle(SwissColor.inkSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(SwissColor.canvas)
            .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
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

struct VideoCreatorView: View {
    let library: Library
    @Binding var incomingSeed: VideoCreatorSeed?
    var draftDefaults: UserDefaults = .standard

    @State private var coordinator = VideoCreatorCoordinator()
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
    private var preview: VideoCreatorWorkspaceIO.StagedPreview? { coordinator.preview }
    private var compiledBundle: HyperframesBundle? { preview?.bundle }
    @State private var preservePlayheadOnReload: Bool = false
    @State private var stageController = HyperframesStageController()

    @State private var inspectorTab: StageInspectorTab = .timeline
    @State private var showDiscoveredDrawer: Bool = true
    @State private var didBootstrap: Bool = false

    private var allTopics: [String] {
        DiscoveredCopyCollector.topics(in: library)
    }

    static func sourceChoices(in library: Library) -> ArraySlice<Video> {
        library.videos
            .filter { $0.downloaded && $0.moviePath != nil }
            .sorted(by: Video.byViewsThenKey)
            .prefix(20)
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
            if let failure = coordinator.previewFailure ?? stageController.failure {
                HStack {
                    Text(failure).font(SwissFont.micro).foregroundStyle(SwissColor.accent)
                    Button("Retry Preview") {
                        if let storyboard { commitStoryboard(storyboard, preservePlayhead: true) }
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
            }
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
        }
        .onDisappear {
            stageController.pause()
            coordinator.finishEditing()
            persistDraftNow()
        }
        .onChange(of: incomingSeed) { _, _ in
            applyIncomingSeedIfPresent()
        }
    }

    private func presentationField<Value: Equatable>(
        _ field: Binding<Value>, _ key: WritableKeyPath<HyperframesStoryboard, Value>
    ) -> Binding<Value> {
        Binding(get: { field.wrappedValue }, set: { next in
            guard field.wrappedValue != next else { return }
            coordinator.draftChanged()
            field.wrappedValue = next
            guard var board = storyboard else { scheduleDraftSave(); return }
            board[keyPath: key] = next
            commitStoryboard(board, preservePlayhead: true)
        })
    }

    private func copyField(_ field: Binding<String>) -> Binding<String> {
        coordinator.draftText(field, save: persistDraftNow)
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
                    Picker("Aspect", selection: presentationField($aspect, \.aspect)) {
                        ForEach(VideoAspectRatio.allCases) { ratio in
                            Text(ratio.rawValue).tag(ratio)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 158)

                    Picker("Style", selection: presentationField($style, \.style)) {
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
        case .succeeded(let message, let artifact):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(SwissColor.positive)
                Text(message).font(SwissFont.micro).foregroundStyle(SwissColor.ink)
                Spacer()
                if let artifact {
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([artifact])
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
                Button("Dismiss") { coordinator.dismissStatus() }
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
                Button("Dismiss") { coordinator.dismissStatus() }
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

                let topics = allTopics
                if !topics.isEmpty {
                    Picker("Niche", selection: coordinator.draftTopic($selectedTopic, save: persistDraftNow)) {
                        Text("All niches").tag(String?.none)
                        ForEach(topics, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .labelsHidden()
                    .frame(width: 120)
                }

                Button("Auto-Draft Script") {
                    coordinator.autoDraft {
                        script = DiscoveredCopyCollector.autoDraftScript(from: library, topic: selectedTopic)
                        scheduleDraftSave()
                        generateTeaser()
                    }
                }
                .disabled(coordinator.status.isBusy)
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

                let snippets = DiscoveredCopyCollector.visibleSnippets(in: library, topic: selectedTopic, kind: copyFilterKind, search: copySearchText)
                if snippets.isEmpty {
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
                            ForEach(snippets.prefix(18)) { snippet in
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
                                            coordinator.draftChanged()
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
                            copyField($prompt).wrappedValue = preset.prompt
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .font(SwissFont.microStrong)
            }

            TextEditor(text: copyField($prompt))
                .font(.system(size: 12.5, weight: .regular))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 82)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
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

            TextEditor(text: copyField($script))
                .font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 150, maxHeight: 230)
                .background(SwissColor.canvas)
                .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }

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
                        replaceSourceFootage(nil)
                    }
                    .buttonStyle(SwissLinkButtonStyle())
                }
            }

            HStack(spacing: 8) {
                Button("Choose Local Video…") {
                    chooseLocalVideoFile()
                }
                .buttonStyle(SwissOutlineButtonStyle(compact: true))

                let choices = Self.sourceChoices(in: library)
                if !choices.isEmpty {
                    Menu("From Catalog") {
                        ForEach(choices) { video in
                            Button("@\(video.handle) · \(String(video.name.prefix(34)))") {
                                replaceSourceFootage(video.moviePath)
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
                        if let preview {
                            HyperframesStageWebView(
                                controller: stageController,
                                preview: preview,
                                duration: storyboard?.durationSeconds ?? parsedDirectives.targetDurationSeconds,
                                preservePlayhead: preservePlayheadOnReload
                            )
                            .frame(width: stageSize.width, height: stageSize.height)
                            .clipped()
                            .overlay {
                                Rectangle().strokeBorder(Color.white.opacity(0.14), lineWidth: 1)
                            }
                            .shadow(color: Color.black.opacity(0.35), radius: 18, y: 8)
                        } else if coordinator.isPreparingPreview {
                            ProgressView("Preparing preview…")
                                .colorScheme(.dark)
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
                    hasStagedHTML: preview != nil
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
                    selection: Binding(get: { inspectorTab }, set: { tab in
                        if tab == .code { coordinator.flushPreviewStage() }
                        inspectorTab = tab
                    })
                )
                Spacer()
                if inspectorTab == .code, compiledBundle != nil {
                    Button("Copy index.html") {
                        coordinator.copyHTML(compiledBundle?.exportHTML) { html in
                            NSPasteboard.general.clearContents()
                            return NSPasteboard.general.setString(html, forType: .string)
                        }
                    }
                    .disabled(coordinator.status.isBusy)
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
                    ForEach(board.beats) { beat in
                        StageBeatRowView(
                            currentBeat: {
                                guard let latest = storyboard, let index = latest.beatIndex(beat.id, from: board) else { return beat }
                                return latest.beats[index]
                            },
                            controller: stageController,
                            onSeek: { stageController.seek(to: $0) },
                            onEdit: { updateBeat(beat.id, from: board, field: $0, to: $1) }
                        )
                    }
                }
                .id(board.generatedByModel)
                .id(board.id)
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

    private func bootstrapIfNeeded() {
        guard !didBootstrap else {
            applyIncomingSeedIfPresent()
            if preview == nil, !coordinator.isPreparingPreview, let storyboard {
                coordinator.preparePreview(storyboard)
            }
            return
        }
        didBootstrap = true
        let saved = VideoCreatorWorkspaceIO.loadDraft(defaults: draftDefaults)
        if incomingSeed != nil {
            applyIncomingSeedIfPresent(replacing: saved)
            return
        }
        if let saved {
            openDraft(saved, saveDraft: false)
            if saved.storyboard != nil { return }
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
            sourceVideoPath: sourceVideoPath,
            transcribedWords: transcribedWords
        )
        commitStoryboard(initial, saveDraft: true, preservePlayhead: false)
    }

    private func openDraft(_ draft: VideoCreatorWorkspaceIO.DraftState, saveDraft: Bool) {
        coordinator.discardSourceChoice()
        prompt = draft.prompt
        script = draft.script
        selectedTopic = draft.topic
        aspect = draft.aspect
        style = draft.style
        sourceVideoPath = draft.sourceVideoPath
        transcribedWords = draft.sourceWords
        if let board = draft.storyboard { commitStoryboard(board, saveDraft: saveDraft) }
    }

    private func applyIncomingSeedIfPresent(replacing previous: VideoCreatorWorkspaceIO.DraftState? = nil) {
        guard let seed = incomingSeed else { return }
        incomingSeed = nil
        let draft = seed.draft(replacing: previous ?? draftState)
        openDraft(draft, saveDraft: true)
        generateTeaser(refining: draft.storyboard)
    }

    private func appendCopy(_ snippet: String) {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        copyField($script).wrappedValue = trimmed.isEmpty ? snippet : "\(trimmed)\n\(snippet)"
    }

    private func generateTeaser(refining initial: HyperframesStoryboard? = nil) {
        let input = draftState
        coordinator.runOperation(activity: "Building HyperFrames opener composition…",
                                 replaceExisting: initial != nil, dependsOnDraft: true) {
            guard !Task.isCancelled else { return .idle }
            let board = if let initial {
                await HyperframesStoryboardGenerator.refining(initial)
            } else {
                await HyperframesStoryboardGenerator.generate(
                    script: input.script, prompt: input.prompt, topic: input.topic, aspect: input.aspect,
                    style: input.style, sourceVideoPath: input.sourceVideoPath, transcribedWords: input.sourceWords
                )
            }
            guard !Task.isCancelled, draftState == input else { return .idle }
            let modeLabel = board.generatedByModel ? "Apple Intelligence" : "deterministic HyperFrames"
            let terminalNote = board.directives.noTerminalMode ? " (no terminal commands run)" : ""
            let success = VideoCreatorStatus.succeeded("Generated \(board.beats.count) beats + \(board.punchIns.count) punch-ins via \(modeLabel)\(terminalNote).")
            if board == initial, preview != nil || coordinator.isPreparingPreview { return success }
            commitStoryboard(board, preservePlayhead: initial != nil)
            return success
        }
    }

    /// Mutates in-memory beat immediately for smooth typing, then debounces disk staging + WebView reload
    /// while preserving the current playhead timestamp.
    private func updateBeat(
        _ id: String, from origin: HyperframesStoryboard, field: TeaserBeat.CopyField, to value: String
    ) {
        guard var board = storyboard, board.editBeat(id, from: origin, field: field, to: value) else { return }
        coordinator.draftChanged()
        storyboard = board
        coordinator.schedulePreviewStage(currentStoryboard: { storyboard }) { latest in
            commitStoryboard(latest, saveDraft: true, preservePlayhead: true)
        }
        if inspectorTab == .code { coordinator.flushPreviewStage() }
    }

    private func commitStoryboard(
        _ board: HyperframesStoryboard,
        saveDraft: Bool = true,
        preservePlayhead: Bool = false
    ) {
        coordinator.discardPendingPreviewStage()
        storyboard = board
        if saveDraft { persistDraftNow() }
        preservePlayheadOnReload = preservePlayhead
        coordinator.preparePreview(board)
    }

    private var draftState: VideoCreatorWorkspaceIO.DraftState {
        .init(prompt: prompt, script: script, topic: selectedTopic, aspect: aspect,
              style: style, sourceVideoPath: sourceVideoPath, storyboard: storyboard, transcribedWords: transcribedWords)
    }

    private func scheduleDraftSave() {
        coordinator.scheduleDraftSave { persistDraftNow() }
    }

    private func persistDraftNow() {
        VideoCreatorWorkspaceIO.saveDraft(draftState, defaults: draftDefaults)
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
        let choice = coordinator.beginSourceChoice()
        panel.begin { response in
            coordinator.finishSourceChoice(choice, path: response == .OK ? panel.url?.path : nil) {
                replaceSourceFootage($0)
            }
        }
    }

    private func replaceSourceFootage(_ path: String?) {
        coordinator.discardSourceChoice()
        guard sourceVideoPath != path else { return }
        coordinator.draftChanged()
        sourceVideoPath = path
        transcribedWords = []
        if let board = storyboard {
            commitStoryboard(HyperframesStoryboardGenerator.replacingSource(in: board, with: path),
                             saveDraft: true, preservePlayhead: true)
        } else {
            scheduleDraftSave()
        }
    }

    private func transcribeAttachedFootage() {
        guard let path = sourceVideoPath else { return }
        let duration = parsedDirectives.targetDurationSeconds
        let input = draftState
        coordinator.runOperation(activity: "Transcribing spoken words on-device for timing sync…",
                                 dependsOnDraft: true) {
            await VideoCreatorCoordinator.transcribe(
                script: input.script, duration: duration, isCurrent: { draftState == input },
                recognize: { try await VideoWordTranscriber.transcribeWords(from: URL(fileURLWithPath: path), maxDuration: duration + 2) },
                generate: { copy, words in
                    await HyperframesStoryboardGenerator.generate(
                        script: copy, prompt: input.prompt, topic: input.topic, aspect: input.aspect,
                        style: input.style, sourceVideoPath: path, transcribedWords: words
                    )
                },
                apply: { copy, words, board in
                    script = copy
                    transcribedWords = words
                    commitStoryboard(board)
                }
            )
        }
    }

    private func exportHyperframesFolder() {
        guard let board = storyboard else { return }
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)
        coordinator.exportProject(board, to: parentDir)
    }

    private func renderMP4ViaCLI() {
        guard let board = storyboard else { return }
        let parentDir = VideoCreatorWorkspaceIO.defaultExportParentDirectory(mediaFolder: library.mediaFolder)

        coordinator.runOperation(activity: "Exporting & running `npx hyperframes render`…") {
            do {
                let mp4URL = try await VideoCreatorWorkspaceIO.exportAndRenderMP4(storyboard: board, to: parentDir)
                if Task.isCancelled { return .idle }
                return .succeeded("Rendered MP4 to \(mp4URL.lastPathComponent)", artifact: mp4URL)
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
