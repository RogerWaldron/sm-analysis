import Charts
import Foundation
import FoundationModels
import SwiftUI

enum HookTitlePattern: String, CaseIterable, Identifiable, Sendable {
    case mistakeMyth = "Mistake / Myth-Bust"
    case listicle = "Listicle / Numbered"
    case howToTutorial = "How-To / Tutorial"
    case povStory = "POV / Relatable"
    case songChallenge = "Song / Challenge"
    case demoOther = "Demo / General"

    var id: String { rawValue }

    var tint: Color {
        switch self {
        case .mistakeMyth: .orange
        case .listicle: .blue
        case .howToTutorial: .teal
        case .povStory: .purple
        case .songChallenge: .pink
        case .demoOther: .gray
        }
    }
}

struct HookPatternBucket: Identifiable {
    let pattern: HookTitlePattern
    let videos: [Video]
    let medianViews: Double
    let withViewsCount: Int
    let multiplierVsSlice: Double?
    let topVideo: Video?

    var id: String { pattern.id }
}

@Generable
private struct GeneratedPatternAssignment {
    @Guide(description: "Video post ID exactly as supplied.")
    var postId: String
    @Guide(description: "Exactly one of: Mistake / Myth-Bust, Listicle / Numbered, How-To / Tutorial, POV / Relatable, Song / Challenge, Demo / General")
    var pattern: String
}

@Generable
private struct GeneratedPatternBatch {
    @Guide(description: "Pattern classification for each supplied video.")
    var assignments: [GeneratedPatternAssignment]
    @Guide(description: "One concise, data-grounded sentence summarizing which hook/title style is outperforming in this format.")
    var takeaway: String
}

enum HookPatternClassifier {
    static func classifyDeterministic(_ video: Video) -> HookTitlePattern {
        let hookHint = (video.hookType ?? video.parsedDeconstruction?.hookType ?? "").lowercased()
        let text = [video.title ?? "", hookHint, video.hashtags.joined(separator: " ")]
            .joined(separator: " ")
            .lowercased()

        // 1. Mistake / Myth-Bust / Comparison
        let mistakeKeywords = [
            "mistake", "stop ", "don't ", "dont ", "never ", "wrong", "myth",
            "avoid", "ruining", "truth about", "why your", " vs ", " vs.", "versus",
            "common error", "you're doing", "youre doing",
        ]
        if mistakeKeywords.contains(where: { text.contains($0) }) || hookHint.contains("problem") || hookHint.contains("contrarian") {
            return .mistakeMyth
        }

        // 2. Song / Rhythm / Quiz / Challenge
        let songChallengeKeywords = [
            "song", "music", "sing", "rhythm", "dance", "challenge", "quiz",
            "guess", "test your", "lyrics", "rap", "bruno", "karaoke", "game",
        ]
        if songChallengeKeywords.contains(where: { text.contains($0) }) {
            return .songChallenge
        }

        // 3. Listicle / Numbered
        if text.firstMatch(of: /\b([2-9]|[1-9]\d)\s+(?:signs|ways|tips|words|phrases|steps|things|verbs|nouns|mistakes|apps|hacks|lessons|reasons|facts|basics|rules)\b/) != nil
            || text.contains("top 10") || text.contains("top 5") || text.contains("top 3")
            || text.contains("a-z") || text.contains("a to z") || text.contains("alphabet") {
            return .listicle
        }

        // 4. POV / Relatable / Story / Q&A
        let povKeywords = [
            "pov", "when you", "storytime", "i tried", "i tested", "day in the life",
            "relatable", "funny", "comedy", "skit", "reaction", "is sign language",
            "why i ", "how i ", "my experience", "asked ", "what it's like",
        ]
        if povKeywords.contains(where: { text.contains($0) }) || hookHint.contains("pov") || hookHint.contains("story") {
            return .povStory
        }

        // 5. How-To / Tutorial
        let tutorialKeywords = [
            "how to", "learn", "lesson", "tutorial", "guide", "beginner",
            "explained", "step by step", "step-by-step", "basics", "course",
            "class", "practice", "teach", "introduction", "vocab", "grammar",
        ]
        if tutorialKeywords.contains(where: { text.contains($0) }) || hookHint.contains("tutorial") || hookHint.contains("demo") {
            return .howToTutorial
        }

        return .demoOther
    }

    static func refineWithAI(
        videos: [Video],
        sliceLabel: String,
        timeoutSeconds: Double = 10
    ) async -> (assignments: [String: HookTitlePattern], takeaway: String?)? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability, !videos.isEmpty else { return nil }
        let sample = Array(videos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }.prefix(20))
        let payload: [[String: Any]] = sample.map { v in
            [
                "postId": v.postId,
                "title": String(v.name.prefix(140)),
                "views": v.views ?? 0,
                "hashtags": Array(v.hashtags.prefix(5)),
            ]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: ["format": sliceLabel, "videos": payload], options: [.sortedKeys]) else {
            return nil
        }
        let prompt = String(decoding: data, as: UTF8.self)
        let instructions = """
            Classify each video's title/hook into exactly one of these 6 buckets:
            - Mistake / Myth-Bust
            - Listicle / Numbered
            - How-To / Tutorial
            - POV / Relatable
            - Song / Challenge
            - Demo / General
            Then write one concrete, data-grounded takeaway sentence comparing which pattern earns higher views in this format.
            """
        do {
            let result: ([String: HookTitlePattern], String?)? = try await withThrowingTaskGroup(of: ([String: HookTitlePattern], String?)?.self) { group in
                group.addTask {
                    let session = LanguageModelSession(model: model, instructions: instructions)
                    #if compiler(>=6.4)
                    let options = GenerationOptions(samplingMode: .greedy)
                    #else
                    let options = GenerationOptions(sampling: .greedy)
                    #endif
                    let res = try await session.respond(to: prompt, generating: GeneratedPatternBatch.self, options: options)
                    var map: [String: HookTitlePattern] = [:]
                    for item in res.content.assignments {
                        if let parsed = HookTitlePattern.allCases.first(where: { $0.rawValue.caseInsensitiveCompare(item.pattern.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame }) {
                            map[item.postId] = parsed
                        }
                    }
                    let note = res.content.takeaway.trimmingCharacters(in: .whitespacesAndNewlines)
                    return (map, note.isEmpty ? nil : note)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeoutSeconds))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }
            return result
        } catch {
            return nil
        }
    }
}

struct HookPatternBreakdownCard: View {
    let sliceLabel: String
    let videos: [Video]

    @State private var aiAssignments: [String: HookTitlePattern] = [:]
    @State private var aiTakeaway: String?
    @State private var refining = false
    @State private var expandedPattern: HookTitlePattern?

    private func median(_ values: [Int]) -> Double {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return Double(sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return Double(sorted[mid])
    }

    private var sliceMedianViews: Double {
        median(videos.compactMap(\.views))
    }

    private var buckets: [HookPatternBucket] {
        let topSample = Array(videos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }.prefix(25))
        guard !topSample.isEmpty else { return [] }
        let baseMed = sliceMedianViews

        let grouped = Dictionary(grouping: topSample) { video -> HookTitlePattern in
            aiAssignments[video.postId] ?? HookPatternClassifier.classifyDeterministic(video)
        }

        return grouped.compactMap { pattern, group -> HookPatternBucket? in
            let views = group.compactMap(\.views).filter { $0 > 0 }
            let med = median(views)
            let mult: Double? = (baseMed > 0 && med > 0) ? (med / baseMed) : nil
            let topVid = group.max { ($0.views ?? -1) < ($1.views ?? -1) }
            return HookPatternBucket(
                pattern: pattern,
                videos: group.sorted { ($0.views ?? -1) > ($1.views ?? -1) },
                medianViews: med,
                withViewsCount: views.count,
                multiplierVsSlice: mult,
                topVideo: topVid
            )
        }
        .sorted { lhs, rhs in
            if lhs.medianViews != rhs.medianViews { return lhs.medianViews > rhs.medianViews }
            return lhs.videos.count > rhs.videos.count
        }
    }

    private var autoTakeaway: String? {
        if let aiTakeaway { return aiTakeaway }
        let scored = buckets.filter { $0.medianViews > 0 && $0.withViewsCount >= 1 }
        guard scored.count >= 2, let best = scored.first else { return nil }
        let baseline = scored.first(where: { $0.pattern == .howToTutorial && $0.pattern != best.pattern }) ?? scored.last!
        guard baseline.medianViews > 0 else { return nil }
        let ratio = best.medianViews / baseline.medianViews
        if ratio >= 1.25 {
            return "\(best.pattern.rawValue) averages \(ratio.formatted(.number.precision(.fractionLength(1))))× higher median views (\(formatCompact(best.medianViews))) than \(baseline.pattern.rawValue) (\(formatCompact(baseline.medianViews))) in \(sliceLabel)."
        }
        return "\(best.pattern.rawValue) leads \(sliceLabel) with \(formatCompact(best.medianViews)) median views across \(best.videos.count) video(s)."
    }

    var body: some View {
        let activeBuckets = buckets
        let chartBuckets = activeBuckets.filter { $0.medianViews > 0 }
        let maxMed = chartBuckets.map(\.medianViews).max() ?? 0

        if !activeBuckets.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label("Hook & Title Pattern Breakdown · \(sliceLabel)", systemImage: "text.magnifyingglass")
                        .font(.headline)
                    Spacer()
                    Button {
                        runAIRefine()
                    } label: {
                        if refining {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Refining…")
                            }
                        } else {
                            Label(aiAssignments.isEmpty ? "Refine with AI" : "AI Refined", systemImage: "sparkles")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(refining)
                    .help("Use on-device Apple Intelligence to refine hook/title bucket assignments for the top 20 videos")
                }

                if let takeaway = autoTakeaway {
                    Text(takeaway)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                }

                if !chartBuckets.isEmpty && maxMed > 0 {
                    Chart(chartBuckets) { bucket in
                        BarMark(
                            x: .value("Median Views", bucket.medianViews),
                            y: .value("Pattern", bucket.pattern.rawValue),
                            height: .fixed(20)
                        )
                        .foregroundStyle(bucket.pattern.tint)
                        .cornerRadius(5)
                        .annotation(position: .trailing, alignment: .leading, spacing: 8) {
                            let multText = bucket.multiplierVsSlice.map { " · \($0.formatted(.number.precision(.fractionLength(1))))× med" } ?? ""
                            Text("\(formatCompact(bucket.medianViews)) (n=\(bucket.withViewsCount)\(multText))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .chartXScale(domain: 0...(maxMed * 1.28))
                    .chartYAxis {
                        AxisMarks(preset: .aligned, position: .leading) { value in
                            AxisValueLabel {
                                if let label = value.as(String.self) {
                                    Text(label)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .padding(.trailing, 6)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
                                .foregroundStyle(.secondary.opacity(0.35))
                            AxisValueLabel {
                                if let num = value.as(Double.self) {
                                    Text(formatCompact(num))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .frame(height: CGFloat(max(90, chartBuckets.count * 34 + 26)))
                }

                // Compact expandable pattern examples
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(activeBuckets) { bucket in
                        let isExpanded = expandedPattern == bucket.pattern
                        VStack(alignment: .leading, spacing: 4) {
                            Button {
                                expandedPattern = isExpanded ? nil : bucket.pattern
                            } label: {
                                HStack(spacing: 8) {
                                    Circle().fill(bucket.pattern.tint).frame(width: 8, height: 8)
                                    Text(bucket.pattern.rawValue)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(bucket.videos.count) video\(bucket.videos.count == 1 ? "" : "s")")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    if let top = bucket.topVideo {
                                        Text("· e.g. \"\(top.name)\"")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    if let mult = bucket.multiplierVsSlice, mult >= 1.5 {
                                        Text("\(mult.formatted(.number.precision(.fractionLength(1))))× slice med")
                                            .font(.caption2.monospacedDigit().weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.green.opacity(0.16), in: Capsule())
                                            .foregroundStyle(.green)
                                    }
                                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                ForEach(bucket.videos.prefix(4)) { video in
                                    HStack(spacing: 8) {
                                        Text("@\(video.handle)").font(.caption2.weight(.semibold))
                                        Text(video.name).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                        Spacer()
                                        if let views = video.views {
                                            Text("\(formatCompact(Double(views))) views")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.leading, 16)
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            .onChange(of: sliceLabel) { _, _ in
                aiAssignments = [:]
                aiTakeaway = nil
                expandedPattern = nil
            }
        }
    }

    private func runAIRefine() {
        guard !refining else { return }
        refining = true
        let currentVideos = videos
        let label = sliceLabel
        Task {
            defer { refining = false }
            if let result = await HookPatternClassifier.refineWithAI(videos: currentVideos, sliceLabel: label, timeoutSeconds: 10) {
                aiAssignments = result.assignments
                aiTakeaway = result.takeaway
            }
        }
    }

    private func formatCompact(_ value: Double) -> String {
        if value >= 1_000_000 {
            return "\((value / 1_000_000).formatted(.number.precision(.fractionLength(1))))M"
        }
        if value >= 1_000 {
            return "\((value / 1_000).formatted(.number.precision(.fractionLength(1))))K"
        }
        return "\(Int(value.rounded()))"
    }
}
