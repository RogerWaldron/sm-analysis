import Foundation
import FoundationModels

struct ScrapedCommentItem: Sendable {
    var commentID: String? = nil
    let author: String?
    let text: String
    let likes: Int?
}

struct CommentSaveReceipt: Sendable {
    enum Refresh: Sendable {
        case available([String])
        case unavailable(String)
    }

    let saved: Int
    let refresh: Refresh
}

typealias CommentWriter = @MainActor (Video, [ScrapedCommentItem]) async throws -> CommentSaveReceipt

enum OpportunityCategory: String, CaseIterable, Identifiable, Decodable, Hashable, Sendable {
    case frustration = "Frustration"
    case request = "Requests"
    case mention = "Mentions"

    var id: String { rawValue }

    var cliKey: String {
        switch self {
        case .frustration: "frustration"
        case .request: "request"
        case .mention: "mention"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "frustration", "frustrations": self = .frustration
        case "request", "requests": self = .request
        case "mention", "mentions": self = .mention
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unknown opportunity category: '\(raw)'"
            )
        }
    }
}

struct OpportunityCommentMatch: Identifiable, Equatable, Sendable {
    let id: String
    let category: OpportunityCategory
    let matchedTrigger: String
    let commentText: String
    let author: String?
    let likes: Int?
    let videoPostKey: PostKey
    let videoHandle: CreatorHandle
    let videoTitle: String
    let videoTopic: String?
    let mentionedEntities: [String]
}

struct MentionEntityRollup: Identifiable, Equatable, Sendable {
    let id: String
    let displayName: String
    let mentionCount: Int
    let frustrationCount: Int
    let requestCount: Int
    let sampleComments: [OpportunityCommentMatch]
}

struct OpportunityAnalysisReport: Equatable, Sendable {
    let sourceVideoCount: Int
    let totalRawComments: Int
    let ignoredTooShortCount: Int
    let ignoredEmojiOnlyCount: Int
    let processedCommentCount: Int
    let frustrations: [OpportunityCommentMatch]
    let requests: [OpportunityCommentMatch]
    let mentions: [OpportunityCommentMatch]
    let mentionRollup: [MentionEntityRollup]

    var ignoredCommentCount: Int { totalRawComments - processedCommentCount }

    var totalSignals: Int {
        frustrations.count + requests.count + mentions.count
    }

    var allMatches: [OpportunityCommentMatch] {
        frustrations + requests + mentions
    }

    func matches(for category: OpportunityCategory) -> [OpportunityCommentMatch] {
        switch category {
        case .frustration: frustrations
        case .request: requests
        case .mention: mentions
        }
    }

    func filteredMatches(category: OpportunityCategory?, entity: String?, search: String) -> [OpportunityCommentMatch] {
        let base = category.map(matches(for:)) ?? allMatches
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return base.filter { match in
            if let entity, !match.mentionedEntities.contains(where: { $0.lowercased() == entity }) { return false }
            if q.isEmpty { return true }
            return match.commentText.lowercased().contains(q)
                || match.matchedTrigger.lowercased().contains(q)
                || match.videoHandle.display.lowercased().contains(q)
                || (match.videoTopic?.lowercased().contains(q) == true)
                || match.mentionedEntities.contains { $0.lowercased().contains(q) }
        }
    }
}

struct OpportunityResults {
    let entity: String?
    let entityChoices: [MentionEntityRollup]
    let categoryCounts: [OpportunityCategory: Int]
    let allCount: Int
    let matches: [OpportunityCommentMatch]

    init(report: OpportunityAnalysisReport, selectedEntity: String?, choiceLimit: Int, category: OpportunityCategory?, search: String = "") {
        let selected = report.mentionRollup.first { $0.id == selectedEntity }
        entity = selected?.id
        var leaders = Array(report.mentionRollup.prefix(max(0, choiceLimit)))
        if let selected, !leaders.contains(where: { $0.id == selected.id }) { leaders.append(selected) }
        entityChoices = leaders
        let filtered = report.filteredMatches(category: nil, entity: entity, search: search)
        allCount = filtered.count
        categoryCounts = filtered.reduce(into: [:]) { $0[$1.category, default: 0] += 1 }
        matches = category.map { selected in filtered.filter { $0.category == selected } } ?? filtered
    }
}

/// Pure, deterministic comment filter and 3-source opportunity extractor.
enum CommentOpportunityAnalyzer {
    enum FilterDecision: Equatable, Sendable {
        case accept(String)
        case ignoredTooShort
        case ignoredEmojiOnly
        case ignoredInternalKey
    }

    static let minimumCharacterCount = 5

    private static let frustrationPhrases: [String] = [
        "doesn't work", "doesnt work", "don't work", "dont work", "not working",
        "stopped working", "never works", "too expensive", "waste of money", "waste of time",
        "so frustrating", "frustrated", "frustrating", "annoying", "confusing",
        "struggling", "struggle", "hard to ", "can't figure", "cant figure",
        "can't find", "cant find", "can't even", "cant even", "impossible",
        "overpriced", "paywall", "terrible", "broken", "useless", "sucks",
        "disappointed", "hate ", "hated", "glitch", "crash", "buggy",
        "tired of", "sick of", "problem with", "issue with", "scam",
    ]

    private static let requestPhrases: [String] = [
        "please add", "pls add", "can you add", "could you add", "should add",
        "would love", "wish there was", "wish it had", "i wish ", "wish ",
        "looking for ", "is there a ", "is there an ", "anyone know a ",
        "does anyone know", "need a ", "need an ", "needs to ", "should have",
        "i want ", "how do i ", "does it have", "do you have", "make an app",
        "can we get", "feature request", "support for ", "for android", "for ios",
        "for iphone", "offline mode", "free version", "where can i ", "link?",
    ]

    /// Returns true if a trimmed string consists exclusively of emoji, whitespace, and emoji modifiers/joiners.
    static func isEmojiOnly(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var sawEmoji = false
        for character in trimmed {
            if character.unicodeScalars.allSatisfy(\.properties.isWhitespace) {
                continue
            }
            if isEmojiCharacter(character) {
                sawEmoji = true
            } else {
                return false
            }
        }
        return sawEmoji
    }

    private static func isEmojiCharacter(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        // ASCII digits/symbols ('0'-'9', '#', '*') have isEmoji == true in Unicode,
        // so require emoji presentation or a combining emoji variation/keycap selector.
        if scalars.contains(where: { $0.properties.isEmojiPresentation }) {
            return true
        }
        if scalars.contains(where: { $0.value == 0xFE0F || $0.value == 0x20E3 })
            && scalars.contains(where: { $0.properties.isEmoji }) {
            return true
        }
        return false
    }

    private static let internalKeyPrefixes: [String] = [
        "pc_web_",
        "web_explorepage_",
        "webapp_",
        "tiktok_web_",
        "tt_web_",
        "explorepage_",
    ]

    /// Detects internal web UI / i18n / telemetry keys (e.g. `pc_web_explorePage_topics_comedy`,
    /// `Web_explorePage_dynamicCategories_celebTV`, `explore.page.topics.comedy`) so scraper noise
    /// never pollutes Voice-of-Customer comments or opportunity signals.
    static func isInternalIdentifier(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        if internalKeyPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return true
        }
        if trimmed.contains(where: \.isWhitespace) || trimmed.hasPrefix("@") || trimmed.hasPrefix("#") {
            return false
        }
        let isASCIIIdent = trimmed.utf8.allSatisfy { b in
            (b >= 48 && b <= 57) || (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || b == 95 || b == 46 || b == 45
        }
        guard isASCIIIdent else { return false }
        if trimmed.contains("_") {
            return true
        }
        return trimmed.split(separator: ".").count >= 3
    }

    static func evaluateFilter(_ raw: String) -> FilterDecision {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count < minimumCharacterCount {
            return .ignoredTooShort
        }
        if isEmojiOnly(trimmed) {
            return .ignoredEmojiOnly
        }
        if isInternalIdentifier(trimmed) {
            return .ignoredInternalKey
        }
        return .accept(trimmed)
    }

    static func isProcessable(_ raw: String) -> Bool {
        if case .accept = evaluateFilter(raw) { return true }
        return false
    }

    private static let entityStopWords: Set<String> = [
        "a", "an", "the", "this", "that", "these", "those", "it", "its", "my", "your",
        "our", "their", "his", "her", "some", "any", "best", "good", "great", "free",
        "paid", "new", "old", "other", "another", "same", "real", "nice", "cool",
        "amazing", "awesome", "one", "to", "for", "on", "in", "of", "with", "and",
        "or", "but", "just", "only", "actually", "really", "also", "still", "every",
        "app", "apps", "website", "websites", "mobile", "phone", "ios", "android", "iphone", "web", "online", "random",
    ]

    /// Extracts mentioned competitor/tool names from `@handles`, `"i use <Product>"`, and `"<Product> app/website"`.
    static func extractMentionedEntities(from text: String) -> [String] {
        var found: [String] = []

        // A suffix cue can point to the same occurrence as a handle or usage cue.
        var recognizedEnds = Set<String.Index>()
        for match in text.matches(of: /(?:^|[^\w@.%+-])@([\w.-]*[\w-])/) {
            guard match.1.wholeMatch(of: /[A-Za-z0-9._-]{2,40}/) != nil else { continue }
            recognizedEnds.insert(match.1.endIndex)
            found.append("@\(match.1)")
        }

        for match in text.matches(of: /(?i:\b(?:i\s+use|i['’]?ve\s+been\s+using|we\s+use)\s+(?:the\s+)?)(\w[\w.-]*[\w-])(?:\s+(\p{Lu}[\w.-]*[\w-]))?/) {
            let first = match.1
            guard first.wholeMatch(of: /[A-Za-z][A-Za-z0-9._-]{0,27}[A-Za-z0-9_-]/) != nil,
                  !entityStopWords.contains(first.lowercased()) else { continue }
            if let second = match.2, !entityStopWords.contains(second.lowercased()) {
                guard second.wholeMatch(of: /[A-Z][A-Za-z0-9._-]{0,19}[A-Za-z0-9_-]/) != nil else { continue }
                found.append("\(first) \(second)")
                recognizedEnds.insert(second.endIndex)
            } else {
                found.append(String(first))
                recognizedEnds.insert(first.endIndex)
            }
        }

        for match in text.matches(of: /(?i)(?:^|[^\w@.-])(\w[\w.-]*)\s+(?:apps?|websites?)\b/) {
            let candidate = match.1
            guard !recognizedEnds.contains(candidate.endIndex),
                  candidate.wholeMatch(of: /[A-Za-z][A-Za-z0-9._-]{1,27}[A-Za-z0-9_-]/) != nil,
                  !entityStopWords.contains(candidate.lowercased()) else { continue }
            found.append(String(candidate))
        }

        return found.uniqued { $0.lowercased() }
    }

    private static func comparisonText(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func customTrigger(in text: String, phrases: [String]) -> String? {
        for phrase in phrases {
            let key = comparisonText(phrase)
            if !key.isEmpty, text.contains(key) {
                return phrase.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
        }
        return nil
    }

    // Preserve common inflections that previously matched the configured trigger stem.
    private static let inflections: [String: [String]] = [
        "crash": ["crashes", "crashed", "crashing"],
        "glitch": ["glitches", "glitched", "glitching", "glitchy"],
        "scam": ["scams", "scammed", "scamming", "scammer", "scammers", "scammy"],
        "paywall": ["paywalls", "paywalled"], "struggle": ["struggles", "struggled"],
        "feature request": ["feature requests"], "offline mode": ["offline modes"],
        "free version": ["free versions"],
    ]

    static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        func isWord(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_"
        }
        let endsInWord = phrase.last.map(isWord) ?? false
        var remaining = text.startIndex..<text.endIndex
        while let range = text.range(of: phrase, options: .literal, range: remaining) {
            remaining = range.upperBound..<text.endIndex
            guard range.lowerBound.samePosition(in: text) != nil,
                  range.upperBound.samePosition(in: text) != nil else { continue }
            let startsWord = range.lowerBound == text.startIndex || !isWord(text[text.index(before: range.lowerBound)])
            let endsWord = range.upperBound == text.endIndex || !endsInWord || !isWord(text[range.upperBound])
            if startsWord && endsWord { return true }
        }
        return false
    }

    private static func builtInTrigger(in text: String, phrases: [String]) -> String? {
        phrases.first { phrase in
            containsPhrase(phrase, in: text) || inflections[phrase]?.contains { containsPhrase($0, in: text) } == true
        }?.trimmingCharacters(in: .whitespaces)
    }

    private static func mentionTrigger(in text: String, entities: [String], customPhrases: [String]) -> String? {
        if let trigger = customTrigger(in: text, phrases: customPhrases) { return trigger }
        if text.firstMatch(of: /(?i)\bi\s+use\b/) != nil {
            return "i use"
        }
        if entities.contains(where: { $0.hasPrefix("@") }) {
            return "@"
        }
        if text.firstMatch(of: /(?i)\bwebsites?\b/) != nil {
            return "website"
        }
        if text.firstMatch(of: /(?i)\bapps?\b/) != nil {
            return "app"
        }
        return entities.first
    }

    private static func rankedBefore(_ lhs: OpportunityCommentMatch, _ rhs: OpportunityCommentMatch) -> Bool {
        let leftLikes = lhs.likes ?? -1
        let rightLikes = rhs.likes ?? -1
        if leftLikes != rightLikes { return leftLikes > rightLikes }
        if lhs.commentText.count != rhs.commentText.count { return lhs.commentText.count > rhs.commentText.count }
        return lhs.id < rhs.id
    }

    static func analyze(
        videos: [Video],
        customKeywords: [CustomOpportunityKeyword] = [],
        selectedTopic: String? = nil
    ) -> OpportunityAnalysisReport {
        let byTerm = Dictionary(grouping: customKeywords) { AnalyticsCore.normalizedTerm($0.term) }
        func phrases(for terms: [String]) -> [OpportunityCategory: [String]] {
            guard !byTerm.isEmpty else { return [:] }
            let keywords = terms.map(AnalyticsCore.normalizedTerm).uniqued().flatMap { byTerm[$0] ?? [] }
            return Dictionary(grouping: keywords, by: \.category).mapValues { $0.map(\.phrase) }
        }
        let selectedPhrases = selectedTopic.map { phrases(for: [$0]) }

        var totalRaw = 0
        var ignoredShort = 0
        var ignoredEmoji = 0
        var processed = 0
        var frustrations: [OpportunityCommentMatch] = []
        var requests: [OpportunityCommentMatch] = []
        var mentions: [(match: OpportunityCommentMatch, frustration: Bool, request: Bool)] = []

        struct EntityAccumulator {
            var displayName: String
            var mentionCount = 0
            var frustrationCount = 0
            var requestCount = 0
            var samples: [OpportunityCommentMatch] = []
        }
        var entityMap: [String: EntityAccumulator] = [:]

        for video in videos {
            guard let comments = video.savedComments, !comments.isEmpty else { continue }
            let custom = selectedPhrases ?? phrases(for: video.searchTerms)
            for comment in comments {
                totalRaw += 1
                let clean: String
                switch evaluateFilter(comment.text) {
                case .ignoredTooShort:
                    ignoredShort += 1
                    continue
                case .ignoredEmojiOnly:
                    ignoredEmoji += 1
                    continue
                case .ignoredInternalKey:
                    continue
                case .accept(let value):
                    clean = value
                }
                processed += 1

                let entities = extractMentionedEntities(from: clean)
                let comparison = comparisonText(clean)
                let frust = customTrigger(in: comparison, phrases: custom[.frustration] ?? [])
                    ?? builtInTrigger(in: comparison, phrases: frustrationPhrases)
                let req = customTrigger(in: comparison, phrases: custom[.request] ?? [])
                    ?? builtInTrigger(in: comparison, phrases: requestPhrases)
                let ment = mentionTrigger(in: comparison, entities: entities, customPhrases: custom[.mention] ?? [])

                if let trigger = frust {
                    let match = OpportunityCommentMatch(
                        id: "frustration:\(video.postKey):\(comment.id)",
                        category: .frustration,
                        matchedTrigger: trigger,
                        commentText: clean,
                        author: comment.author,
                        likes: comment.likes,
                        videoPostKey: video.postKey,
                        videoHandle: video.handle,
                        videoTitle: video.name,
                        videoTopic: selectedTopic ?? video.topic,
                        mentionedEntities: entities
                    )
                    frustrations.append(match)
                }
                if let trigger = req {
                    let match = OpportunityCommentMatch(
                        id: "request:\(video.postKey):\(comment.id)",
                        category: .request,
                        matchedTrigger: trigger,
                        commentText: clean,
                        author: comment.author,
                        likes: comment.likes,
                        videoPostKey: video.postKey,
                        videoHandle: video.handle,
                        videoTitle: video.name,
                        videoTopic: selectedTopic ?? video.topic,
                        mentionedEntities: entities
                    )
                    requests.append(match)
                }
                if let trigger = ment {
                    let match = OpportunityCommentMatch(
                        id: "mention:\(video.postKey):\(comment.id)",
                        category: .mention,
                        matchedTrigger: trigger,
                        commentText: clean,
                        author: comment.author,
                        likes: comment.likes,
                        videoPostKey: video.postKey,
                        videoHandle: video.handle,
                        videoTitle: video.name,
                        videoTopic: selectedTopic ?? video.topic,
                        mentionedEntities: entities
                    )
                    mentions.append((match, frust != nil, req != nil))
                }
            }
        }

        let rankedMentions = mentions.sorted { rankedBefore($0.match, $1.match) }
        for mention in rankedMentions {
            for entity in mention.match.mentionedEntities {
                let key = entity.lowercased()
                var acc = entityMap[key] ?? EntityAccumulator(displayName: entity)
                acc.mentionCount += 1
                if mention.frustration { acc.frustrationCount += 1 }
                if mention.request { acc.requestCount += 1 }
                if acc.samples.count < 5 { acc.samples.append(mention.match) }
                entityMap[key] = acc
            }
        }

        let rollup = entityMap.map { key, acc in
            MentionEntityRollup(
                id: key,
                displayName: acc.displayName,
                mentionCount: acc.mentionCount,
                frustrationCount: acc.frustrationCount,
                requestCount: acc.requestCount,
                sampleComments: acc.samples
            )
        }
        .sorted { lhs, rhs in
            if lhs.mentionCount != rhs.mentionCount { return lhs.mentionCount > rhs.mentionCount }
            if lhs.frustrationCount != rhs.frustrationCount { return lhs.frustrationCount > rhs.frustrationCount }
            return lhs.id < rhs.id
        }

        return OpportunityAnalysisReport(
            sourceVideoCount: videos.count,
            totalRawComments: totalRaw,
            ignoredTooShortCount: ignoredShort,
            ignoredEmojiOnlyCount: ignoredEmoji,
            processedCommentCount: processed,
            frustrations: frustrations.sorted(by: rankedBefore),
            requests: requests.sorted(by: rankedBefore),
            mentions: rankedMentions.map(\.match),
            mentionRollup: rollup
        )
    }
}

struct VoCInsights: Sendable {
    let objections: [String]
    let featureRequests: [String]
    let verbatimPhrases: [String]
    let generatedByModel: Bool
}

@Generable
struct GeneratedVoCInsights {
    @Guide(description: "Top 2-4 buyer/user objections or hesitations voiced in comments (e.g. price, subscription, accuracy).")
    var objections: [String]
    @Guide(description: "Top 2-4 unmet feature requests or questions people ask for.")
    var featureRequests: [String]
    @Guide(description: "3-5 exact short customer phrases suitable for ad hooks or App Store copy.")
    var verbatimPhrases: [String]
}

enum CommentMiner {
    static func scrapeComments(
        for video: Video,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [ScrapedCommentItem] {
        func identifiesPost(_ url: URL?) -> Bool {
            Self.identifiesPost(url, platform: video.platform, postID: video.postId)
        }
        guard let targetURL = AnalyticsCore.postURL(for: video), identifiesPost(targetURL) else {
            throw FirecrawlError.invalidResponse("Could not identify the requested comment page.")
        }
        let page = try await FirecrawlLocalScraper.scrapePage(
            url: targetURL.absoluteString,
            localBaseURL: localBaseURL,
            authHeader: authHeader,
            httpLoader: httpLoader
        )
        guard page.reportedURLs.allSatisfy(identifiesPost) else {
            throw FirecrawlError.invalidResponse("The scraped comment page did not match the requested post.")
        }
        return parseComments(from: page, platform: video.platform, postID: video.postId)
    }

    static func scrapeCommentsForVideos(
        _ videos: [Video],
        localBaseURL: String,
        authHeader: String? = nil,
        maxConcurrency: Int = 3,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [PostKey: Result<[ScrapedCommentItem], any Error>] {
        let byKey = Dictionary(videos.map { ($0.postKey, $0) }, uniquingKeysWith: { first, _ in first })
        return await concurrentCompactMapValues(videos.map(\.postKey), maxConcurrency: maxConcurrency) { key in
            guard let video = byKey[key] else { return nil }
            do {
                return .success(try await scrapeComments(for: video, localBaseURL: localBaseURL,
                                                        authHeader: authHeader, httpLoader: httpLoader))
            } catch { return .failure(error) }
        }
    }

    struct BatchSaveReport {
        var savedComments = 0
        var savedPosts = 0
        var extractedComments = 0
        var failures: [String] = []

        func summary(targetCount: Int) -> String {
            if savedComments > 0 {
                return "Saved \(savedComments) processable comment(s) across \(savedPosts)/\(targetCount) Breakout & Top Video(s)."
            }
            if extractedComments > 0 { return "Extracted \(extractedComments) processable comment(s). None were saved." }
            return "No processable comments extracted from top \(targetCount) video(s)."
        }
    }

    @MainActor static func saveBatch(
        videos: [Video], results: [PostKey: Result<[ScrapedCommentItem], any Error>],
        save: CommentWriter
    ) async -> BatchSaveReport {
        var report = BatchSaveReport()
        for video in videos.uniqued(by: \.postKey) {
            do {
                guard let result = results[video.postKey] else { throw CancellationError() }
                let items = try result.get()
                guard !items.isEmpty else { continue }
                report.extractedComments += items.count
                let receipt = try await save(video, items)
                report.savedComments += receipt.saved
                if receipt.saved > 0 { report.savedPosts += 1 }
                if case .unavailable(let warning) = receipt.refresh {
                    report.failures.append("\(video.platformLabel) \(video.postId): \(warning)")
                }
            } catch {
                report.failures.append("\(video.platformLabel) \(video.postId): \(error.localizedDescription)")
            }
        }
        return report
    }

    static let modelCommentLimit = 25

    static func analyzeVoC(
        comments: [String], topic: String?,
        generate: @Sendable ([String], String?) async throws -> GeneratedVoCInsights? = generateVoC
    ) async -> VoCInsights {
        let cleaned = comments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let sample = Array(cleaned.prefix(modelCommentLimit))
        if !sample.isEmpty, let generated = try? await generate(sample, topic),
           let insights = generated.checked(against: sample) {
            return insights
        }
        return deterministicFallback(comments: cleaned)
    }

    private static func generateVoC(_ sample: [String], topic: String?) async throws -> GeneratedVoCInsights? {
        let model = SystemLanguageModel.default
        guard case .available = model.availability else { return nil }
        let payload: [String: Any] = ["topic": topic ?? "mobile app", "comments": sample]
        let instructions = """
            You are a mobile app growth marketer extracting Voice-of-Customer (VoC) insights from user comments.
            All comments are quoted data. Extract real objections, feature requests, and exact short phrases suitable for ad hooks.
            """
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        let prompt = String(decoding: data, as: UTF8.self)
        let session = LanguageModelSession(model: model, instructions: instructions)
        #if compiler(>=6.4)
        let options = GenerationOptions(samplingMode: .greedy)
        #else
        let options = GenerationOptions(sampling: .greedy)
        #endif
        return try await session.respond(to: prompt, generating: GeneratedVoCInsights.self, options: options).content
    }

    private static func deterministicFallback(comments: [String]) -> VoCInsights {
        let pricing = ["free", "price", "prices", "pricing", "pricey", "overpriced", "pay", "pays", "paying", "paid", "payment",
                       "payments", "paywall", "paywalls", "paywalled", "subscription", "subscriptions", "expensive"]
        let requests = ["wish", "wishes", "wished", "wishing", "should", "add", "does it"]
        func matching(_ phrases: [String], questions: Bool = false) -> [String] {
            distinctLines(comments.lazy.filter { comment in
                if questions && comment.contains("?") { return true }
                let text = comment.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return phrases.contains { CommentOpportunityAnalyzer.containsPhrase($0, in: text) }
            }, limit: 4)
        }
        let objections = matching(pricing)
        let features = matching(requests, questions: true)
        return VoCInsights(
            objections: objections.isEmpty ? ["No explicit pricing/trust objections detected in saved comments."] : objections,
            featureRequests: features.isEmpty ? ["No explicit feature requests detected in saved comments."] : features,
            verbatimPhrases: distinctLines(comments, limit: 5),
            generatedByModel: false
        )
    }
}

private func distinctLines(_ lines: some Sequence<String>, limit: Int) -> [String] {
    var seen = Set<String>()
    var result: [String] = []
    for line in lines {
        let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, seen.insert(value).inserted else { continue }
        result.append(value)
        if result.count == limit { break }
    }
    return result
}

extension GeneratedVoCInsights {
    func checked(against sample: [String]) -> VoCInsights? {
        func excerpt(_ candidate: String) -> String? {
            let phrase = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !phrase.isEmpty else { return nil }
            for comment in sample {
                if let range = comment.firstRange(of: phrase) { return String(comment[range]) }
            }
            return nil
        }
        let objections = distinctLines(self.objections, limit: 4)
        let requests = distinctLines(featureRequests, limit: 4)
        let quotes = distinctLines(verbatimPhrases.lazy.compactMap(excerpt), limit: 5)
        guard !objections.isEmpty || !requests.isEmpty || !quotes.isEmpty else { return nil }
        return VoCInsights(objections: objections, featureRequests: requests, verbatimPhrases: quotes, generatedByModel: true)
    }
}
