import AppKit
import Foundation
import FoundationModels
import SwiftUI
import UniformTypeIdentifiers

enum BriefFormat: String, Sendable {
    case shortForm = "Short-Form"
    case longForm = "Long-Form"
    case mixed = "Shorts + Long-Form"
}

struct BriefReferenceItem: Identifiable, Sendable {
    let id: String
    let platformLabel: String
    let handle: String
    let title: String
    let url: String
    let views: Int?
    let likes: Int?
    let hookType: String?
    let rankingWindow: RankingWindow
    let creativeFormat: String?
    let cta: String?
    let outlierNote: String?
    let sampleComments: [String]
}

extension BriefReferenceItem {
    static let commentLimit = 4

    static func commentSample(_ texts: some Sequence<String>) -> [String] {
        var sample: [String] = []
        for text in texts where CommentOpportunityAnalyzer.isProcessable(text) {
            sample.append(text)
            if sample.count == commentLimit { break }
        }
        return sample
    }

    init(video: Video, outlierNote: String?) {
        self.init(key: video.postKey, handle: video.handle, title: video.name,
                  url: AnalyticsCore.postURL(for: video)?.absoluteString ?? "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)",
                  views: video.views, likes: video.likes, window: video.resultWindow,
                  catalog: video, outlierNote: outlierNote)
    }

    init(post: NichePost, catalog: Video?, outlierNote: String?) {
        self.init(key: post.postKey, handle: post.handle, title: post.displayTitle, url: post.postUrl,
                  views: post.views, likes: post.likes, window: post.resultWindow,
                  catalog: catalog, outlierNote: outlierNote)
    }

    private init(key: PostKey, handle: CreatorHandle, title: String, url: String, views: Int?, likes: Int?,
                 window: RankingWindow, catalog: Video?, outlierNote: String?) {
        self.init(id: key.description, platformLabel: key.platform.displayName, handle: handle.rawValue,
                  title: title, url: url, views: views, likes: likes,
                  hookType: catalog?.resolvedHookType, rankingWindow: window,
                  creativeFormat: catalog?.resolvedMarketingFormat,
                  cta: catalog?.resolvedCTA,
                  outlierNote: outlierNote, sampleComments: Self.commentSample((catalog?.savedComments ?? []).lazy.map(\.text)))
    }
}

struct OpportunityBriefContext: Equatable, Sendable {
    let frustrations: [String]
    let requests: [String]
    let mentions: [String]

    init(frustrations: [String] = [], requests: [String] = [], mentions: [String] = []) {
        self.frustrations = frustrations
        self.requests = requests
        self.mentions = mentions
    }

    init?(report: OpportunityAnalysisReport?) {
        guard let report, report.totalSignals > 0 else { return nil }
        self.frustrations = Array(report.frustrations.prefix(4).map(\.commentText))
        self.requests = Array(report.requests.prefix(4).map(\.commentText))
        self.mentions = Array(report.mentionRollup.prefix(5).map { "\($0.displayName) (\($0.mentionCount) mentions)" })
    }

    var isEmpty: Bool {
        frustrations.isEmpty && requests.isEmpty && mentions.isEmpty
    }
}

struct CreativeBrief: Identifiable, Sendable {
    let id: UUID
    let topic: String
    let title: String
    let platform: String
    let format: BriefFormat
    let targetAudience: String
    let coreAngle: String
    let painPointsAddressed: [String]
    let hookVariations: [String]
    let shotList: [String]
    let ctaOptions: [String]
    let references: [BriefReferenceItem]
    let opportunityContext: OpportunityBriefContext?
    let generatedByModel: Bool

    init(
        id: UUID = UUID(),
        topic: String,
        title: String,
        platform: String,
        format: BriefFormat = .shortForm,
        targetAudience: String,
        coreAngle: String,
        painPointsAddressed: [String] = [],
        hookVariations: [String],
        shotList: [String],
        ctaOptions: [String],
        references: [BriefReferenceItem],
        opportunityContext: OpportunityBriefContext? = nil,
        generatedByModel: Bool
    ) {
        self.id = id
        self.topic = topic
        self.title = title
        self.platform = platform
        self.format = format
        self.targetAudience = targetAudience
        self.coreAngle = coreAngle
        self.painPointsAddressed = painPointsAddressed
        self.hookVariations = hookVariations
        self.shotList = shotList
        self.ctaOptions = ctaOptions
        self.references = references
        self.opportunityContext = opportunityContext
        self.generatedByModel = generatedByModel
    }

    var modelReferences: [BriefReferenceItem] {
        var sample = Array(references.prefix(8))
        if format == .mixed, sample.count < references.count {
            let represented = Set(sample.map(\.rankingWindow))
            if let missing = references.dropFirst(sample.count).first(where: { !represented.contains($0.rankingWindow) }) {
                sample[sample.count - 1] = missing
            }
        }
        return sample
    }

    var referenceSummary: String {
        generatedByModel
            ? "Enhanced with Apple Intelligence · \(modelReferences.count) of \(references.count) references supplied to the model"
            : "Structured brief · \(references.count) reference(s)"
    }

    var markdown: String {
        var lines: [String] = []
        lines.append("# \(title)")
        lines.append("")
        lines.append("- **Platform:** \(platform)")
        lines.append("- **Format:** \(format.rawValue)")
        lines.append("- **Target Audience:** \(targetAudience)")
        lines.append("- **Core Angle:** \(coreAngle)")
        lines.append("")
        if !painPointsAddressed.isEmpty {
            lines.append("## Pain Points & Audience Requests Addressed")
            for point in painPointsAddressed {
                lines.append("- \(point)")
            }
            lines.append("")
        }
        switch format {
        case .longForm:
            lines.append("## Title, Thumbnail & 0–30s Intro Hooks")
        case .mixed:
            lines.append("## Hook & Packaging Variations (Shorts + Long-Form)")
        case .shortForm:
            lines.append("## 0–3s Hook Variations")
        }
        for (i, hook) in hookVariations.enumerated() {
            lines.append("\(i + 1). \(hook)")
        }
        lines.append("")
        switch format {
        case .longForm:
            lines.append("## Chaptered Video Outline & Retention Beats")
        case .mixed:
            lines.append("## Production Structure (Long-Form Pillar + Short-Form Cutdowns)")
        case .shortForm:
            lines.append("## Beat-by-Beat Shot List")
        }
        for (i, beat) in shotList.enumerated() {
            lines.append("\(i + 1). \(beat)")
        }
        lines.append("")
        lines.append(format == .longForm ? "## Pinned Comment, Description & End-Screen CTAs" : "## CTA Options")
        for cta in ctaOptions {
            lines.append("- \(cta)")
        }
        lines.append("")
        lines.append("## Reference Videos")
        let submitted = generatedByModel ? Set(modelReferences.map(\.id)) : []
        for ref in references {
            let stats = [
                ref.rankingWindow.platform == .youtube ? ref.rankingWindow.displayName : nil,
                submitted.contains(ref.id) ? "Supplied to model" : nil,
                ref.creativeFormat,
                ref.views.map { "\($0.formatted(.number.notation(.compactName))) views" },
                ref.outlierNote,
            ].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            lines.append("- **@\(ref.handle)** (\(ref.platformLabel)\(stats.isEmpty ? "" : " · \(stats)")): \(ref.title) — \(ref.url)")
        }
        return lines.joined(separator: "\n")
    }
}

@Generable
struct GeneratedCreativeBrief {
    @Guide(description: "Short campaign brief title.")
    var title: String
    @Guide(description: "One-sentence target audience definition.")
    var targetAudience: String
    @Guide(description: "One-sentence core marketing angle.")
    var coreAngle: String
    @Guide(description: "2-4 specific buyer pain points or feature requests addressed, citing real comment frustrations/requests when supplied.")
    var painPointsAddressed: [String]
    @Guide(description: "Three distinct hook or title/thumbnail packaging options tailored to the requested format.")
    var hookVariations: [String]
    @Guide(description: "Four to six beat-by-beat shot list steps (short-form) or chaptered video outline beats (long-form).")
    var shotList: [String]
    @Guide(description: "Two to three concrete call-to-action lines tailored to the platform and format.")
    var ctaOptions: [String]
}

extension GeneratedCreativeBrief {
    func checked(for base: CreativeBrief) -> CreativeBrief? {
        let hooks = distinctLines(hookVariations, limit: 3)
        let shots = distinctLines(shotList, limit: 6)
        let calls = distinctLines(ctaOptions, limit: 3)
        guard let title = CreativeDeconstruction.nonblank(title),
              let audience = CreativeDeconstruction.nonblank(targetAudience),
              let angle = CreativeDeconstruction.nonblank(coreAngle),
              hooks.count == 3, shots.count >= (base.format == .longForm ? 5 : 4), calls.count >= 2 else { return nil }
        let pain = distinctLines(painPointsAddressed, limit: 4)
        return CreativeBrief(id: base.id, topic: base.topic, title: title, platform: base.platform,
            format: base.format, targetAudience: audience, coreAngle: angle,
            painPointsAddressed: pain.isEmpty ? base.painPointsAddressed : pain,
            hookVariations: hooks, shotList: shots, ctaOptions: calls, references: base.references,
            opportunityContext: base.opportunityContext, generatedByModel: true)
    }
}

enum BriefEnhancement: Sendable {
    case enhanced(CreativeBrief)
    case retained(String)
    case cancelled
}

enum CreativeBriefGenerator {
    private static func inferredFormat(for items: [BriefReferenceItem]) -> BriefFormat {
        guard items.contains(where: { $0.rankingWindow == .youtubeLong }) else { return .shortForm }
        return items.contains(where: { $0.rankingWindow == .youtubeShorts }) ? .mixed : .longForm
    }

    static func instantBrief(
        topic: String,
        platform: String,
        format: BriefFormat? = nil,
        items: [BriefReferenceItem],
        opportunities: OpportunityAnalysisReport? = nil
    ) -> CreativeBrief {
        deterministicFallback(
            topic: topic,
            platform: platform,
            format: format ?? inferredFormat(for: items),
            items: items,
            opportunityContext: OpportunityBriefContext(report: opportunities)
        )
    }

    static func generate(
        topic: String,
        platform: String,
        format: BriefFormat? = nil,
        items: [BriefReferenceItem],
        opportunities: OpportunityAnalysisReport? = nil
    ) async -> CreativeBrief {
        let fallback = instantBrief(topic: topic, platform: platform, format: format, items: items, opportunities: opportunities)
        if case .enhanced(let brief) = await enhanceWithAI(base: fallback) { return brief }
        return fallback
    }

    static func modelPrompt(for base: CreativeBrief) throws -> String {
        let encodedItems = base.modelReferences.map { item -> [String: Any] in
            [
                "creator": "@\(item.handle)",
                "title": String(item.title.prefix(160)),
                "views": item.views as Any,
                "likes": item.likes as Any,
                "hookType": item.hookType ?? "",
                "rankingWindow": item.rankingWindow.rawValue,
                "format": item.creativeFormat ?? "",
                "cta": item.cta ?? "",
                "outlier": item.outlierNote ?? "",
                "comments": item.sampleComments.prefix(BriefReferenceItem.commentLimit).map { String($0.prefix(120)) },
            ]
        }
        var payload: [String: Any] = [
            "topic": base.topic,
            "platform": base.platform,
            "format": base.format.rawValue,
            "references": encodedItems,
        ]
        if let opp = base.opportunityContext, !opp.isEmpty {
            payload["opportunitySignals"] = [
                "frustrations": opp.frustrations,
                "requests": opp.requests,
                "competitorMentions": opp.mentions,
            ]
        }
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    static func enhanceWithAI(
        base: CreativeBrief,
        generate: @escaping @Sendable (CreativeBrief) async throws -> GeneratedCreativeBrief? = generateContent,
        waitUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }
    ) async -> BriefEnhancement {
        guard !Task.isCancelled else { return .cancelled }
        guard !base.references.isEmpty else { return .retained("No references available for enhancement.") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(12))
        let expired = BriefEnhancement.retained("Apple Intelligence timed out after 12s — showing structured brief.")
        // A task group would wait for a cancelled model request before returning the timeout.
        let (results, output) = AsyncStream<BriefEnhancement>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let timer = Task {
            do {
                try await waitUntil(deadline)
                output.yield(expired)
            } catch {
                if !Task.isCancelled { output.yield(.retained("Enhancement interrupted — showing structured brief.")) }
            }
        }
        let model = Task {
            guard !Task.isCancelled else { return }
            let result: BriefEnhancement
            do {
                if let content = try await generate(base) {
                    result = content.checked(for: base).map(BriefEnhancement.enhanced)
                        ?? .retained("Apple Intelligence returned an incomplete brief — showing structured brief.")
                } else {
                    result = .retained("Apple Intelligence unavailable on this Mac — showing structured brief.")
                }
            } catch {
                result = .retained("Apple Intelligence skipped (\(error.localizedDescription)) — showing structured brief.")
            }
            output.yield(ContinuousClock.now < deadline ? result : expired)
        }
        defer {
            output.finish()
            timer.cancel()
            model.cancel()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { return .cancelled }
        return result
    }

    private static func generateContent(_ base: CreativeBrief) async throws -> GeneratedCreativeBrief? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }
        let formatGuidance: String = switch base.format {
        case .longForm:
            """
            You are writing a YouTube LONG-FORM (5–15 minute horizontal) video brief—NOT a vertical Short.
            - hookVariations: 3 concrete Title + Thumbnail + 0–30s Intro Hook concepts modeled on the long-form references.
            - shotList: 5–6 chaptered outline sections with timestamps (e.g. 0:00–0:30 Intro Hook, 0:30–2:30 Problem/Context, 2:30–6:00 Core Walkthrough, 6:00–8:30 Proof/Mistakes, 8:30–10:00 Recap & End-Screen).
            - ctaOptions: 2–3 YouTube long-form CTAs (pinned comment link, description resource, end-screen next video).
            """
        case .mixed:
            """
            You are writing a COMBINED YouTube Long-Form + Shorts content brief.
            - hookVariations: include both a Long-Form Title/Thumbnail hook and two 0–3s Shorts discovery hooks.
            - shotList: outline the Long-Form pillar video chapters plus 2–3 high-retention Shorts cutdowns that funnel viewers to the full video.
            - ctaOptions: include both Shorts-to-Long-Form bridge CTAs and description/pinned-comment CTAs.
            """
        case .shortForm:
            """
            You are writing a short-form vertical (15–45s) UGC creative brief.
            - hookVariations: 3 distinct 0–3s visual + spoken hooks.
            - shotList: 4–6 fast beat-by-beat shot list steps from 0s to CTA.
            - ctaOptions: 2–3 punchy short-form CTAs.
            """
        }
        let instructions = """
            You are a senior video & mobile app creative strategist writing a production-ready creative brief based on winning reference videos.
            \(formatGuidance)
            Ground every hook, outline beat, and CTA in the supplied reference items and user comments.
            """

        let prompt = try modelPrompt(for: base)
        let session = LanguageModelSession(model: model, instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        return try await session.respond(to: prompt, generating: GeneratedCreativeBrief.self, options: options).content
    }

    private static func deterministicFallback(
        topic: String,
        platform: String,
        format: BriefFormat,
        items: [BriefReferenceItem],
        opportunityContext: OpportunityBriefContext? = nil
    ) -> CreativeBrief {
        let cleanTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "App Campaign"
            : topic.trimmingCharacters(in: .whitespacesAndNewlines)
        var firstHook: String? { items.lazy.compactMap(\.hookType).first { !$0.isEmpty } }
        var firstCTA: String? { items.lazy.compactMap(\.cta).first { !$0.isEmpty } }
        let topRef = items.first
        let topViewsNote = topRef?.views.map { " (\($0.formatted(.number.notation(.compactName))) views)" } ?? ""
        let topHandleNote = topRef.map { "@\($0.handle)\(topViewsNote)" } ?? "top \(platform) creators"
        let topFrustration = opportunityContext?.frustrations.first
        let topRequest = opportunityContext?.requests.first
        let topCompetitor = opportunityContext?.mentions.first
        let sampleComment = topFrustration ?? topRequest ?? items.lazy.compactMap { $0.sampleComments.first }.first

        var painPoints: [String] = []
        if let f = topFrustration {
            painPoints.append("Frustration voiced in breakout comments: \"\(f)\"")
        }
        if let r = topRequest {
            painPoints.append("Direct viewer request: \"\(r)\"")
        }
        if let m = topCompetitor {
            painPoints.append("Competitor/tool already mentioned by viewers: \(m) — contrast clearly.")
        }

        switch format {
        case .longForm:
            var ctas: [String] = []
            if let observedCTA = firstCTA {
                ctas.append("Reference CTA: \"\(observedCTA)\"")
            }
            ctas.append("Pinned comment + top line of description: direct link to try the workflow/app featured in the walkthrough.")
            ctas.append("End-screen bridge: point viewers to a follow-up deep-dive video so session watch time keeps compounding.")

            return CreativeBrief(
                topic: cleanTopic,
                title: "\(cleanTopic.capitalized) — YouTube Long-Form Brief",
                platform: platform,
                format: .longForm,
                targetAudience: "Search-intent YouTube viewers looking for a clear, step-by-step \(cleanTopic) guide or honest walkthrough.",
                coreAngle: "Build a high-retention long-form pillar video modeled on \(topHandleNote), pairing a high-CTR search title with clear chapters and visual proof.",
                painPointsAddressed: painPoints,
                hookVariations: [
                    "Search-Intent Title + Thumbnail: \"\(cleanTopic.capitalized) Explained (Step-by-Step for Beginners)\" — 0–30s intro previews the exact finished result first.",
                    topFrustration.map { "Pain-Point Hook: Directly call out \"\($0)\" in the first 15s before walking through the exact fix." }
                        ?? "Mistake-Avoidance Angle: \"Stop Making These 3 \(cleanTopic.capitalized) Mistakes\" — 0–30s shows the common pain point before walking through the fix.",
                    "Comparison / Proof Angle: \"I Tested the Fastest Way to Learn \(cleanTopic.capitalized)\" — 0–30s opens with a real before/after demonstration inspired by \(topHandleNote).",
                ],
                shotList: [
                    "0:00–0:30 (Intro Hook): Confirm the title/thumbnail promise immediately, preview the payoff, and skip long channel intros.",
                    "0:30–2:00 (Setup & Context): Frame the core problem viewers search for around \(cleanTopic) and outline what they'll walk away with.",
                    "2:00–6:00 (Core Walkthrough): Teach or demonstrate the 3–5 key steps with clean chapters, screen callouts, and pattern interrupts every 45–60s.",
                    sampleComment.map { "6:00–8:00 (Viewer Objections & Proof): Directly answer real audience questions (e.g. \"\($0)\") with live examples." }
                        ?? "6:00–8:00 (Common Mistakes & Proof): Address top viewer bottlenecks and show real-world results.",
                    "8:00–9:30 (Recap & CTA): Summarize the key takeaway, point to the pinned comment/description link, and tee up the end-screen video.",
                ],
                ctaOptions: ctas,
                references: items,
                opportunityContext: opportunityContext,
                generatedByModel: false
            )

        case .mixed:
            let shortRef = items.first { $0.rankingWindow == .youtubeShorts }
            let longRef = items.first { $0.rankingWindow == .youtubeLong }
            let longNote = longRef.map { "@\($0.handle)" } ?? topHandleNote
            let shortNote = shortRef.map { "@\($0.handle)" } ?? topHandleNote

            return CreativeBrief(
                topic: cleanTopic,
                title: "\(cleanTopic.capitalized) — YouTube Long-Form + Shorts Brief",
                platform: platform,
                format: .mixed,
                targetAudience: "Both search-driven YouTube Long-Form learners and Shorts feed viewers discovering \(cleanTopic).",
                coreAngle: "Film one Long-Form pillar video (modeled on \(longNote)) and slice 3 high-retention Shorts (modeled on \(shortNote)) that funnel discovery traffic back to the full guide.",
                painPointsAddressed: painPoints,
                hookVariations: [
                    "Long-Form Title/Thumbnail (0–30s): \"Complete \(cleanTopic.capitalized) Walkthrough\" — preview the end result in the first 15 seconds.",
                    topFrustration.map { "Short Cutdown #1 (0–3s): Lead with viewer frustration \"\($0)\" and immediately show the faster fix." }
                        ?? "Short Cutdown #1 (0–3s): Lead with the single sharpest tip or visual payoff from the full video with burned-in captions.",
                    "Short Cutdown #2 (0–3s): Call out a relatable \(cleanTopic) mistake and link the related Long-Form video directly on the Short.",
                ],
                shotList: [
                    "Pillar Long-Form (0:00–0:30): Immediate payoff preview + clear roadmap of the 3–5 chapters.",
                    "Pillar Long-Form (0:30–7:00): Chaptered step-by-step demonstration with visual callouts and proof moments.",
                    sampleComment.map { "Pillar Long-Form (7:00–9:00): Answer real comment signal (\"\($0)\"), recap, and pinned-comment CTA." }
                        ?? "Pillar Long-Form (7:00–9:00): Viewer objection Q&A, recap, and pinned-comment + end-screen CTA.",
                    "Shorts Cutdowns (3 × 20–35s): Extract the 3 most self-contained moments, tighten pacing with jump cuts, and attach the YouTube Related Video link to the full guide.",
                ],
                ctaOptions: [
                    "On Shorts: use YouTube's Related Video link to send viewers straight to the full Long-Form guide.",
                    "On Long-Form: pin the primary resource/app link in the top comment and first 2 lines of the description.",
                ],
                references: items,
                opportunityContext: opportunityContext,
                generatedByModel: false
            )

        case .shortForm:
            var ctas: [String] = []
            if let observedCTA = firstCTA {
                ctas.append("Reference CTA: \"\(observedCTA)\"")
            }
            ctas.append("Try it free today — link in bio.")
            ctas.append("Save this for later and comment \"\(cleanTopic.uppercased())\" for the link.")

            return CreativeBrief(
                topic: cleanTopic,
                title: "\(cleanTopic.capitalized) — \(platform) Short-Form Brief",
                platform: platform,
                format: .shortForm,
                targetAudience: "Viewers actively searching for \(cleanTopic) on \(platform) who engage with fast, practical demonstrations.",
                coreAngle: "Model the breakout short-form hook and pacing patterns led by \(topHandleNote) for \"\(cleanTopic)\" on \(platform).",
                painPointsAddressed: painPoints,
                hookVariations: [
                    topFrustration.map { "Problem / Agitation (0–3s): Open with real viewer pain point (\"\($0)\") while showing the fix immediately on-screen." }
                        ?? "Problem / Agitation (0–3s): Call out the #1 frustration people face with \(cleanTopic) while showing the fix immediately on-screen.",
                    "Demo-First (0–3s): Open straight on the core \(cleanTopic) moment (inspired by \(topHandleNote)) with bold, high-contrast captions.",
                    topRequest.map { "Request-Answered POV (0–3s): \"Someone asked: '\($0)' — here's the exact way to do it.\"" }
                        ?? "Social Proof / POV (0–3s): \"POV: You finally found an easier way to handle \(cleanTopic) in under 5 minutes a day.\"",
                ],
                shotList: [
                    "0–3s: Visual + spoken hook\(firstHook.map { " (\($0))" } ?? "") with burned-in caption in the top third.",
                    "3–10s: Fast screen recording or creator POV showing the core \(cleanTopic) workflow in real time.",
                    sampleComment.map { "10–18s: Directly answer viewer objection/comment (e.g. \"\($0)\") with visual proof." }
                        ?? "10–18s: Address the top viewer objection (ease of use, speed, beginner-friendly flow) with visual proof.",
                    "18–25s: Show the clear before/after payoff and close with an on-screen + spoken CTA.",
                ],
                ctaOptions: ctas,
                references: items,
                opportunityContext: opportunityContext,
                generatedByModel: false
            )
        }
    }
}

struct BriefDocument {
    let markdown: String
    let filename: String
    private let version: String

    init(_ brief: CreativeBrief) {
        markdown = brief.markdown
        version = brief.generatedByModel ? "enhanced" : "structured"
        filename = brief.title.lowercased().replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: "/", with: "-") + ".md"
    }

    func export(pick: (String) -> URL?, write: (Data, URL) throws -> Void) -> BriefFeedback? {
        guard let url = pick(filename) else { return nil }
        do {
            try write(Data(markdown.utf8), url)
            return BriefFeedback(message: "Saved the \(version) brief to \(url.lastPathComponent)", failed: false)
        } catch {
            return BriefFeedback(message: "Export failed: \(error.localizedDescription)", failed: true)
        }
    }
}

struct BriefFeedback: Identifiable {
    let id = UUID()
    let message: String
    let failed: Bool
}

struct BriefActions {
    private(set) var copy: BriefFeedback?
    var export: BriefFeedback?

    mutating func copyDocument(_ document: BriefDocument, write: (String) -> Bool) {
        let saved = write(document.markdown)
        copy = BriefFeedback(message: saved ? "Copied" : "Could not copy the brief to the clipboard.", failed: !saved)
    }

    mutating func changedDocument() { copy = nil }

    mutating func expireCopy(_ id: UUID) {
        if copy?.id == id { copy = nil }
    }

    mutating func expireExport(_ id: UUID) {
        if export?.id == id { export = nil }
    }
}

struct CreativeBriefSheet: View {
    let brief: CreativeBrief

    var body: some View {
        BriefEditor(brief: brief).id(brief.id)
    }
}

private struct BriefEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State var brief: CreativeBrief
    @State private var enhancing = false
    @State private var statusNote: String?
    @State private var actions = BriefActions()

    var body: some View {
        let document = BriefDocument(brief)
        let copied = actions.copy?.failed == false
        let copyID = actions.copy?.id
        let exportID = actions.export?.id
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker("CREATIVE BRIEF · \(brief.format.rawValue)")
                    Text(brief.title)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(SwissColor.ink)
                    HStack(spacing: 6) {
                        if enhancing {
                            ProgressView().controlSize(.mini)
                            Text("Enhancing with Apple Intelligence… · \(brief.modelReferences.count) of \(brief.references.count) references")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        } else {
                            Text(brief.referenceSummary)
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                    }
                    if let statusNote, !enhancing {
                        Text(statusNote)
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkTertiary)
                            .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    Button {
                        actions.copyDocument(document) { text in
                            NSPasteboard.general.clearContents()
                            return NSPasteboard.general.setString(text, forType: .string)
                        }
                    } label: {
                        Text(copied ? "Copied" : "Copy Markdown")
                            .frame(minWidth: 92)
                            .contentTransition(.opacity)
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: copied, compact: true))

                    Button("Export .md") { exportMarkdown(document) }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))

                    Button("Done") { dismiss() }
                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                        .keyboardShortcut(.cancelAction)
                }
            }

            if let copy = actions.copy, copy.failed {
                Text(copy.message).font(SwissFont.micro).foregroundStyle(SwissColor.accent)
            }
            if let export = actions.export {
                Text(export.message)
                    .font(SwissFont.micro)
                    .foregroundStyle(export.failed ? SwissColor.accent : SwissColor.positive)
                    .transition(SwissMotion.transition(reduceMotion: reduceMotion))
            }

            SwissHairline(strong: true)

            ScrollView {
                Text(document.markdown)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(SwissColor.ink)
                    .textSelection(.enabled)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(SwissColor.canvas)
            .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
        }
        .padding(22)
        .frame(minWidth: 540, idealWidth: 680, minHeight: 420, idealHeight: 560)
        .background(SwissColor.surface)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: exportID)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: copied)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: statusNote)
        .animation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state, value: enhancing)
        .task {
            guard !brief.generatedByModel else { return }
            enhancing = true
            let result = await CreativeBriefGenerator.enhanceWithAI(base: brief)
            guard !Task.isCancelled else { return }
            enhancing = false
            switch result {
            case .enhanced(let enhanced):
                actions.changedDocument()
                brief = enhanced
                statusNote = nil
            case .retained(let note):
                statusNote = note
            case .cancelled:
                break
            }
        }
        .task(id: copyID) {
            guard let copyID, copied else { return }
            do { try await Task.sleep(for: .milliseconds(1600)) } catch { return }
            actions.expireCopy(copyID)
        }
        .task(id: exportID) {
            guard let exportID, actions.export?.failed == false else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            actions.expireExport(exportID)
        }
    }

    private func exportMarkdown(_ document: BriefDocument) {
        let result = document.export { filename in
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = filename
            return panel.runModal() == .OK ? panel.url : nil
        } write: { data, url in
            try data.write(to: url, options: .atomic)
        }
        if let result { actions.export = result }
    }
}
