import Foundation

enum YouTubeLocalScraper {
    static func scrapeSuggestedSearches(
        keyword: String,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [String] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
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
        var suggestions: [String] = []
        if let url = components.url?.absoluteString,
           let page = try? await FirecrawlLocalScraper.scrapePage(url: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader) {
            let combined = page.markdown + "\n" + page.html
            if let start = combined.firstIndex(of: "["),
               let end = combined.lastIndex(of: "]"),
               start < end,
               let data = String(combined[start...end]).data(using: .utf8),
               let arr = try? JSONSerialization.jsonObject(with: data) as? [Any],
               arr.count >= 2,
               let list = arr[1] as? [String] {
                suggestions.append(contentsOf: list)
            }
        }
        if suggestions.isEmpty {
            var search = URLComponents()
            search.scheme = "https"
            search.host = "www.youtube.com"
            search.path = "/results"
            search.queryItems = [URLQueryItem(name: "search_query", value: trimmed)]
            if let url = search.url?.absoluteString {
                let page = try await FirecrawlLocalScraper.scrapePage(url: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
                for match in page.html.matches(of: /"refinementCardRenderer".*?"simpleText"\s*:\s*"([^"\\]{2,80})"/) {
                    suggestions.append(String(match.1))
                }
            }
        }
        return dedupe(suggestions.filter { SwissLanguageFilter.isEnglishSuggestion($0) }, excluding: trimmed, limit: 15)
    }

    static func scrapeTopCreators(
        topic: String,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [ScrapedNicheUser] {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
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
        guard let url = components.url?.absoluteString else { return [] }
        let page = try await FirecrawlLocalScraper.scrapePage(url: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
        return parseChannels(from: page, limit: 10)
    }

    static func scrapeTopicVideos(
        topic: String,
        localBaseURL: String,
        authHeader: String? = nil,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async throws -> [NichePost] {
        let trimmed = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw FirecrawlError.apiError("Enter a topic to scrape YouTube videos & Shorts.")
        }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.youtube.com"
        components.path = "/results"
        components.queryItems = [URLQueryItem(name: "search_query", value: trimmed)]
        guard let url = components.url?.absoluteString else { return [] }
        let page = try await FirecrawlLocalScraper.scrapePage(url: url, localBaseURL: localBaseURL, authHeader: authHeader, httpLoader: httpLoader)
        let parsed = parseVideos(from: page)
        let placeholderIds = parsed
            .filter { $0.handle.isPlaceholder }
            .map(\.postId)
        guard !placeholderIds.isEmpty else { return parsed }
        let resolved = await resolveCreatorHandles(for: placeholderIds, httpLoader: httpLoader)
        guard !resolved.isEmpty else { return parsed }
        return parsed.map { post in
            guard let realHandle = resolved[post.postId] else { return post }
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
                shares: post.shares
            )
        }
    }

    /// Resolves real YouTube channel handles for Shorts/videos whose search shelf omitted the author.
    /// Uses YouTube's public oEmbed endpoint in parallel batches (no API key or browser needed).
    static func resolveCreatorHandles(
        for videoIds: [String],
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [String: CreatorHandle] {
        let uniqueIds = Array(NSOrderedSet(array: videoIds)).compactMap { $0 as? String }
        guard !uniqueIds.isEmpty else { return [:] }
        var resolved: [String: CreatorHandle] = [:]
        let batchSize = 8
        var idx = 0
        while idx < uniqueIds.count {
            let batch = Array(uniqueIds[idx..<min(idx + batchSize, uniqueIds.count)])
            await withTaskGroup(of: (String, CreatorHandle?).self) { group in
                for videoId in batch {
                    group.addTask {
                        let handle = await fetchOEmbedHandle(videoId: videoId, httpLoader: httpLoader)
                        return (videoId, handle)
                    }
                }
                for await (videoId, handle) in group {
                    if let handle, !handle.isPlaceholder {
                        resolved[videoId] = handle
                    }
                }
            }
            idx += batchSize
        }
        return resolved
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
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        if let authorURL = json["author_url"] as? String,
           let match = authorURL.firstMatch(of: /youtube\.com\/@([A-Za-z0-9._-]{2,50})/) {
            let handle = CreatorHandle(String(match.1))
            if !handle.isPlaceholder { return handle }
        }
        if let authorName = json["author_name"] as? String {
            let slug = authorName
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
                .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") }
            let handle = CreatorHandle(String(slug))
            if !handle.isPlaceholder {
                return handle
            }
        }
        return nil
    }

    /// Fetches follower/subscriber counts for a batch of creator handles on YouTube or TikTok.
    static func fetchCreatorFollowers(
        platform: Platform,
        handles: [CreatorHandle],
        localBaseURL: String,
        httpLoader: @escaping HTTPDataLoader = DefaultAsyncDependencies.httpLoader
    ) async -> [CreatorHandle: Int] {
        var seen = Set<CreatorHandle>()
        let cleaned = handles.filter { !$0.isPlaceholder && seen.insert($0).inserted }
        guard !cleaned.isEmpty else { return [:] }

        var results: [CreatorHandle: Int] = [:]
        let batchSize = 6
        var idx = 0
        while idx < cleaned.count {
            let batch = Array(cleaned[idx..<min(idx + batchSize, cleaned.count)])
            await withTaskGroup(of: (CreatorHandle, Int?).self) { group in
                for handle in batch {
                    group.addTask {
                        let count: Int? = switch platform {
                        case .youtube:
                            await fetchYouTubeSubscriberCount(handle: handle, httpLoader: httpLoader)
                        case .tiktok:
                            await fetchTikTokFollowerCount(handle: handle, localBaseURL: localBaseURL, httpLoader: httpLoader)
                        }
                        return (handle, count)
                    }
                }
                for await (handle, count) in group {
                    if let count, count > 0 {
                        results[handle] = count
                    }
                }
            }
            idx += batchSize
        }
        return results
    }

    private static func fetchYouTubeSubscriberCount(
        handle: CreatorHandle,
        httpLoader: HTTPDataLoader
    ) async -> Int? {
        guard let url = Platform.youtube.profileURL(handle: handle) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 7
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await httpLoader(request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        if let m = html.firstMatch(of: /"subscriberCountText"\s*:\s*\{[^}]*"simpleText"\s*:\s*"([^"]+)"/) {
            if let n = parseCompactCount(String(m.1)) { return n }
        }
        if let m = html.lowercased().firstMatch(of: /"([0-9][0-9.,]*\s*[kmb]?)\s+subscribers"/) {
            if let n = parseCompactCount(String(m.1)) { return n }
        }
        if let m = html.lowercased().firstMatch(of: /([0-9][0-9.,]*\s*[kmb]?)\s+subscribers/) {
            if let n = parseCompactCount(String(m.1)) { return n }
        }
        return nil
    }

    private static func fetchTikTokFollowerCount(
        handle: CreatorHandle,
        localBaseURL: String,
        httpLoader: HTTPDataLoader
    ) async -> Int? {
        let profileURL = "\(Platform.tiktok.profileBaseURL)\(handle.rawValue)"
        if let url = URL(string: profileURL) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 7
            request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await httpLoader(request),
               let http = response as? HTTPURLResponse,
               (200...299).contains(http.statusCode) {
                let html = String(decoding: data, as: UTF8.self)
                if let m = html.firstMatch(of: /"followerCount"\s*:\s*(\d+)/), let n = Int(m.1), n > 0 {
                    return n
                }
            }
        }
        if let page = try? await FirecrawlLocalScraper.scrapePage(url: profileURL, localBaseURL: localBaseURL, httpLoader: httpLoader) {
            if let m = page.html.firstMatch(of: /"followerCount"\s*:\s*(\d+)/), let n = Int(m.1), n > 0 {
                return n
            }
            let combined = page.markdown.lowercased()
            if let m = combined.firstMatch(of: /([0-9][0-9.,]*\s*[kmb]?)\s+followers/) {
                if let n = parseCompactCount(String(m.1)) { return n }
            }
        }
        return nil
    }

    private static func parseChannels(from page: FirecrawlLocalScraper.PageResult, limit: Int) -> [ScrapedNicheUser] {
        var users: [ScrapedNicheUser] = []
        var seen = Set<String>()

        func add(handle raw: String, displayName: String? = nil, subscribers: String? = nil, bio: String? = nil) {
            guard users.count < limit else { return }
            let clean = raw
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "@/"))
                .lowercased()
            guard !clean.isEmpty,
                  clean.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }),
                  seen.insert(clean).inserted else { return }
            users.append(ScrapedNicheUser(
                handle: clean,
                displayName: displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
                followers: subscribers?.trimmingCharacters(in: .whitespacesAndNewlines),
                bio: bio?.trimmingCharacters(in: .whitespacesAndNewlines)
            ))
        }

        if let initial = extractYTInitialData(from: page.html) {
            var renderers: [[String: Any]] = []
            collectDictionaries(named: "channelRenderer", in: initial, into: &renderers)
            for r in renderers {
                let title = ((r["title"] as? [String: Any])?["simpleText"] as? String)
                let sub = ((r["videoCountText"] as? [String: Any])?["simpleText"] as? String)
                    ?? ((r["subscriberCountText"] as? [String: Any])?["simpleText"] as? String)
                let canonical = (((r["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["canonicalBaseUrl"] as? String) ?? ""
                let handle = canonical.hasPrefix("/@") ? String(canonical.dropFirst(2)) : (title?.replacingOccurrences(of: " ", with: "") ?? "")
                let bio = runsText(r["descriptionSnippet"])
                add(handle: handle, displayName: title, subscribers: sub, bio: bio)
            }
        }

        for link in page.links where users.count < limit {
            guard let match = link.firstMatch(of: /https?:\/\/(?:www\.)?youtube\.com\/@([A-Za-z0-9._-]{2,50})/) else { continue }
            add(handle: String(match.1))
        }
        return users
    }

    private static func parseVideos(from page: FirecrawlLocalScraper.PageResult) -> [NichePost] {
        var posts: [NichePost] = []
        var seen = Set<String>()

        func appendPost(
            videoId: String,
            handle rawHandle: String,
            title: String,
            isShort: Bool = false,
            views: Int? = nil,
            publishedAt: Date? = nil,
            thumbnailUrl: String? = nil
        ) {
            guard !videoId.isEmpty,
                  videoId.count >= 6 && videoId.count <= 20,
                  videoId.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 95].contains($0) }),
                  seen.insert(videoId).inserted else { return }
            let handle = rawHandle
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "@/"))
                .lowercased()
                .replacingOccurrences(of: " ", with: "")
            let safeHandle = handle.isEmpty ? "youtube_creator" : String(handle.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") })
            guard !safeHandle.isEmpty else { return }

            let tags = Array(Set(
                title.matches(of: /#([\p{L}\p{M}\p{N}_]+)/)
                    .map { String($0.1).lowercased() }
                    .filter { !$0.isEmpty }
            )).sorted()
            let detectedShort = isShort || tags.contains("shorts") || title.lowercased().contains("#shorts")
            let postUrl = detectedShort
                ? "https://www.youtube.com/shorts/\(videoId)"
                : "https://www.youtube.com/watch?v=\(videoId)"

            posts.append(NichePost(
                rank: posts.count + 1,
                platform: .youtube,
                postId: videoId,
                handle: CreatorHandle(safeHandle),
                session: .anonymous,
                caption: title,
                postUrl: postUrl,
                thumbnailUrl: thumbnailUrl ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg",
                publishedAt: publishedAt,
                hashtags: tags,
                views: views,
                likes: nil,
                comments: nil,
                shares: nil
            ))
        }

        if let initial = extractYTInitialData(from: page.html) {
            var renderers: [[String: Any]] = []
            collectDictionaries(named: "videoRenderer", in: initial, into: &renderers)
            for r in renderers {
                guard let videoId = r["videoId"] as? String else { continue }
                let title = runsText(r["title"]) ?? ((r["title"] as? [String: Any])?["simpleText"] as? String) ?? ""
                let owner = runsText(r["ownerText"]) ?? runsText(r["longBylineText"]) ?? ""
                let canonical = (((((r["ownerText"] as? [String: Any])?["runs"] as? [[String: Any]])?.first?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["canonicalBaseUrl"] as? String) ?? ""
                let handle = canonical.hasPrefix("/@") ? String(canonical.dropFirst(2)) : owner
                let viewsText = ((r["viewCountText"] as? [String: Any])?["simpleText"] as? String)
                    ?? runsText(r["viewCountText"])
                    ?? ((r["shortViewCountText"] as? [String: Any])?["simpleText"] as? String)
                    ?? runsText(r["shortViewCountText"])
                    ?? ""
                let publishedText = ((r["publishedTimeText"] as? [String: Any])?["simpleText"] as? String)
                    ?? runsText(r["publishedTimeText"])
                    ?? ""
                let thumb = (((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String)
                appendPost(
                    videoId: videoId,
                    handle: handle,
                    title: title,
                    isShort: false,
                    views: parseCompactCount(viewsText),
                    publishedAt: parseRelativeDate(publishedText),
                    thumbnailUrl: thumb
                )
            }

            var shortRenderers: [[String: Any]] = []
            collectDictionaries(named: "reelItemRenderer", in: initial, into: &shortRenderers)
            for r in shortRenderers {
                guard let videoId = r["videoId"] as? String else { continue }
                let title = ((r["headline"] as? [String: Any])?["simpleText"] as? String) ?? runsText(r["headline"]) ?? ""
                let viewsText = ((r["viewCountText"] as? [String: Any])?["simpleText"] as? String) ?? runsText(r["viewCountText"]) ?? ""
                let thumb = (((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last?["url"] as? String)
                appendPost(videoId: videoId, handle: "youtube_shorts", title: title, isShort: true, views: parseCompactCount(viewsText), thumbnailUrl: thumb)
            }

            var lockupShorts: [[String: Any]] = []
            collectDictionaries(named: "shortsLockupViewModel", in: initial, into: &lockupShorts)
            for r in lockupShorts {
                let entityId = (r["entityId"] as? String) ?? ""
                let videoId = entityId.replacingOccurrences(of: "shorts-shelf-item-", with: "")
                guard videoId.count >= 8 else { continue }
                let overlay = r["overlayMetadata"] as? [String: Any]
                let title = ((overlay?["primaryText"] as? [String: Any])?["content"] as? String)
                    ?? (r["accessibilityText"] as? String) ?? ""
                let viewsText = ((overlay?["secondaryText"] as? [String: Any])?["content"] as? String)
                    ?? (r["accessibilityText"] as? String) ?? ""
                let views = viewsText.lowercased().firstMatch(of: /([0-9][0-9.,]*\s*[kmb]?)\s+views/)
                    .flatMap { parseCompactCount(String($0.1)) }
                appendPost(videoId: videoId, handle: "youtube_shorts", title: title, isShort: true, views: views)
            }
        }

        // Rendered HTML DOM fallback (extracts YouTube aria-label, view counts, dates, and handles).
        for match in page.html.matches(of: /(watch\?v=|shorts\/)([A-Za-z0-9_-]{11})/) {
            let isShort = String(match.1).hasPrefix("shorts")
            let videoId = String(match.2)
            let start = page.html.index(match.range.lowerBound, offsetBy: -250, limitedBy: page.html.startIndex) ?? page.html.startIndex
            let end = page.html.index(match.range.upperBound, offsetBy: 1800, limitedBy: page.html.endIndex) ?? page.html.endIndex
            let slice = String(page.html[start..<end])
            let lowerSlice = slice.lowercased()
            let views = lowerSlice.firstMatch(of: /([0-9][0-9.,]*\s*[kmb]?)\s+views/)
                .flatMap { parseCompactCount(String($0.1)) }
            let published = parseRelativeDate(lowerSlice)
            let handle = slice.firstMatch(of: /\/@([A-Za-z0-9._-]{2,50})/)
                .map { String($0.1) } ?? (isShort ? "youtube_shorts" : "youtube_creator")
            let title: String = {
                if let m = slice.firstMatch(of: /title="([^"]{4,180})"/) {
                    return String(m.1)
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .replacingOccurrences(of: "&quot;", with: "\"")
                        .replacingOccurrences(of: "&#39;", with: "'")
                }
                if let m = slice.firstMatch(of: /aria-label="([^"]{6,220})"/) {
                    let label = String(m.1)
                    if let byRange = label.range(of: " by ") {
                        return String(label[..<byRange.lowerBound])
                    }
                    return label
                }
                return ""
            }()
            if views != nil || !title.isEmpty {
                appendPost(videoId: videoId, handle: handle, title: title, isShort: isShort, views: views, publishedAt: published)
            }
        }

        // Markdown fallback if ytInitialData and DOM extraction missed a video.
        let mdLines = page.markdown.components(separatedBy: .newlines)
        for (idx, line) in mdLines.enumerated() {
            for match in line.matches(of: /(?:youtube\.com)?\/(watch\?v=|shorts\/)([A-Za-z0-9_-]{8,15})/) {
                let isShort = String(match.1).hasPrefix("shorts")
                let videoId = String(match.2)
                let window = mdLines[max(0, idx - 1)..<min(mdLines.count, idx + 5)].joined(separator: " ")
                let views = window.lowercased().firstMatch(of: /([0-9]+(?:[.,][0-9]+)?\s*[kmb]?)\s+views/)
                    .flatMap { parseCompactCount(String($0.1)) }
                let published = parseRelativeDate(window)
                let handle = window.firstMatch(of: /(?:youtube\.com)?\/@([A-Za-z0-9._-]{2,50})/)
                    .map { String($0.1) } ?? (isShort ? "youtube_shorts" : "youtube_creator")
                let cleanTitle = line
                    .replacing(/!\[[^\]]*\]\([^)]*\)/, with: "")
                    .replacing(/\[([^\]]+)\]\([^)]*\)/, with: "$1")
                    .replacing(/https?:\/\/\S+/, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                appendPost(videoId: videoId, handle: handle, title: String(cleanTitle.prefix(160)), isShort: isShort, views: views, publishedAt: published)
            }
        }

        for link in page.links {
            if let match = link.firstMatch(of: /youtube\.com\/(watch\?v=|shorts\/)([A-Za-z0-9_-]{8,15})/) {
                let isShort = String(match.1).hasPrefix("shorts")
                appendPost(videoId: String(match.2), handle: isShort ? "youtube_shorts" : "youtube_creator", title: "", isShort: isShort)
            }
        }
        return posts
    }

    private static func extractYTInitialData(from html: String) -> Any? {
        for marker in ["var ytInitialData = ", "window[\"ytInitialData\"] = ", "ytInitialData = "] {
            guard let start = html.range(of: marker)?.upperBound else { continue }
            guard let end = html[start...].range(of: ";</script>")?.lowerBound
                ?? html[start...].range(of: ";\n")?.lowerBound
                ?? html[start...].range(of: "</script>")?.lowerBound else { continue }
            let slice = String(html[start..<end])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: ";"))
            if let data = slice.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                return obj
            }
        }
        return nil
    }

    private static func parseRelativeDate(_ raw: String) -> Date? {
        let lower = raw.lowercased()
        guard let match = lower.firstMatch(of: /(\d+)\s+(minute|hour|day|week|month|year)s?\s+ago/) else {
            return nil
        }
        guard let count = Int(match.1) else { return nil }
        let secondsPerUnit: Double = switch String(match.2) {
        case "minute": 60
        case "hour": 3600
        case "day": 86_400
        case "week": 86_400 * 7
        case "month": 86_400 * 30
        case "year": 86_400 * 365
        default: 86_400
        }
        return Date().addingTimeInterval(-Double(count) * secondsPerUnit)
    }

    private static func collectDictionaries(named key: String, in value: Any, into results: inout [[String: Any]]) {
        if let dict = value as? [String: Any] {
            if let target = dict[key] as? [String: Any] {
                results.append(target)
            }
            for child in dict.values {
                collectDictionaries(named: key, in: child, into: &results)
            }
        } else if let array = value as? [Any] {
            for item in array {
                collectDictionaries(named: key, in: item, into: &results)
            }
        }
    }

    private static func runsText(_ value: Any?) -> String? {
        guard let dict = value as? [String: Any],
              let runs = dict["runs"] as? [[String: Any]] else { return nil }
        let joined = runs.compactMap { $0["text"] as? String }.joined()
        return joined.isEmpty ? nil : joined
    }

    private static func parseCompactCount(_ raw: String) -> Int? {
        let cleaned = raw.lowercased().replacingOccurrences(of: ",", with: "")
        if let match = cleaned.firstMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*([kmb])?/) {
            guard let base = Double(match.1) else { return nil }
            let mult: Double = switch match.2.map(String.init) {
            case "k": 1_000
            case "m": 1_000_000
            case "b": 1_000_000_000
            default: 1
            }
            return Int(base * mult)
        }
        return nil
    }

    private static func dedupe(_ items: [String], excluding: String, limit: Int) -> [String] {
        var out: [String] = []
        var seen = Set<String>([excluding.lowercased()])
        for item in items {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            out.append(trimmed)
            if out.count >= limit { break }
        }
        return out
    }
}
