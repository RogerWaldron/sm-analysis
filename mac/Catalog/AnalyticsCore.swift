import Foundation

enum WorkspaceRoute: Hashable, Sendable {
    case allVideos
    case nicheExplorer
    case adExplorer
    case creatorPipeline
    case hookBank
    case scorecard
    case archive
    case help
    case analyticsHelp
    case topic(String)
    case playlist(String)
    case creator(String)
}

enum AdOverrideState: String, Sendable {
    case auto
    case ad
    case organic
}

enum TopicWorkspaceState: String, Sendable {
    case active
    case saved
    case archived
}

/// Pure, referentially transparent analytics functions.
/// Every time-dependent calculation accepts `now: Date` explicitly rather than reading global clock state.
enum AnalyticsCore {
    static func normalizedTerm(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func median(_ values: [Int]) -> Double? {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return Double(sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return Double(sorted[mid])
    }

    static func median(_ values: [Double]) -> Double? {
        let sorted = values.filter { $0 > 0 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2.0
        }
        return sorted[mid]
    }

    static func video(_ video: Video, matchesTerm term: String, includeHandle: Bool = false) -> Bool {
        let q = normalizedTerm(term)
        guard !q.isEmpty else { return false }
        let inTopic = video.topic?.lowercased().contains(q) == true
        let inTitle = video.title?.lowercased().contains(q) == true
        let inTags = video.hashtags.contains { $0.contains(q) }
        let inHandle = includeHandle && video.handle.lowercased().contains(q)
        return inTopic || inTitle || inTags || inHandle
    }

    static func videos(in library: Library, matchingTerm term: String, includeHandle: Bool = false) -> [Video] {
        library.videos.filter { video($0, matchesTerm: term, includeHandle: includeHandle) }
    }

    static func effectiveViewsPerDay(for video: Video, now: Date) -> Double? {
        if let vpd = video.viewsPerDay, vpd > 0 { return vpd }
        guard let views = video.views, views > 0, let published = video.publishedAt else { return nil }
        let ageDays = max(1.0, (now.timeIntervalSince1970 - published) / 86_400.0)
        return Double(views) / ageDays
    }

    static func compactAgeText(for publishedAt: Double?, now: Date) -> String? {
        guard let publishedAt else { return nil }
        let days = max(0, Int((now.timeIntervalSince1970 - publishedAt) / 86_400.0))
        if days < 1 { return "0d" }
        if days < 30 { return "\(days)d" }
        if days < 365 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }

    static func isWithinRecency(_ publishedAt: Double?, maxAgeSeconds: Double?, now: Date) -> Bool {
        guard let maxAgeSeconds else { return true }
        guard let publishedAt else { return false }
        return publishedAt >= (now.timeIntervalSince1970 - maxAgeSeconds)
    }

    static func postURL(for video: Video) -> URL? {
        let raw = video.platform == "youtube"
            ? (video.isYouTubeShort
                ? "https://www.youtube.com/shorts/\(video.postId)"
                : "https://www.youtube.com/watch?v=\(video.postId)")
            : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
        return URL(string: raw)
    }

    static func profileURL(platform: String, handle: String) -> URL? {
        let base = platform == "youtube" ? "https://www.youtube.com/@" : "https://www.tiktok.com/@"
        return URL(string: "\(base)\(handle)")
    }
}
