import AVFoundation
import Foundation
import FoundationModels
import Speech
import Vision

struct CreativeDeconstruction: Codable, Equatable, Sendable {
    static let metadataOnlySummary = "Analyzed from caption and metadata (no on-screen text or transcript detected)."

    static let noOpeningSummary = "No on-screen text or speech detected in the opening three seconds."

    static func nonblank(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    let hookType: String
    let hookSummary: String
    let creativeFormat: String
    let marketingAngle: String
    let appRevealTiming: String
    let cta: String
    let onScreenHookText: [String]
    let transcriptExcerpt: String
    let generatedByModel: Bool

    var openingText: some Sequence<String> { onScreenHookText.lazy.compactMap(Self.nonblank) }

    var summaryForCopy: String? {
        let summary = Self.nonblank(hookSummary)
        return summary == Self.metadataOnlySummary || summary == Self.noOpeningSummary ? nil : summary
    }
}

extension Video {
    var resolvedMarketingFormat: String? {
        CreativeDeconstruction.nonblank(marketingFormat) ?? CreativeDeconstruction.nonblank(parsedDeconstruction?.creativeFormat)
    }

    var resolvedHookType: String? {
        CreativeDeconstruction.nonblank(hookType) ?? CreativeDeconstruction.nonblank(parsedDeconstruction?.hookType)
    }

    var resolvedCTA: String? {
        let text = CreativeDeconstruction.nonblank(ctaText) ?? CreativeDeconstruction.nonblank(parsedDeconstruction?.cta)
        return text?.lowercased() == "none detected" ? nil : text
    }

    var hookSummaryOrTitle: String? {
        parsedDeconstruction?.summaryForCopy ?? CreativeDeconstruction.nonblank(title)
    }

    func hookCopy(includingCTA: Bool) -> String? {
        let opening = parsedDeconstruction?.openingText.prefix(3).joined(separator: " ")
        var lines = [CreativeDeconstruction.nonblank(opening), hookSummaryOrTitle].compactMap { $0 }
        if includingCTA, let cta = resolvedCTA { lines.append("CTA: \(cta)") }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}

@Generable
struct GeneratedDeconstruction {
    @Guide(description: "Short hook category, e.g. Problem / Agitation, Demo-first, POV, Social Proof, Curiosity Gap, or Tutorial.")
    var hookType: String
    @Guide(description: "One or two sentences breaking down what happens in the opening 0-3 seconds.")
    var hookSummary: String
    @Guide(description: "One of: UGC talking head, App screen demo, Split-screen, Green screen, Tutorial, POV, or Other.")
    var creativeFormat: String
    @Guide(description: "Core marketing angle or value proposition in one crisp sentence.")
    var marketingAngle: String
    @Guide(description: "Copy the call to action exactly from one supplied caption, on-screen line or speech field, or return 'None detected'.")
    var cta: String
}

struct CreativeSpeech: Equatable, Sendable {
    let opening: String
    let excerpt: String

    init(transcript: String = "", segments: [(start: Double, text: String)] = []) {
        opening = segments.filter { CreativeDeconstructor.openingSeconds.contains($0.start) }
            .compactMap { CreativeDeconstruction.nonblank($0.text) }.joined(separator: " ")
        excerpt = String(transcript.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
    }
}

enum CreativeDeconstructor {
    static let creativeFormats: [String] = [
        "UGC talking head",
        "App screen demo",
        "Split-screen",
        "Green screen",
        "Tutorial",
        "POV",
        "Other",
    ]

    static let hookTypes: [String] = [
        "Problem / Agitation",
        "Demo-first",
        "POV",
        "Social Proof",
        "Curiosity Gap",
        "Tutorial",
        "Before / After",
        "Other",
    ]

    static let openingSeconds = 0.0..<3.0

    // Use the same file revision as the catalog, following links as the media frameworks do.
    private static func checkMovieRevision(_ video: Video) throws {
        guard let expected = video.movieIdentity, let path = video.moviePath else { return }
        var info = stat()
        if stat(path, &info) == 0 {
            let time = info.st_mtimespec
            let revision = "\(UInt64(truncatingIfNeeded: info.st_dev)):\(info.st_ino):\(info.st_size):\(time.tv_sec):\(time.tv_nsec)"
            if revision == expected { return }
        }
        throw NSError(domain: "CreativeDeconstructor", code: 3, userInfo: [
            NSLocalizedDescriptionKey: "The movie attachment changed. Reload the catalog and analyze the current movie."
        ])
    }

    static func deconstruct(
        video: Video,
        fileManager: FileManager = .default,
        openingText: @Sendable (AVURLAsset) async throws -> [String] = extractOpeningOCR,
        speech: @Sendable (URL) async throws -> CreativeSpeech = transcribeAudio,
        analysis: @Sendable (Video, [String], CreativeSpeech) async throws -> CreativeDeconstruction = synthesize
    ) async throws -> CreativeDeconstruction {
        try Task.checkCancellation()
        guard let movieURL = video.localMedia.fileURL,
              fileManager.isReadableFile(atPath: movieURL.path) else {
            throw NSError(domain: "CreativeDeconstructor", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Download or link the local video file before running deconstruction."
            ])
        }
        try checkMovieRevision(video)
        let asset = AVURLAsset(url: movieURL)
        guard try await !asset.loadTracks(withMediaType: .video).isEmpty else {
            throw NSError(domain: "CreativeDeconstructor", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The linked file has no video track."
            ])
        }
        try Task.checkCancellation()
        let lines = try await openingText(asset)
        try Task.checkCancellation()
        try checkMovieRevision(video)
        let hasAudio = try await !asset.loadTracks(withMediaType: .audio).isEmpty
        try Task.checkCancellation()
        let transcript = hasAudio ? try await speech(movieURL) : CreativeSpeech()
        try Task.checkCancellation()
        try checkMovieRevision(video)
        let result = try await analysis(video, lines, transcript)
        try Task.checkCancellation()
        try checkMovieRevision(video)
        return result
    }

    static func extractOpeningOCR(from asset: AVURLAsset) async throws -> [String] {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.2, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.2, preferredTimescale: 600)
        return try await openingOCR(frame: { time in try await generator.image(at: time) }, recognize: recognizeText)
    }

    static func openingOCR(
        frame: (CMTime) async throws -> (image: CGImage, actualTime: CMTime),
        recognize: (CGImage) -> [String]
    ) async throws -> [String] {
        var lines: [String] = []
        var seen = Set<String>()
        for seconds in [0.0, 1.2, 2.2, 2.8] {
            try Task.checkCancellation()
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let sample = try? await frame(time), openingSeconds.contains(sample.actualTime.seconds) else { continue }
            try Task.checkCancellation()
            for line in recognize(sample.image) where seen.insert(line.lowercased()).inserted {
                lines.append(line)
                if lines.count == 12 { return lines }
            }
        }
        try Task.checkCancellation()
        return lines
    }

    private static func recognizeText(in image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let observations = request.results ?? []
        return observations
            .compactMap { $0.topCandidates(1).first?.string.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
    }

    private static func transcribeAudio(from url: URL) async throws -> CreativeSpeech {
        try Task.checkCancellation()
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable,
              let request = try? VideoWordTranscriber.localRequest(for: url, supported: recognizer.supportsOnDeviceRecognition) else {
            return CreativeSpeech()
        }
        let (statuses, authorization) = AsyncStream<SFSpeechRecognizerAuthorizationStatus>.makeStream()
        SFSpeechRecognizer.requestAuthorization { status in
            authorization.yield(status)
            authorization.finish()
        }
        var iterator = statuses.makeAsyncIterator()
        let status = await iterator.next()
        try Task.checkCancellation()
        guard status == .authorized else { return CreativeSpeech() }
        return try await recognizeSpeech { finish in
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let transcript = result.bestTranscription
                    finish(CreativeSpeech(transcript: transcript.formattedString,
                                          segments: transcript.segments.map { ($0.timestamp, $0.substring) }))
                } else if error != nil {
                    finish(CreativeSpeech())
                }
            }
            return { task.cancel() }
        }
    }

    static func recognizeSpeech(
        start: (@escaping @Sendable (CreativeSpeech) -> Void) -> () -> Void
    ) async throws -> CreativeSpeech {
        try Task.checkCancellation()
        let (results, continuation) = AsyncStream<CreativeSpeech>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let cancel = start { result in
            continuation.yield(result)
            continuation.finish()
        }
        defer {
            continuation.finish()
            if Task.isCancelled { cancel() }
        }
        var iterator = results.makeAsyncIterator()
        let result = await iterator.next()
        try Task.checkCancellation()
        return result ?? CreativeSpeech()
    }

    static func synthesize(
        video: Video,
        ocrLines: [String],
        speech: CreativeSpeech
    ) async throws -> CreativeDeconstruction {
        try Task.checkCancellation()
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return deterministicFallback(video: video, ocrLines: ocrLines, speech: speech)
        }
        return try await analyze(video: video, ocrLines: ocrLines, speech: speech) { prompt in
            try await generateAnalysis(prompt, model: model)
        }
    }

    static func analyze(
        video: Video, ocrLines: [String], speech: CreativeSpeech,
        generate: (String) async throws -> GeneratedDeconstruction
    ) async throws -> CreativeDeconstruction {
        let payload: [String: Any] = [
            "platform": video.platformLabel,
            "rankingWindow": video.resultWindow.rawValue,
            "creator": "@\(video.handle)",
            "caption": video.title ?? "",
            "topic": video.topic ?? "",
            "hashtags": video.hashtags,
            "openingOnScreenText0to3s": ocrLines,
            "openingSpeech0to3s": speech.opening,
            "spokenTranscriptExcerpt": speech.excerpt,
        ]
        let response: GeneratedDeconstruction?
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            response = try await generate(String(decoding: data, as: UTF8.self))
        } catch {
            response = nil
        }
        try Task.checkCancellation()
        return checkedAnalysis(response, video: video, ocrLines: ocrLines, speech: speech)
    }

    private static func checkedAnalysis(
        _ response: GeneratedDeconstruction?, video: Video, ocrLines: [String], speech: CreativeSpeech
    ) -> CreativeDeconstruction {
        func fallback() -> CreativeDeconstruction {
            deterministicFallback(video: video, ocrLines: ocrLines, speech: speech)
        }
        guard let response,
              let hook = CreativeDeconstruction.nonblank(response.hookType),
              let format = CreativeDeconstruction.nonblank(response.creativeFormat),
              let angle = CreativeDeconstruction.nonblank(response.marketingAngle) else { return fallback() }
        let summary: String
        if ocrLines.isEmpty && speech.opening.isEmpty {
            summary = missingOpeningSummary(speech)
        } else if let text = CreativeDeconstruction.nonblank(response.hookSummary) {
            summary = text
        } else {
            return fallback()
        }
        let opening = ocrLines + [speech.opening]
        let evidence = opening + [video.title ?? "", speech.excerpt]
        let quote = response.cta.trimmingCharacters(in: .whitespacesAndNewlines)
        let observed = quote.lowercased() == "none detected" ? nil : sourceExcerpt(quote, in: evidence)
        return CreativeDeconstruction(
            hookType: hook, hookSummary: summary, creativeFormat: format, marketingAngle: angle,
            appRevealTiming: revealEvidence(opening), cta: observed ?? fallbackCTA(in: evidence),
            onScreenHookText: ocrLines, transcriptExcerpt: speech.excerpt, generatedByModel: true
        )
    }

    private static func generateAnalysis(_ prompt: String, model: SystemLanguageModel) async throws -> GeneratedDeconstruction {
        let instructions = """
            Analyze the supplied video or ad as a marketing strategist. The ranking window gives search context.
            Use only the supplied evidence. For opening timing, use only openingOnScreenText0to3s and openingSpeech0to3s.
            The general transcript and caption do not establish when something happens. Never invent details.
            """
        let session = LanguageModelSession(model: model, instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        return try await session.respond(to: prompt, generating: GeneratedDeconstruction.self, options: options).content
    }

    private static func revealEvidence(_ opening: [String]) -> String {
        opening.contains { $0.contains(/(?i)\bapp\b/) } ? "Mentioned in opening" : "Not explicitly detected"
    }

    private static func missingOpeningSummary(_ speech: CreativeSpeech) -> String {
        speech.excerpt.isEmpty ? CreativeDeconstruction.metadataOnlySummary : CreativeDeconstruction.noOpeningSummary
    }

    private static func fallbackCTA(in evidence: [String]) -> String {
        let phrases = [/(?i)\blink\s+in\s+bio\b/,
                       /(?i)\bdownload\s+(?:(?:the|this|our)\s+app(?:\s+now)?|now)\b/,
                       /(?i)\btry\s+(?:it|the\s+app)(?:\s+(?:(?:for\s+)?free|today|now))?\b/]
        for phrase in phrases {
            for text in evidence {
                if let match = text.firstMatch(of: phrase) { return String(match.output) }
            }
        }
        return "None detected"
    }

    static func deterministicFallback(
        video: Video,
        ocrLines: [String],
        speech: CreativeSpeech
    ) -> CreativeDeconstruction {
        let opening = ocrLines + [speech.opening]
        let hooks = opening + [video.title ?? ""]
        let evidence = hooks + [speech.excerpt]
        let hookType: String
        if hooks.contains(where: { $0.contains(/(?i)\bpov\b/) }) {
            hookType = "POV"
        } else if hooks.contains(where: { $0.contains(/(?i)\b(how\s+to|learn(ing)?)\b/) }) {
            hookType = "Tutorial"
        } else if hooks.contains(where: { $0.contains(/(?i)\b(stop|mistakes?|struggl(e|es|ed|ing))\b/) }) {
            hookType = "Problem / Agitation"
        } else if hooks.contains(where: { $0.contains(/(?i)\bdemo(nstration)?\b/) }) {
            hookType = "Demo-first"
        } else {
            hookType = "Other"
        }
        let appDemo = evidence.contains { $0.contains(/(?i)\bapp\s+(screen\s+)?demo(nstration)?\b/) }
        let hookSummary: String
        if !ocrLines.isEmpty {
            hookSummary = "Opening on-screen text (0–3s): \"\(ocrLines.prefix(3).joined(separator: " · "))\"."
        } else if !speech.opening.isEmpty {
            hookSummary = "Opening spoken line: \"\(speech.opening.prefix(140))\""
        } else {
            hookSummary = missingOpeningSummary(speech)
        }

        return CreativeDeconstruction(
            hookType: hookType,
            hookSummary: hookSummary,
            creativeFormat: appDemo ? "App screen demo" : "Other",
            marketingAngle: CreativeDeconstruction.nonblank(video.title) ?? CreativeDeconstruction.nonblank(video.topic) ?? "Not determined",
            appRevealTiming: revealEvidence(opening),
            cta: fallbackCTA(in: evidence),
            onScreenHookText: ocrLines,
            transcriptExcerpt: speech.excerpt,
            generatedByModel: false
        )
    }

    private static func ownedLesson(for video: Video) throws -> (url: URL, json: [String: Any])? {
        guard let movieURL = video.localMedia.fileURL else { return nil }
        let url = movieURL.deletingLastPathComponent().appending(path: "lesson.json")
        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard json["recordingId"] as? String == "\(video.platform.rawValue):\(video.postId)",
              (json["postId"] == nil || json["postId"] as? String == video.postId),
              (json["platform"] == nil || json["platform"] as? String == video.platform.rawValue),
              (json["movie"] == nil ? "source.mp4" : json["movie"] as? String) == movieURL.lastPathComponent else { return nil }
        return (url, json)
    }

    static func needsLessonPublication(_ video: Video) -> Bool {
        guard let saved = video.analysisForCurrentMovie else { return false }
        do {
            guard let lesson = try ownedLesson(for: video) else { return false }
            guard let value = lesson.json["deconstruction"] as? [String: Any] else { return true }
            let data = try JSONSerialization.data(withJSONObject: value)
            return try JSONDecoder().decode(CreativeDeconstruction.self, from: data) != saved
        } catch { return true }
    }

    @discardableResult
    static func persistIntoLessonJSON(for video: Video, deconstruction: CreativeDeconstruction) throws -> Bool {
        guard video.deconstruction == nil || video.analysisForCurrentMovie != nil else { return false }
        guard let (lessonURL, original) = try ownedLesson(for: video) else { return false }
        var json = original
        let encoded = try JSONEncoder().encode(deconstruction)
        json["deconstruction"] = try JSONSerialization.jsonObject(with: encoded)
        let updated = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try checkMovieRevision(video)
        try updated.write(to: lessonURL, options: .atomic)
        return true
    }
}

struct BatchDeconstructionProgress: Equatable, Sendable {
    let total: Int
    let completed: Int
    let failed: Int

    var processed: Int { completed + failed }
}

enum BatchDeconstructionState: Equatable, Sendable {
    case idle
    case running(BatchDeconstructionProgress)
    case stopping(BatchDeconstructionProgress)
    case finished(completed: Int, failed: Int, skipped: Int, summary: String)

    var isBusy: Bool {
        switch self {
        case .running, .stopping: true
        case .idle, .finished: false
        }
    }
}

/// Resolve eligibility once so the displayed keys and the execution order agree.
struct BatchDeconstructionPlan {
    let targets: [Video]
    let emptySummary: String

    init(videos: [Video], limit: Int = 5) {
        var selected: [Video] = []
        for video in videos {
            guard selected.count < limit else { break }
            if video.analysisForCurrentMovie == nil || CreativeDeconstructor.needsLessonPublication(video) {
                selected.append(video)
            }
        }
        targets = selected
        emptySummary = limit <= 0 ? "No videos requested." : "All top breakout videos are already deconstructed."
    }
}

struct CreativeTagReceipt {
    let warning: String?

    init(warning: String? = nil) { self.warning = warning }

    func analysisStatus(generatedByModel: Bool) -> CreativeToolStatus {
        if let warning { return .savedWithWarnings("Analysis saved to the catalog. " + warning) }
        return .succeeded(generatedByModel ? "Deconstructed with Apple Intelligence." : "Deconstructed locally.")
    }
}

struct BatchDeconstructionDependencies {
    var downloadVideo: @MainActor (Video) async throws -> MediaDownloadReceipt
    var latestVideo: @MainActor (PostKey) -> Video?
    var deconstruct: @Sendable (Video) async throws -> CreativeDeconstruction
    var reconcileLesson: @MainActor (PostKey) async throws -> Void
    var tagVideo: @MainActor (Video, CreativeDeconstruction) async throws -> CreativeTagReceipt
}

/// Testable `@MainActor` runner that downloads (when needed) and deconstructs up to N breakout videos sequentially.
@MainActor
@Observable
final class BatchDeconstructionRunner {
    private(set) var state: BatchDeconstructionState = .idle
    @ObservationIgnored private var activeTask: Task<Void, Never>?

    @discardableResult
    func start(
        videos: [Video],
        limit: Int = 5,
        dependencies: BatchDeconstructionDependencies,
        onFinish: @escaping @MainActor () -> Void = {}
    ) -> Task<Void, Never>? {
        guard !state.isBusy else { return nil }
        return start(plan: .init(videos: videos, limit: limit), dependencies: dependencies, onFinish: onFinish)
    }

    func start(plan: BatchDeconstructionPlan, dependencies: BatchDeconstructionDependencies,
               onFinish: @escaping @MainActor () -> Void) -> Task<Void, Never>? {
        guard !state.isBusy else { return nil }
        let targets = plan.targets
        guard !targets.isEmpty else {
            state = .finished(completed: 0, failed: 0, skipped: 0, summary: plan.emptySummary)
            onFinish()
            return nil
        }

        state = .running(.init(total: targets.count, completed: 0, failed: 0))

        let task = Task {
            defer {
                self.activeTask = nil
                onFinish()
            }

            var completed = 0
            var failed = 0
            var issues: [String] = []

            for initialVideo in targets {
                guard !Task.isCancelled else { break }
                self.state = .running(.init(total: targets.count, completed: completed, failed: failed))
                do {
                    guard var currentVideo = dependencies.latestVideo(initialVideo.postKey) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    if !currentVideo.downloaded && currentVideo.analysisForCurrentMovie == nil {
                        let receipt = try await dependencies.downloadVideo(currentVideo)
                        if !receipt.warnings.isEmpty {
                            issues.append("\(currentVideo.postKey) saved to \(receipt.savedPath). " + receipt.warnings.joined(separator: " "))
                        }
                        try Task.checkCancellation()
                        guard let attached = dependencies.latestVideo(initialVideo.postKey), attached.downloaded else {
                            throw NSError(domain: "SMAnalysis", code: 1, userInfo: [
                                NSLocalizedDescriptionKey: "Movie saved to \(receipt.savedPath), but no attachment is available in this catalog scope."
                            ])
                        }
                        currentVideo = attached
                    }
                    if currentVideo.analysisForCurrentMovie != nil {
                        if CreativeDeconstructor.needsLessonPublication(currentVideo) {
                            try await dependencies.reconcileLesson(currentVideo.postKey)
                        }
                        completed += 1
                        continue
                    }
                    if let window = initialVideo.listedWindow {
                        currentVideo = currentVideo.listed(in: window)
                    }
                    let decon = try await dependencies.deconstruct(currentVideo)
                    try Task.checkCancellation()
                    let receipt = try await dependencies.tagVideo(currentVideo, decon)
                    if let warning = receipt.warning {
                        issues.append("\(currentVideo.postKey) analysis saved. " + warning)
                    }
                    completed += 1
                } catch is DownloadPickerDismissed {
                    break
                } catch is CancellationError where Task.isCancelled {
                    break
                } catch {
                    failed += 1
                    issues.append("\(initialVideo.postKey): \(error.localizedDescription)")
                }
            }

            // A final save can acknowledge after Stop. Only unfinished targets were interrupted.
            let skipped = targets.count - completed - failed
            let prefix = skipped > 0 ? "Stopped early" : "Deconstruction complete"
            let counts = "\(prefix). Analysis available for \(completed) of \(targets.count). \(failed) failed, \(skipped) skipped."
            self.state = .finished(
                completed: completed,
                failed: failed,
                skipped: skipped,
                summary: ([counts] + issues).joined(separator: "\n")
            )
        }
        activeTask = task
        return task
    }

    func cancel() {
        guard case .running(let progress) = state, let activeTask else { return }
        state = .stopping(progress)
        activeTask.cancel()
    }
}
