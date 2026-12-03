import CoreFoundation
import Foundation

private extension Set {
    var agreedValue: Element? { count == 1 ? first : nil }
}

struct YouTubeVideoDetails: Equatable, Sendable {
    let titles: Set<String>
    let views: Int?
    let likes: Int?
    let publishedAt: Date?
    let owners: Set<CreatorHandle>
    var handle: CreatorHandle? { owners.agreedValue }
    let durations: Set<Int>

    var title: String? { titles.agreedValue }
    var lengthSeconds: Int? { durations.agreedValue }

    fileprivate func titleFormats(for card: NichePost) -> Set<Bool> {
        guard card.knownYouTubeShort == nil, !card.hasObservedCaption else { return [] }
        return Set(titles.map { card.updating(caption: $0).isYouTubeShort })
    }

    enum DurationEvidence {
        case unknown, withinShortLimit, longForm, conflicting
    }

    var durationEvidence: DurationEvidence {
        guard let shortest = durations.min(), let longest = durations.max() else { return .unknown }
        if shortest > 180 { return .longForm }
        return longest <= 180 ? .withinShortLimit : .conflicting
    }

    fileprivate func conflictsWithFormat(of card: NichePost) -> Bool {
        switch durationEvidence {
        case .conflicting: true
        case .longForm: card.knownYouTubeShort == true
        case .withinShortLimit, .unknown: titleFormats(for: card).count > 1
        }
    }

    var hasAnyValue: Bool {
        !titles.isEmpty || views != nil || likes != nil || publishedAt != nil || !owners.isEmpty || !durations.isEmpty
    }
}

enum YouTubeLocalScraper {
    private static func validatedHandle(_ raw: String) -> String? {
        let candidate = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingPrefix("@")
        return candidate.wholeMatch(of: /[A-Za-z0-9._-]+/) == nil ? nil : candidate.lowercased()
    }

    static func scrapeSuggestedSearches(
        keyword: String,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [String] {
        let trimmed = keyword.trimmingUnicodeWhitespace
        guard !trimmed.isEmpty else {
            throw FirecrawlError.apiError("Enter a keyword to scrape YouTube suggested searches.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "suggestqueries.google.com"
        components.path = "/complete/search"
        components.queryItems = [
            URLQueryItem(name: "client", value: "firefox"),
            URLQueryItem(name: "ds", value: "yt"),
            URLQueryItem(name: "hl", value: "en"),
            URLQueryItem(name: "gl", value: "us"),
            URLQueryItem(name: "q", value: trimmed),
        ]
        guard let url = components.formQueryURL?.absoluteString else { throw FirecrawlError.invalidResponse("Invalid autocomplete URL.") }
        do {
            let page = try await FirecrawlLocalScraper.scrapePage(url: url, localBaseURL: localBaseURL, authHeader: nil, httpLoader: httpLoader)
            if let terms = autocompleteTerms(from: page, keyword: trimmed) {
                return dedupe(terms.filter { SwissLanguageFilter.isEnglishSuggestion($0) }, excluding: trimmed, limit: 15)
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            // A public endpoint failure can still be recovered from the search results.
        }
        try Task.checkCancellation()
        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.youtube.com"
        search.path = "/results"
        search.queryItems = [URLQueryItem(name: "search_query", value: trimmed)]
        guard let url = search.formQueryURL else { throw FirecrawlError.invalidResponse("Invalid YouTube search URL.") }
        let page = try await searchPage(at: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
        let terms = try refinementTerms(from: page)
        return dedupe(terms.filter { SwissLanguageFilter.isEnglishSuggestion($0) }, excluding: trimmed, limit: 15)
    }

    private static func autocompleteTerms(from page: FirecrawlLocalScraper.PageResult, keyword: String) -> [String]? {
        var documents: [String] = []
        let html = page.html.trimmingCharacters(in: .whitespacesAndNewlines)
        if !html.isEmpty {
            guard let document = html.hasPrefix("[") ? html : CatalogHTML.preformattedDocument(in: html) else { return nil }
            documents.append(document)
        }
        let markdown = page.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = markdown.components(separatedBy: .newlines)
        if lines.count >= 3, ["```", "```json"].contains(lines[0].lowercased()), lines.last == "```" {
            documents.append(lines.dropFirst().dropLast().joined(separator: "\n"))
        } else if markdown.hasPrefix("[") {
            documents.append(markdown)
        }
        var selected: [String]?
        for document in documents {
            guard let response = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? [Any],
                  response.count >= 2, let echoed = response[0] as? String,
                  echoed.caseInsensitiveCompare(keyword) == .orderedSame, let terms = response[1] as? [String],
                  terms.allSatisfy({ !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  selected == nil || selected == terms else { return nil }
            selected = terms
        }
        return selected
    }

    private static func refinementTerms(from page: FirecrawlLocalScraper.PageResult) throws -> [String] {
        let invalid = FirecrawlError.invalidResponse("Could not verify YouTube search refinements.")
        if let terms = try primarySearchMetadata(from: page, renderer: "refinementCardRenderer", kind: .suggestions, project: { cards in
            try cards.map { card in
                guard let fields = card as? [String: Any],
                      let term = rendererText(fields["query"]), !term.isEmpty else { throw invalid }
                return term
            }
        }) { return terms }
        guard page.hasStandaloneNotice(for: .suggestions, rejecting: { link in
            guard let url = URLComponents(string: link) else { return false }
            return url.path == "/results" || videoDestination(link) != nil
        }) else { throw invalid }
        return []
    }

    private static func rendererText(_ value: Any?) -> String? {
        guard let fields = value as? [String: Any] else { return nil }
        let text = fields["simpleText"] as? String ?? runsText(fields)
        return nonblank(text)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// An absent assignment permits a rendered fallback. An unusable assignment cannot authorize a replacement.
    private static func primarySearchMetadata<Row: Equatable>(
        from page: FirecrawlLocalScraper.PageResult, renderer: String, kind: FirecrawlLocalScraper.PageResult.ResultKind,
        project: ([Any]) throws -> [Row]
    ) throws -> [Row]? {
        let invalid = FirecrawlError.invalidResponse("Could not verify YouTube search " + kind.rawValue + ".")
        let roots = scriptObjects(from: page.html, assignment: "ytInitialData", includeMalformed: true)
        guard !roots.isEmpty else { return nil }
        func rows(in contents: Any) throws -> [Row] {
            var cards: [Any] = []
            var emptyNotice = false
            var otherRow = false
            func visit(_ value: Any) throws {
                if let rows = value as? [Any] {
                    for row in rows { try visit(row) }
                    return
                }
                guard let object = value as? [String: Any] else { throw invalid }
                if let card = object[renderer] {
                    cards.append(card)
                    return
                }
                if let message = object["messageRenderer"] as? [String: Any], let text = rendererText(message["text"]),
                   kind.matchesEmptyLabel(text.lowercased()) {
                    emptyNotice = true
                    return
                }
                if let columns = object["twoColumnSearchResultsRenderer"] as? [String: Any] {
                    guard let primary = columns["primaryContents"] else { throw invalid }
                    try visit(primary)
                    return
                }
                for key in ["singleColumnSearchResultsRenderer", "sectionListRenderer", "itemSectionRenderer",
                            "horizontalCardListRenderer", "shelfRenderer", "horizontalListRenderer", "verticalListRenderer",
                            "contents", "content", "cards", "items"] {
                    if let child = object[key] { try visit(child); return }
                }
                otherRow = true
            }
            try visit(contents)
            if emptyNotice && !otherRow && cards.isEmpty { return [] }
            guard !emptyNotice, !cards.isEmpty else { throw invalid }
            return try project(cards)
        }
        var selected: [Row]?
        for value in roots {
            guard let root = value as? [String: Any], root["error"] == nil else { throw invalid }
            guard let contents = root["contents"] else { continue }
            let result = try rows(in: contents)
            guard selected == nil || selected == result else { throw invalid }
            selected = result
        }
        guard let selected else { throw invalid }
        return selected
    }

    static func scrapeTopCreators(
        topic: String,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [ScrapedNicheUser] {
        let trimmed = topic.trimmingUnicodeWhitespace
        guard !trimmed.isEmpty else {
            throw FirecrawlError.apiError("Enter a topic to scrape top YouTube creators.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/results"
        // sp=EgIQAg%3D%3D filters YouTube search strictly to Channels.
        components.queryItems = [
            URLQueryItem(name: "search_query", value: trimmed),
            URLQueryItem(name: "sp", value: "EgIQAg=="),
        ]
        guard let url = components.formQueryURL else { throw FirecrawlError.invalidResponse("Invalid channel search URL.") }
        let page = try await searchPage(at: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
        return try parseChannels(from: page, limit: 10)
    }

    static func scrapeTopicVideos(
        topic: String,
        localBaseURL: String,
        authHeader: String? = nil,
        now: Date = Date(),
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [NichePost] {
        let trimmed = topic.trimmingUnicodeWhitespace
        guard !trimmed.isEmpty else {
            throw FirecrawlError.apiError("Enter a topic to scrape YouTube videos & Shorts.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/results"
        components.queryItems = [URLQueryItem(name: "search_query", value: trimmed)]
        guard let url = components.formQueryURL else { throw FirecrawlError.invalidResponse("Invalid YouTube search URL.") }
        let page = try await searchPage(at: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
        let initial = try initialSearch(page, now: now, ranked: false)
        let parsed = discoveries(from: page, initial: initial, now: now)
        guard !parsed.isEmpty || initial?.confirmsEmpty == true else {
            throw FirecrawlError.invalidResponse("Could not verify the YouTube video results.")
        }
        var cache = EnrichmentCache()
        let posts = await finalizeParsedPosts(parsed, observedAt: now, authHeader: authHeader, skipEnrichmentIDs: [], cache: &cache, httpLoader: httpLoader)
        try Task.checkCancellation()
        return posts
    }

    /// Scrapes up to `targetCount` (default 100) YouTube search results dedicated to a single window
    /// (`.youtubeLong` or `.youtubeShorts`) using YouTube Innertube continuation pagination.
    static func scrapeWindowVideos(
        topic: String,
        window: RankingWindow,
        targetCount: Int = RankingWindow.trackedLimit,
        localBaseURL: String,
        authHeader: String? = nil,
        skipEnrichmentIDs: Set<String> = [],
        now: Date = Date(),
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> RankingWindowScrape {
        let trimmed = topic.trimmingUnicodeWhitespace
        guard !trimmed.isEmpty else {
            throw FirecrawlError.apiError("Enter a topic to scrape YouTube videos.")
        }

        let wantShorts = (window == .youtubeShorts)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/results"
        components.queryItems = wantShorts
            ? [URLQueryItem(name: "search_query", value: "\(trimmed) #shorts")]
            : [
                URLQueryItem(name: "search_query", value: trimmed),
                URLQueryItem(name: "sp", value: "EgIQAQ=="),
            ]
        guard let searchURL = components.formQueryURL else { throw URLError(.badURL) }

        // Try direct Safari-UA fetch first (fast and preserves full Innertube API key + continuation tokens);
        // fall back to Firecrawl Local when direct HTTP fails or omits ytInitialData.
        try Task.checkCancellation()
        var html = await fetchDirectHTML(url: searchURL, authHeader: authHeader, httpLoader: httpLoader) ?? ""
        try Task.checkCancellation()
        var initial = try? initialSearch(.init(markdown: "", html: html, links: []), now: now, ranked: true)
        if initial == nil {
            let fcPage = try await searchPage(
                at: searchURL,
                localBaseURL: localBaseURL,
                authHeader: authHeader,
                httpLoader: httpLoader
            )
            html = fcPage.html
            initial = try initialSearch(fcPage, now: now, ranked: true)
        }

        guard var page = initial else {
            throw FirecrawlError.invalidResponse("Could not verify the order of YouTube search results.")
        }
        let targets = page.targets
        let apiKey = extractInnertubeAPIKey(from: html)
        let clientVersion = extractInnertubeClientVersion(from: html) ?? "2.20261125.00.00"
        var visitedTokens = Set<String>()
        var order: [String] = []
        var cards: [String: [NichePost]] = [:]
        var cache = EnrichmentCache()

        while true {
            try Task.checkCancellation()
            let decoded = page.videos
            if visitedTokens.isEmpty && decoded.posts.isEmpty && decoded.identifiedAll {
                guard page.confirmsEmpty || (page.hasContinuation && !page.unrecognized && page.skippedNonVideo) else {
                    throw FirecrawlError.invalidResponse("Could not identify YouTube search results.")
                }
            }
            for post in decoded.posts {
                if cards[post.postId] == nil { order.append(post.postId) }
                cards[post.postId, default: []].append(post)
            }

            var prefix: [NichePost] = []
            for id in order {
                guard !decoded.rejectedIDs.contains(id), let evidence = cards[id], let card = mergedCard(evidence) else { break }
                prefix.append(card)
            }
            var posts: [NichePost] = []
            var candidates = prefix[...]
            collect: while posts.count < targetCount && !candidates.isEmpty {
                try Task.checkCancellation()
                let limit = posts.count < RankingWindow.visibleLimit ? min(targetCount, RankingWindow.visibleLimit) : targetCount
                let batch = candidates.prefix(limit - posts.count)
                let ranked = batch.enumerated().map { $0.element.withRank(posts.count + $0.offset + 1) }
                let enriched = await finalizeParsedPosts(ranked, observedAt: now, authHeader: authHeader, skipEnrichmentIDs: skipEnrichmentIDs,
                                                         cache: &cache, httpLoader: httpLoader)
                for (card, post) in zip(ranked, enriched) {
                    let player = cache.details[card.postId]
                    let duration = player?.durationEvidence ?? .unknown
                    if player?.conflictsWithFormat(of: card) == true { break collect }
                    if card.knownYouTubeShort == nil, skipEnrichmentIDs.contains(card.postId),
                       !card.isInVisibleRanks, duration == .unknown {
                        break collect
                    }
                    if post.isYouTubeShort == wantShorts { posts.append(post.withRank(posts.count + 1)) }
                }
                candidates = candidates.dropFirst(batch.count)
            }

            try Task.checkCancellation()
            let exhausted = !page.hasContinuation && !page.unrecognized && decoded.identifiedAll && prefix.count == order.count && candidates.isEmpty
            let result = RankingWindowScrape(posts: posts, window: window, observedAt: now,
                                             collectionSucceeded: posts.count >= targetCount || exhausted)
            guard posts.count < targetCount, decoded.identifiedAll, visitedTokens.count < 6,
                  let token = page.nextToken, let apiKey, visitedTokens.insert(token).inserted,
                  let continuation = await fetchInnertubeContinuation(apiKey: apiKey, clientVersion: clientVersion,
                      token: token, authHeader: authHeader, httpLoader: httpLoader) else {
                try Task.checkCancellation()
                return result
            }
            try Task.checkCancellation()
            guard let next = searchResults(in: continuation, now: now, ranked: true, targets: targets),
                  next.receivedContinuation else { return result }
            page = next
        }
    }

    // Rank belongs to the first appearance. Repeated cards can refine its format and measurements.
    private static func mergedCard(_ evidence: [NichePost]) -> NichePost? {
        if evidence.count == 1 { return evidence.first }
        let owners = Set(evidence.lazy.map(\.handle).filter { !$0.isPlaceholder })
        guard owners.count <= 1 else { return nil }
        let confirmed = evidence.filter { $0.knownYouTubeShort != nil }
        let strongest = confirmed.isEmpty ? evidence : confirmed
        guard Set(strongest.map(\.isYouTubeShort)).count == 1 else { return nil }
        func metadata(_ card: NichePost) -> [String] {
            [card.handle.isPlaceholder ? "1" : "0", card.hasObservedCaption ? "0" : "1",
             card.handle.rawValue, card.caption, card.postUrl, card.thumbnailUrl ?? ""]
        }
        func precedes(_ left: NichePost, _ right: NichePost) -> Bool {
            for (a, b) in zip(metadata(left), metadata(right)) where !a.utf8.elementsEqual(b.utf8) {
                return a.utf8.lexicographicallyPrecedes(b.utf8)
            }
            return false
        }
        guard let card = strongest.min(by: precedes) else { return nil }
        let titled = card.hasObservedCaption ? card : evidence.filter(\.hasObservedCaption).min(by: precedes)
        return card.updating(handle: owners.agreedValue, caption: titled?.caption, publishedAt: evidence.compactMap(\.publishedAt).min(),
                              hashtags: titled?.hashtags,
                              views: evidence.compactMap(\.views).max(), likes: evidence.compactMap(\.likes).max(),
                              comments: evidence.compactMap(\.comments).max(), shares: evidence.compactMap(\.shares).max())
    }

    private static func matchesSearch(_ location: URL?, requested: URL) -> Bool {
        guard let location, let route = youtubeRoute(location), route.percentEncodedPath == "/results",
              let original = URLComponents(url: requested, resolvingAgainstBaseURL: false) else { return false }
        return route.formValues(named: "search_query") == original.formValues(named: "search_query")
            && route.formValues(named: "sp") == original.formValues(named: "sp")
    }

    private static func searchPage(at url: URL, localBaseURL: String, authHeader: String?,
                                   httpLoader: @escaping HTTPDataLoader) async throws -> FirecrawlLocalScraper.PageResult {
        let page = try await FirecrawlLocalScraper.scrapePage(url: url.absoluteString, localBaseURL: localBaseURL,
                                                            authHeader: authHeader, httpLoader: httpLoader)
        guard page.reportedURLs.allSatisfy({ matchesSearch($0, requested: url) }) else {
            throw FirecrawlError.invalidResponse("The returned YouTube page does not match the requested search.")
        }
        return page
    }

    // An absent assignment allows rendered discovery. A failed or disputed page cannot supply evidence.
    private static func initialSearch(_ page: FirecrawlLocalScraper.PageResult, now: Date, ranked: Bool) throws -> SearchResults? {
        let roots = scriptObjects(from: page.html, assignment: "ytInitialData", includeMalformed: true)
        if roots.isEmpty {
            guard page.hasStandaloneNotice(for: .videos, rejecting: { videoDestination($0) != nil }) else { return nil }
            return SearchResults(primaryEmpty: true)
        }
        let invalid = FirecrawlError.invalidResponse("Could not verify the YouTube search response.")
        var selected: SearchResults?
        for value in roots {
            guard let root = value as? [String: Any], root["error"] == nil else { throw invalid }
            guard root["contents"] != nil else { continue }
            guard let result = searchResults(in: root, now: now, ranked: ranked),
                  selected == nil || selected == result else { throw invalid }
            selected = result
        }
        return selected
    }

    private static func fetchDirectHTML(
        url: URL,
        authHeader: String? = nil,
        httpLoader: HTTPDataLoader
    ) async -> String? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        req.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let authHeader {
            guard let header = ResearchCookies.authenticatedHeader(authHeader, for: url) else { return nil }
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        guard let (data, resp) = try? await httpLoader(req),
              let final = completeResponseURL(resp), matchesSearch(final, requested: url) else {
            return nil
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func extractInnertubeAPIKey(from html: String) -> String? {
        html.firstMatch(of: /"INNERTUBE_API_KEY"\s*:\s*"([^"]+)"/).map { String($0.1) }
    }

    private static func extractInnertubeClientVersion(from html: String) -> String? {
        html.firstMatch(of: /"INNERTUBE_CLIENT_VERSION"\s*:\s*"([^"]+)"/).map { String($0.1) }
    }

    private static func fetchInnertubeContinuation(
        apiKey: String,
        clientVersion: String,
        token: String,
        authHeader: String? = nil,
        httpLoader: HTTPDataLoader
    ) async -> Any? {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/search?key=\(apiKey)") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        if let authHeader {
            guard let header = ResearchCookies.authenticatedHeader(authHeader, for: url) else { return nil }
            req.setValue(header, forHTTPHeaderField: "Cookie")
        }
        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": "WEB",
                    "clientVersion": clientVersion,
                    "hl": "en",
                    "gl": "US",
                ]
            ],
            "continuation": token,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: body) else { return nil }
        req.httpBody = jsonData
        guard let (data, resp) = try? await httpLoader(req),
              let final = completeResponseURL(resp), let route = youtubeRoute(final),
              route.percentEncodedPath == url.path, singleQueryValue("key", in: route) == apiKey,
              let parsed = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        return parsed
    }

    private struct EnrichmentCache {
        var requestedPlayers = Set<String>()
        var details: [String: YouTubeVideoDetails] = [:]
        var requestedHandles = Set<String>()
        var handles: [String: CreatorHandle] = [:]
    }

    private static func finalizeParsedPosts(
        _ parsed: [NichePost],
        observedAt: Date,
        authHeader: String?,
        skipEnrichmentIDs: Set<String>,
        cache: inout EnrichmentCache,
        httpLoader: @escaping HTTPDataLoader
    ) async -> [NichePost] {
        guard !parsed.isEmpty else { return parsed }

        func frozen(_ post: NichePost) -> Bool {
            skipEnrichmentIDs.contains(post.postId) && !post.isInVisibleRanks
        }
        let ids = parsed.filter { !frozen($0) || $0.knownYouTubeShort != false }.map(\.postId)
            .filter { cache.requestedPlayers.insert($0).inserted }
        let fetched = await enrichVideoDetails(for: ids, observedAt: observedAt, authHeader: authHeader, httpLoader: httpLoader)
        cache.details.merge(fetched) { _, new in new }
        let afterWatchEnrichment: [NichePost] = parsed.map { post in
            guard let player = cache.details[post.postId] else { return post }
            let exceedsShortLimit = player.durationEvidence == .longForm
            // Ranking can use the player's format evidence even when publishing fresh metrics is frozen.
            let details = frozen(post) ? nil : player
            let resolvedHandle: CreatorHandle = {
                if player.owners.count > 1 { return CreatorHandle("youtube_creator") }
                guard let owner = player.handle, !owner.isPlaceholder else { return post.handle }
                if post.handle.isPlaceholder { return frozen(post) ? post.handle : owner }
                return owner == post.handle ? owner : CreatorHandle("youtube_creator")
            }()
            let resolvedCaption = post.hasObservedCaption ? post.caption : (details?.title ?? post.caption)
            let tags = resolvedCaption == post.caption ? post.hashtags
                : ContentClassifier.titleTags(resolvedCaption).union(post.hashtags).sorted()
            let postURL: String
            if exceedsShortLimit {
                postURL = "https://www.youtube.com/watch?v=\(post.postId)"
            } else if player.titleFormats(for: post).agreedValue == true {
                postURL = "https://www.youtube.com/shorts/\(post.postId)"
            } else {
                postURL = post.postUrl
            }
            return NichePost(
                rank: post.rank,
                platform: post.platform,
                postId: post.postId,
                handle: resolvedHandle,
                session: post.session,
                caption: resolvedCaption,
                postUrl: postURL,
                thumbnailUrl: post.thumbnailUrl,
                publishedAt: details?.publishedAt ?? post.publishedAt,
                hashtags: tags,
                views: details?.views ?? post.views,
                likes: details?.likes ?? post.likes,
                comments: post.comments,
                shares: post.shares,
                knownYouTubeShort: player.conflictsWithFormat(of: post) ? nil : (exceedsShortLimit ? false : post.knownYouTubeShort)
            )
        }

        func canResolve(_ post: NichePost) -> Bool {
            guard post.handle.isPlaceholder, !frozen(post) else { return false }
            return cache.details[post.postId]?.owners.isEmpty != false
        }
        let remainingPlaceholders = afterWatchEnrichment.filter(canResolve).map(\.postId)
        let missing = remainingPlaceholders.filter { cache.requestedHandles.insert($0).inserted }
        let handles = await resolveCreatorHandles(for: missing, httpLoader: httpLoader)
        cache.handles.merge(handles) { _, new in new }
        return afterWatchEnrichment.map { post in
            guard canResolve(post), let realHandle = cache.handles[post.postId] else { return post }
            return NichePost(
                rank: post.rank,
                platform: post.platform,
                postId: post.postId,
                handle: realHandle,
                session: post.session,
                caption: post.caption,
                postUrl: post.postUrl,
                thumbnailUrl: post.thumbnailUrl,
                publishedAt: post.publishedAt,
                hashtags: post.hashtags,
                views: post.views,
                likes: post.likes,
                comments: post.comments,
                shares: post.shares,
                knownYouTubeShort: post.knownYouTubeShort
            )
        }
    }

    /// Fetches exact views, likes, publish timestamp, and canonical `@handle` from YouTube watch pages in parallel.
    static func enrichVideoDetails(
        for videoIds: [String],
        observedAt: Date,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [String: YouTubeVideoDetails] {
        await concurrentCompactMapValues(videoIds, maxConcurrency: 8) { videoId in
            await fetchVideoDetails(videoId: videoId, observedAt: observedAt, authHeader: authHeader, httpLoader: httpLoader)
        }
    }

    private static func fetchVideoDetails(
        videoId: String,
        observedAt: Date,
        authHeader: String?,
        httpLoader: HTTPDataLoader
    ) async -> YouTubeVideoDetails? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/watch"
        components.queryItems = [URLQueryItem(name: "v", value: videoId)]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if let authHeader {
            guard let header = ResearchCookies.authenticatedHeader(authHeader, for: url) else { return nil }
            request.setValue(header, forHTTPHeaderField: "Cookie")
        }
        guard let (data, response) = try? await httpLoader(request),
              let final = completeResponseURL(response), identifiesVideo(final, id: videoId),
              let html = String(data: data, encoding: .utf8) else { return nil }
        let details = parseWatchPageDetails(html: html, expectedVideoID: videoId, observedAt: observedAt)
        return details.hasAnyValue ? details : nil
    }

    /// Pure parser for exact YouTube watch-page HTML stats (works for both Long-Form and Shorts).
    static func parseWatchPageDetails(html: String, expectedVideoID: String? = nil, observedAt: Date? = nil) -> YouTubeVideoDetails {
        // Legacy responses can prefix a JSON object with real HTML metadata. Text inside the
        // JSON object belongs to the player and must never enter the HTML or script scanner.
        let standalone = standaloneWatchResponse(in: html)
        let document = standalone?.metadata ?? html
        let standaloneHead = standalone.map { WatchHead($0.metadata) }
        let players = standalone.map { [$0.player] } ?? scriptObjects(from: html, assignment: "ytInitialPlayerResponse")
            .compactMap { $0 as? [String: Any] }

        var titles = Set<String>(), views = Set<Int>(), likes = Set<Int>(), durations = Set<Int>()
        var publications = Set<Date>(), uploads = Set<Date>(), handles = Set<CreatorHandle>()
        func eligibleDate(_ value: Any?) -> Date? {
            guard let raw = value as? String, let date = parseISODate(raw) else { return nil }
            guard let observedAt else { return date }
            guard let second = ObservationTime.unixSeconds(observedAt.timeIntervalSince1970),
                  CatalogClient.publicationTimestamp(date, observedAt: second) != nil else { return nil }
            return date
        }
        var sawForeignPlayer = false
        var matchedID: String?
        for player in expectedVideoID == nil ? players.prefix(1) : players[...] {
            let video = player["videoDetails"] as? [String: Any]
            let ids = [player["videoId"], video?["videoId"]].compactMap { $0 }
            if let expectedVideoID {
                if ids.contains(where: { $0 as? String != expectedVideoID }) {
                    sawForeignPlayer = true
                    continue
                }
                if ids.isEmpty {
                    guard standaloneHead?.identity.allows(expectedVideoID, requireMatch: false) == true else { continue }
                }
            }

            let id = (video?["videoId"] ?? player["videoId"]) as? String
            if let id { matchedID = id }
            let microformat = (player["microformat"] as? [String: Any])?["playerMicroformatRenderer"] as? [String: Any]
            if id != nil || expectedVideoID == nil {
                if let title = (video?["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !title.isEmpty { titles.insert(title.precomposedStringWithCanonicalMapping) }
                for raw in [video?["lengthSeconds"], microformat?["lengthSeconds"]] {
                    if let seconds = nonnegativeInteger(raw), seconds > 0 { durations.insert(seconds) }
                }
            }
            let rawViews = video == nil ? standalone?.player["viewCount"] : video?["viewCount"]
            if let count = nonnegativeInteger(rawViews) { views.insert(count) }
            if id != nil || (standalone != nil && video != nil) {
                if let count = nonnegativeInteger(video?["likeCount"] ?? standalone?.player["likeCount"]) { likes.insert(count) }
                if let date = eligibleDate(microformat?["publishDate"]) { publications.insert(date) }
                if let date = eligibleDate(microformat?["uploadDate"]) { uploads.insert(date) }
                if let raw = microformat?["ownerProfileUrl"] as? String,
                   let name = ChannelDestination(raw)?.handle {
                    let owner = CreatorHandle(name)
                    if !owner.isPlaceholder { handles.insert(owner) }
                }
            }
        }

        let actionID = likes.isEmpty && standalone == nil ? matchedID : nil
        if (matchedID != nil || !sawForeignPlayer) && (titles.isEmpty || actionID != nil) {
            let fallback = watchFallbacks(document: document, head: standaloneHead ?? WatchHead(document),
                                          expectedID: expectedVideoID, needsDocumentID: sawForeignPlayer, actionID: actionID)
            if titles.isEmpty { titles = fallback.titles }
            if let count = fallback.likes { likes.insert(count) }
        }
        if expectedVideoID == nil && standalone == nil && players.first?["videoDetails"] == nil {
            let counts = html.matches(of: /"viewCount"\s*:\s*"(\d+)"/)
            if counts.count == 1, let count = Int(counts[0].1) { views.insert(count) }
        }
        if expectedVideoID == nil && players.isEmpty && !html.localizedCaseInsensitiveContains("<script") && !html.contains("\"videoId\"") {
            if let match = html.firstMatch(of: /"likeCount"\s*:\s*"?(\d+)"?/), let count = Int(match.1) {
                likes.insert(count)
            } else { likes.formUnion(accessibleLikes(in: html)) }
            for match in html.matches(of: /"(publishDate|uploadDate)"\s*:\s*"([^"]+)"/) {
                guard let date = eligibleDate(String(match.2)) else { continue }
                if match.1 == "publishDate" { publications.insert(date) } else { uploads.insert(date) }
            }
            if let match = html.firstMatch(of: /"ownerProfileUrl"\s*:\s*"https?:\/\/(?:www\.)?youtube\.com\/@([A-Za-z0-9._-]{2,50})"/) {
                let handle = CreatorHandle(String(match.1))
                if !handle.isPlaceholder { handles.insert(handle) }
            }
        }
        return YouTubeVideoDetails(titles: titles, views: views.agreedValue, likes: likes.agreedValue,
                                   publishedAt: (publications.isEmpty ? uploads : publications).agreedValue,
                                   owners: handles, durations: durations)
    }

    private static func standaloneWatchResponse(in html: String) -> (player: [String: Any], metadata: String)? {
        var payload = html.trimmingCharacters(in: .whitespacesAndNewlines)[...]
        var metadata = ""
        if let head = payload.prefixMatch(of: /(?is)(?:<meta\s+(?:[^>'"]|"[^"]*"|'[^']*')*>\s*)+/) {
            metadata = String(payload[head.range])
            payload = payload[head.range.upperBound...]
        }
        if let wrapped = payload.wholeMatch(of: /(?is)<script\s*>\s*(\{.*?)<\/script\s*>/) { payload = wrapped.1 }
        guard payload.first == "{",
              let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { return nil }
        return (object, metadata)
    }

    // Missing identity permits a legacy fallback. Invalid or conflicting identity never does.
    private enum WatchIdentity: Equatable {
        case missing, video(String), disputed

        mutating func include(_ other: Self) {
            if other == .missing || self == other { return }
            self = self == .missing ? other : .disputed
        }

        func allows(_ id: String, requireMatch: Bool) -> Bool {
            self == .video(id) || (self == .missing && !requireMatch)
        }

        static func identified(by id: String?) -> Self {
            guard let id, !id.isEmpty else { return .disputed }
            return .video(id)
        }

        static func endpoint(_ raw: Any?) -> Self {
            guard let raw else { return .missing }
            guard let endpoint = raw as? [String: Any] else { return .disputed }
            var identity = Self.missing
            for key in ["watchEndpoint", "reelWatchEndpoint"] where endpoint[key] != nil {
                let watch = endpoint[key] as? [String: Any]
                identity.include(.identified(by: watch?["videoId"] as? String))
            }
            let metadata = endpoint["commandMetadata"] as? [String: Any]
            let web = metadata?["webCommandMetadata"] as? [String: Any]
            if let raw = web?["url"] {
                identity.include(.identified(by: (raw as? String).flatMap(videoDestination)?.id))
            }
            return identity == .missing ? .disputed : identity
        }
    }

    private struct ActionLikes {
        var counts = Set<Int>()
        var labels = Set<Int>()
        var value: Int? { (counts.isEmpty ? labels : counts).agreedValue }

        mutating func includePrimaryRows(in data: [String: Any]) {
            let contents = data["contents"] as? [String: Any]
            let watch = contents?["twoColumnWatchNextResults"] as? [String: Any]
            let results = (watch?["results"] as? [String: Any])?["results"] as? [String: Any]
            for case let row as [String: Any] in results?["contents"] as? [Any] ?? [] {
                let primary = row["videoPrimaryInfoRenderer"] as? [String: Any]
                if let actions = primary?["videoActions"] as? [String: Any] { collect(actions) }
            }
        }

        private mutating func collect(_ value: Any) {
            if let object = value as? [String: Any] {
                if let count = nonnegativeInteger(object["likeCount"]) { counts.insert(count) }
                for child in object.values { collect(child) }
            } else if let items = value as? [Any] {
                for item in items { collect(item) }
            } else if let text = value as? String {
                labels.formUnion(accessibleLikes(in: text))
            }
        }
    }

    private static func accessibleLikes(in text: String) -> Set<Int> {
        Set(text.matches(of: /(?i)\blike this video along with ([0-9,]+) other\b/).compactMap {
            AnalyticsCore.parseCompactCount(String($0.1), includingZero: true)
        })
    }

    private struct WatchHead {
        var identity = WatchIdentity.missing
        var metadata = Set<String>()
        var titles = Set<String>()
        var preferredTitles: Set<String> { metadata.isEmpty ? titles : metadata }

        init(_ html: String) {
            CatalogHTML.visitPageElements(in: html) { element in
                switch element {
                case let .tag("link", text, true):
                    let fields = CatalogHTML.attributes(in: text)
                    if fields["rel"]?.lowercased().split(whereSeparator: \.isWhitespace).contains("canonical") == true {
                        identity.include(.identified(by: fields["href"].flatMap(videoDestination)?.id))
                    }
                case let .tag("meta", text, true):
                    let fields = CatalogHTML.attributes(in: text)
                    if fields["property"]?.lowercased() == "og:url" {
                        identity.include(.identified(by: fields["content"].flatMap(videoDestination)?.id))
                    }
                    if fields["name"]?.lowercased() == "title", let content = fields["content"] {
                        let title = CatalogHTML.decodeHTMLEntities(content).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !title.isEmpty { metadata.insert(title.precomposedStringWithCanonicalMapping) }
                    }
                case let .title(body):
                    var title = CatalogHTML.decodeHTMLEntities(String(body)).trimmingCharacters(in: .whitespacesAndNewlines)
                    let suffix = " - YouTube"
                    if title.hasSuffix(suffix) {
                        title.removeLast(suffix.count)
                        title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    if !title.isEmpty && title.lowercased() != "youtube" {
                        titles.insert(title.precomposedStringWithCanonicalMapping)
                    }
                default: break
                }
                return false
            }
        }
    }

    private static func watchFallbacks(
        document: String, head: WatchHead, expectedID: String?, needsDocumentID: Bool, actionID: String?
    ) -> (titles: Set<String>, likes: Int?) {
        guard actionID != nil || !head.preferredTitles.isEmpty else { return ([], nil) }
        var endpoints = WatchIdentity.missing
        var matched = ActionLikes(), legacy = ActionLikes()
        for case let data as [String: Any] in scriptObjects(from: document, assignment: "ytInitialData") {
            let identity = WatchIdentity.endpoint(data["currentVideoEndpoint"])
            endpoints.include(identity)
            guard let actionID else { continue }
            if identity == .video(actionID) { matched.includePrimaryRows(in: data) }
            else if identity == .missing { legacy.includePrimaryRows(in: data) }
        }
        var documentID = head.identity
        documentID.include(endpoints)
        let compatible = expectedID.map { documentID.allows($0, requireMatch: needsDocumentID) } ?? true
        let likes = endpoints == .missing && compatible ? legacy.value : matched.value
        return (compatible ? head.preferredTitles : [], likes)
    }

    private static func nonnegativeInteger(_ raw: Any?) -> Int? {
        if let number = raw as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
        let value = (raw as? String).flatMap(Int.init) ?? raw as? Int
        return value.flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func parseISODate(_ raw: String) -> Date? {
        // A day denotes UTC midnight. Never reinterpret a malformed timestamp as its day prefix.
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let day = text.prefixMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/),
              let year = Int(day.1), year > 0, let month = Int(day.2), let number = Int(day.3) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let components = DateComponents(year: year, month: month, day: number)
        guard components.isValidDate(in: calendar), let midnight = calendar.date(from: components) else { return nil }
        let rest = text[day.range.upperBound...]
        if rest.isEmpty { return midnight }
        let clockAndZone = #/
            [Tt] ([01][0-9]|2[0-3]) : ([0-5][0-9]) : ([0-5][0-9](?:\.[0-9]+)?)
            (?: [Zz] | ([+-]) ([01][0-9]|2[0-3]) :? ([0-5][0-9]) )
            /#
        guard let time = rest.wholeMatch(of: clockAndZone),
              let hours = Int(time.1), let minutes = Int(time.2), let seconds = Double(time.3) else { return nil }
        var offset = 0
        if let sign = time.4 {
            guard let h = time.5.flatMap({ Int($0) }), let m = time.6.flatMap({ Int($0) }) else { return nil }
            offset = (sign == "-" ? -1 : 1) * (h * 60 + m)
        }
        return midnight.addingTimeInterval(Double((hours * 60 + minutes - offset) * 60) + seconds)
    }

    /// Resolves real YouTube channel handles for Shorts/videos whose search shelf omitted the author.
    /// Uses YouTube's public oEmbed endpoint in parallel batches (no API key or browser needed).
    static func resolveCreatorHandles(
        for videoIds: [String],
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [String: CreatorHandle] {
        await concurrentCompactMapValues(videoIds, maxConcurrency: 8) { videoId in
            guard let handle = await fetchOEmbedHandle(videoId: videoId, httpLoader: httpLoader),
                  !handle.isPlaceholder else {
                return nil
            }
            return handle
        }
    }

    private static func fetchOEmbedHandle(
        videoId: String,
        httpLoader: HTTPDataLoader
    ) async -> CreatorHandle? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/oembed"
        components.queryItems = [
            URLQueryItem(name: "url", value: "https://www.youtube.com/watch?v=\(videoId)"),
            URLQueryItem(name: "format", value: "json"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 6
        guard let (data, response) = try? await httpLoader(request),
              let final = completeResponseURL(response), let route = youtubeRoute(final), route.percentEncodedPath == "/oembed",
              let target = singleQueryValue("url", in: route).flatMap(URL.init(string:)), identifiesVideo(target, id: videoId),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = json["author_url"] as? String, !raw.hasPrefix("/"), ChannelDestination(raw)?.handle != nil,
              let segment = URL(string: raw)?.lastPathComponent,
              let match = segment.wholeMatch(of: /@([A-Za-z0-9._-]{2,50})/) else { return nil }
        let handle = CreatorHandle(String(match.1))
        return handle.isPlaceholder ? nil : handle
    }

    /// Fetches follower/subscriber counts for a batch of creator handles on YouTube or TikTok.
    static func fetchCreatorFollowers(
        platform: Platform,
        handles: [CreatorHandle],
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [CreatorHandle: Int] {
        return await concurrentCompactMapValues(handles, maxConcurrency: 6) { handle in
            guard handle.canFetchFollowerCount, let profile = platform.profileURL(handle: handle) else { return nil }
            var request = URLRequest(url: profile)
            request.timeoutInterval = 7
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            if platform == .youtube {
                request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            } else if let authHeader {
                guard let cookie = ResearchCookies.authenticatedHeader(authHeader, for: profile) else { return nil }
                request.setValue(cookie, forHTTPHeaderField: "Cookie")
            }
            do {
                let (data, response) = try await httpLoader(request)
                if let final = completeResponseURL(response), matchesProfile(final, platform: platform, handle: handle),
                   let html = String(data: data, encoding: .utf8) {
                    if platform == .youtube { return subscriberCount(in: html, handle: handle) }
                    if let count = FirecrawlLocalScraper.profileFollowerCount(html: html, markdown: "", handle: handle) { return count }
                }
            } catch is CancellationError { return nil }
            catch let error as URLError where error.code == .cancelled { return nil }
            catch { /* Recover a TikTok profile through the configured scraper. */ }
            guard platform == .tiktok, !Task.isCancelled,
                  let page = try? await FirecrawlLocalScraper.scrapePage(url: profile.absoluteString, localBaseURL: localBaseURL,
                      authHeader: authHeader, httpLoader: httpLoader),
                  page.reportedURLs.allSatisfy({ matchesProfile($0, platform: platform, handle: handle) }) else { return nil }
            return FirecrawlLocalScraper.profileFollowerCount(html: page.html, markdown: page.markdown, handle: handle)
        }
    }

    private static func completeResponseURL(_ response: URLResponse) -> URL? {
        guard let http = response as? HTTPURLResponse, [200, 203].contains(http.statusCode),
              http.value(forHTTPHeaderField: "Content-Range") == nil else { return nil }
        return http.url
    }

    private static func youtubeRoute(_ url: URL) -> URLComponents? {
        guard let route = URLComponents(url: url, resolvingAgainstBaseURL: false),
              route.scheme?.lowercased() == "https", route.user == nil, route.password == nil,
              route.port == nil || route.port == 443, let host = route.host?.lowercased(),
              ["www.youtube.com", "youtube.com", "m.youtube.com"].contains(host) else { return nil }
        return route
    }

    private static func singleQueryValue(_ name: String, in route: URLComponents) -> String? {
        let fields = route.queryItems?.filter { $0.name == name }
        return fields?.count == 1 ? fields?.first?.value : nil
    }

    static func identifiesVideo(_ url: URL, id: String) -> Bool {
        guard let route = youtubeRoute(url) else { return false }
        if route.percentEncodedPath == "/watch" { return singleQueryValue("v", in: route) == id }
        guard let short = route.percentEncodedPath.wholeMatch(of: /\/shorts\/([A-Za-z0-9_-]+)\/?/) else { return false }
        return short.1 == id
    }

    private static func matchesProfile(_ url: URL?, platform: Platform, handle: CreatorHandle) -> Bool {
        guard let url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.scheme?.lowercased() == "https", parts.user == nil, parts.password == nil,
              parts.port == nil || parts.port == 443, let host = parts.host?.lowercased() else { return false }
        let domain = platform == .tiktok ? "tiktok.com" : "youtube.com"
        guard [domain, "www." + domain, "m." + domain].contains(host),
              let path = parts.percentEncodedPath.removingPercentEncoding?.lowercased() else { return false }
        let expected = "/@" + handle.canonical
        return path == expected || path == expected + "/"
    }

    private static func subscriberCount(in html: String, handle: CreatorHandle) -> Int? {
        typealias Object = [String: Any]
        let document = html.trimmingCharacters(in: .whitespacesAndNewlines)
        let roots: [Any]
        if document.hasPrefix("{") {
            guard let root = (try? JSONSerialization.jsonObject(with: Data(document.utf8))) as? Object else { return nil }
            if root.keys.count == 1, let label = rendererText(root["subscriberCountText"]) {
                return Library.parseCompactFollowerCount(label, for: .youtube)
            }
            roots = [root]
        } else {
            roots = scriptObjects(from: document, assignment: "ytInitialData", includeMalformed: true)
        }
        if roots.isEmpty {
            let label = (CatalogHTML.preformattedDocument(in: document) ?? document).lowercased()
            guard label.hasSuffix(" subscribers") || label.hasSuffix(" subscriber") else { return nil }
            return Library.parseCompactFollowerCount(label, for: .youtube)
        }
        var counts = Set<Int>()
        for value in roots {
            guard let root = value as? Object, root["error"] == nil else { return nil }
            let metadata = (root["metadata"] as? Object)?["channelMetadataRenderer"] as? Object
            if let raw = metadata?["vanityChannelUrl"] {
                guard let link = raw as? String else { return nil }
                let base = link.hasPrefix("/@") ? Platform.youtube.profileURL(handle: handle) : nil
                guard matchesProfile(URL(string: link, relativeTo: base), platform: .youtube, handle: handle) else { return nil }
            }
            guard let header = root["header"] as? Object else { continue }
            if let classic = header["c4TabbedHeaderRenderer"] as? Object {
                if let raw = classic["channelHandleText"] {
                    guard let label = rendererText(raw), label.trimmingPrefix("@").lowercased() == handle.canonical else { return nil }
                }
                if let raw = classic["subscriberCountText"] {
                    guard let label = rendererText(raw), let count = Library.parseCompactFollowerCount(label, for: .youtube) else { return nil }
                    counts.insert(count)
                }
            }
            let content = (header["pageHeaderRenderer"] as? Object)?["content"] as? Object
            let model = content?["pageHeaderViewModel"] as? Object
            let metadataView = (model?["metadata"] as? Object)?["contentMetadataViewModel"] as? Object
            for row in metadataView?["metadataRows"] as? [Object] ?? [] {
                for part in row["metadataParts"] as? [Object] ?? [] {
                    guard let text = (part["text"] as? Object)?["content"] as? String else { continue }
                    let label = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if label.hasPrefix("@"), label.dropFirst() != handle.canonical { return nil }
                    if label.hasSuffix(" subscribers") || label.hasSuffix(" subscriber") {
                        guard let count = Library.parseCompactFollowerCount(label, for: .youtube) else { return nil }
                        counts.insert(count)
                    }
                }
            }
        }
        return counts.agreedValue
    }

    private enum ChannelDestination: Equatable {
        case profile(String)
        case channelID(String)

        init?(_ raw: String) {
            guard let url = URLComponents(string: raw), url.user == nil, url.password == nil else { return nil }
            if raw.hasPrefix("/"), !raw.hasPrefix("//") {
                guard url.scheme == nil, url.host == nil else { return nil }
            } else {
                guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                      let host = url.host?.lowercased(), ["youtube.com", "www.youtube.com", "m.youtube.com"].contains(host),
                      url.port == nil || url.port == (scheme == "https" ? 443 : 80) else { return nil }
            }
            let path = url.percentEncodedPath
            if let match = path.wholeMatch(of: /\/@([^\/]+)\/?/),
               let name = String(match.1).removingPercentEncoding, name.wholeMatch(of: /[A-Za-z0-9._-]+/) != nil {
                self = .profile(name.lowercased())
            } else if let match = path.wholeMatch(of: /\/channel\/([A-Za-z0-9_-]+)\/?/) {
                self = .channelID(String(match.1))
            } else { return nil }
        }

        var handle: String? {
            if case let .profile(name) = self { return name }
            return nil
        }
    }

    private static func channelUser(_ card: Any) throws -> ScrapedNicheUser {
        let invalid = FirecrawlError.invalidResponse("Could not identify a YouTube channel result.")
        guard let fields = card as? [String: Any] else { throw invalid }
        let navigation = fields["navigationEndpoint"] as? [String: Any]
        let browse = navigation?["browseEndpoint"] as? [String: Any]
        let metadata = navigation?["commandMetadata"] as? [String: Any]
        let web = metadata?["webCommandMetadata"] as? [String: Any]
        var handles = Set<String>()
        var ids = Set([fields["channelId"] as? String, browse?["browseId"] as? String].compactMap { $0 })
        for case let raw? in [browse?["canonicalBaseUrl"], web?["url"]] {
            guard let link = raw as? String, let destination = ChannelDestination(link) else { throw invalid }
            switch destination {
            case .profile(let handle): handles.insert(handle)
            case .channelID(let id): ids.insert(id)
            }
        }
        let subscriberLabel = rendererText(fields["subscriberCountText"])
        for case let label? in [rendererText(fields["handleText"]), subscriberLabel] where label.hasPrefix("@") {
            guard let handle = validatedHandle(label) else { throw invalid }
            handles.insert(handle)
        }
        guard ids.count <= 1, let handle = handles.agreedValue else { throw invalid }
        let subscribers = subscriberLabel.flatMap { Library.parseCompactFollowerCount($0, for: .youtube) == nil ? nil : $0 }
            ?? rendererText(fields["videoCountText"]).flatMap { label in
                label.lowercased().contains("subscriber") && Library.parseCompactFollowerCount(label, for: .youtube) != nil ? label : nil
            }
        return ScrapedNicheUser(handle: handle, displayName: rendererText(fields["title"]),
                                followers: subscribers, bio: rendererText(fields["descriptionSnippet"]))
    }

    private static func renderedChannelHandles(in html: String, limit: Int) throws -> [String]? {
        var handles: [String] = []
        var cardTag: String?
        var cardHandles = Set<String>()
        var channelIDs = Set<String>()
        var invalid = false
        CatalogHTML.visitPageElements(in: html) { element in
            guard case let .tag(name, attributes, _) = element else { return false }
            if name == "ytd-channel-renderer" || name == "ytm-channel-renderer" {
                guard cardTag == nil else { invalid = true; return true }
                cardTag = name
                cardHandles.removeAll()
                channelIDs.removeAll()
            } else if let tag = cardTag {
                if name == "/" + tag {
                    guard let handle = cardHandles.agreedValue, channelIDs.count <= 1 else { invalid = true; return true }
                    if !handles.contains(handle) { handles.append(handle) }
                    cardTag = nil
                } else if name == "a", let link = CatalogHTML.attributes(in: attributes)["href"],
                          let destination = ChannelDestination(CatalogHTML.decodeHTMLEntities(link)) {
                    switch destination {
                    case .profile(let handle): cardHandles.insert(handle)
                    case .channelID(let id): channelIDs.insert(id)
                    }
                }
            }
            return handles.count == limit
        }
        guard !invalid, cardTag == nil else { throw FirecrawlError.invalidResponse("Incomplete rendered YouTube channel card.") }
        return handles.isEmpty ? nil : handles
    }

    private static func parseChannels(from page: FirecrawlLocalScraper.PageResult, limit: Int) throws -> [ScrapedNicheUser] {
        if let rows = try primarySearchMetadata(from: page, renderer: "channelRenderer", kind: .channels, project: { cards in
            var users: [ScrapedNicheUser] = []
            var seen = Set<String>()
            for card in cards {
                let user = try channelUser(card)
                if seen.insert(user.handle).inserted { users.append(user) }
                if users.count == limit { break }
            }
            return users
        }) { return rows }

        let handles: [String]
        if let cards = try renderedChannelHandles(in: page.html, limit: limit) {
            handles = cards
        } else {
            let markdownLinks = page.markdown.components(separatedBy: .newlines).flatMap { markdownDestinations($0).map(\.url) }
            handles = (markdownLinks + page.links).compactMap { ChannelDestination($0)?.handle }.uniqued { $0 }
        }
        if handles.isEmpty {
            guard page.hasStandaloneNotice(for: .channels, rejecting: { ChannelDestination($0) != nil }) else {
                throw FirecrawlError.invalidResponse("Could not verify YouTube search channels.")
            }
            return []
        }
        guard !page.hasStandaloneNotice(for: .channels, rejecting: { _ in false }) else {
            throw FirecrawlError.invalidResponse("The empty channel result conflicts with a profile link.")
        }
        return handles.prefix(limit).map { ScrapedNicheUser(handle: $0, displayName: nil, followers: nil, bio: nil) }
    }

    private struct RenderedVideoLink {
        let id: String
        var short: Bool
        let title: String
        var cardTitle: String?
        let label: String
        var text = ""
        var owner: String?
        var cardText = ""
        var cardLabels: [String]?

        func labelMetadata(for title: String) -> String? {
            let prefix = title + " by "
            guard !title.isEmpty, label.hasPrefix(prefix) else { return nil }
            return String(label.dropFirst(prefix.count))
        }

        var explicitTitle: String {
            if !title.isEmpty { return title }
            let visible = CatalogHTML.decodeHTMLEntities(text).trimmingCharacters(in: .whitespacesAndNewlines)
            return visible
        }

        var anchorTitle: String {
            if let cardTitle { return cardTitle }
            if !explicitTitle.isEmpty { return explicitTitle }
            return label.components(separatedBy: " by ").first ?? label
        }
    }

    private struct RenderedCard {
        let name: String
        var links: [Int] = []
        var owners = Set<String>()
        var text = ""
    }

    private static func renderedVideoLinks(in html: String) -> [RenderedVideoLink] {
        let cardNames: Set<String> = ["article", "li", "ytd-video-renderer", "ytd-grid-video-renderer",
            "ytd-rich-item-renderer", "ytd-reel-item-renderer", "yt-lockup-view-model", "ytm-shorts-lockup-view-model"]
        var cards: [RenderedCard] = []
        var links: [RenderedVideoLink] = []
        var redundant = Set<Int>()
        enum Anchor { case outside, other, video(Int) }
        var anchor = Anchor.outside
        CatalogHTML.visitPageElements(in: html) { element in
            switch element {
            case let .text(text):
                switch anchor {
                case .outside:
                    if !cards.isEmpty { cards[cards.count - 1].text += " " + text }
                case .video(let index): links[index].text += text
                case .other: break
                }
            case let .tag(name, attributesText, _):
                if cardNames.contains(name) {
                    cards.append(RenderedCard(name: name))
                } else if name.hasPrefix("/"), cards.last?.name == String(name.dropFirst()), let card = cards.popLast() {
                    // A shelf can contain several videos. Only a single-video card owns its siblings' metadata.
                    if let index = card.links.first, card.links.allSatisfy({ links[$0].id == links[index].id }) {
                        let owner = card.owners.agreedValue
                        let anchors = card.links.map { links[$0] }
                        func preferred(_ values: [String]) -> String? {
                            values.lazy.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping }
                                .filter { !$0.isEmpty }.min()
                        }
                        let explicit = preferred(anchors.map(\.title)) ?? preferred(anchors.map { CatalogHTML.decodeHTMLEntities($0.text) })
                        let title = explicit ?? preferred(anchors.map(\.anchorTitle)) ?? ""
                        let hasShortsDestination = anchors.contains(where: \.short)
                        let labels = explicit.map { title in anchors.compactMap { $0.labelMetadata(for: title) } } ?? []
                        links[index].short = hasShortsDestination
                        links[index].owner = owner
                        links[index].cardText = card.text
                        links[index].cardLabels = labels
                        links[index].cardTitle = title
                        redundant.formUnion(card.links.dropFirst())
                    }
                } else if name == "/a" {
                    anchor = .outside
                } else if name == "a" {
                    anchor = .other
                    let fields = CatalogHTML.attributes(in: attributesText)
                    guard let href = fields["href"] else { return false }
                    if let video = videoDestination(href), video.id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil {
                        let index = links.count
                        links.append(RenderedVideoLink(id: video.id, short: video.short,
                            title: CatalogHTML.decodeHTMLEntities(fields["title"] ?? ""), label: CatalogHTML.decodeHTMLEntities(fields["aria-label"] ?? "")))
                        anchor = .video(index)
                        if !cards.isEmpty { cards[cards.count - 1].links.append(index) }
                    } else if !cards.isEmpty, let owner = ChannelDestination(href)?.handle {
                        cards[cards.count - 1].owners.insert(owner)
                    }
                }
            default: break
            }
            return false
        }
        return links.indices.compactMap { redundant.contains($0) ? nil : links[$0] }
    }

    private static func searchPost(
        rank: Int, videoId: String, handle: String, title: String, knownShort: Bool?,
        views: Int?, publishedAt: Date?, thumbnailUrl: String? = nil
    ) -> NichePost {
        let owner = validatedHandle(handle) ?? (knownShort == true ? "youtube_shorts" : "youtube_creator")
        let tags = ContentClassifier.titleTags(title).sorted()
        let short = knownShort ?? (tags.contains("shorts") || tags.contains("short"))
        let url = short ? "https://www.youtube.com/shorts/\(videoId)" : "https://www.youtube.com/watch?v=\(videoId)"
        return NichePost(rank: rank, platform: .youtube, postId: videoId, handle: CreatorHandle(owner),
                         session: .anonymous, caption: title, postUrl: url,
                         thumbnailUrl: thumbnailUrl ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg",
                         publishedAt: publishedAt, hashtags: tags, views: views, likes: nil, comments: nil,
                         shares: nil, knownYouTubeShort: knownShort)
    }

    static func parseVideos(from page: FirecrawlLocalScraper.PageResult, now: Date = Date()) -> [NichePost] {
        do {
            return discoveries(from: page, initial: try initialSearch(page, now: now, ranked: false), now: now)
        } catch {
            return []
        }
    }

    private static func discoveries(from page: FirecrawlLocalScraper.PageResult, initial: SearchResults?, now: Date) -> [NichePost] {
        var posts: [NichePost] = []
        var seen = initial?.videos.rejectedIDs ?? []
        var candidates = initial?.videos.posts ?? []

        // Finish a source before consulting a weaker one. Disputed IDs stay reserved.
        func finishSource() {
            let groups = Dictionary(grouping: candidates, by: \.postId)
            for post in candidates where seen.insert(post.postId).inserted {
                if let evidence = groups[post.postId], let merged = mergedCard(evidence) {
                    posts.append(merged.withRank(posts.count + 1))
                }
            }
            candidates = []
        }

        func appendPost(videoId: String, handle: String, title: String, isShort: Bool,
                        views: Int? = nil, publishedAt: Date? = nil) {
            guard validVideoID(videoId), !seen.contains(videoId) else { return }
            candidates.append(searchPost(rank: candidates.count + 1, videoId: videoId, handle: handle, title: title,
                                         knownShort: isShort ? true : nil, views: views, publishedAt: publishedAt))
        }

        finishSource()

        for link in renderedVideoLinks(in: page.html) where !seen.contains(link.id) {
            let labels = link.cardLabels ?? [link.labelMetadata(for: link.explicitTitle)].compactMap { $0 }
            let views = viewCount(link.cardText) ?? Set(labels.compactMap { viewCount($0) }).agreedValue
            let date = parseRelativeDate(link.cardText, now: now)
                ?? Set(labels.compactMap { parseRelativeDate($0, now: now) }).agreedValue
            guard !link.anchorTitle.isEmpty || link.owner != nil || views != nil else { continue }
            appendPost(videoId: link.id, handle: link.owner ?? "",
                       title: link.anchorTitle, isShort: link.short, views: views, publishedAt: date)
        }

        finishSource()
        // Markdown fallback if ytInitialData and DOM extraction missed a video.
        let lines = page.markdown.components(separatedBy: .newlines)
        let links = lines.map(markdownDestinations)
        for (index, row) in links.enumerated() {
            let videos = row.compactMap { link in videoDestination(link.url).map { (link, $0) } }
            guard videos.contains(where: { !seen.contains($0.1.id) }) else { continue }
            let single = Set(videos.map { $0.1.id }).count == 1
            let end = lines.indices.dropFirst(index + 1).prefix(4).prefix {
                !lines[$0].isEmpty && !links[$0].contains { videoDestination($0.url) != nil }
            }.last ?? index
            // The title can itself mention counts or dates. Only read metadata after the video destination.
            let suffix = videos.last.map { String(lines[index][$0.0.end...]) } ?? ""
            let context = single ? ([suffix] + lines[index...end].dropFirst()).map(markdownMetadata).joined(separator: " ") : ""
            let owner = single ? Set(links[index...end].joined().compactMap { ChannelDestination($0.url)?.handle }).agreedValue : nil
            let views = viewCount(context)
            let publishedAt = parseRelativeDate(context, now: now)
            for (link, video) in videos {
                appendPost(videoId: video.id, handle: owner ?? "", title: String((link.label ?? "").prefix(160)),
                           isShort: video.short, views: views, publishedAt: publishedAt)
            }
        }
        finishSource()
        for link in page.links {
            if let video = videoDestination(link) {
                appendPost(videoId: video.id, handle: "", title: "", isShort: video.short)
            }
        }
        finishSource()
        return posts
    }

    private struct DecodedVideos: Equatable {
        var posts: [NichePost] = []
        var rejectedIDs: Set<String> = []
        var identifiedAll = true

        mutating func reject(_ id: String) {
            identifiedAll = false
            if validVideoID(id) { rejectedIDs.insert(id) }
        }
    }

    private struct SearchResults: Equatable {
        var videos = DecodedVideos()
        // A missing token is evidence too. It prevents agreement with a usable sibling.
        var successors = Set<String?>()
        var hasContinuation: Bool { !successors.isEmpty }
        var nextToken: String? { successors.agreedValue ?? nil }
        var receivedContinuation = false
        var primaryEmpty = false
        var unrecognized = false
        var skippedNonVideo = false
        var targets: Set<String> = ["search-feed"]
        var confirmsEmpty: Bool {
            videos.posts.isEmpty && videos.identifiedAll && !unrecognized && !hasContinuation && (primaryEmpty || skippedNonVideo)
        }
    }

    /// Follow primary result containers in display order. Shelves can supply ranked
    /// videos, but their own continuations paginate only that shelf.
    private static func searchResults(in root: Any, now: Date, ranked: Bool, targets: Set<String> = ["search-feed"]) -> SearchResults? {
        var page = SearchResults(targets: targets)
        var items: [[String: Any]] = []
        var failed = false
        let videoTypes = ["videoRenderer", "videoWithContextRenderer", "reelItemRenderer", "shortsLockupViewModel", "lockupViewModel"]
        func containsVideo(_ value: Any) -> Bool {
            if let rows = value as? [Any] { return rows.contains(where: containsVideo) }
            guard let object = value as? [String: Any] else { return false }
            return object["reelWatchEndpoint"] != nil || object["watchEndpoint"] != nil
                || videoTypes.contains { object[$0] != nil } || object.values.contains(where: containsVideo)
        }
        func visit(_ value: Any, inShelf: Bool = false) {
            guard !failed else { return }
            if let rows = value as? [Any] {
                if rows.isEmpty && !inShelf { page.primaryEmpty = true }
                for row in rows { visit(row, inShelf: inShelf) }
                return
            }
            guard let object = value as? [String: Any], !object.isEmpty else {
                page.unrecognized = true
                items.append([:])
                return
            }
            if object["error"] != nil { failed = true; return }
            if let message = object["messageRenderer"] as? [String: Any],
               let label = rendererText(message["text"]),
               FirecrawlLocalScraper.PageResult.ResultKind.videos.matchesEmptyLabel(label.lowercased()) {
                if !inShelf { page.primaryEmpty = true }
                return
            }
            if let key = ["playlistRenderer", "channelRenderer", "radioRenderer", "gridPlaylistRenderer",
                          "gridChannelRenderer"].first(where: { object[$0] != nil }) {
                if object[key] is [String: Any] { page.skippedNonVideo = true }
                else { page.unrecognized = true }
                return
            }
            if let lockup = object["lockupViewModel"] as? [String: Any],
               let type = lockup["contentType"] as? String,
               ["LOCKUP_CONTENT_TYPE_PLAYLIST", "LOCKUP_CONTENT_TYPE_CHANNEL", "LOCKUP_CONTENT_TYPE_ALBUM",
                "LOCKUP_CONTENT_TYPE_PODCAST"].contains(type) {
                page.skippedNonVideo = true
                return
            }
            if videoTypes.contains(where: { object[$0] != nil }) {
                items.append(object)
                return
            }
            if let raw = object["continuationItemRenderer"] {
                guard !inShelf else { return }
                let continuation = raw as? [String: Any]
                let endpoint = continuation?["continuationEndpoint"] as? [String: Any]
                let command = endpoint?["continuationCommand"] as? [String: Any]
                let token = command?["token"] as? String
                page.successors.insert(nonblank(token))
                return
            }
            if let columns = object["twoColumnSearchResultsRenderer"] as? [String: Any] {
                if let primary = columns["primaryContents"] { visit(primary) } else { page.unrecognized = true }
                return
            }
            for key in ["appendContinuationItemsAction", "reloadContinuationItemsCommand"] {
                if let action = object[key] as? [String: Any] {
                    if let target = action["targetId"] as? String, !targets.contains(target) { return }
                    if action["error"] != nil { failed = true; return }
                    if let rows = action["continuationItems"] as? [Any] {
                        page.receivedContinuation = true
                        visit(rows)
                    } else {
                        items.append([:])
                    }
                    return
                }
            }
            for key in ["reelShelfRenderer", "shelfRenderer", "richShelfRenderer", "gridShelfViewModel", "shortsShelfViewModel"] {
                if let shelf = object[key] { visit(shelf, inShelf: true); return }
            }
            if !inShelf, let target = object["targetId"] as? String { page.targets.insert(target) }
            for key in ["contents", "onResponseReceivedCommands", "onResponseReceivedActions",
                        "singleColumnSearchResultsRenderer", "sectionListRenderer", "itemSectionRenderer",
                        "richGridRenderer", "richItemRenderer", "horizontalListRenderer", "verticalListRenderer",
                        "richSectionRenderer", "gridRenderer", "content", "items", "gridShelfItems"] {
                if let child = object[key] { visit(child, inShelf: inShelf); return }
            }
            // An unfamiliar container with video results leaves their rank uncertain.
            page.unrecognized = true
            if containsVideo(object) { items.append([:]) }
        }
        visit(root)
        guard !failed else { return nil }
        page.videos = parseVideos(fromItems: items, now: now, stopAtMissingID: ranked)
        return page
    }

    /// A watch endpoint can open either player. Its web destination disambiguates Shorts.
    private static func shortDestination(in navigation: [String: Any]?, videoID: String) -> Bool? {
        let reel = navigation?["reelWatchEndpoint"] as? [String: Any]
        let watch = navigation?["watchEndpoint"] as? [String: Any]
        for endpoint in [reel, watch] {
            if let id = endpoint?["videoId"] as? String, id != videoID { return nil }
        }
        let metadata = navigation?["commandMetadata"] as? [String: Any]
        let web = metadata?["webCommandMetadata"] as? [String: Any]
        if let raw = web?["url"] as? String {
            guard let url = URLComponents(string: raw),
                  url.scheme == nil || ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host.map({ $0.lowercased() == "youtube.com" || $0.lowercased().hasSuffix(".youtube.com") }) ?? true
            else { return nil }
            let parts = url.path.split(separator: "/")
            if parts.first == "shorts" {
                guard parts.count == 2, parts[1] == videoID else { return nil }
                return true
            }
            if url.path == "/watch" {
                guard reel == nil, singleQueryValue("v", in: url) == videoID else { return nil }
                return false
            }
            if parts.first == "embed" || parts.first == "v" || parts.first == "live" {
                guard parts.count == 2, parts[1] == videoID else { return nil }
                return reel != nil
            }
            return nil
        }
        return reel != nil
    }

    private static func exceedsShortDuration(_ renderer: [String: Any]) -> Bool {
        typealias Object = [String: Any]
        func tooLong(_ value: Any?) -> Bool {
            exceedsShortDuration((value as? Object)?["simpleText"] as? String) || exceedsShortDuration(runsText(value))
        }
        if tooLong(renderer["lengthText"]) { return true }
        for case let overlay as Object in renderer["thumbnailOverlays"] as? [Any] ?? [] {
            let status = overlay["thumbnailOverlayTimeStatusRenderer"] as? Object
            if tooLong(status?["text"]) { return true }
        }
        let image = renderer["contentImage"] as? Object
        let thumbnail = image?["thumbnailViewModel"] as? Object
        for case let overlay as Object in thumbnail?["overlays"] as? [Any] ?? [] {
            let group = overlay["thumbnailOverlayBadgeViewModel"] as? Object
            for case let item as Object in group?["thumbnailBadges"] as? [Any] ?? [] {
                let badge = item["thumbnailBadgeViewModel"] as? Object
                if exceedsShortDuration(badge?["text"] as? String) { return true }
            }
        }
        return false
    }

    private static func exceedsShortDuration(_ text: String?) -> Bool {
        guard let text else { return false }
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":", omittingEmptySubsequences: false)
        let numbers = fields.compactMap { Int($0) }
        guard (2...3).contains(fields.count), numbers.count == fields.count,
              numbers.allSatisfy({ $0 >= 0 }), numbers.dropFirst().allSatisfy({ $0 < 60 })
        else { return false }
        let minutes = numbers[numbers.count - 2]
        return (numbers.count == 3 && numbers[0] > 0) || minutes > 3 || (minutes == 3 && numbers.last != 0)
    }

    private static func viewCount(_ text: String, bare: Bool = false) -> Int? {
        if let count = AnalyticsCore.videoViewCount(in: text, acceptsBareCount: bare) { return count }
        let zero = bare ? /(?i)^\s*no views\s*$/ : /(?i)\bno views\s*(?:$|[·•|,])/
        return text.firstMatch(of: zero) == nil ? nil : 0
    }

    private static func rendererViews(_ value: Any?) -> Int? {
        let simple = (value as? [String: Any])?["simpleText"] as? String
        return simple.flatMap { viewCount($0, bare: true) } ?? runsText(value).flatMap { viewCount($0, bare: true) }
    }

    private static func accessibleShortViews(_ label: String, title: String?) -> Int? {
        var metadata = label[...]
        if let title, !title.isEmpty, label.hasPrefix(title) {
            metadata = label.dropFirst(title.count)
            guard let separator = metadata.prefixMatch(of: /(?:\s*[,·–—]\s*|\s+-\s+|\s+)/) else { return nil }
            metadata = metadata[separator.range.upperBound...]
        }
        // Without a distinct caption boundary only a standalone count is evidence.
        guard metadata.wholeMatch(of: /(?i)(?:no|[0-9][0-9.,]*\s*[kmb]?)\s+views?\s*/) != nil else { return nil }
        return viewCount(String(metadata))
    }

    private static func validVideoID(_ id: String) -> Bool {
        (6...20).contains(id.utf8.count) && id.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func videoOwners(_ value: Any?) -> Set<String> {
        typealias Object = [String: Any]
        let runs = (value as? Object)?["runs"] as? [Any] ?? []
        var handles = Set<String>()
        for case let run as Object in runs {
            let navigation = run["navigationEndpoint"] as? Object
            let browse = navigation?["browseEndpoint"] as? Object
            let metadata = navigation?["commandMetadata"] as? Object
            let web = metadata?["webCommandMetadata"] as? Object
            for case let raw as String in [browse?["canonicalBaseUrl"], web?["url"]] {
                if let handle = ChannelDestination(raw)?.handle { handles.insert(handle) }
            }
        }
        return handles
    }

    private static func nonblank(_ text: String?) -> String? {
        text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    private static func parseVideos(
        fromItems items: [[String: Any]], now: Date, stopAtMissingID: Bool = false
    ) -> DecodedVideos {
        var result = DecodedVideos()

        func push(
            renderer: [String: Any],
            videoId: String,
            handle rawHandle: String,
            title: String,
            isShort: Bool,
            views: Int?,
            publishedAt: Date?,
            thumbnailUrl: String?
        ) {
            let tooLong = exceedsShortDuration(renderer)
            guard validVideoID(videoId), !(isShort && tooLong) else {
                result.reject(videoId)
                return
            }
            let knownShort: Bool? = tooLong ? false : (isShort ? true : nil)
            result.posts.append(searchPost(rank: result.posts.count + 1, videoId: videoId, handle: rawHandle, title: title,
                                          knownShort: knownShort, views: views, publishedAt: publishedAt, thumbnailUrl: thumbnailUrl))
        }

        for item in items {
            // Later videos can still be discoveries, but their exact ranks are unknown.
            if stopAtMissingID && !result.identifiedAll { break }
            if let r = (item["videoRenderer"] ?? item["videoWithContextRenderer"]) as? [String: Any] {
                let videoId = r["videoId"] as? String ?? ""
                let title = runsText(r["title"]) ?? nonblank((r["title"] as? [String: Any])?["simpleText"] as? String) ?? ""
                let owners = videoOwners(r["ownerText"])
                let views = rendererViews(r["viewCountText"]) ?? rendererViews(r["shortViewCountText"])
                let time = r["publishedTimeText"] as? [String: Any]
                let published = (time?["simpleText"] as? String).flatMap { parseRelativeDate($0, now: now) }
                    ?? runsText(time).flatMap { parseRelativeDate($0, now: now) }
                let thumb = (((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String)
                guard owners.count <= 1, let isReel = shortDestination(in: r["navigationEndpoint"] as? [String: Any], videoID: videoId) else {
                    result.reject(videoId)
                    continue
                }
                push(
                    renderer: r,
                    videoId: videoId,
                    handle: owners.agreedValue ?? "",
                    title: title,
                    isShort: isReel,
                    views: views,
                    publishedAt: published,
                    thumbnailUrl: thumb
                )
            } else if let r = item["reelItemRenderer"] as? [String: Any] {
                let videoId = r["videoId"] as? String ?? ""
                guard shortDestination(in: r["navigationEndpoint"] as? [String: Any], videoID: videoId) != nil else {
                    result.reject(videoId)
                    continue
                }
                let title = nonblank((r["headline"] as? [String: Any])?["simpleText"] as? String) ?? runsText(r["headline"]) ?? ""
                let thumb = (((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String)
                push(renderer: r, videoId: videoId, handle: "youtube_shorts", title: title, isShort: true, views: rendererViews(r["viewCountText"]), publishedAt: nil, thumbnailUrl: thumb)
            } else if let lockup = item["lockupViewModel"] as? [String: Any] {
                let context = lockup["rendererContext"] as? [String: Any]
                let commands = context?["commandContext"] as? [String: Any]
                let tap = commands?["onTap"] as? [String: Any]
                let command = tap?["innertubeCommand"] as? [String: Any]
                let reel = command?["reelWatchEndpoint"] as? [String: Any]
                let watch = command?["watchEndpoint"] as? [String: Any]
                let type = lockup["contentType"] as? String
                if reel == nil && watch == nil {
                    if type == nil || type == "LOCKUP_CONTENT_TYPE_VIDEO" { result.identifiedAll = false }
                    continue
                }
                let endpointID = (reel ?? watch)?["videoId"] as? String ?? ""
                let cardID = lockup["contentId"] as? String ?? ""
                if validVideoID(cardID), validVideoID(endpointID), cardID != endpointID {
                    result.reject(cardID)
                    continue
                }
                let id = validVideoID(endpointID) ? endpointID : cardID
                guard let isShort = shortDestination(in: command, videoID: id) else {
                    result.reject(id)
                    continue
                }
                let metadata = (lockup["metadata"] as? [String: Any])?["lockupMetadataViewModel"] as? [String: Any]
                let title = (metadata?["title"] as? [String: Any])?["content"] as? String ?? ""
                push(renderer: lockup, videoId: id, handle: "", title: title, isShort: isShort,
                     views: nil, publishedAt: nil, thumbnailUrl: nil)
            } else if let r = item["shortsLockupViewModel"] as? [String: Any] {
                let entityId = (r["entityId"] as? String) ?? ""
                let prefix = "shorts-shelf-item-"
                let entityVideo = entityId.hasPrefix(prefix) ? String(entityId.dropFirst(prefix.count)) : entityId
                let tap = r["onTap"] as? [String: Any]
                let command = tap?["innertubeCommand"] as? [String: Any]
                let endpoint = command?["reelWatchEndpoint"] as? [String: Any] ?? command?["watchEndpoint"] as? [String: Any]
                let navigationVideo = endpoint?["videoId"] as? String ?? ""
                if validVideoID(entityVideo), validVideoID(navigationVideo), entityVideo != navigationVideo {
                    result.reject(entityVideo)
                    continue
                }
                let videoId = validVideoID(navigationVideo) ? navigationVideo : entityVideo
                guard shortDestination(in: command, videoID: videoId) != nil else {
                    result.reject(videoId)
                    continue
                }
                let overlay = r["overlayMetadata"] as? [String: Any]
                let title = nonblank((overlay?["primaryText"] as? [String: Any])?["content"] as? String)
                let label = (r["accessibilityText"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let secondary = (overlay?["secondaryText"] as? [String: Any])?["content"] as? String
                let accessible = accessibleShortViews(label, title: title)
                let views = secondary.flatMap { viewCount($0, bare: true) } ?? accessible
                let caption = title ?? (accessible == nil ? label : "")
                push(renderer: r, videoId: videoId, handle: "youtube_shorts", title: caption, isShort: true, views: views, publishedAt: nil, thumbnailUrl: nil)
            } else {
                result.identifiedAll = false
            }
        }
        return result
    }

    private static func videoDestination(_ raw: String) -> (id: String, short: Bool)? {
        guard let url = URLComponents(string: CatalogHTML.decodeHTMLEntities(raw)),
              url.scheme.map({ ["https", "http"].contains($0.lowercased()) }) ?? true,
              url.host.map({ $0.lowercased() == "youtube.com" || $0.lowercased().hasSuffix(".youtube.com") }) ?? true
        else { return nil }
        let parts = url.path.split(separator: "/")
        if parts.count == 2, parts[0] == "shorts" { return (String(parts[1]), true) }
        guard url.path == "/watch", let id = singleQueryValue("v", in: url) else { return nil }
        return (id, false)
    }

    static func scriptObjects(from html: String, assignment name: String, includeMalformed: Bool = false) -> [Any] {
        // Tokenize only inline JavaScript. The first alternative consumes strings and comments
        // so assignment-like examples inside them never enter the JSON decoder.
        let assignment = #"(?<![\w.$])(?:(?:window\s*\.\s*)?\#(name)|window\s*\[\s*["']\#(name)["']\s*\])\s*=(?!=|>)\s*"# + (includeMalformed ? "" : #"(?=[{\[])"#)
        let skipped = #"//[^\r\n]*|/\*[\s\S]*?(?:\*/|$)|"(?:\\[\s\S]|[^"\\])*"|\x27(?:\\[\s\S]|[^\x27\\])*\x27|`(?:\\[\s\S]|[^`\\])*`"#
        guard let tokens = try? NSRegularExpression(pattern: skipped + "|(" + assignment + ")") else { return [] }
        var objects: [Any] = []
        CatalogHTML.visitPageElements(in: html) { element in
            guard case let .script(text, script) = element, script.contains(name) else { return false }
            let fields = CatalogHTML.attributes(in: text)
            let type = fields["type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            guard fields["src"] == nil, ["", "module", "text/javascript", "application/javascript",
                "text/ecmascript", "application/ecmascript"].contains(type) else { return false }
            let source = String(script)
            tokens.enumerateMatches(in: source, range: NSRange(source.startIndex..., in: source)) { match, _, _ in
                guard let match, let range = Range(match.range(at: 1), in: source) else { return }
                if let first = source[range.upperBound...].first, first == "{" || first == "[",
                   let object = jsonObject(at: range.upperBound, in: source) {
                    objects.append(object)
                } else if includeMalformed {
                    objects.append(NSNull())
                }
            }
            return false
        }
        return objects
    }

    private static func jsonObject(at start: String.Index, in source: String) -> Any? {
        let bytes = source.utf8[start...]
        var depth = 0
        var quoted = false
        var escaped = false
        for index in bytes.indices {
            let byte = bytes[index]
            if quoted {
                if escaped { escaped = false }
                else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { quoted = false }
            } else {
                switch byte {
                case UInt8(ascii: "\""): quoted = true
                case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
                default: break
                }
                if depth == 0 {
                    if let value = try? JSONSerialization.jsonObject(with: Data(bytes[...index])) { return value }
                    break
                }
            }
        }
        return nil
    }

    static func parseRelativeDate(_ raw: String, now: Date = Date()) -> Date? {
        let lower = raw.lowercased()
        func elapsed(_ seconds: Double) -> Date? {
            let date = now.addingTimeInterval(-seconds)
            return date.timeIntervalSince1970.isFinite ? date : nil
        }
        if lower.firstMatch(of: /\byesterday\b/) != nil { return elapsed(86_400) }
        guard let match = lower.firstMatch(
            of: /(?:^|[^\w.,+−\-])([0-9]+)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?|weeks?|wks?|months?|mos?|mo|years?|yrs?|yr|d|w|h|y)\s+ago\b/
        ) else {
            return nil
        }
        guard let count = Int(match.1) else { return nil }
        let unit = String(match.2)
        let secondsPerUnit: Double
        if unit.hasPrefix("sec") {
            secondsPerUnit = 1
        } else if unit.hasPrefix("min") {
            secondsPerUnit = 60
        } else if unit.hasPrefix("h") {
            secondsPerUnit = 3600
        } else if unit.hasPrefix("d") {
            secondsPerUnit = 86_400
        } else if unit.hasPrefix("w") {
            secondsPerUnit = 86_400 * 7
        } else if unit.hasPrefix("mo") {
            secondsPerUnit = 86_400 * 30
        } else if unit.hasPrefix("y") {
            secondsPerUnit = 86_400 * 365
        } else {
            return nil
        }
        return elapsed(Double(count) * secondsPerUnit)
    }

    private static func runsText(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else { return nil }
        let parts = runs.compactMap { $0["text"] as? String }
        guard parts.count == runs.count else { return nil }
        return nonblank(parts.joined())
    }

    private static func dedupe(_ items: [String], excluding: String, limit: Int) -> [String] {
        let excluded = excluding.lowercased()
        return Array(
            items
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.lowercased() != excluded }
                .uniqued { $0.lowercased() }
                .prefix(limit)
        )
    }
}
