import AVFoundation
import Foundation
import FoundationModels
import Speech

// MARK: - Domain Types

enum VideoAspectRatio: String, CaseIterable, Identifiable, Codable, Sendable {
    case vertical9x16 = "9:16"
    case landscape16x9 = "16:9"
    case square1x1 = "1:1"

    var id: String { rawValue }

    var width: Int {
        switch self {
        case .vertical9x16: 1080
        case .landscape16x9: 1920
        case .square1x1: 1080
        }
    }

    var height: Int {
        switch self {
        case .vertical9x16: 1920
        case .landscape16x9: 1080
        case .square1x1: 1080
        }
    }

    var displayLabel: String {
        switch self {
        case .vertical9x16: "9:16 Vertical"
        case .landscape16x9: "16:9 Wide"
        case .square1x1: "1:1 Square"
        }
    }

    var ratio: Double {
        Double(width) / Double(height)
    }
}

enum TeaserVisualStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case swissEditorial = "Swiss Editorial"
    case obsidianKinetic = "Obsidian Kinetic"
    case studioClean = "Studio Clean"

    var id: String { rawValue }
}

struct TimedWord: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let word: String
    let start: Double
    let duration: Double

    var end: Double { start + duration }

    init(id: String? = nil, word: String, start: Double, duration: Double) {
        self.id = id ?? "\(Int(exactly: (start * 1000).rounded()).map(String.init) ?? String(start))-\(word)"
        self.word = word
        self.start = start.isFinite ? max(0, start) : 0
        self.duration = start.isFinite && duration.isFinite ? max(0, duration + min(0, start)) : 0
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: fields.decode(String.self, forKey: .id), word: fields.decode(String.self, forKey: .word),
                      start: fields.decode(Double.self, forKey: .start), duration: fields.decode(Double.self, forKey: .duration))
    }

    static func timeline(_ words: [TimedWord], within limit: Double) -> [TimedWord] {
        words.compactMap { entry -> TimedWord? in
            let duration = min(entry.duration, limit - entry.start)
            guard duration > 0, !entry.word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return TimedWord(id: entry.id, word: entry.word, start: entry.start, duration: duration)
        }.sorted { $0.start < $1.start }
    }
}

struct HyperframesPromptDirectives: Codable, Equatable, Sendable {
    let targetDurationSeconds: Double
    let keywordTitlesTimedToWords: Bool
    let numberedPointGraphics: Bool
    let punchInsEnabled: Bool
    let noTerminalMode: Bool
    let isOpener: Bool

    static let defaultOpenerPrompt = "edit the first thirty seconds into a finished opener using Hyperframes. Keyword titles timed to my words. a graphic for each numbered point. Punch-ins where they help. no terminal: no preview, no renders"

    var badgeLabels: [String] {
        let seconds = targetDurationSeconds.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).precision(.fractionLength(0...2)))
        var labels: [String] = ["\(seconds)s \(isOpener ? "Opener" : "Teaser")"]
        if keywordTitlesTimedToWords { labels.append("Timed Keyword Titles") }
        if numberedPointGraphics { labels.append("Numbered Graphics") }
        if punchInsEnabled { labels.append("Punch-Ins") }
        if noTerminalMode { labels.append("No Terminal") }
        return labels
    }
}

struct HyperframesPromptPreset: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let prompt: String

    static let all: [HyperframesPromptPreset] = [
        HyperframesPromptPreset(
            id: "finished-30s-opener",
            name: "30s Finished Opener",
            prompt: HyperframesPromptDirectives.defaultOpenerPrompt
        ),
        HyperframesPromptPreset(
            id: "15s-hook-test",
            name: "15s Hook Teaser",
            prompt: "edit the first 15 seconds into a punchy hook opener using Hyperframes. Keyword titles timed to my words. Punch-ins where they help. no terminal: no preview, no renders"
        ),
        HyperframesPromptPreset(
            id: "3-point-myth-buster",
            name: "3-Point Myth Buster",
            prompt: "edit the first thirty seconds into a 3-point myth-buster opener using Hyperframes. Keyword titles timed to my words. a graphic for each numbered point. Punch-ins on every reveal. no terminal: no preview, no renders"
        ),
        HyperframesPromptPreset(
            id: "voc-pain-payoff",
            name: "VoC Pain → Payoff",
            prompt: "edit the first 25 seconds into a customer-pain opener using Hyperframes. Keyword titles timed to my words. a graphic for each numbered point. Punch-ins on objections and CTA. no terminal: no preview, no renders"
        ),
    ]
}

enum PointGraphicSymbol: String, CaseIterable, Codable, Equatable, Sendable {
    case spark
    case target
    case bolt
    case layers
    case check
    case flame

    static let palette: [PointGraphicSymbol] = [.spark, .target, .bolt, .layers, .check, .flame]

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self))?.lowercased() ?? ""
        self = PointGraphicSymbol(rawValue: raw) ?? .spark
    }
}

enum TeaserBeatKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case hookTitle = "Hook Title"
    case keywordTitle = "Keyword Title"
    case numberedPoint = "Numbered Graphic"
    case ctaCard = "CTA / Payoff"

    var id: String { rawValue }

    var trackIndex: Int {
        switch self {
        case .numberedPoint: 1
        case .hookTitle, .keywordTitle, .ctaCard: 2
        }
    }
}

struct TeaserBeat: Identifiable, Codable, Equatable, Sendable {
    enum CopyField {
        case headline, keyword, subtitle

        var keyPath: WritableKeyPath<TeaserBeat, String> {
            switch self {
            case .headline: \.headline
            case .keyword: \.keyword
            case .subtitle: \.subtitle
            }
        }
    }

    var id: String
    var kind: TeaserBeatKind
    var start: Double
    var duration: Double
    var headline: String
    var keyword: String
    var subtitle: String
    var pointNumber: Int?
    var graphicSymbol: PointGraphicSymbol

    var end: Double { start + duration }
    var pointLabel: String { String(format: "%02lld", Int64(pointNumber ?? 1)) }

    // Keep the cue IDs already stored in drafts ("beat-3" owns "punch-3").
    var punchInID: String { id.replacingOccurrences(of: "beat-", with: "punch-", options: .anchored) }
    var keywordCueReason: String { "Keyword emphasis: \(keyword)" }

    /// Pure smart constructor that enforces beat invariants (positive duration, non-negative start,
    /// `pointNumber >= 1` iff `.numberedPoint`).
    static func make(
        id: String,
        kind: TeaserBeatKind,
        start: Double,
        duration: Double,
        headline: String,
        keyword: String,
        subtitle: String,
        pointNumber: Int? = nil,
        graphicSymbol: PointGraphicSymbol = .spark
    ) -> TeaserBeat {
        let normalizedPointNumber: Int? = switch kind {
        case .numberedPoint: max(1, pointNumber ?? 1)
        case .hookTitle, .keywordTitle, .ctaCard: nil
        }
        return TeaserBeat(
            id: id,
            kind: kind,
            start: max(0, start),
            duration: max(0.25, duration),
            headline: headline,
            keyword: keyword,
            subtitle: subtitle,
            pointNumber: normalizedPointNumber,
            graphicSymbol: graphicSymbol
        )
    }
}

struct PunchInCue: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var start: Double
    var duration: Double
    var scale: Double
    var focusYPercent: Double
    var reason: String

    var end: Double { start + duration }
}

struct HyperframesStoryboard: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var title: String
    var topic: String?
    var prompt: String
    var script: String
    var aspect: VideoAspectRatio
    var style: TeaserVisualStyle
    var durationSeconds: Double
    var fps: Int
    var directives: HyperframesPromptDirectives
    var sourceVideoPath: String?
    var beats: [TeaserBeat]
    var punchIns: [PunchInCue]
    var timedWords: [TimedWord]
    var generatedByModel: Bool

    func beatIndex(_ beatID: String, from origin: Self) -> Int? {
        guard id == origin.id, generatedByModel == origin.generatedByModel else { return nil }
        return beats.firstIndex { $0.id == beatID }
    }

    mutating func editBeat(
        _ beatID: String, from origin: Self, field: TeaserBeat.CopyField, to value: String
    ) -> Bool {
        guard let index = beatIndex(beatID, from: origin),
              !beats[index][keyPath: field.keyPath].utf8.elementsEqual(value.utf8) else { return false }
        beats[index][keyPath: field.keyPath] = value
        let beat = beats[index]
        if field == .keyword, beat.kind == .keywordTitle,
           let cue = punchIns.firstIndex(where: { $0.id == beat.punchInID }) {
            punchIns[cue].reason = beat.keywordCueReason
        }
        return true
    }
}

struct HyperframesBundle: Equatable, Sendable {
    let compositionID: String
    let previewHTML: String
    let exportHTML: String
    let configJSON: String
    let readmeMarkdown: String
}

// MARK: - Discovered Copy Collector

enum DiscoveredCopyKind: String, CaseIterable, Identifiable, Sendable {
    case hook = "Hooks"
    case opportunity = "Opportunities"
    case voc = "VoC Quotes"
    case caption = "Top Captions"

    var id: String { rawValue }
}

struct DiscoveredCopySnippet: Identifiable, Equatable, Sendable {
    let id: String
    let kind: DiscoveredCopyKind
    let title: String
    let body: String
    let sourceLabel: String
    let topic: String?
    let metricBadge: String?
}

enum DiscoveredCopyCollector {
    static func topics(in library: Library) -> [String] {
        library.videos.searchTermChoices
    }

    static func visibleSnippets(in library: Library, topic: String?, kind: DiscoveredCopyKind, search: String) -> [DiscoveredCopySnippet] {
        collect(from: library, topic: topic, kinds: [kind], search: search)
    }

    static func collect(from library: Library, topic: String? = nil,
                        kinds: [DiscoveredCopyKind] = DiscoveredCopyKind.allCases, search: String = "",
                        includeHookCTA: Bool = true) -> [DiscoveredCopySnippet] {
        let selectedTopic = CreativeDeconstruction.nonblank(topic)
        let scopedVideos = library.researchVideos(for: selectedTopic)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var snippets: [DiscoveredCopySnippet] = []

        func appendMatches<Row>(from rows: [Row], limit: Int, snippet: (Row) -> DiscoveredCopySnippet?) {
            var added = 0
            for row in rows {
                guard let item = snippet(row) else { continue }
                guard query.isEmpty || item.title.lowercased().contains(query) || item.body.lowercased().contains(query)
                    || item.sourceLabel.lowercased().contains(query) else { continue }
                snippets.append(item)
                added += 1
                if added == limit { break }
            }
        }

        for kind in kinds {
            switch kind {
            case .hook:
                let hookVideos = scopedVideos.filter { $0.parsedDeconstruction != nil || $0.resolvedHookType != nil || $0.resolvedCTA != nil }
                appendMatches(from: hookVideos.sorted(by: Video.byViewsThenKey), limit: 25) { video in
                    guard let copy = video.hookCopy(includingCTA: includeHookCTA) else { return nil }
                    return DiscoveredCopySnippet(id: "hook:\(video.postKey)", kind: .hook, title: video.resolvedHookType ?? "Hook",
                        body: copy, sourceLabel: "@\(video.handle)", topic: selectedTopic ?? video.topic,
                        metricBadge: video.views.map { "\(SwissNumber.compact($0)) views" })
                }
            case .opportunity:
                let report = CommentOpportunityAnalyzer.analyze(videos: scopedVideos, customKeywords: library.opportunityKeywords,
                                                               selectedTopic: selectedTopic)
                appendMatches(from: report.allMatches, limit: 30) { match in
                    DiscoveredCopySnippet(id: "opp:\(match.id)", kind: .opportunity,
                        title: "\(match.category.rawValue) · \(match.matchedTrigger)", body: match.commentText,
                        sourceLabel: "@\(match.videoHandle)", topic: match.videoTopic,
                        metricBadge: match.likes.flatMap { $0 > 0 ? "\(SwissNumber.compact($0)) likes" : nil })
                }
            case .voc:
                let ranked = CatalogQuote.ranked(in: scopedVideos, topic: selectedTopic)
                appendMatches(from: ranked, limit: 30) { entry in
                    DiscoveredCopySnippet(id: "voc:\(entry.video.postKey):\(entry.comment.id)", kind: .voc,
                        title: "Verbatim Comment", body: entry.comment.text, sourceLabel: "@\(entry.video.handle)",
                        topic: entry.topic,
                        metricBadge: entry.comment.likes.flatMap { $0 > 0 ? "\(SwissNumber.compact($0)) likes" : nil })
                }
            case .caption:
                appendMatches(from: scopedVideos.sorted(by: Video.byViewsThenKey), limit: 25) { video in
                    guard let title = CreativeDeconstruction.nonblank(video.title), title.count >= 10 else { return nil }
                    return DiscoveredCopySnippet(id: "cap:\(video.postKey)", kind: .caption,
                        title: video.isLikelyAd ? "Ad Copy" : "Viral Caption", body: title, sourceLabel: "@\(video.handle)",
                        topic: selectedTopic ?? video.topic, metricBadge: video.views.map { "\(SwissNumber.compact($0)) views" })
                }
            }
        }
        return snippets
    }

    /// Auto-builds a crisp 30-second numbered-point teaser script directly from discovered catalog signals.
    static func autoDraftScript(from library: Library, topic: String?) -> String {
        let snippets = collect(from: library, topic: topic, includeHookCTA: false)
        let label: String
        if let selected = CreativeDeconstruction.nonblank(topic) {
            label = selected
        } else if let first = CreativeDeconstruction.nonblank(snippets.first?.topic),
                  snippets.allSatisfy({ AnalyticsCore.normalizedTerm($0.topic ?? "") == AnalyticsCore.normalizedTerm(first) }) {
            label = first
        } else {
            label = "your niche"
        }

        let hooks = snippets.filter { $0.kind == .hook }
        let opps = snippets.filter { $0.kind == .opportunity }
        let vocs = snippets.filter { $0.kind == .voc }
        let captions = snippets.filter { $0.kind == .caption }

        func scriptLine(_ snippet: DiscoveredCopySnippet) -> String {
            if snippet.kind == .hook, let firstLine = snippet.body.split(whereSeparator: \.isNewline).first {
                return firstSentence(of: String(firstLine))
            }
            return firstSentence(of: snippet.body)
        }

        let openerLine = (hooks.first ?? captions.first).map(scriptLine)
            ?? "Most people struggle with \(label) because they start with the wrong system."
        var used = Set([openerLine.lowercased()])
        var points: [String] = []
        func addPoints(from candidates: [DiscoveredCopySnippet], limit: Int) {
            let target = min(3, points.count + limit)
            for candidate in candidates {
                guard points.count < target else { break }
                let line = scriptLine(candidate)
                if used.insert(line.lowercased()).inserted { points.append(line) }
            }
        }

        addPoints(from: opps, limit: 2)
        addPoints(from: hooks, limit: 2)
        addPoints(from: vocs, limit: 2)
        addPoints(from: captions, limit: 3)

        let fallbackPoints = [
            "Lead with the sharpest pain point your audience already voices in comments.",
            "Show one concrete visual proof moment before pitching any feature.",
            "Close with a single low-friction action they can try in under sixty seconds.",
            "Demonstrate the first step using one example your audience can follow.",
        ]
        for line in fallbackPoints.dropFirst(points.count) + fallbackPoints.prefix(points.count) {
            guard points.count < 3 else { break }
            if used.insert(line.lowercased()).inserted { points.append(line) }
        }

        return """
        \(openerLine)
        Here are three things that actually move the needle in \(label):
        1. \(points[0])
        2. \(points[1])
        3. \(points[2])
        Save this framework and test the opener today.
        """
    }

    private static func firstSentence(of text: String) -> String {
        let collapsed = text
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = collapsed.range(of: #"[.!?](\s|$)"#, options: .regularExpression) {
            let cut = String(collapsed[..<range.upperBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if cut.count >= 16 { return String(cut.prefix(140)) }
        }
        return String(collapsed.prefix(140))
    }
}

// MARK: - Pure Prompt Parser

enum HyperframesPromptParser {
    private enum Feature: Hashable {
        case titles, graphics, punchIns, terminal, opener
    }

    static func parse(_ prompt: String) -> HyperframesPromptDirectives {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let (requested, excluded) = features(in: text)
        let enabled = requested.subtracting(excluded)
        let duration = durationRequest(in: text)
        let boundedSeconds = min(max(duration?.seconds ?? 30, 6), 120)

        return HyperframesPromptDirectives(
            targetDurationSeconds: (boundedSeconds * 100).rounded() / 100,
            keywordTitlesTimedToWords: text.isEmpty || enabled.contains(.titles),
            numberedPointGraphics: text.isEmpty || enabled.contains(.graphics),
            punchInsEnabled: enabled.contains(.punchIns),
            noTerminalMode: excluded.contains(.terminal),
            isOpener: !excluded.contains(.opener) && (enabled.contains(.opener) || duration?.isOpening == true)
        )
    }

    private static func features(in text: String) -> (requested: Set<Feature>, excluded: Set<Feature>) {
        let terms = #/
            \b(?:
                (?<negator> no | without | skip | omit | avoid | disable
                           | (?:not|do\s+not|don['’]t)(?:\s+(?:add|use|include))? )
                (?:\s+(?:any|the|an?))?
              | (?<title> keywords? | titles? | timed\s+to | caption(?:s|ed|ing)? | kinetic )
              | (?<graphic> numbered | graphics? | points? | callouts? | steps? )
              | (?<punch> (?:punch|push)(?:\s+|\p{Pd})?ins? | zoom(?:s|ed|ing)? )
              | (?<terminal> terminals? | preview(?:s|ing)? | render(?:s|ing)? )
              | openers? | hooks? | intros? | introductions? | first\s+(?:scene|shot|frame|segment|clip|beat)
            )\b
            /#
        var requested: Set<Feature> = []
        var excluded: Set<Feature> = []
        var phrase: Set<Feature> = []
        var nextStart = text.endIndex
        var hasConjunction = false

        // Reading back from “or zooms” distinguishes “no titles, graphics or zooms”
        // from separate commands such as “no titles, graphics”.
        for match in text.matches(of: terms).reversed() {
            let gap = text[match.range.upperBound..<nextStart].trimmingCharacters(in: .whitespacesAndNewlines)
            nextStart = match.range.lowerBound
            if gap.wholeMatch(of: /,?\s*(?:and|or)/) != nil {
                hasConjunction = true
            } else if !gap.isEmpty && !(gap == "," && hasConjunction) {
                requested.formUnion(phrase)
                phrase.removeAll()
                hasConjunction = false
            }

            if match.negator != nil {
                excluded.formUnion(phrase)
                phrase.removeAll()
                hasConjunction = false
            } else if match.title != nil {
                phrase.insert(.titles)
            } else if match.graphic != nil {
                phrase.insert(.graphics)
            } else if match.punch != nil {
                phrase.insert(.punchIns)
            } else if match.terminal != nil {
                phrase.insert(.terminal)
            } else {
                phrase.insert(.opener)
            }
        }
        requested.formUnion(phrase)
        return (requested, excluded)
    }

    private static let smallNumbers: [Substring: Int] = [
        "zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7,
        "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13,
        "fourteen": 14, "fifteen": 15, "sixteen": 16, "seventeen": 17, "eighteen": 18,
        "nineteen": 19, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50,
        "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90
    ]

    private static func durationRequest(in text: String) -> (seconds: Double, isOpening: Bool)? {
        // Keep punctuation so a count cannot acquire a seconds unit from the next sentence.
        let tokens = text.matches(of: /[+-]?(?:(?:[0-9]{1,3}(?:,[0-9]{3})+|[0-9]+)(?:\.[0-9]+)?|\.[0-9]+)|[\w]+|\S/).map(\.output)
        var shorthand: (Double, Bool)?
        var remaining = tokens[...]
        while !remaining.isEmpty {
            let start = remaining.startIndex
            guard let amount = readAmount(remaining) else {
                remaining = remaining.dropFirst()
                continue
            }
            remaining = amount.remainder
            let isOpening = start > 0 && tokens[start - 1] == "first"
            let tail = remaining.first?.wholeMatch(of: /\p{Pd}/) == nil ? remaining : remaining.dropFirst()
            if let unit = tail.first, ["s", "sec", "secs", "second", "seconds"].contains(unit) {
                return (amount.seconds, isOpening)
            }
            if isOpening, shorthand == nil,
               remaining.first.map({ [".", ",", "!", "?", "into", "as", "with"].contains($0) }) ?? true {
                shorthand = (amount.seconds, true)
            }
        }
        return shorthand
    }

    private static func readAmount(_ tokens: ArraySlice<Substring>) -> (seconds: Double, remainder: ArraySlice<Substring>)? {
        guard let token = tokens.first else { return nil }
        var rest = tokens.dropFirst()
        if token.first?.isLetter == false, let numeric = Double(token.replacingOccurrences(of: ",", with: "")) {
            return (numeric, rest)
        }
        guard var value = smallNumbers[token] else { return nil }
        if (1...9).contains(value), rest.first == "hundred" {
            value *= 100
            rest = rest.dropFirst()
            let remainder = rest.first == "and" ? rest.dropFirst() : rest
            if let next = remainder.first, let small = smallNumbers[next] {
                value += small
                rest = remainder.dropFirst()
            }
        }
        if value % 100 >= 20, value % 10 == 0 {
            let ones = rest.first?.wholeMatch(of: /\p{Pd}/) == nil ? rest : rest.dropFirst()
            if let next = ones.first, let digit = smallNumbers[next], (1...9).contains(digit) {
                value += digit
                rest = ones.dropFirst()
            }
        }
        return (Double(value), rest)
    }
}

// MARK: - Storyboard Synthesizer (Pure Deterministic + Optional Apple Intelligence)

@Generable
struct GeneratedTeaserBeat {
    @Guide(description: "Beat type.", .anyOf(["hook", "keyword", "point", "cta"]))
    var role: String
    @Guide(description: "Short punchy on-screen headline (3 to 8 words max) strictly derived from the script.")
    var headline: String
    @Guide(description: "Single strongest keyword to highlight visually (1 to 2 words).")
    var keyword: String
    @Guide(description: "Concise supporting subtitle (max 10 words, or empty string if none).")
    var subtitle: String
    @Guide(description: "Point number (1, 2, 3...) when role is point, otherwise 0.")
    var pointNumber: Int
}

@Generable
struct GeneratedTeaserPlan {
    @Guide(description: "Short title for the teaser composition (3 to 6 words).")
    var title: String
    @Guide(description: "4 to 7 ordered beats covering the full opener script with crisp keyword titles and numbered point graphics.", .count(4...7))
    var beats: [GeneratedTeaserBeat]
}

private func storyboardWords(in text: String) -> [Substring] {
    text.matches(of: /[\p{L}\p{N}][\p{L}\p{M}\p{N}]*(?:['’-][\p{L}\p{N}][\p{L}\p{M}\p{N}]*)*/).map(\.output)
}

private func storyboardKeywordRange(_ keyword: String, in text: String) -> Range<String.Index>? {
    guard !keyword.isEmpty else { return nil }
    let words = storyboardWords(in: text)
    var start = text.startIndex
    while start < text.endIndex,
          let match = text.range(of: keyword, options: .caseInsensitive, range: start..<text.endIndex),
          !match.isEmpty {
        let splitsWord = words.contains { word in
            (word.startIndex < match.lowerBound && match.lowerBound < word.endIndex) ||
            (word.startIndex < match.upperBound && match.upperBound < word.endIndex)
        }
        if !splitsWord { return match }
        start = text.index(after: match.lowerBound)
    }
    return nil
}

enum HyperframesStoryboardGenerator {
    private static let keywordStopWords: Set<String> = [
        "the", "and", "for", "that", "this", "with", "from", "your", "you", "are",
        "was", "were", "have", "has", "had", "not", "but", "into", "about", "just",
        "they", "them", "their", "what", "when", "where", "which", "who", "how",
        "here", "there", "will", "would", "could", "should", "can", "all", "one",
        "two", "three", "first", "second", "third", "point", "number", "step",
        "more", "most", "very", "really", "actually", "literally", "because", "than",
    ]

    private static let pointSymbols: [PointGraphicSymbol] = PointGraphicSymbol.palette

    /// Generates word-level timings across the target duration when no spoken transcript timestamps are supplied.
    static func synthesizeWordTimings(script: String, targetDuration: Double) -> [TimedWord] {
        let tokens = script
            .components(separatedBy: .whitespacesAndNewlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return [] }

        let weights: [Double] = tokens.map { token in
            var w = max(2.0, Double(token.count) * 0.45)
            if token.hasSuffix(".") || token.hasSuffix("!") || token.hasSuffix("?") { w += 2.6 }
            else if token.hasSuffix(",") || token.hasSuffix(":") || token.hasSuffix(";") { w += 1.2 }
            return w
        }
        let totalWeight = max(1.0, weights.reduce(0, +))
        let usableDuration = max(4.0, targetDuration - 0.6)
        var cursor = 0.25
        var result: [TimedWord] = []
        result.reserveCapacity(tokens.count)

        for (idx, token) in tokens.enumerated() {
            let dur = (weights[idx] / totalWeight) * usableDuration
            result.append(TimedWord(id: "w\(idx)", word: token, start: cursor, duration: dur))
            cursor += dur
        }
        return result
    }

    static func replacingSource(in original: HyperframesStoryboard, with path: String?) -> HyperframesStoryboard {
        var board = original
        board.sourceVideoPath = path
        board.timedWords = original.sourceVideoPath == nil
            ? TimedWord.timeline(original.timedWords, within: original.durationSeconds) : []
        let segments = board.beats.map { beat in
            ScriptSegment(kind: beat.kind, rawText: beat.headline + " " + beat.subtitle, headline: beat.headline,
                          keyword: beat.keyword, subtitle: beat.subtitle, pointNumber: beat.pointNumber)
        }
        let timing = alignSegmentsToTimeline(segments: segments, timedWords: board.timedWords,
                                             totalDuration: board.durationSeconds, directives: board.directives)
        for (i, beat) in timing.enumerated() {
            board.beats[i].start = beat.start
            board.beats[i].duration = beat.duration
        }
        board.punchIns = board.directives.punchInsEnabled ? buildPunchInCues(for: board.beats, totalDuration: board.durationSeconds) : []
        return board
    }

    /// Pure, deterministic storyboard compiler from script + prompt + optional real word timings.
    static func deterministicStoryboard(
        script: String,
        prompt: String,
        topic: String? = nil,
        aspect: VideoAspectRatio = .vertical9x16,
        style: TeaserVisualStyle = .swissEditorial,
        sourceVideoPath: String? = nil,
        transcribedWords: [TimedWord] = [],
        id: String = UUID().uuidString
    ) -> HyperframesStoryboard {
        let directives = HyperframesPromptParser.parse(prompt)
        let trimmedScript = script.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveScript = trimmedScript.isEmpty
            ? "Stop losing viewers in the first three seconds.\n1. Open with the exact frustration your audience already feels.\n2. Pair every numbered takeaway with a bold visual graphic.\n3. Use subtle punch-ins on key words to lock attention.\nTest this opener structure on your next video."
            : trimmedScript

        let duration = directives.targetDurationSeconds
        let timedWords = transcribedWords.isEmpty
            ? synthesizeWordTimings(script: effectiveScript, targetDuration: duration)
            : TimedWord.timeline(transcribedWords, within: duration)

        let rawSegments = parseScriptSegments(effectiveScript, numberedGraphics: directives.numberedPointGraphics)
        let beats = alignSegmentsToTimeline(
            segments: rawSegments,
            timedWords: timedWords,
            totalDuration: duration,
            directives: directives
        )
        let punchIns = directives.punchInsEnabled
            ? buildPunchInCues(for: beats, totalDuration: duration)
            : []

        let title = deriveTitle(from: beats, topic: topic)
        return HyperframesStoryboard(
            id: id,
            title: title,
            topic: topic,
            prompt: prompt,
            script: effectiveScript,
            aspect: aspect,
            style: style,
            durationSeconds: duration,
            fps: 30,
            directives: directives,
            sourceVideoPath: sourceVideoPath,
            beats: beats,
            punchIns: punchIns,
            timedWords: timedWords,
            generatedByModel: false
        )
    }

    /// Uses Apple Intelligence (`FoundationModels`) when available to refine beat headlines/keywords,
    /// falling back seamlessly to the deterministic storyboard.
    static func generate(
        script: String,
        prompt: String,
        topic: String? = nil,
        aspect: VideoAspectRatio = .vertical9x16,
        style: TeaserVisualStyle = .swissEditorial,
        sourceVideoPath: String? = nil,
        transcribedWords: [TimedWord] = [],
        id: String = UUID().uuidString
    ) async -> HyperframesStoryboard {
        let base = deterministicStoryboard(
            script: script,
            prompt: prompt,
            topic: topic,
            aspect: aspect,
            style: style,
            sourceVideoPath: sourceVideoPath,
            transcribedWords: transcribedWords,
            id: id
        )

        return await refining(base)
    }

    static func refining(_ base: HyperframesStoryboard) async -> HyperframesStoryboard {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            return base
        }

        let payload: [String: Any] = [
            "prompt": base.prompt,
            "topic": base.topic ?? "",
            "targetDurationSeconds": base.durationSeconds,
            "script": base.script,
            "directives": base.directives.badgeLabels,
        ]
        let instructions = """
            You are a short-form motion-graphics editor designing a HyperFrames video opener storyboard.
            Base every beat headline, emphasized keyword, and numbered point strictly on the provided script and prompt.
            Keep headlines punchy (3-8 words). Never invent unrelated claims or add commentary outside the script.
            """
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            let promptJSON = String(decoding: data, as: UTF8.self)
            let session = LanguageModelSession(model: model, instructions: instructions)
            #if compiler(>=6.4)
            let options = GenerationOptions(samplingMode: .greedy)
            #else
            let options = GenerationOptions(sampling: .greedy)
            #endif
            let response = try await session.respond(to: promptJSON, generating: GeneratedTeaserPlan.self, options: options)
            return applying(response.content, to: base)
        } catch {
            return base
        }
    }

    static func applying(_ plan: GeneratedTeaserPlan, to base: HyperframesStoryboard) -> HyperframesStoryboard {
        guard (4...7).contains(plan.beats.count) else { return base }

        var segments: [ScriptSegment] = []
        for item in plan.beats {
            let kind: TeaserBeatKind
            let role = item.role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            switch role {
            case "hook": kind = .hookTitle
            case "keyword": kind = .keywordTitle
            case "cta": kind = .ctaCard
            case "point" where item.pointNumber > 0: kind = base.directives.numberedPointGraphics ? .numberedPoint : .keywordTitle
            default: return base
            }

            let headline = item.headline.trimmingCharacters(in: .whitespacesAndNewlines)
            let subtitle = item.subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...8).contains(storyboardWords(in: headline).count),
                  storyboardWords(in: subtitle).count <= 10 else { return base }

            let proposedKeyword = item.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            let keyword: String
            if (1...2).contains(storyboardWords(in: proposedKeyword).count),
               let match = storyboardKeywordRange(proposedKeyword, in: headline) {
                keyword = String(headline[match])
            } else {
                keyword = strongestKeyword(in: headline)
            }
            segments.append(ScriptSegment(
                kind: kind, rawText: "\(headline) \(subtitle)", headline: headline, keyword: keyword,
                subtitle: subtitle, pointNumber: kind == .numberedPoint ? item.pointNumber : nil
            ))
        }

        var refined = base
        let title = plan.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if (1...6).contains(storyboardWords(in: title).count) { refined.title = title }
        refined.beats = alignSegmentsToTimeline(segments: segments, timedWords: base.timedWords,
                                                totalDuration: base.durationSeconds, directives: base.directives)
        refined.punchIns = base.directives.punchInsEnabled
            ? buildPunchInCues(for: refined.beats, totalDuration: base.durationSeconds) : []
        refined.generatedByModel = true
        return refined
    }

    // MARK: Internal Pure Helpers

    private struct ScriptSegment {
        let kind: TeaserBeatKind
        let rawText: String
        let headline: String
        let keyword: String
        let subtitle: String
        let pointNumber: Int?
    }

    private static func parseScriptSegments(_ script: String, numberedGraphics: Bool) -> [ScriptSegment] {
        // Split by newlines first; if it's a single paragraph, split into sentences.
        let rawLines = script
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let units: [String]
        if rawLines.count >= 2 {
            units = rawLines
        } else {
            // Keep the period of a point marker with its body in a pasted paragraph.
            var sentences: [String] = []
            var start = script.startIndex
            for boundary in script.matches(of: /[.!?]\s+/) {
                let sentence = script[start...boundary.range.lowerBound]
                if numericPointPrefix(in: sentence)?.end == sentence.endIndex { continue }
                sentences.append(String(sentence))
                start = boundary.range.upperBound
            }
            if start < script.endIndex { sentences.append(String(script[start...])) }
            units = sentences
        }

        var segments: [ScriptSegment] = []
        var detectedPointCount = 0

        for (index, line) in units.enumerated() {
            if let (num, body) = extractNumberedPoint(from: line) {
                detectedPointCount += 1
                let (head, sub) = splitHeadlineAndSubtitle(body)
                segments.append(
                    ScriptSegment(
                        kind: numberedGraphics ? .numberedPoint : .keywordTitle,
                        rawText: line,
                        headline: head,
                        keyword: strongestKeyword(in: head),
                        subtitle: sub,
                        pointNumber: numberedGraphics ? num : nil
                    )
                )
            } else if index == 0 {
                let (head, sub) = splitHeadlineAndSubtitle(line)
                segments.append(
                    ScriptSegment(
                        kind: .hookTitle,
                        rawText: line,
                        headline: head,
                        keyword: strongestKeyword(in: head),
                        subtitle: sub,
                        pointNumber: nil
                    )
                )
            } else if index == units.count - 1 && looksLikeCTA(line) {
                let (head, sub) = splitHeadlineAndSubtitle(line)
                segments.append(
                    ScriptSegment(
                        kind: .ctaCard,
                        rawText: line,
                        headline: head,
                        keyword: strongestKeyword(in: head),
                        subtitle: sub,
                        pointNumber: nil
                    )
                )
            } else {
                let (head, sub) = splitHeadlineAndSubtitle(line)
                segments.append(
                    ScriptSegment(
                        kind: .keywordTitle,
                        rawText: line,
                        headline: head,
                        keyword: strongestKeyword(in: head),
                        subtitle: sub,
                        pointNumber: nil
                    )
                )
            }
        }

        // If user asked for numbered point graphics but pasted plain prose without explicit `1. 2. 3.`,
        // promote middle beats into clean numbered points so the storytelling structure shines.
        if numberedGraphics && detectedPointCount == 0 && segments.count >= 3 {
            var nextPoint = 1
            for idx in 1..<segments.count {
                let isFinalCTA = (idx == segments.count - 1 && segments[idx].kind == .ctaCard)
                if !isFinalCTA {
                    let existing = segments[idx]
                    segments[idx] = ScriptSegment(
                        kind: .numberedPoint,
                        rawText: existing.rawText,
                        headline: existing.headline,
                        keyword: existing.keyword,
                        subtitle: existing.subtitle,
                        pointNumber: nextPoint
                    )
                    nextPoint += 1
                }
            }
        }

        return Array(segments.prefix(8))
    }

    private static func numericPointPrefix(in line: Substring) -> (number: Int, end: String.Index)? {
        guard let marker = line.prefixMatch(of: /(?i)(?:point\s+|step\s+|#)?([0-9]{1,2})([.):\-])/),
              let number = Int(marker.1), (1...20).contains(number) else { return nil }
        let end = marker.range.upperBound
        // An adjacent digit after a period, colon or hyphen also occurs in decimals, times and ranges.
        if marker.2 != ")", line[end...].first?.isNumber == true { return nil }
        return (number, end)
    }

    private static func extractNumberedPoint(from line: String) -> (Int, String)? {
        if let marker = numericPointPrefix(in: line[...]) {
            let body = line[marker.end...].trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { return (marker.number, body) }
        }
        let ordinals: [(String, Int)] = [
            ("first", 1), ("second", 2), ("third", 3), ("fourth", 4), ("fifth", 5),
            ("number one", 1), ("number two", 2), ("number three", 3), ("number four", 4),
        ]
        let lower = line.lowercased()
        for (prefix, num) in ordinals where lower.hasPrefix(prefix) {
            let suffix = line.dropFirst(prefix.count)
            guard let delimiter = suffix.prefixMatch(of: /(?:[:,]|\s+-)\s*/) else { continue }
            let body = suffix[delimiter.range.upperBound...]
            if !body.isEmpty { return (num, String(body)) }
        }
        return nil
    }

    private static func looksLikeCTA(_ line: String) -> Bool {
        line.firstMatch(of: /(?i)\b(?:save|follow|try|test|comment|link|download|start|click|join|subscribe|check\s+out)\b/) != nil
    }

    private static func splitHeadlineAndSubtitle(_ raw: String) -> (headline: String, subtitle: String) {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let separator = clean.firstMatch(of: /:\s+/) {
            let left = String(clean[..<separator.range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(clean[separator.range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if left.count >= 4 && left.count <= 48 && !right.isEmpty {
                return (left, String(right.prefix(88)))
            }
        }
        let words = clean.split(whereSeparator: \.isWhitespace)
        if words.count <= 7 {
            return (clean, "")
        }
        let head = words.prefix(6).joined(separator: " ")
        let sub = words.dropFirst(6).prefix(12).joined(separator: " ")
        return (head, sub)
    }

    static func strongestKeyword(in text: String) -> String {
        let cleaned = storyboardWords(in: text).map(String.init)
        let candidates = cleaned.filter { word in
            let lower = word.lowercased()
            return word.count >= 3 && !keywordStopWords.contains(lower)
        }
        if let longest = candidates.max(by: { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count < rhs.count }
            return false
        }) {
            return longest
        }
        return cleaned.first ?? "FOCUS"
    }

    private static func alignSegmentsToTimeline(
        segments: [ScriptSegment],
        timedWords: [TimedWord],
        totalDuration: Double,
        directives: HyperframesPromptDirectives
    ) -> [TeaserBeat] {
        guard !segments.isEmpty else { return [] }

        let safeDuration = max(4.0, totalDuration)
        let count = segments.count
        let minSlot = min(1.5, safeDuration / Double(count))

        let rawWeights: [Double] = segments.map { seg in
            let words = seg.rawText.split(separator: " ").count
            let bonus: Double = seg.kind == .numberedPoint ? 3.0 : (seg.kind == .hookTitle ? 2.0 : 1.0)
            return max(3.0, Double(words) + bonus)
        }
        let totalWeight = max(1.0, rawWeights.reduce(0, +))

        // Allocate strictly positive durations summing exactly to `safeDuration`, guaranteeing every
        // beat gets at least `minSlot` even on very short durations (e.g. 8 beats in 6s).
        let slack = max(0.0, safeDuration - minSlot * Double(count))
        let plannedDurations: [Double] = rawWeights.map { w in
            minSlot + slack * (w / totalWeight)
        }

        let anchors: [(token: String, start: Double)] = directives.keywordTitlesTimedToWords
            ? timedWords.flatMap { word in storyboardWords(in: word.word.lowercased()).map { (String($0), word.start) } } : []
        var cursor = 0.0
        var beats: [TeaserBeat] = []
        var symbolIdx = 0

        for (idx, seg) in segments.enumerated() {
            let remainingAfter = Double(count - idx - 1) * minSlot
            let maxAllowedEnd = safeDuration - remainingAfter
            let plannedDur = plannedDurations[idx]

            let start: Double
            if idx == 0 {
                start = 0.0
            } else if directives.keywordTitlesTimedToWords,
                      let matchedWord = findWordAnchor(
                          for: seg.keyword,
                          after: cursor - 0.4,
                          before: min(maxAllowedEnd - minSlot, cursor + plannedDur * 0.3),
                          in: anchors
                      ) {
                let anchored = max(cursor, min(maxAllowedEnd - minSlot, matchedWord - 0.10))
                start = anchored
            } else {
                start = cursor
            }

            let isLast = idx == count - 1
            let rawEnd = isLast ? safeDuration : min(maxAllowedEnd, start + plannedDur)
            let dur = max(0.25, rawEnd - start)
            let symbol: PointGraphicSymbol = seg.kind == .numberedPoint
                ? pointSymbols[symbolIdx % pointSymbols.count]
                : .spark
            if seg.kind == .numberedPoint { symbolIdx += 1 }

            let roundedStart = (start * 100).rounded() / 100
            if idx > 0, roundedStart > cursor {
                beats[idx - 1].duration = ((roundedStart - beats[idx - 1].start) * 100).rounded() / 100
            }
            let roundedDur = isLast
                ? max(0.25, ((safeDuration - roundedStart) * 100).rounded() / 100)
                : max(0.25, (dur * 100).rounded() / 100)

            beats.append(
                TeaserBeat.make(
                    id: "beat-\(idx + 1)",
                    kind: seg.kind,
                    start: roundedStart,
                    duration: roundedDur,
                    headline: seg.headline,
                    keyword: seg.keyword,
                    subtitle: seg.subtitle,
                    pointNumber: seg.pointNumber,
                    graphicSymbol: symbol
                )
            )
            cursor = min(safeDuration, roundedStart + roundedDur)
        }

        return beats
    }

    private static func findWordAnchor(
        for keyword: String,
        after minTime: Double,
        before maxTime: Double,
        in words: [(token: String, start: Double)]
    ) -> Double? {
        let phrase = storyboardWords(in: keyword.lowercased())
        guard maxTime >= minTime, !phrase.isEmpty else { return nil }
        for index in words.indices where words[index].start >= minTime {
            guard words[index].start <= maxTime else { break }
            if words[index...].starts(with: phrase, by: { $0.token == $1 }) {
                return words[index].start
            }
        }
        return nil
    }

    private static func buildPunchInCues(for beats: [TeaserBeat], totalDuration: Double) -> [PunchInCue] {
        let limit = max(0.5, totalDuration)
        func clampedCue(id: String, start: Double, desiredDuration: Double, scale: Double, focusY: Double, reason: String) -> PunchInCue? {
            let s = max(0, min(limit - 0.3, (start * 100).rounded() / 100))
            let maxDur = limit - s
            guard maxDur >= 0.3 else { return nil }
            let d = (min(maxDur, max(0.3, desiredDuration)) * 100).rounded() / 100
            return PunchInCue(id: id, start: s, duration: d, scale: scale, focusYPercent: focusY, reason: reason)
        }

        return beats.enumerated().compactMap { idx, beat in
            switch beat.kind {
            case .hookTitle:
                return clampedCue(
                    id: beat.punchInID,
                    start: beat.start + min(0.25, beat.duration * 0.2),
                    desiredDuration: min(2.4, beat.duration * 0.65),
                    scale: 1.12,
                    focusY: 42,
                    reason: "Hook emphasis punch-in"
                )
            case .numberedPoint:
                return clampedCue(
                    id: beat.punchInID,
                    start: beat.start,
                    desiredDuration: min(2.2, beat.duration * 0.55),
                    scale: idx.isMultiple(of: 2) ? 1.10 : 1.14,
                    focusY: 44,
                    reason: "Point \(beat.pointNumber ?? (idx + 1)) reveal"
                )
            case .ctaCard:
                return clampedCue(
                    id: beat.punchInID,
                    start: beat.start,
                    desiredDuration: min(2.4, beat.duration * 0.7),
                    scale: 1.11,
                    focusY: 46,
                    reason: "Closing payoff push-in"
                )
            case .keywordTitle:
                guard idx.isMultiple(of: 2) else { return nil }
                return clampedCue(
                    id: beat.punchInID,
                    start: beat.start,
                    desiredDuration: min(1.8, beat.duration * 0.5),
                    scale: 1.09,
                    focusY: 45,
                    reason: beat.keywordCueReason
                )
            }
        }
    }

    private static func deriveTitle(from beats: [TeaserBeat], topic: String?) -> String {
        if let first = beats.first?.headline, !first.isEmpty {
            return String(first.prefix(48))
        }
        if let topic, !topic.isEmpty {
            return "\(topic) Teaser Opener"
        }
        return "HyperFrames Opener"
    }
}

// MARK: - Pure HyperFrames HTML/CSS/JS Compiler

enum HyperframesHTMLCompiler {
    static func compile(
        _ storyboard: HyperframesStoryboard,
        previewVideoSrc: String? = nil,
        exportVideoRelativeSrc: String? = nil
    ) -> HyperframesBundle {
        let slug = slugify(storyboard.title)
        let wordsJSON = storyboard.directives.keywordTitlesTimedToWords
            ? encodeJSON(TimedWord.timeline(storyboard.timedWords, within: storyboard.durationSeconds)) : "[]"
        let punchInsJSON = encodeJSON(storyboard.punchIns)
        func document(_ videoSrc: String?) -> String {
            renderHTML(storyboard: storyboard, slug: slug, wordsJSON: wordsJSON, punchInsJSON: punchInsJSON, videoSrc: videoSrc)
        }
        let previewSrc = previewVideoSrc == "" ? nil : previewVideoSrc
        let exportSrc = exportVideoRelativeSrc == "" ? nil : exportVideoRelativeSrc
        let previewHTML = document(previewSrc)
        let exportHTML = previewSrc == exportSrc ? previewHTML : document(exportSrc)

        let configObject: [String: Any] = [
            "compositionId": slug,
            "entry": "index.html",
            "width": storyboard.aspect.width,
            "height": storyboard.aspect.height,
            "fps": storyboard.fps,
            "duration": storyboard.durationSeconds,
            "style": storyboard.style.rawValue,
            "directives": [
                "keywordTitlesTimedToWords": storyboard.directives.keywordTitlesTimedToWords,
                "numberedPointGraphics": storyboard.directives.numberedPointGraphics,
                "punchInsEnabled": storyboard.directives.punchInsEnabled,
                "noTerminalMode": storyboard.directives.noTerminalMode,
            ],
        ]
        let configData = (try? JSONSerialization.data(withJSONObject: configObject, options: [.prettyPrinted, .sortedKeys])) ?? Data("{}".utf8)
        let configJSON = String(decoding: configData, as: UTF8.self)

        let readme = """
        # \(storyboard.title)

        Generated by **SM Analysis · Video Creator** for **HyperFrames**.

        - Composition ID: `\(slug)`
        - Canvas: `\(storyboard.aspect.width)x\(storyboard.aspect.height)` @ `\(storyboard.fps) fps`
        - Duration: `\(formatSeconds(storyboard.durationSeconds))s`
        - Visual Style: `\(storyboard.style.rawValue)`
        - Beats: `\(storyboard.beats.count)` · Punch-Ins: `\(storyboard.punchIns.count)`

        ## Prompt
        > \(storyboard.prompt)

        ## Optional HyperFrames CLI Commands
        ```bash
        npx hyperframes lint
        npx hyperframes preview
        npx hyperframes render --output \(slug).mp4
        ```
        """

        return HyperframesBundle(
            compositionID: slug,
            previewHTML: previewHTML,
            exportHTML: exportHTML,
            configJSON: configJSON,
            readmeMarkdown: readme
        )
    }

    private static func renderHTML(
        storyboard: HyperframesStoryboard,
        slug: String,
        wordsJSON: String,
        punchInsJSON: String,
        videoSrc: String?
    ) -> String {
        let w = storyboard.aspect.width
        let h = storyboard.aspect.height
        let dur = formatSeconds(storyboard.durationSeconds)
        let palette = StylePalette.forStyle(storyboard.style, hasVideo: videoSrc != nil)

        let beatElements = storyboard.beats.map { beat -> String in
            let start = formatSeconds(beat.start)
            let beatDur = formatSeconds(beat.duration)
            let track = beat.kind.trackIndex
            switch beat.kind {
            case .hookTitle:
                return """
                <div class="hf-clip hf-hook" data-clip-id="\(escapeAttr(beat.id))" data-start="\(start)" data-duration="\(beatDur)" data-track-index="\(track)">
                  <div class="hf-kicker">OPENER · \(escapeHTML(storyboard.topic?.uppercased() ?? "STORYTELLING"))</div>
                  <h1 class="hf-headline">\(highlightKeyword(beat.headline, keyword: beat.keyword))</h1>
                  \(beat.subtitle.isEmpty ? "" : "<p class=\"hf-sub\">\(escapeHTML(beat.subtitle))</p>")
                </div>
                """
            case .keywordTitle:
                return """
                <div class="hf-clip hf-keyword-card" data-clip-id="\(escapeAttr(beat.id))" data-start="\(start)" data-duration="\(beatDur)" data-track-index="\(track)">
                  <div class="hf-keyword-pill">\(escapeHTML(beat.keyword.uppercased()))</div>
                  <h2 class="hf-keyword-headline">\(highlightKeyword(beat.headline, keyword: beat.keyword))</h2>
                  \(beat.subtitle.isEmpty ? "" : "<p class=\"hf-sub\">\(escapeHTML(beat.subtitle))</p>")
                </div>
                """
            case .numberedPoint:
                let iconSVG = svgIcon(for: beat.graphicSymbol, accent: palette.accent)
                return """
                <div class="hf-clip hf-point-card" data-clip-id="\(escapeAttr(beat.id))" data-start="\(start)" data-duration="\(beatDur)" data-track-index="\(track)">
                  <div class="hf-point-header">
                    <div class="hf-point-num">\(beat.pointLabel)</div>
                    <div class="hf-point-icon">\(iconSVG)</div>
                  </div>
                  <div class="hf-point-bar"><span></span></div>
                  <h2 class="hf-point-title">\(highlightKeyword(beat.headline, keyword: beat.keyword))</h2>
                  \(beat.subtitle.isEmpty ? "" : "<p class=\"hf-point-sub\">\(escapeHTML(beat.subtitle))</p>")
                </div>
                """
            case .ctaCard:
                return """
                <div class="hf-clip hf-cta-card" data-clip-id="\(escapeAttr(beat.id))" data-start="\(start)" data-duration="\(beatDur)" data-track-index="\(track)">
                  <div class="hf-kicker">TAKEAWAY</div>
                  <h2 class="hf-cta-title">\(highlightKeyword(beat.headline, keyword: beat.keyword))</h2>
                  \(beat.subtitle.isEmpty ? "" : "<p class=\"hf-sub\">\(escapeHTML(beat.subtitle))</p>")
                  <div class="hf-cta-badge">\(escapeHTML(beat.keyword.uppercased())) →</div>
                </div>
                """
            }
        }.joined(separator: "\n")

        let videoLayer: String
        if let videoSrc {
            videoLayer = """
            <video id="hf-source-video" class="hf-media-layer" data-start="0" data-duration="\(dur)" data-track-index="0" src="\(escapeAttr(videoSrc))" playsinline preload="auto"></video>
            <div class="hf-scrim"></div>
            """
        } else {
            videoLayer = """
            <div class="hf-studio-backdrop" data-start="0" data-duration="\(dur)" data-track-index="0">
              <div class="hf-grid-overlay"></div>
              <div class="hf-orb hf-orb-a"></div>
              <div class="hf-orb hf-orb-b"></div>
            </div>
            """
        }

        let isVertical = storyboard.aspect == .vertical9x16
        let headlineSize = isVertical ? 82 : 72
        let pointTitleSize = isVertical ? 64 : 56
        let subSize = isVertical ? 36 : 32
        let safePadX = isVertical ? 84 : 112

        let runtimeScript = """
        <script>
        (function() {
          const DURATION = \(dur);
          const PUNCH_INS = \(punchInsJSON);
          const WORDS = \(wordsJSON);
          const stage = document.getElementById('stage');
          const camera = document.getElementById('camera-rig');
          const clips = Array.from(document.querySelectorAll('.hf-clip'));
          const progressFill = document.getElementById('hf-progress-fill');
          const captionRail = document.getElementById('hf-caption-rail');
          const sourceVideo = document.getElementById('hf-source-video');

          let currentTime = 0;
          let playing = false;
          let lastFrameTs = null;
          let rafId = null;
          let displayedCaptionIndex = null;
          let playRequest = null;
          let mediaFailure = null;

          function fitStage() {
            const vw = window.innerWidth || \(w);
            const vh = window.innerHeight || \(h);
            const scale = Math.min(vw / \(w), vh / \(h));
            stage.style.transform = 'translate(-50%, -50%) scale(' + scale.toFixed(5) + ')';
          }
          window.addEventListener('resize', fitStage);
          fitStage();

          function easeOutCubic(x) { return 1 - Math.pow(1 - Math.max(0, Math.min(1, x)), 3); }
          function easeInOutQuad(x) { return x < 0.5 ? 2*x*x : 1 - Math.pow(-2*x + 2, 2)/2; }

          function renderFrame(t) {
            currentTime = Math.max(0, Math.min(DURATION, t));
            if (progressFill) {
              progressFill.style.width = ((currentTime / Math.max(0.01, DURATION)) * 100).toFixed(2) + '%';
            }

            // Camera punch-in rig
            let camScale = 1.0;
            let camOriginY = 45;
            for (const cue of PUNCH_INS) {
              if (currentTime >= cue.start && currentTime <= cue.start + cue.duration) {
                const local = (currentTime - cue.start) / Math.max(0.01, cue.duration);
                const envelope = local < 0.22
                  ? easeOutCubic(local / 0.22)
                  : (local > 0.78 ? easeOutCubic((1 - local) / 0.22) : 1.0);
                const candidate = 1.0 + (cue.scale - 1.0) * envelope;
                if (candidate > camScale) {
                  camScale = candidate;
                  camOriginY = cue.focusYPercent || 45;
                }
              }
            }
            if (camera) {
              camera.style.transformOrigin = '50% ' + camOriginY + '%';
              camera.style.transform = 'scale(' + camScale.toFixed(4) + ')';
            }

            // Clip visibility and smooth entrance/exit transitions
            for (const el of clips) {
              const s = parseFloat(el.dataset.start || '0');
              const d = parseFloat(el.dataset.duration || '1');
              const e = s + d;
              if (currentTime >= s && currentTime < e) {
                const inP = Math.min(1, (currentTime - s) / 0.28);
                const outP = Math.min(1, (e - currentTime) / 0.22);
                const alpha = Math.min(easeOutCubic(inP), easeOutCubic(outP));
                const lift = (1 - easeOutCubic(inP)) * 34;
                const pop = 0.96 + 0.04 * easeOutCubic(inP);
                el.style.opacity = alpha.toFixed(3);
                el.style.transform = 'translateY(' + lift.toFixed(1) + 'px) scale(' + pop.toFixed(4) + ')';
                el.style.pointerEvents = 'auto';
                const bar = el.querySelector('.hf-point-bar span');
                if (bar) {
                  const pct = Math.max(0, Math.min(1, (currentTime - s) / Math.max(0.01, d)));
                  bar.style.width = (easeInOutQuad(pct) * 100).toFixed(1) + '%';
                }
              } else {
                el.style.opacity = '0';
                el.style.transform = 'translateY(28px) scale(0.96)';
                el.style.pointerEvents = 'none';
              }
            }

            // Timed word-by-word caption rail
            if (captionRail) {
              let lo = 0, hi = WORDS.length;
              while (lo < hi) {
                const mid = Math.floor((lo + hi) / 2);
                if (WORDS[mid].start <= currentTime) lo = mid + 1;
                else hi = mid;
              }
              const activeIdx = lo - 1;
              const word = WORDS[activeIdx];
              const visibleIdx = word && currentTime < DURATION && currentTime < word.start + word.duration + 0.18 ? activeIdx : -1;
              if (visibleIdx === displayedCaptionIndex) return;
              displayedCaptionIndex = visibleIdx;
              if (visibleIdx >= 0) {
                const chunkStart = Math.floor(activeIdx / 6) * 6;
                const slice = WORDS.slice(chunkStart, chunkStart + 6);
                captionRail.innerHTML = slice.map((w, idx) => {
                  const isCurrent = (chunkStart + idx) === activeIdx;
                  const safe = w.word.replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
                  return '<span class="hf-word' + (isCurrent ? ' active' : '') + '">' + safe + '</span>';
                }).join(' ');
                captionRail.style.opacity = '1';
              } else {
                captionRail.innerHTML = '';
                captionRail.style.opacity = '0';
              }
            }

          }

          function failMedia(message) {
            if (mediaFailure) return;
            mediaFailure = message;
            stopPlayback();
            sourceVideo.pause();
            notifyHost();
          }

          function syncSource() {
            playRequest = null;
            if (!sourceVideo || mediaFailure) return;
            const end = Number.isFinite(sourceVideo.duration) ? sourceVideo.duration : Infinity;
            try { sourceVideo.currentTime = Math.min(currentTime, end); } catch (_) {}
            if (playing && currentTime < end) {
              const request = playRequest = {};
              sourceVideo.play().catch(function() {
                if (request === playRequest) failMedia('The attached video could not start playing.');
              });
            } else {
              sourceVideo.pause();
            }
          }

          function notifyHost() {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.hfPlayer) {
              window.webkit.messageHandlers.hfPlayer.postMessage({
                documentID: window.hfDocumentID,
                time: currentTime,
                playing: playing,
                failure: mediaFailure,
                duration: DURATION
              });
            }
          }

          function tick(ts) {
            rafId = null;
            if (!playing) return;
            if (lastFrameTs === null) lastFrameTs = ts;
            const dt = (ts - lastFrameTs) / 1000;
            lastFrameTs = ts;
            let nextTime = currentTime + dt;
            if (sourceVideo && Number.isFinite(sourceVideo.currentTime)) {
              if (sourceVideo.ended) nextTime = Math.max(nextTime, sourceVideo.currentTime);
              else if (!sourceVideo.paused) nextTime = sourceVideo.currentTime;
            }
            if (nextTime >= DURATION) {
              seek(DURATION);
              return;
            }
            renderFrame(nextTime);
            notifyHost();
            rafId = requestAnimationFrame(tick);
          }

          function seek(time) {
            renderFrame(Number(time) || 0);
            lastFrameTs = null;
            if (playing && currentTime >= DURATION) {
              pause();
              return;
            }
            syncSource();
            notifyHost();
          }

          function play() {
            if (playing || mediaFailure) return;
            if (currentTime >= DURATION) renderFrame(0);
            playing = true;
            lastFrameTs = null;
            syncSource();
            notifyHost();
            rafId = requestAnimationFrame(tick);
          }

          function stopPlayback() {
            playRequest = null;
            playing = false;
            if (rafId !== null) cancelAnimationFrame(rafId);
            rafId = null;
          }

          function pause() {
            stopPlayback();
            syncSource();
            notifyHost();
          }

          window.__hfSeek = seek;
          window.hfPlayer = {
            play, pause, seek,
            toggle: function() { if (playing) pause(); else play(); },
            setMuted: function(muted) {
              if (sourceVideo) sourceVideo.muted = Boolean(muted);
            }
          };

          if (sourceVideo) {
            const unavailable = () => failMedia('The attached video could not be loaded. Check the file or choose another video.');
            sourceVideo.addEventListener('error', unavailable);
            if (sourceVideo.error) unavailable();
          }
          renderFrame(0);
        })();
        </script>
        """

        return """
        <!DOCTYPE html>
        <html lang="en">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>\(escapeHTML(storyboard.title))</title>
          <style>
            * { box-sizing: border-box; margin: 0; padding: 0; }
            html, body {
              width: 100%;
              height: 100%;
              overflow: hidden;
              background: #0d0e11;
              font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", Arial, sans-serif;
              -webkit-font-smoothing: antialiased;
            }
            #stage {
              position: absolute;
              top: 50%;
              left: 50%;
              width: \(w)px;
              height: \(h)px;
              transform: translate(-50%, -50%);
              transform-origin: center center;
              overflow: hidden;
              background: \(palette.canvas);
              color: \(palette.ink);
            }
            #camera-rig {
              position: absolute;
              inset: 0;
              will-change: transform;
            }
            .hf-media-layer {
              position: absolute;
              inset: 0;
              width: 100%;
              height: 100%;
              object-fit: cover;
            }
            .hf-scrim {
              position: absolute;
              inset: 0;
              background: linear-gradient(180deg, rgba(10,12,16,0.46) 0%, rgba(10,12,16,0.18) 42%, rgba(10,12,16,0.72) 100%);
            }
            .hf-studio-backdrop {
              position: absolute;
              inset: 0;
              background: \(palette.backdropGradient);
            }
            .hf-grid-overlay {
              position: absolute;
              inset: 0;
              background-image:
                linear-gradient(\(palette.gridLine) 1px, transparent 1px),
                linear-gradient(90deg, \(palette.gridLine) 1px, transparent 1px);
              background-size: 96px 96px;
              opacity: 0.5;
            }
            .hf-orb {
              position: absolute;
              border-radius: 9999px;
              filter: blur(110px);
              opacity: 0.24;
            }
            .hf-orb-a {
              width: 560px; height: 560px;
              top: -120px; right: -120px;
              background: \(palette.accent);
            }
            .hf-orb-b {
              width: 480px; height: 480px;
              bottom: -140px; left: -100px;
              background: \(palette.secondaryGlow);
            }
            .hf-progress-track {
              position: absolute;
              top: 0; left: 0; right: 0;
              height: 10px;
              background: \(palette.progressTrack);
              z-index: 40;
            }
            #hf-progress-fill {
              height: 100%;
              width: 0%;
              background: \(palette.accent);
            }
            .hf-clip {
              position: absolute;
              left: \(safePadX)px;
              right: \(safePadX)px;
              top: 50%;
              margin-top: \(isVertical ? "-320px" : "-230px");
              opacity: 0;
              will-change: opacity, transform;
              z-index: 20;
            }
            .hf-kicker {
              display: inline-block;
              font-size: 24px;
              font-weight: 700;
              letter-spacing: 0.16em;
              text-transform: uppercase;
              color: \(palette.accent);
              margin-bottom: 24px;
            }
            .hf-headline {
              font-size: \(headlineSize)px;
              font-weight: 850;
              line-height: 1.04;
              letter-spacing: -0.03em;
              color: \(palette.ink);
              text-shadow: \(palette.textShadow);
            }
            .hf-keyword-card {
              background: \(palette.cardBg);
              border: 2px solid \(palette.cardBorder);
              padding: 52px 56px;
              backdrop-filter: blur(18px);
            }
            .hf-keyword-pill {
              display: inline-block;
              background: \(palette.accent);
              color: #ffffff;
              font-size: 24px;
              font-weight: 800;
              letter-spacing: 0.12em;
              padding: 10px 22px;
              margin-bottom: 28px;
            }
            .hf-keyword-headline {
              font-size: \(pointTitleSize)px;
              font-weight: 800;
              line-height: 1.08;
              letter-spacing: -0.025em;
              color: \(palette.cardInk);
            }
            .hf-point-card {
              background: \(palette.cardBg);
              border: 2px solid \(palette.cardBorder);
              border-top: 10px solid \(palette.accent);
              padding: 54px 56px;
              backdrop-filter: blur(20px);
              box-shadow: 0 28px 80px rgba(0, 0, 0, 0.22);
            }
            .hf-point-header {
              display: flex;
              align-items: center;
              justify-content: space-between;
              margin-bottom: 28px;
            }
            .hf-point-num {
              font-size: 92px;
              font-weight: 900;
              line-height: 1;
              letter-spacing: -0.04em;
              color: \(palette.accent);
              font-variant-numeric: tabular-nums;
            }
            .hf-point-icon {
              width: 84px;
              height: 84px;
              border: 2px solid \(palette.cardBorder);
              display: flex;
              align-items: center;
              justify-content: center;
              background: \(palette.iconBg);
            }
            .hf-point-bar {
              width: 100%;
              height: 6px;
              background: \(palette.cardBorder);
              margin-bottom: 32px;
              overflow: hidden;
            }
            .hf-point-bar span {
              display: block;
              height: 100%;
              width: 0%;
              background: \(palette.accent);
            }
            .hf-point-title {
              font-size: \(pointTitleSize)px;
              font-weight: 800;
              line-height: 1.08;
              letter-spacing: -0.025em;
              color: \(palette.cardInk);
            }
            .hf-point-sub, .hf-sub {
              margin-top: 24px;
              font-size: \(subSize)px;
              font-weight: 500;
              line-height: 1.35;
              color: \(palette.cardInk);
            }
            .hf-hook .hf-sub {
              color: \(palette.subInk);
            }
            .hf-cta-card .hf-sub { color: inherit; }
            .hf-cta-card {
              background: \(palette.ctaBg);
              color: \(palette.ctaInk);
              padding: 58px 56px;
              border-left: 12px solid \(palette.accent);
            }
            .hf-cta-title {
              font-size: \(pointTitleSize)px;
              font-weight: 850;
              line-height: 1.08;
              letter-spacing: -0.025em;
              color: \(palette.ctaInk);
            }
            .hf-cta-badge {
              display: inline-block;
              margin-top: 34px;
              background: \(palette.accent);
              color: #ffffff;
              font-size: 28px;
              font-weight: 800;
              letter-spacing: 0.1em;
              padding: 16px 32px;
            }
            .hf-kw {
              color: \(palette.accent);
              text-decoration: underline;
              text-decoration-thickness: 5px;
              text-underline-offset: 8px;
            }
            #hf-caption-rail {
              position: absolute;
              left: \(safePadX)px;
              right: \(safePadX)px;
              bottom: \(isVertical ? 140 : 68)px;
              z-index: 30;
              display: flex;
              flex-wrap: wrap;
              justify-content: center;
              gap: 12px;
              padding: 20px 28px;
              background: \(palette.captionBg);
              border: 1px solid \(palette.cardBorder);
              backdrop-filter: blur(14px);
              transition: opacity 0.15s ease;
            }
            .hf-word {
              font-size: \(isVertical ? 34 : 28)px;
              font-weight: 600;
              color: \(palette.captionInk);
              transition: color 0.08s ease, transform 0.08s ease;
            }
            .hf-word.active {
              color: \(palette.accent);
              font-weight: 800;
              transform: scale(1.06);
            }
          </style>
        </head>
        <body>
          <div id="stage"
               data-composition-id="\(escapeAttr(slug))"
               data-start="0"
               data-duration="\(dur)"
               data-width="\(w)"
               data-height="\(h)"
               data-fps="\(storyboard.fps)">
            <div class="hf-progress-track"><div id="hf-progress-fill"></div></div>
            <div id="camera-rig">
              \(videoLayer)
              \(beatElements)
            </div>
            \(storyboard.directives.keywordTitlesTimedToWords ? "<div id=\"hf-caption-rail\" data-start=\"0\" data-duration=\"\(dur)\" data-track-index=\"3\"></div>" : "")
          </div>
          \(runtimeScript)
        </body>
        </html>
        """
    }

    private struct StylePalette {
        let canvas: String
        let backdropGradient: String
        let gridLine: String
        let ink: String
        let subInk: String
        let accent: String
        let secondaryGlow: String
        let cardBg: String
        let cardBorder: String
        let cardInk: String
        let iconBg: String
        let ctaBg: String
        let ctaInk: String
        let captionBg: String
        let captionInk: String
        let progressTrack: String
        let textShadow: String

        static func forStyle(_ style: TeaserVisualStyle, hasVideo: Bool) -> StylePalette {
            switch style {
            case .swissEditorial:
                return StylePalette(
                    canvas: "#f7f5f0",
                    backdropGradient: "linear-gradient(155deg, #f7f5f0 0%, #ebe6dc 100%)",
                    gridLine: "rgba(18, 18, 20, 0.06)",
                    ink: hasVideo ? "#ffffff" : "#121214",
                    subInk: hasVideo ? "rgba(255,255,255,0.88)" : "#45454d",
                    accent: "#e11d2a",
                    secondaryGlow: "#121214",
                    cardBg: hasVideo ? "rgba(247, 245, 240, 0.92)" : "#ffffff",
                    cardBorder: "rgba(18, 18, 20, 0.14)",
                    cardInk: "#121214",
                    iconBg: "#f7f5f0",
                    ctaBg: "#121214",
                    ctaInk: "#ffffff",
                    captionBg: hasVideo ? "rgba(18, 18, 20, 0.78)" : "rgba(255, 255, 255, 0.92)",
                    captionInk: hasVideo ? "#ffffff" : "#121214",
                    progressTrack: "rgba(18, 18, 20, 0.12)",
                    textShadow: hasVideo ? "0 8px 32px rgba(0,0,0,0.45)" : "none"
                )
            case .obsidianKinetic:
                return StylePalette(
                    canvas: "#0b0d12",
                    backdropGradient: "radial-gradient(circle at 20% 20%, #171d2c 0%, #090b10 72%)",
                    gridLine: "rgba(255, 255, 255, 0.06)",
                    ink: "#f8fafc",
                    subInk: "rgba(226, 232, 240, 0.84)",
                    accent: "#ff4d2e",
                    secondaryGlow: "#38bdf8",
                    cardBg: "rgba(15, 20, 30, 0.86)",
                    cardBorder: "rgba(255, 255, 255, 0.16)",
                    cardInk: "#f8fafc",
                    iconBg: "rgba(255, 255, 255, 0.05)",
                    ctaBg: "#111827",
                    ctaInk: "#f8fafc",
                    captionBg: "rgba(9, 11, 16, 0.82)",
                    captionInk: "#f8fafc",
                    progressTrack: "rgba(255, 255, 255, 0.12)",
                    textShadow: "0 10px 36px rgba(0,0,0,0.5)"
                )
            case .studioClean:
                return StylePalette(
                    canvas: "#ffffff",
                    backdropGradient: "linear-gradient(160deg, #ffffff 0%, #f1f5f9 100%)",
                    gridLine: "rgba(15, 23, 42, 0.05)",
                    ink: hasVideo ? "#ffffff" : "#0f172a",
                    subInk: hasVideo ? "rgba(255,255,255,0.88)" : "#475569",
                    accent: "#2563eb",
                    secondaryGlow: "#0ea5e9",
                    cardBg: hasVideo ? "rgba(255, 255, 255, 0.90)" : "#ffffff",
                    cardBorder: "rgba(15, 23, 42, 0.12)",
                    cardInk: "#0f172a",
                    iconBg: "#eff6ff",
                    ctaBg: "#0f172a",
                    ctaInk: "#ffffff",
                    captionBg: hasVideo ? "rgba(15, 23, 42, 0.78)" : "rgba(255, 255, 255, 0.94)",
                    captionInk: hasVideo ? "#ffffff" : "#0f172a",
                    progressTrack: "rgba(15, 23, 42, 0.1)",
                    textShadow: hasVideo ? "0 8px 32px rgba(0,0,0,0.4)" : "none"
                )
            }
        }
    }

    private static func highlightKeyword(_ text: String, keyword: String) -> String {
        let cleanKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKeyword.isEmpty,
              let match = storyboardKeywordRange(cleanKeyword, in: text) else { return escapeHTML(text) }
        let before = escapeHTML(String(text[..<match.lowerBound]))
        let matched = escapeHTML(String(text[match]))
        let after = escapeHTML(String(text[match.upperBound...]))
        return "\(before)<span class=\"hf-kw\">\(matched)</span>\(after)"
    }

    private static func svgIcon(for symbol: PointGraphicSymbol, accent: String) -> String {
        switch symbol {
        case .target:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2\"><circle cx=\"12\" cy=\"12\" r=\"9\"/><circle cx=\"12\" cy=\"12\" r=\"5\"/><circle cx=\"12\" cy=\"12\" r=\"1.5\" fill=\"\(accent)\"/></svg>"
        case .bolt:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2\"><polygon points=\"13 2 3 14 12 14 11 22 21 10 12 10 13 2\"/></svg>"
        case .layers:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2\"><polygon points=\"12 2 2 7 12 12 22 7 12 2\"/><polyline points=\"2 17 12 22 22 17\"/><polyline points=\"2 12 12 17 22 12\"/></svg>"
        case .check:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2.2\"><polyline points=\"20 6 9 17 4 12\"/></svg>"
        case .flame:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2\"><path d=\"M12 2c2.5 3.5 5 6.2 5 10a5 5 0 1 1-10 0c0-2.4 1.3-4.6 2.8-6.4.2 1.8 1.2 2.9 2.2 3.4-.3-2.5-.1-4.8 0-7z\"/></svg>"
        case .spark:
            return "<svg width=\"42\" height=\"42\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"\(accent)\" stroke-width=\"2\"><path d=\"M12 2l2.6 6.8L21 12l-6.4 3.2L12 22l-2.6-6.8L3 12l6.4-3.2L12 2z\"/></svg>"
        }
    }

    static func slugify(_ raw: String) -> String {
        let lower = raw.lowercased()
        let dashed = lower.replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return dashed.isEmpty ? "hyperframes-opener" : String(dashed.prefix(48))
    }

    private static func formatSeconds(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func escapeHTML(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func escapeAttr(_ text: String) -> String {
        escapeHTML(text).replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func encodeJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value),
              let raw = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return raw.replacingOccurrences(of: "<", with: #"\u003C"#)
    }
}

// MARK: - On-Device Word-Level Transcription (Effect Shell)

enum VideoWordTranscriber {
    // The waiter owns the cancellation handle. The provider retains only the stream output.
    static func firstResult<Value: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        _ start: (@escaping @Sendable (Result<Value, Error>) -> Void) -> (() -> Void)?
    ) async throws -> Value {
        try Task.checkCancellation()
        let (results, output) = AsyncStream<Result<Value, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        defer { output.finish() }
        let cancel = start { result in
            output.yield(result)
            output.finish()
        }
        var iterator = results.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else {
            cancel?()
            throw CancellationError()
        }
        return try result.get()
    }

    enum LocalSpeechError: LocalizedError {
        case permission
        case unavailable

        var errorDescription: String? {
            switch self {
            case .permission: "Speech Recognition permission is missing. Check System Settings or paste your script."
            case .unavailable: "On-device speech recognition is unavailable. You can paste your script instead."
            }
        }
    }

    static func requireAuthorization(_ status: SFSpeechRecognizerAuthorizationStatus) throws {
        guard status == .authorized else { throw LocalSpeechError.permission }
    }

    static func localRequest(for url: URL, supported: Bool) throws -> SFSpeechURLRecognitionRequest {
        guard supported else { throw LocalSpeechError.unavailable }
        let request = SFSpeechURLRecognitionRequest(url: url)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        return request
    }

    static func transcribeWords(from url: URL, maxDuration: Double = 35.0) async throws -> [TimedWord] {
        let status: SFSpeechRecognizerAuthorizationStatus = try await firstResult { finish in
            SFSpeechRecognizer.requestAuthorization { finish(.success($0)) }
            return nil
        }
        try requireAuthorization(status)
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw LocalSpeechError.unavailable
        }
        let request = try localRequest(for: url, supported: recognizer.supportsOnDeviceRecognition)
        return try await firstResult { finish in
            let task = recognizer.recognitionTask(with: request) { result, error in
                if let result, result.isFinal {
                    let words = result.bestTranscription.segments
                        .filter { $0.timestamp <= maxDuration }
                        .enumerated()
                        .map { idx, seg in
                            TimedWord(id: "speech-\(idx)", word: seg.substring, start: seg.timestamp,
                                      duration: max(0.12, seg.duration))
                        }
                    finish(.success(words))
                } else if let error {
                    finish(.failure(error))
                }
            }
            return { task.cancel() }
        }
    }
}

// MARK: - Project Staging, Export & Optional CLI Render (Effect Shell)

enum VideoCreatorWorkspaceIO {
    private static let draftDefaultsKey = "SMAnalysis.videoCreatorDraft.v1"

    struct DraftState: Codable, Equatable, Sendable {
        var prompt: String
        var script: String
        var topic: String?
        var aspect: VideoAspectRatio
        var style: TeaserVisualStyle
        var sourceVideoPath: String?
        var storyboard: HyperframesStoryboard?
        var transcribedWords: [TimedWord]? = nil

        var sourceWords: [TimedWord] {
            guard let sourceVideoPath else { return [] }
            if let transcribedWords { return transcribedWords }
            // Older drafts stored only the compiled timeline. Its synthesized words have different IDs.
            guard let storyboard, storyboard.sourceVideoPath == sourceVideoPath else { return [] }
            return storyboard.timedWords.filter { $0.id.hasPrefix("speech-") }
        }
    }

    static func saveDraft(_ draft: DraftState, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(draft) else { return }
        defaults.set(data, forKey: draftDefaultsKey)
    }

    static func loadDraft(defaults: UserDefaults = .standard) -> DraftState? {
        guard let data = defaults.data(forKey: draftDefaultsKey),
              let decoded = try? JSONDecoder().decode(DraftState.self, from: data) else {
            return nil
        }
        return decoded
    }

    /// Each editor serializes staging away from the main actor. Reuse only the last
    /// local movie, including when a newer edit arrived during the initial copy.
    actor PreviewStager {
        private var last: StagedPreview?

        func stage(_ board: HyperframesStoryboard) throws -> StagedPreview {
            try Task.checkCancellation()
            do {
                let next = try stagePreview(storyboard: board, reusing: last)
                last = next
                return next
            } catch {
                last = nil
                throw error
            }
        }
    }

    fileprivate struct MovieVersion: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds, modifiedNanos, changedSeconds, changedNanos: Int

        init(_ source: URL) throws {
            var info = stat()
            guard stat(source.path, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }

    fileprivate struct PreviewMovie: Sendable {
        let source: URL
        let url: URL
        let version: MovieVersion

        func materialize(reusing cached: Self?, fileManager: FileManager) throws {
            // WebKit cannot follow a symlink outside the granted directory. Hard links
            // between our own snapshots keep repeated text edits cheap across volumes.
            if let cached, cached.version == version, link(cached.url.path, url.path) == 0 { return }
            try fileManager.copyItem(at: source, to: url)
            guard try MovieVersion(source) == version else {
                throw CocoaError(.fileReadUnknown, userInfo: [
                    NSLocalizedDescriptionKey: "The attached video changed while preparing the preview. Try again."
                ])
            }
        }
    }

    /// The editor and WebKit retain this directory for as long as they need its files.
    final class StagedPreview: Sendable {
        let readAccessURL: URL
        let bundle: HyperframesBundle
        fileprivate let movie: PreviewMovie?
        var htmlURL: URL { readAccessURL.appending(path: "index.html") }

        fileprivate init(directory: URL, bundle: HyperframesBundle, movie: PreviewMovie?) {
            readAccessURL = directory
            self.bundle = bundle
            self.movie = movie
        }

        deinit { try? FileManager.default.removeItem(at: readAccessURL) }
    }

    static func stagePreview(
        storyboard: HyperframesStoryboard,
        fileManager: FileManager = .default,
        reusing previous: StagedPreview? = nil
    ) throws -> StagedPreview {
        let root = fileManager.temporaryDirectory
            .appending(path: "SMAnalysis-Hyperframes-Preview", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let movie = try storyboard.sourceVideoPath.map { path in
            let source = try readableSource(path, fileManager: fileManager)
            return PreviewMovie(source: source, url: root.appending(path: sourceAssetName(path)), version: try MovieVersion(source))
        }
        let reference = movie.map { assetURLPath($0.url.lastPathComponent) }
        let bundle = HyperframesHTMLCompiler.compile(
            storyboard, previewVideoSrc: reference, exportVideoRelativeSrc: reference.map { "assets/" + $0 }
        )
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        let preview = StagedPreview(directory: root, bundle: bundle, movie: movie)
        try movie?.materialize(reusing: previous?.movie, fileManager: fileManager)
        try bundle.previewHTML.write(to: preview.htmlURL, atomically: true, encoding: .utf8)
        return preview
    }

    private static func readableSource(_ path: String, fileManager: FileManager) throws -> URL {
        let source = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw CocoaError(.fileReadUnknown, userInfo: [
                NSFilePathErrorKey: path, NSLocalizedDescriptionKey: "The attached video must be a regular file at \(path)."
            ])
        }
        guard fileManager.isReadableFile(atPath: source.path) else {
            throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: path])
        }
        return source
    }

    private static func assetURLPath(_ filename: String) -> String {
        var components = URLComponents()
        components.path = filename
        return components.percentEncodedPath
    }

    private static func sourceAssetName(_ path: String) -> String {
        let ext = URL(fileURLWithPath: path).pathExtension
        return "source.\(ext.isEmpty ? "mp4" : ext)"
    }

    /// Older exports could leave detached clips without a matching manifest entry.
    /// Preserve such a folder and publish a clean sibling until its asset ownership is clear.
    private static func exportAssets(in project: URL, owner: HyperframesStoryboard, fileManager: FileManager) throws -> [String] {
        let assets = project.appending(path: "assets")
        guard (try? fileManager.destinationOfSymbolicLink(atPath: assets.path)) == nil else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        guard fileManager.fileExists(atPath: assets.path) else { return [] }
        let named = owner.sourceVideoPath.map(sourceAssetName)
        return try fileManager.contentsOfDirectory(atPath: assets.path).filter { name in
            let url = assets.appending(path: name)
            return name == named || url.deletingPathExtension().lastPathComponent.lowercased() == "source"
        }
    }

    /// Exports a complete standalone HyperFrames project folder ready for `npx hyperframes`.
    static func exportProject(
        storyboard: HyperframesStoryboard,
        to parentDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> URL {
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        let fd = open(parentDirectory.path, O_RDONLY)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

        return try publishProject(storyboard: storyboard, to: parentDirectory, fileManager: fileManager)
    }

    private static func publishProject(
        storyboard: HyperframesStoryboard, to parentDirectory: URL, fileManager: FileManager
    ) throws -> URL {
        let slug = HyperframesHTMLCompiler.slugify(storyboard.title)
        let caseSensitive = try parentDirectory.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]).volumeSupportsCaseSensitiveNames ?? true
        let entries = try fileManager.contentsOfDirectory(atPath: parentDirectory.path)
        let occupied = Set(entries)
        var suffix = 1
        func folderName(_ index: Int) -> String { index == 1 ? slug : "\(slug)-\(index)" }
        while occupied.contains(folderName(suffix)) ||
                fileManager.fileExists(atPath: parentDirectory.appending(path: folderName(suffix)).path) {
            suffix += 1
        }
        var destination = parentDirectory.appending(path: folderName(suffix))
        var template: URL?
        var oldAssets: [String] = []
        var previousRender: String?
        let candidates = entries.compactMap { entry -> (Int, String)? in
            let name = caseSensitive ? entry : entry.lowercased()
            if name == slug { return (1, entry) }
            guard name.hasPrefix(slug + "-"), let index = Int(name.dropFirst(slug.count + 1)),
                  index >= 2, folderName(index) == name else { return nil }
            return (index, entry)
        }.sorted { $0.0 < $1.0 }
        for (_, name) in candidates {
            let candidate = parentDirectory.appending(path: name)
            if (try? candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
               (try? fileManager.destinationOfSymbolicLink(atPath: candidate.appending(path: "storyboard.json").path)) == nil,
               let data = try? Data(contentsOf: candidate.appending(path: "storyboard.json")),
               let owner = try? JSONDecoder().decode(HyperframesStoryboard.self, from: data), owner.id == storyboard.id {
                let names = try exportAssets(in: candidate, owner: owner, fileManager: fileManager)
                let recorded = owner.sourceVideoPath.map(sourceAssetName)
                // A rendered folder is a snapshot. Its MP4 stays with the exact
                // project that produced it, including legacy or user-supplied outputs.
                let outputName = HyperframesHTMLCompiler.slugify(owner.title) + ".mp4"
                let render = try fileManager.contentsOfDirectory(atPath: candidate.path).first {
                    (caseSensitive ? $0 : $0.lowercased()) == outputName
                }
                let canReplace = render == nil && names.allSatisfy { $0 == recorded }
                template = candidate
                oldAssets = names
                previousRender = render
                if canReplace { destination = candidate; break }
            }
        }
        let projectDir = parentDirectory.appending(path: ".export-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: projectDir) }
        if let template {
            try fileManager.copyItem(at: template, to: projectDir)
            if let previousRender { try fileManager.removeItem(at: projectDir.appending(path: previousRender)) }
            for asset in oldAssets {
                try fileManager.removeItem(at: projectDir.appending(path: "assets").appending(path: asset))
            }
        } else {
            try fileManager.createDirectory(at: projectDir, withIntermediateDirectories: false)
        }

        var exportVideoRel: String? = nil
        if let path = storyboard.sourceVideoPath {
            let assetsDir = projectDir.appending(path: "assets", directoryHint: .isDirectory)
            try fileManager.createDirectory(at: assetsDir, withIntermediateDirectories: true)
            let source = try readableSource(path, fileManager: fileManager)
            let name = sourceAssetName(path)
            try fileManager.copyItem(at: source, to: assetsDir.appending(path: name))
            exportVideoRel = "assets/\(assetURLPath(name))"
        }

        let bundle = HyperframesHTMLCompiler.compile(
            storyboard,
            previewVideoSrc: exportVideoRel,
            exportVideoRelativeSrc: exportVideoRel
        )
        try bundle.exportHTML.write(to: projectDir.appending(path: "index.html"), atomically: true, encoding: .utf8)
        try bundle.configJSON.write(to: projectDir.appending(path: "hyperframes.json"), atomically: true, encoding: .utf8)
        try bundle.readmeMarkdown.write(to: projectDir.appending(path: "README.md"), atomically: true, encoding: .utf8)
        try storyboard.prompt.write(to: projectDir.appending(path: "PROMPT.txt"), atomically: true, encoding: .utf8)
        let storyboardData = try manifestData(storyboard)
        try storyboardData.write(to: projectDir.appending(path: "storyboard.json"), options: .atomic)
        try Task.checkCancellation()
        let flags = UInt32(template == destination ? RENAME_SWAP : RENAME_EXCL)
        guard renamex_np(projectDir.path, destination.path, flags) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        return destination
    }

    private static func manifestData(_ storyboard: HyperframesStoryboard) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(storyboard)
    }

    static func defaultExportParentDirectory(mediaFolder: String?, fileManager: FileManager = .default) -> URL {
        if let mediaFolder, !mediaFolder.isEmpty {
            return URL(fileURLWithPath: mediaFolder, isDirectory: true)
                .appending(path: "VideoCreator", directoryHint: .isDirectory)
        }
        return fileManager.homeDirectoryForCurrentUser
            .appending(path: "Movies/SM Analysis/VideoCreator", directoryHint: .isDirectory)
    }

    private static func withRenderLock<T>(
        in directory: URL, perform: () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { close(fd) }
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK || errno == EINTR else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            try await Task.sleep(for: .milliseconds(25))
        }
        try Task.checkCancellation()
        return try perform()
    }

    @concurrent private static func withPublishedProject<Value: Sendable>(
        _ storyboard: HyperframesStoryboard, to parentDirectory: URL, fileManager: FileManager,
        capture: @Sendable (URL) throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        try fileManager.createDirectory(at: parentDirectory, withIntermediateDirectories: true)
        return try await withRenderLock(in: parentDirectory) {
            let url = try publishProject(storyboard: storyboard, to: parentDirectory, fileManager: fileManager)
            return try capture(url)
        }
    }

    static func exportFolder(
        storyboard: HyperframesStoryboard, to parentDirectory: URL, fileManager: FileManager = .default
    ) async throws -> URL {
        try await withPublishedProject(storyboard, to: parentDirectory, fileManager: fileManager) { $0 }
    }

    @concurrent static func exportAndRenderMP4(
        storyboard: HyperframesStoryboard, to parentDirectory: URL, npxURL: URL? = nil,
        fileManager: FileManager = .default
    ) async throws -> URL {
        let project = try await withPublishedProject(storyboard, to: parentDirectory, fileManager: fileManager) {
            try RenderProject($0)
        }
        return try await renderMP4(project: project, storyboard: storyboard, npxURL: npxURL, fileManager: fileManager)
    }

    /// Each queue owns its pipe reader and retains only the end of the renderer's log.
    private final class RenderLog: @unchecked Sendable {
        let pipe = Pipe()
        private let queue = DispatchQueue(label: "VideoCreator.render.output", qos: .utility)
        private let source: any DispatchSourceRead
        private var tail: [UInt8] = []
        private var finished = false

        init() {
            source = DispatchSource.makeReadSource(fileDescriptor: pipe.fileHandleForReading.fileDescriptor, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                if source.data == 0 { source.cancel() }
                else { drain() }
            }
            source.resume()
        }

        deinit { source.cancel() }

        private func drain() {
            guard !finished else { return }
            let reader = pipe.fileHandleForReading
            // Darwin reports a pipe's queued byte count in st_size. This queue is its sole reader.
            var info = stat()
            guard fstat(reader.fileDescriptor, &info) == 0 else { return }
            var available = Int(info.st_size)
            while available > 0 {
                guard let chunk = try? reader.read(upToCount: min(available, 16_384)), !chunk.isEmpty else { break }
                let suffix = chunk.suffix(4096)
                tail.removeFirst(max(0, tail.count + suffix.count - 4096))
                tail.append(contentsOf: suffix)
                available -= chunk.count
            }
        }

        func finish() -> String {
            queue.sync {
                // Descendants may still hold a writer after npx exits. Read only queued bytes.
                drain()
                finished = true
                source.cancel()
                return String(decoding: tail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private final class ProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func start(_ process: Process) throws {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled else { throw CancellationError() }
            try process.run()
            self.process = process
        }

        func terminate() {
            lock.lock()
            cancelled = true
            let p = process
            lock.unlock()
            guard let p, p.isRunning else { return }
            let pid = p.processIdentifier
            if pid > 0, getpgid(pid) == pid {
                // Foundation launches the renderer in its own group on macOS.
                _ = killpg(pid, SIGKILL)
            } else {
                p.terminate()
            }
        }
    }

    /// Pin the published directory before releasing the writer lock. A later export can
    /// have the same manifest and different footage at the very same URL.
    struct RenderProject: Sendable {
        let url: URL
        private let directory: FileHandle

        init(_ url: URL) throws {
            let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            directory = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            self.url = url
        }

        func requireCurrent(manifest expected: Data) throws {
            var original = stat(), current = stat()
            let changed = NSError(domain: "VideoCreator", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "The project changed during rendering. Render the current edit again."
            ])
            guard fstat(directory.fileDescriptor, &original) == 0, lstat(url.path, &current) == 0,
                  original.st_dev == current.st_dev, original.st_ino == current.st_ino else { throw changed }
            let data = try Data(contentsOf: url.appending(path: "storyboard.json"))
            if data == expected { return }
            // Legacy writers used a different key order. Keep exact text bytes when comparing.
            let saved = try JSONDecoder().decode(HyperframesStoryboard.self, from: data)
            guard try manifestData(saved) == expected else { throw changed }
        }
    }

    /// Optional one-click MP4 render via `npx hyperframes render` (only invoked when the user clicks Render MP4).
    /// Drains stdout/stderr concurrently without blocking Swift concurrency threads and honors `Task` cancellation.
    static func renderMP4(
        projectDir: URL,
        storyboard: HyperframesStoryboard,
        npxURL: URL? = nil,
        fileManager: FileManager = .default
    ) async throws -> URL {
        try Task.checkCancellation()
        return try await renderMP4(project: RenderProject(projectDir), storyboard: storyboard, npxURL: npxURL, fileManager: fileManager)
    }

    static func renderMP4(
        project: RenderProject, storyboard: HyperframesStoryboard, npxURL: URL?, fileManager: FileManager = .default
    ) async throws -> URL {
        try Task.checkCancellation()
        let projectDir = project.url
        let outputFilename = HyperframesHTMLCompiler.slugify(storyboard.title) + ".mp4"
        let outputURL = projectDir.appending(path: outputFilename)
        let manifest = try manifestData(storyboard)
        try project.requireCurrent(manifest: manifest)
        let parent = projectDir.deletingLastPathComponent()
        let staging = parent.appending(path: ".render-" + UUID().uuidString)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }
        let stagedMovie = staging.appending(path: outputFilename)
        var env = ProcessInfo.processInfo.environment
        let pathDirectories = (env["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        let systemDirectories = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        let nvmRoot = fileManager.homeDirectoryForCurrentUser.appending(path: ".nvm/versions/node")
        guard let npxPath = npxURL?.path ?? findExecutable("npx", directories: pathDirectories + systemDirectories,
                                                         nvmRoot: nvmRoot, fileManager: fileManager) else {
            throw NSError(
                domain: "VideoCreator",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Node.js / npx not found on PATH. Exported the HyperFrames folder cleanly — install Node.js (`brew install node`) to enable one-click `npx hyperframes render`."]
            )
        }

        let box = ProcessBox()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let process = Process()
            process.executableURL = URL(fileURLWithPath: npxPath)
            process.arguments = ["--yes", "hyperframes", "render", "--output", stagedMovie.path]
            process.currentDirectoryURL = projectDir
            let toolDirectory = URL(fileURLWithPath: npxPath).deletingLastPathComponent().path
            env["PATH"] = ([toolDirectory] + pathDirectories + systemDirectories).joined(separator: ":")
            process.environment = env

            let stdout = RenderLog(), stderr = RenderLog()
            process.standardOutput = stdout.pipe
            process.standardError = stderr.pipe
            let exitStatus: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    continuation.resume(returning: proc.terminationStatus)
                }
                do {
                    try box.start(process)
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            let outText = stdout.finish()
            let errText = stderr.finish()

            if Task.isCancelled {
                throw CancellationError()
            }
            if exitStatus == 0 {
                let movie = try stagedMovie.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard movie.isRegularFile == true, (movie.fileSize ?? 0) > 0 else { throw CocoaError(.fileReadCorruptFile) }
                // An export may replace the project while the renderer is running.
                // Publish only into the directory this render started with.
                let asset = AVURLAsset(url: stagedMovie)
                do {
                    guard try await asset.load(.isPlayable),
                          !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                        throw CocoaError(.fileReadCorruptFile)
                    }
                } catch {
                    try Task.checkCancellation()
                    throw error
                }
                return try await withRenderLock(in: parent) {
                    try project.requireCurrent(manifest: manifest)
                    try Task.checkCancellation()
                    guard renamex_np(stagedMovie.path, outputURL.path, UInt32(RENAME_EXCL)) == 0 else {
                        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                    }
                    return outputURL
                }
            }
            let detail = errText.isEmpty ? outText : errText
            throw NSError(
                domain: "VideoCreator",
                code: Int(exitStatus),
                userInfo: [NSLocalizedDescriptionKey: detail.isEmpty ? "HyperFrames render exited with status \(exitStatus)." : String(detail.suffix(320))]
            )
        } onCancel: {
            box.terminate()
        }
    }

    static func findExecutable(
        _ name: String, directories: [String], nvmRoot: URL, fileManager: FileManager = .default
    ) -> String? {
        func executable(in directory: URL) -> String? {
            let url = directory.appending(path: name)
            guard fileManager.isExecutableFile(atPath: url.path),
                  (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { return nil }
            return url.path
        }
        for directory in directories where directory.hasPrefix("/") {
            if let path = executable(in: URL(fileURLWithPath: directory)) { return path }
        }
        let versions = (try? fileManager.contentsOfDirectory(atPath: nvmRoot.path)) ?? []
        for version in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
            if let path = executable(in: nvmRoot.appending(path: version).appending(path: "bin")) { return path }
        }
        return nil
    }
}
