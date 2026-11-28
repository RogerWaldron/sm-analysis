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
        case .mistakeMyth: SwissColor.accent
        case .listicle: SwissColor.seriesPrimary
        case .howToTutorial: SwissColor.seriesSecondary
        case .povStory: SwissColor.seriesSecondary
        case .songChallenge: SwissColor.seriesTertiary
        case .demoOther: SwissColor.seriesTertiary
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

        let mistakeKeywords = [
            "mistake", "stop ", "don't ", "dont ", "never ", "wrong", "myth",
            "avoid", "ruining", "truth about", "why your", " vs ", " vs.", "versus",
            "common error", "you're doing", "youre doing",
        ]
        if mistakeKeywords.contains(where: { text.contains($0) }) || hookHint.contains("problem") || hookHint.contains("contrarian") {
            return .mistakeMyth
        }

        let songChallengeKeywords = [
            "song", "music", "sing", "rhythm", "dance", "challenge", "quiz",
            "guess", "test your", "lyrics", "rap", "bruno", "karaoke", "game",
        ]
        if songChallengeKeywords.contains(where: { text.contains($0) }) {
            return .songChallenge
        }

        if text.firstMatch(of: /\b([2-9]|[1-9]\d)\s+(?:signs|ways|tips|words|phrases|steps|things|verbs|nouns|mistakes|apps|hacks|lessons|reasons|facts|basics|rules)\b/) != nil
            || text.contains("top 10") || text.contains("top 5") || text.contains("top 3")
            || text.contains("a-z") || text.contains("a to z") || text.contains("alphabet") {
            return .listicle
        }

        let povKeywords = [
            "pov", "when you", "storytime", "i tried", "i tested", "day in the life",
            "relatable", "funny", "comedy", "skit", "reaction", "is sign language",
            "why i ", "how i ", "my experience", "asked ", "what it's like",
        ]
        if povKeywords.contains(where: { text.contains($0) }) || hookHint.contains("pov") || hookHint.contains("story") {
            return .povStory
        }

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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sliceLabel: String
    let videos: [Video]

    @State private var aiAssignments: [String: HookTitlePattern] = [:]
    @State private var aiTakeaway: String?
    @State private var refining = false
    @State private var expandedPattern: HookTitlePattern?

    private var sliceMedianViews: Double {
        AnalyticsCore.median(videos.compactMap(\.views)) ?? 0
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
            let med = AnalyticsCore.median(views) ?? 0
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
        guard scored.count >= 2,
              let best = scored.first,
              let baseline = scored.first(where: { $0.pattern == .howToTutorial && $0.pattern != best.pattern }) ?? scored.last,
              baseline.medianViews > 0 else { return nil }
        let ratio = best.medianViews / baseline.medianViews
        if ratio >= 1.25 {
            return "\(best.pattern.rawValue) averages \(ratio.formatted(.number.precision(.fractionLength(1))))× higher median views (\(SwissNumber.compact(best.medianViews))) than \(baseline.pattern.rawValue) (\(SwissNumber.compact(baseline.medianViews))) in \(sliceLabel)."
        }
        return "\(best.pattern.rawValue) leads \(sliceLabel) with \(SwissNumber.compact(best.medianViews)) median views across \(best.videos.count) video(s)."
    }

    private func barColor(for bucket: HookPatternBucket, index: Int) -> Color {
        if let mult = bucket.multiplierVsSlice, mult >= 1.5 {
            return SwissColor.accent
        }
        return index == 0 ? SwissColor.ink : SwissColor.seriesSecondary
    }

    var body: some View {
        let activeBuckets = buckets
        let chartBuckets = activeBuckets.filter { $0.medianViews > 0 }
        let maxMed = chartBuckets.map(\.medianViews).max() ?? 0

        if !activeBuckets.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SwissSectionHeader(
                    index: "03",
                    title: "Hook & Title Patterns",
                    subtitle: sliceLabel
                ) {
                    Button {
                        runAIRefine()
                    } label: {
                        if refining {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Refining…")
                            }
                        } else {
                            Text(aiAssignments.isEmpty ? "Refine with AI" : "AI Refined")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: !aiAssignments.isEmpty, compact: true))
                    .disabled(refining)
                    .help("Use on-device Apple Intelligence to refine hook/title bucket assignments for the top 20 videos")
                }

                if let takeaway = autoTakeaway {
                    HStack(alignment: .top, spacing: 10) {
                        Rectangle()
                            .fill(SwissColor.accent)
                            .frame(width: 2)
                        Text(takeaway)
                            .font(SwissFont.bodyStrong)
                            .foregroundStyle(SwissColor.ink)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }

                if !chartBuckets.isEmpty && maxMed > 0 {
                    Chart(Array(chartBuckets.enumerated()), id: \.element.id) { idx, bucket in
                        BarMark(
                            x: .value("Median Views", bucket.medianViews),
                            y: .value("Pattern", bucket.pattern.rawValue),
                            height: .fixed(14)
                        )
                        .foregroundStyle(barColor(for: bucket, index: idx))
                        .cornerRadius(0)
                        .annotation(position: .trailing, alignment: .leading, spacing: 8) {
                            HStack(spacing: 5) {
                                Text(SwissNumber.compact(bucket.medianViews))
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(SwissColor.ink)
                                if let mult = bucket.multiplierVsSlice {
                                    Text("\(mult.formatted(.number.precision(.fractionLength(1))))×")
                                        .font(SwissFont.kicker.monospacedDigit())
                                        .foregroundStyle(mult >= 1.5 ? SwissColor.accent : SwissColor.inkSecondary)
                                }
                                Text("n=\(bucket.withViewsCount)")
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                    }
                    .chartXScale(domain: 0...(maxMed * 1.32))
                    .chartYAxis {
                        AxisMarks(preset: .aligned, position: .leading) { value in
                            AxisValueLabel {
                                if let label = value.as(String.self) {
                                    Text(label)
                                        .font(SwissFont.microStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .padding(.trailing, 8)
                                }
                            }
                        }
                    }
                    .chartXAxis {
                        AxisMarks(values: .automatic(desiredCount: 4)) { value in
                            AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                                .foregroundStyle(SwissColor.hairline)
                            AxisValueLabel {
                                if let num = value.as(Double.self) {
                                    Text(SwissNumber.compact(num))
                                        .font(SwissFont.kicker.monospacedDigit())
                                        .foregroundStyle(SwissColor.inkSecondary)
                                }
                            }
                        }
                    }
                    .frame(height: CGFloat(max(80, chartBuckets.count * 28 + 20)))
                }

                // Hairline expandable rows
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(activeBuckets.enumerated()), id: \.element.id) { idx, bucket in
                        let isExpanded = expandedPattern == bucket.pattern
                        let isOutperformer = (bucket.multiplierVsSlice ?? 0) >= 1.5
                        VStack(alignment: .leading, spacing: 6) {
                            Button {
                                withAnimation(reduceMotion ? SwissMotion.reducedFade : SwissMotion.state) {
                                    expandedPattern = isExpanded ? nil : bucket.pattern
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Rectangle()
                                        .fill(barColor(for: bucket, index: idx))
                                        .frame(width: 6, height: 6)
                                    Text(bucket.pattern.rawValue)
                                        .font(SwissFont.bodyStrong)
                                        .foregroundStyle(SwissColor.ink)
                                        .frame(width: 150, alignment: .leading)
                                    if let top = bucket.topVideo {
                                        Text(top.name)
                                            .font(SwissFont.micro)
                                            .foregroundStyle(SwissColor.inkSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(bucket.videos.count) vid")
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .frame(width: 48, alignment: .trailing)
                                    if let mult = bucket.multiplierVsSlice {
                                        Text("\(mult.formatted(.number.precision(.fractionLength(1))))×")
                                            .font(SwissFont.tabularStrong)
                                            .foregroundStyle(isOutperformer ? SwissColor.accent : SwissColor.inkSecondary)
                                            .frame(width: 46, alignment: .trailing)
                                    } else {
                                        Text("—")
                                            .font(SwissFont.tabular)
                                            .foregroundStyle(SwissColor.inkTertiary)
                                            .frame(width: 46, alignment: .trailing)
                                    }
                                    Image(systemName: isExpanded ? "minus" : "plus")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(SwissColor.inkSecondary)
                                        .contentTransition(.symbolEffect(.replace))
                                        .frame(width: 14)
                                }
                                .padding(.vertical, 8)
                                .swissRowHover()
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if isExpanded {
                                VStack(alignment: .leading, spacing: 5) {
                                    ForEach(bucket.videos.prefix(4)) { video in
                                        HStack(spacing: 10) {
                                            Text("@\(video.handle)")
                                                .font(SwissFont.microStrong)
                                                .foregroundStyle(SwissColor.ink)
                                                .frame(width: 130, alignment: .leading)
                                                .lineLimit(1)
                                            Text(video.name)
                                                .font(SwissFont.micro)
                                                .foregroundStyle(SwissColor.inkSecondary)
                                                .lineLimit(1)
                                            Spacer()
                                            Text(video.views.map { SwissNumber.compact($0) } ?? "—")
                                                .font(SwissFont.microTabular)
                                                .foregroundStyle(SwissColor.ink)
                                                .frame(width: 56, alignment: .trailing)
                                        }
                                    }
                                }
                                .padding(.leading, 16)
                                .padding(.bottom, 10)
                                .transition(SwissMotion.transition(reduceMotion: reduceMotion))
                            }
                        }
                        SwissHairline()
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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
}
