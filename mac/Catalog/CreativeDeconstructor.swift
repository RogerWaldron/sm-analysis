import AVFoundation
import Foundation
import FoundationModels
import Speech
import Vision

struct CreativeDeconstruction: Codable, Sendable {
    let hookType: String
    let hookSummary: String
    let creativeFormat: String
    let marketingAngle: String
    let appRevealTiming: String
    let cta: String
    let onScreenHookText: [String]
    let transcriptExcerpt: String
    let generatedByModel: Bool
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

    static func deconstruct(video: Video) async throws -> CreativeDeconstruction {
        guard let moviePath = video.moviePath, FileManager.default.isReadableFile(atPath: moviePath) else {
            throw NSError(
                domain: "CreativeDeconstructor",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Download or link the local video file before running deconstruction."]
            )
        }
        let movieURL = URL(fileURLWithPath: moviePath)
        let ocrLines = await extractOpeningOCR(from: movieURL)
        let transcript = await transcribeAudio(from: movieURL)
        let result = await synthesize(video: video, ocrLines: ocrLines, transcript: transcript)
        persistIntoLessonJSON(movieURL: movieURL, deconstruction: result)
        return result
    }

    private static func extractOpeningOCR(from url: URL) async -> [String] {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let sampleTimes = [0.2, 1.2, 2.2, 3.2].map { CMTime(seconds: $0, preferredTimescale: 600) }

        var found: [String] = []
        var seen = Set<String>()
        for time in sampleTimes {
            guard let cgImage = try? await generator.image(at: time).image else { continue }
            let lines = recognizeText(in: cgImage)
            for line in lines {
                let key = line.lowercased()
                if seen.insert(key).inserted {
                    found.append(line)
                }
            }
        }
        return Array(found.prefix(12))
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
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.shouldReportPartialResults = false
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        return await withCheckedContinuation { continuation in
            var resumed = false
            recognizer.recognitionTask(with: request) { result, error in
                guard !resumed else { return }
                if let result, result.isFinal {
                    resumed = true
                    continuation.resume(returning: result.bestTranscription.formattedString)
                } else if error != nil {
                    resumed = true
                    continuation.resume(returning: "")
                }
            }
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
            : (!transcript.isEmpty ? "Opening spoken line: \"\(String(transcript.prefix(140)))\"" : "Analyzed from caption and metadata (no on-screen text or transcript detected).")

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

    private static func persistIntoLessonJSON(movieURL: URL, deconstruction: CreativeDeconstruction) {
        let lessonURL = movieURL.deletingLastPathComponent().appending(path: "lesson.json")
        guard let data = try? Data(contentsOf: lessonURL),
              var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let encoded = try? JSONEncoder().encode(deconstruction),
              let deconObj = try? JSONSerialization.jsonObject(with: encoded) else {
            return
        }
        json["deconstruction"] = deconObj
        if let updated = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
            try? updated.write(to: lessonURL, options: .atomic)
        }
    }
}
