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
    let reach: ViewMedian?
    var medianViews: Double? { reach?.value }
    let withViewsCount: Int
    let sliceMedian: ViewMedian?
    var multiplierVsSlice: Double? { sliceMedian.flatMap { reach?.multiple(of: $0) } }
    var isOutperformer: Bool {
        guard let reach, let sliceMedian else { return false }
        return reach.reaches(3, over: 2, of: sliceMedian)
    }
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
}

struct HookPatternInput: Hashable, Encodable, Sendable {
    struct Entry: Hashable, Encodable, Sendable {
        let postId: String
        let title: String
        let hook: String
        let hashtags: [String]
    }

    let format: String
    let videos: [Entry]

    func accepted(_ assignments: [(postId: String, pattern: String)]) -> [String: HookTitlePattern] {
        let responses = Dictionary(grouping: assignments, by: \.postId)
        var result: [String: HookTitlePattern] = [:]
        for entry in videos {
            guard let rows = responses[entry.postId] else { continue }
            let labels = Set(rows.map { $0.pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
            if labels.count == 1, let label = labels.first,
               let pattern = HookTitlePattern.allCases.first(where: { $0.rawValue.lowercased() == label }) {
                result[entry.postId] = pattern
            }
        }
        return result
    }
}

enum HookPatternClassifier {
    static func classifyDeterministic(_ video: Video) -> HookTitlePattern {
        func words(_ field: String) -> String {
            let plain = field.lowercased().filter { $0 != "'" && $0 != "’" }
            return " " + plain.split { !$0.isLetter && !$0.isNumber }.joined(separator: " ") + " "
        }
        let hint = words(video.resolvedHookType ?? "")
        let text = ([words(video.postKey.observedCaption(video.title) ?? ""), hint] + video.hashtags.map(words)).joined(separator: "\n")
        func contains(_ phrases: [String]) -> Bool {
            phrases.contains { text.contains(" \($0) ") }
        }

        if contains(["mistake", "mistakes", "stop", "dont", "never", "wrong", "myth", "myths", "avoid",
                     "ruining", "truth about", "why your", "vs", "versus", "common error", "common errors", "youre doing"])
            || hint.contains(" problem ") || hint.contains(" contrarian ") {
            return .mistakeMyth
        }

        if contains(["song", "songs", "music", "musical", "sing", "sings", "singer", "singers", "singing",
                     "rhythm", "dance", "dances", "dancer", "dancing", "challenge", "challenges", "dancechallenge",
                     "quiz", "quizzes", "guess", "guessing", "test your", "lyrics", "rap", "rapper", "rapping",
                     "bruno", "karaoke", "game", "games", "gaming"]) {
            return .songChallenge
        }

        if text.contains(/\b(?:[2-9]|[1-9]\d+) (?:signs|ways|tips|words|phrases|steps|things|verbs|nouns|mistakes|apps|hacks|lessons|reasons|facts|basics|rules)\b/)
            || text.contains(/\btop [1-9]\d*\b/) || contains(["a z", "a to z", "alphabet"]) {
            return .listicle
        }

        if contains(["pov", "when you", "storytime", "i tried", "i tested", "day in the life", "relatable",
                     "funny", "comedy", "skit", "skits", "reaction", "reactions", "is sign language",
                     "why i", "how i", "my experience", "asked", "what its like"])
            || hint.contains(" story ") || hint.contains(" storytelling ") {
            return .povStory
        }

        if contains(["how to", "learn", "learning", "learned", "lesson", "lessons", "tutorial", "tutorials",
                     "guide", "guides", "beginner", "beginners", "explained", "step by step", "basics",
                     "course", "courses", "class", "classes", "practice", "practicing", "teach", "teacher",
                     "teaching", "introduction", "vocab", "vocabulary", "grammar"]) || hint.contains(" demo ") {
            return .howToTutorial
        }

        return .demoOther
    }

    static func refineWithAI(
        input: HookPatternInput,
        generate: @escaping @Sendable (String) async throws -> [(postId: String, pattern: String)] = generateAssignments,
        waitUntil: @escaping @Sendable (ContinuousClock.Instant) async throws -> Void = { try await Task.sleep(until: $0, clock: .continuous) }
    ) async -> [String: HookTitlePattern]? {
        guard !input.videos.isEmpty else { return nil }
        let result = await ModelDeadline<[String: HookTitlePattern]>.run(for: .seconds(10), waitUntil: waitUntil) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            do {
                let prompt = String(decoding: try encoder.encode(input), as: UTF8.self)
                return input.accepted(try await generate(prompt))
            } catch {
                return [:]
            }
        }
        guard case .completed(let assignments) = result, !assignments.isEmpty else { return nil }
        return assignments
    }

    private static func generateAssignments(_ prompt: String) async throws -> [(postId: String, pattern: String)] {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return [] }
        let instructions = "Assign each supplied postId one hook pattern from the six allowed labels using its title, hook and hashtags."
        let session = LanguageModelSession(model: model, instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        let response = try await session.respond(to: prompt, generating: GeneratedPatternBatch.self, options: options)
        return response.content.assignments.map { ($0.postId, $0.pattern) }
    }
}

struct HookPatternSample {
    private let ranked: [Video]
    private let sliceMedian: ViewMedian?
    let input: HookPatternInput

    init(videos: [Video], label: String) {
        let sorted = videos.sorted { lhs, rhs in
            let left = lhs.views ?? -1
            let right = rhs.views ?? -1
            return left == right ? lhs.postKey.description < rhs.postKey.description : left > right
        }
        ranked = Array(sorted.prefix(25))
        sliceMedian = ViewMedian(ordered: sorted.compactMap(\.views))
        input = HookPatternInput(format: label, videos: ranked.prefix(20).compactMap { video in
            let title = video.postKey.observedCaption(video.title) ?? ""
            let hook = video.resolvedHookType ?? ""
            let tags = Array(video.hashtags.lazy.compactMap(CreativeDeconstruction.nonblank).prefix(5))
            guard !title.isEmpty || !hook.isEmpty || !tags.isEmpty else { return nil }
            return HookPatternInput.Entry(postId: video.postKey.description, title: String(title.prefix(140)),
                                          hook: String(hook.prefix(140)), hashtags: tags)
        })
    }

    func refinementLabel(assignments: [String: HookTitlePattern]) -> String {
        guard !assignments.isEmpty else { return "Refine with AI" }
        return "AI refined \(assignments.count) of \(ranked.count)"
    }

    func buckets(assignments: [String: HookTitlePattern]) -> [HookPatternBucket] {
        Dictionary(grouping: ranked) {
            assignments[$0.postKey.description] ?? HookPatternClassifier.classifyDeterministic($0)
        }.map { pattern, group in
            let views = group.compactMap(\.views)
            // Grouping preserves the descending view order of ranked.
            return HookPatternBucket(pattern: pattern, videos: group, reach: ViewMedian(ordered: views),
                                     withViewsCount: views.count, sliceMedian: sliceMedian,
                                     topVideo: views.isEmpty ? nil : group.first)
        }.sorted { lhs, rhs in
            if lhs.reach != rhs.reach { return AnalyticsCore.descending(lhs.reach, rhs.reach, tie: false) }
            if lhs.videos.count != rhs.videos.count { return lhs.videos.count > rhs.videos.count }
            return lhs.pattern.rawValue < rhs.pattern.rawValue
        }
    }

    static func takeaway(buckets: [HookPatternBucket], label: String) -> String? {
        let scored = buckets.compactMap { bucket in bucket.reach.map { (bucket: bucket, median: $0) } }
        guard scored.count >= 2, let best = scored.first else { return nil }
        let leaders = scored.prefix { $0.median == best.median }
        if leaders.count > 1 {
            let names = leaders.map { $0.bucket.pattern.rawValue }.joined(separator: ", ")
            return "\(names) tie for highest median views (\(SwissNumber.compact(best.median.value))) in \(label)."
        }
        let others = scored.dropFirst()
        if let baseline = others.first(where: { $0.bucket.pattern == .howToTutorial }) ?? others.last,
           best.median.reaches(5, over: 4, of: baseline.median),
           let multiple = best.median.multiple(of: baseline.median) {
            let ratio = multiple.formatted(.number.precision(.fractionLength(1)))
            return "\(best.bucket.pattern.rawValue) has \(ratio)× the median views of \(baseline.bucket.pattern.rawValue) in \(label) (\(SwissNumber.compact(best.median.value)) vs. \(SwissNumber.compact(baseline.median.value)))."
        }
        return "\(best.bucket.pattern.rawValue) leads \(label) with \(SwissNumber.compact(best.median.value)) median views across \(best.bucket.withViewsCount) measured video(s)."
    }
}

enum HookPatternRefinement {
    struct Request: Equatable {
        let id = UUID()
        let input: HookPatternInput
        let previous: [String: HookTitlePattern]
    }
    case idle
    case running(Request)
    case applied(HookPatternInput, [String: HookTitlePattern])
    case failed(HookPatternInput, [String: HookTitlePattern])

    func pending(for input: HookPatternInput) -> Request? {
        guard case let .running(request) = self, request.input == input else { return nil }
        return request
    }

    func assignments(for input: HookPatternInput) -> [String: HookTitlePattern] {
        switch self {
        case let .running(request): request.input == input ? request.previous : [:]
        case let .applied(owner, values), let .failed(owner, values): owner == input ? values : [:]
        case .idle: [:]
        }
    }

    mutating func start(_ input: HookPatternInput) {
        guard !input.videos.isEmpty, pending(for: input) == nil else { return }
        self = .running(Request(input: input, previous: assignments(for: input)))
    }

    mutating func cancel() {
        guard case let .running(request) = self else { return }
        self = request.previous.isEmpty ? .idle : .applied(request.input, request.previous)
    }

    mutating func finish(_ request: Request, assignments: [String: HookTitlePattern]?) {
        guard pending(for: request.input) == request else { return }
        if let assignments, !assignments.isEmpty {
            self = .applied(request.input, assignments)
        } else {
            self = .failed(request.input, request.previous)
        }
    }
}

struct HookPatternBreakdownCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sliceLabel: String
    let videos: [Video]

    @State private var refinement: HookPatternRefinement = .idle
    @State private var expandedPattern: HookTitlePattern?

    private func barColor(for bucket: HookPatternBucket, index: Int) -> Color {
        if bucket.isOutperformer {
            return SwissColor.accent
        }
        return index == 0 ? SwissColor.ink : SwissColor.seriesSecondary
    }

    var body: some View {
        let sample = HookPatternSample(videos: videos, label: sliceLabel)
        let input = sample.input
        let request = refinement.pending(for: input)
        let assignments = refinement.assignments(for: input)
        let activeBuckets = sample.buckets(assignments: assignments)
        let chartBuckets = activeBuckets.filter { $0.medianViews != nil }
        let maxMed = chartBuckets.compactMap(\.medianViews).max() ?? 0

        if !activeBuckets.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                SwissSectionHeader(
                    index: "03",
                    title: "Hook & Title Patterns",
                    subtitle: sliceLabel
                ) {
                    Button {
                        refinement.start(input)
                    } label: {
                        if request != nil {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Refining…")
                            }
                        } else {
                            Text(sample.refinementLabel(assignments: assignments))
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(active: !assignments.isEmpty, compact: true))
                    .disabled(request != nil || input.videos.isEmpty)
                    .help(input.videos.isEmpty ? "No titles, hooks or hashtags in the top 20 videos."
                          : "Refine up to 20 videos with Apple Intelligence. Other videos keep their local classifications.")
                }

                if case let .failed(owner, _) = refinement, owner == input {
                    Text(assignments.isEmpty ? "AI refinement didn’t complete. Showing local patterns." : "AI refinement didn’t complete. Showing the previous refinement.")
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }

                if let takeaway = HookPatternSample.takeaway(buckets: activeBuckets, label: sliceLabel) {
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

                if !chartBuckets.isEmpty {
                    Chart(Array(chartBuckets.enumerated()), id: \.element.id) { idx, bucket in
                        BarMark(
                            x: .value("Median Views", bucket.medianViews ?? 0),
                            y: .value("Pattern", bucket.pattern.rawValue),
                            height: .fixed(14)
                        )
                        .foregroundStyle(barColor(for: bucket, index: idx))
                        .cornerRadius(0)
                        .annotation(position: .trailing, alignment: .leading, spacing: 8) {
                            HStack(spacing: 5) {
                                Text(SwissNumber.compact(bucket.medianViews ?? 0))
                                    .font(SwissFont.microTabular)
                                    .foregroundStyle(SwissColor.ink)
                                if let mult = bucket.multiplierVsSlice {
                                    Text("\(mult.formatted(.number.precision(.fractionLength(1))))×")
                                        .font(SwissFont.kicker.monospacedDigit())
                                        .foregroundStyle(bucket.isOutperformer ? SwissColor.accent : SwissColor.inkSecondary)
                                }
                                Text("n=\(bucket.withViewsCount)")
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                    }
                    .chartXScale(domain: 0...(max(1, maxMed) * 1.32))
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
                        let isOutperformer = bucket.isOutperformer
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
            .onChange(of: input) { _, _ in
                refinement = .idle
                expandedPattern = nil
            }
            .onDisappear { refinement.cancel() }
            .task(id: request?.id) {
                guard let request else { return }
                let result = await HookPatternClassifier.refineWithAI(input: request.input)
                guard !Task.isCancelled else { return }
                refinement.finish(request, assignments: result)
            }
        }
    }
}
