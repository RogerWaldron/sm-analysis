import AVFoundation
import Foundation
import FoundationModels
import Speech
import Vision

struct CreativeDeconstruction: Codable, Equatable, Sendable {
    static let metadataOnlySummary = "Analyzed from caption and metadata (no on-screen text or transcript detected)."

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
        return summary == Self.metadataOnlySummary ? nil : summary
    }
}

extension Video {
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
private struct GeneratedDeconstruction {
    @Guide(description: "Short hook category, e.g. Problem / Agitation, Demo-first, POV, Social Proof, Curiosity Gap, or Tutorial.")
    var hookType: String
    @Guide(description: "One or two sentences breaking down what happens in the opening 0-3 seconds.")
    var hookSummary: String
    @Guide(description: "One of: UGC talking head, App screen demo, Split-screen, Green screen, Tutorial, POV, or Other.")
    var creativeFormat: String
    @Guide(description: "Core marketing angle or value proposition in one crisp sentence.")
    var marketingAngle: String
    @Guide(description: "When the app or product is revealed (e.g. '0-3s upfront', 'Mid-video', 'End CTA', or 'Not explicitly shown').")
    var appRevealTiming: String
    @Guide(description: "The call-to-action used (or 'None detected').")
    var cta: String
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

    /// Deconstructs a downloaded local video into a `CreativeDeconstruction` value without mutating disk files.
    /// Call `persistIntoLessonJSON(for:deconstruction:)` explicitly in the imperative shell if needed.
    static func deconstruct(
        video: Video,
        fileManager: FileManager = .default
    ) async throws -> CreativeDeconstruction {
        guard let movieURL = video.localMedia.fileURL,
              fileManager.isReadableFile(atPath: movieURL.path) else {
            throw NSError(
                domain: "CreativeDeconstructor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Download or link the local video file before running deconstruction."]
            )
        }
        let ocrLines = await extractOpeningOCR(from: movieURL)
        let transcript = await transcribeAudio(from: movieURL)
        return await synthesize(video: video, ocrLines: ocrLines, transcript: transcript)
    }

    private static func extractOpeningOCR(from url: URL) async -> [String] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let sampleTimes = [0.2, 1.2, 2.2, 3.2].map { CMTime(seconds: $0, preferredTimescale: 600) }

        var allLines: [String] = []
        for time in sampleTimes {
            if Task.isCancelled { break }
            guard let cgImage = try? await generator.image(at: time).image else { continue }
            allLines.append(contentsOf: recognizeText(in: cgImage))
        }
        return Array(allLines.uniqued { $0.lowercased() }.prefix(12))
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

    private static func transcribeAudio(from url: URL) async -> String {
        let status = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { auth in
                continuation.resume(returning: auth)
            }
        }
        guard status == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            return ""
        }
        guard let request = try? VideoWordTranscriber.localRequest(for: url, supported: recognizer.supportsOnDeviceRecognition) else {
            return ""
        }
        let holder = SpeechRecognitionBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let recognitionTask = recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        holder.resume(continuation, with: result.bestTranscription.formattedString)
                    } else if error != nil {
                        holder.resume(continuation, with: "")
                    }
                }
                holder.store(recognitionTask)
                if Task.isCancelled {
                    holder.cancel()
                    holder.resume(continuation, with: "")
                }
            }
        } onCancel: {
            holder.cancel()
        }
    }

    private static func synthesize(
        video: Video,
        ocrLines: [String],
        transcript: String
    ) async -> CreativeDeconstruction {
        let excerpt = String(transcript.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
        let fallback = deterministicFallback(video: video, ocrLines: ocrLines, transcript: excerpt)
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return fallback
        }

        let payload: [String: Any] = [
            "platform": video.platformLabel,
            "creator": "@\(video.handle)",
            "caption": video.title ?? "",
            "topic": video.topic ?? "",
            "hashtags": video.hashtags,
            "openingOnScreenText0to3s": ocrLines,
            "spokenTranscript": excerpt,
        ]
        let instructions = """
            You are a senior mobile app performance marketer deconstructing a short-form video or ad into a structured swipe-file entry.
            Base every field strictly on the supplied caption, opening 0-3s OCR text, and transcript. Never invent details.
            """
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let prompt = String(decoding: data, as: UTF8.self)
            let session = LanguageModelSession(model: model, instructions: instructions)
            #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy)
            #else
            let options = GenerationOptions(sampling: .greedy)
            #endif
            let response = try await session.respond(
                to: prompt,
                generating: GeneratedDeconstruction.self,
                options: options
            )
            let c = response.content
            return CreativeDeconstruction(
                hookType: c.hookType,
                hookSummary: c.hookSummary,
                creativeFormat: c.creativeFormat,
                marketingAngle: c.marketingAngle,
                appRevealTiming: c.appRevealTiming,
                cta: c.cta,
                onScreenHookText: ocrLines,
                transcriptExcerpt: excerpt,
                generatedByModel: true
            )
        } catch {
            return fallback
        }
    }

    private static func deterministicFallback(
        video: Video,
        ocrLines: [String],
        transcript: String
    ) -> CreativeDeconstruction {
        let combined = ([video.title ?? ""] + ocrLines + [transcript]).joined(separator: " ").lowercased()
        let hookType: String
        if combined.contains("pov") {
            hookType = "POV"
        } else if combined.contains("how to") || combined.contains("learn") {
            hookType = "Tutorial"
        } else if combined.contains("stop ") || combined.contains("mistake") || combined.contains("struggl") {
            hookType = "Problem / Agitation"
        } else if combined.contains("app") || combined.contains("demo") {
            hookType = "Demo-first"
        } else {
            hookType = "Curiosity Gap"
        }

        let format = combined.contains("app") ? "App screen demo" : "UGC talking head"
        let cta: String
        if combined.contains("link in bio") {
            cta = "Link in bio"
        } else if combined.contains("download") {
            cta = "Download the app"
        } else if combined.contains("try") {
            cta = "Try it free"
        } else {
            cta = "None detected"
        }

        let hookSummary = !ocrLines.isEmpty
            ? "Opening on-screen text (0–3s): \"\(ocrLines.prefix(3).joined(separator: " · "))\"."
            : (!transcript.isEmpty ? "Opening spoken line: \"\(String(transcript.prefix(140)))\"" : CreativeDeconstruction.metadataOnlySummary)

        return CreativeDeconstruction(
            hookType: hookType,
            hookSummary: hookSummary,
            creativeFormat: format,
            marketingAngle: video.title ?? video.topic ?? "Short-form demonstration",
            appRevealTiming: combined.contains("app") ? "Mentioned in opening/caption" : "Not explicitly detected",
            cta: cta,
            onScreenHookText: ocrLines,
            transcriptExcerpt: transcript,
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
              (json["postId"] as? String ?? video.postId) == video.postId,
              (json["platform"] as? String ?? video.platform.rawValue) == video.platform.rawValue,
              (json["movie"] as? String ?? "source.mp4") == movieURL.lastPathComponent else { return nil }
        return (url, json)
    }

    static func needsLessonPublication(_ video: Video) -> Bool {
        guard let saved = video.deconstruction else { return false }
        do {
            guard let lesson = try ownedLesson(for: video) else { return false }
            guard let value = lesson.json["deconstruction"] as? [String: Any] else { return true }
            let data = try JSONSerialization.data(withJSONObject: value)
            return try JSONDecoder().decode(CreativeDeconstruction.self, from: data) != saved
        } catch { return true }
    }

    @discardableResult
    static func persistIntoLessonJSON(for video: Video, deconstruction: CreativeDeconstruction) throws -> Bool {
        guard let (lessonURL, original) = try ownedLesson(for: video) else { return false }
        var json = original
        let encoded = try JSONEncoder().encode(deconstruction)
        json["deconstruction"] = try JSONSerialization.jsonObject(with: encoded)
        let updated = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try updated.write(to: lessonURL, options: .atomic)
        return true
    }
}

/// Thread-safe bridge for Speech framework's non-Sendable `SFSpeechRecognitionTask` and single-shot continuation resume.
private final class SpeechRecognitionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: SFSpeechRecognitionTask?
    private var resumed = false

    func store(_ recognitionTask: SFSpeechRecognitionTask) {
        lock.lock()
        task = recognitionTask
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let active = task
        lock.unlock()
        active?.cancel()
    }

    func resume(_ continuation: CheckedContinuation<String, Never>, with value: String) {
        lock.lock()
        let shouldResume = !resumed
        if shouldResume {
            resumed = true
        }
        lock.unlock()
        if shouldResume {
            continuation.resume(returning: value)
        }
    }
}

enum BatchDeconstructionState: Equatable, Sendable {
    case idle
    case running(step: Int, total: Int, label: String, completed: Int, failed: Int)
    case finished(completed: Int, failed: Int, cancelled: Bool, summary: String)

    var isRunning: Bool {
        if case .running = self { true } else { false }
    }
}

struct BatchDeconstructionDependencies {
    var downloadVideo: @MainActor (Video) async throws -> MediaDownloadReceipt
    var latestVideo: @MainActor (PostKey) -> Video?
    var deconstruct: @Sendable (Video) async throws -> CreativeDeconstruction
    var reconcileLesson: @MainActor (PostKey) async throws -> Void
    var tagVideo: @MainActor (Video, CreativeDeconstruction) async throws -> Void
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
        dependencies: BatchDeconstructionDependencies
    ) -> Task<Void, Never>? {
        guard !state.isRunning else { return nil }
        let targets = Array(videos.lazy.filter { $0.deconstruction == nil || CreativeDeconstructor.needsLessonPublication($0) }.prefix(max(1, limit)))
        guard !targets.isEmpty else {
            state = .finished(completed: 0, failed: 0, cancelled: false, summary: "All top breakout videos are already deconstructed.")
            return nil
        }

        state = .running(step: 0, total: targets.count, label: "Starting batch deconstruction…", completed: 0, failed: 0)

        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.activeTask = nil }

            var completed = 0
            var failed = 0
            var wasCancelled = false
            var issues: [String] = []

            for (idx, initialVideo) in targets.enumerated() {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                self.state = .running(
                    step: idx + 1,
                    total: targets.count,
                    label: "@\(initialVideo.handle) · \(initialVideo.name)",
                    completed: completed,
                    failed: failed
                )
                do {
                    guard var currentVideo = dependencies.latestVideo(initialVideo.postKey) else {
                        throw CocoaError(.fileNoSuchFile)
                    }
                    if currentVideo.deconstruction != nil {
                        try await dependencies.reconcileLesson(currentVideo.postKey)
                        completed += 1
                        continue
                    }
                    if !currentVideo.downloaded {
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
                    let decon = try await dependencies.deconstruct(currentVideo)
                    try Task.checkCancellation()
                    try await dependencies.tagVideo(currentVideo, decon)
                    completed += 1
                } catch is DownloadPickerDismissed {
                    wasCancelled = true
                    break
                } catch is CancellationError where Task.isCancelled {
                    wasCancelled = true
                    break
                } catch {
                    failed += 1
                    issues.append("\(initialVideo.postKey): \(error.localizedDescription)")
                }
            }

            let prefix = wasCancelled ? "Stopped early" : "Deconstruction complete"
            let failNote = failed > 0 ? " (\(failed) skipped/failed)" : ""
            self.state = .finished(
                completed: completed,
                failed: failed,
                cancelled: wasCancelled,
                summary: (["\(prefix): \(completed)/\(targets.count) video(s) deconstructed\(failNote)."] + issues).joined(separator: "\n")
            )
        }
        activeTask = task
        return task
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
    }
}
