import Foundation
import SwiftUI

extension String {
    /// Matches Rust str::trim at catalog write boundaries.
    var trimmingUnicodeWhitespace: String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        return String(scalars[first...last])
    }
}

// Missing identity permits a legacy fallback. Invalid or conflicting identity never does.
enum PostIdentityEvidence: Equatable, Sendable {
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
}

/// Supported social platforms as a strongly-typed domain value.
enum Platform: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case tiktok
    case youtube

    var id: String { rawValue }

    init?(strictRawPlatform: String) {
        switch strictRawPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tiktok":
            self = .tiktok
        case "youtube", "yt":
            self = .youtube
        default:
            return nil
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Platform(strictRawPlatform: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Unsupported platform value: '\(raw)'"
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var displayName: String {
        switch self {
        case .tiktok: "TikTok"
        case .youtube: "YouTube"
        }
    }

    var shortBadge: String {
        switch self {
        case .tiktok: "TT"
        case .youtube: "YT"
        }
    }

    var followerUnitShort: String {
        switch self {
        case .tiktok: "fol"
        case .youtube: "subs"
        }
    }

    var profileBaseURL: String {
        switch self {
        case .tiktok: "https://www.tiktok.com/@"
        case .youtube: "https://www.youtube.com/@"
        }
    }

    func profileURL(handle: CreatorHandle) -> URL? {
        URL(string: "\(profileBaseURL)\(handle.rawValue)")
    }

    func postURL(postId: String, handle: CreatorHandle, isShort: Bool = false) -> URL? {
        let raw: String = switch self {
        case .youtube:
            isShort
                ? "https://www.youtube.com/shorts/\(postId)"
                : "https://www.youtube.com/watch?v=\(postId)"
        case .tiktok:
            "https://www.tiktok.com/@\(handle.rawValue)/video/\(postId)"
        }
        return URL(string: raw)
    }
}

enum ObservationTime {
    static func unixSeconds(_ time: Double) -> Int64? {
        guard let seconds = Int64(exactly: time.rounded(.towardZero)),
              (1...253_402_300_799).contains(seconds) else { return nil }
        return seconds
    }
}

/// Independent Top-50 visible / Top-100 tracked ranking window per content format.
enum RankingWindow: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case tiktok = "tiktok"
    case youtubeShorts = "youtube_shorts"
    case youtubeLong = "youtube_long"

    static let visibleLimit = 50
    static let trackedLimit = 100
    static let positions = 1...trackedLimit

    static func rankLabel(_ rank: Int?) -> String {
        rank.map { String(format: "%02ld", $0) } ?? "—"
    }

    var id: String { rawValue }

    var platform: Platform {
        switch self {
        case .tiktok: .tiktok
        case .youtubeShorts, .youtubeLong: .youtube
        }
    }

    var displayName: String {
        switch self {
        case .tiktok: "TikTok"
        case .youtubeShorts: "YouTube Shorts"
        case .youtubeLong: "YouTube Long-Form"
        }
    }

    var shortLabel: String {
        switch self {
        case .tiktok: "TikTok"
        case .youtubeShorts: "YT Shorts"
        case .youtubeLong: "YT Long-Form"
        }
    }
}

enum WindowMembershipStatus: String, Codable, Hashable, Sendable {
    case top50
    case top100
    case dropped
}

/// The ordered, distinct posts actually collected for one ranking window.
struct RankingWindowScrape: Sendable {
    let posts: [NichePost]
    let collectionSucceeded: Bool
    var isComplete: Bool { collectionSucceeded && posts.count == RankingWindow.trackedLimit }
    let observedAt: Date

    init(posts: [NichePost], window: RankingWindow, observedAt: Date, collectionSucceeded: Bool) {
        self.observedAt = observedAt
        self.posts = posts.filter { $0.platform == window.platform }
            .uniqued(by: \.postId)
            .prefix(RankingWindow.trackedLimit)
            .enumerated()
            .map { $0.element.withRank($0.offset + 1) }
        self.collectionSucceeded = collectionSucceeded
    }
}

/// Normalized creator handle value object.
/// Preserves display casing in `rawValue` (without leading `@`) while hashing and comparing case-insensitively on `canonical`.
struct CreatorHandle: Hashable, Codable, Comparable, Sendable, CustomStringConvertible {
    let rawValue: String
    let canonical: String

    init(_ raw: String) {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
        self.rawValue = cleaned
        self.canonical = cleaned.lowercased()
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self.init(raw)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var isEmpty: Bool { canonical.isEmpty }

    var isPlaceholder: Bool {
        canonical.isEmpty
            || canonical == "youtube_shorts"
            || canonical == "youtube_creator"
            || canonical == "unknown"
    }

    var canFetchFollowerCount: Bool {
        !isPlaceholder && rawValue.wholeMatch(of: /[\p{L}\p{M}\p{N}._·-]+/) != nil
    }

    var display: String { "@\(rawValue)" }
    var description: String { rawValue }

    static func == (lhs: CreatorHandle, rhs: CreatorHandle) -> Bool {
        lhs.canonical == rhs.canonical
    }

    static func < (lhs: CreatorHandle, rhs: CreatorHandle) -> Bool {
        lhs.canonical < rhs.canonical
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(canonical)
    }
}

/// Composite identity for a post on a specific platform.
struct PostKey: Hashable, Sendable, CustomStringConvertible {
    let platform: Platform
    let postId: String

    var description: String { "\(platform.rawValue):\(postId)" }

    func observedCaption(_ raw: String?) -> String? {
        guard let text = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text != "Post \(postId)" else { return nil }
        return text
    }
}

/// Composite identity for a creator account on a specific platform (case-insensitive on handle).
struct AccountKey: Hashable, Sendable, CustomStringConvertible {
    let platform: Platform
    let handle: CreatorHandle

    var description: String { "\(platform.rawValue):\(handle.canonical)" }
}

/// Explicit sum type for the research lens under which a post or scrape was captured.
enum SessionContext: Hashable, Sendable {
    case anonymous
    case authenticated(label: String?)

    init(mode: String?, label: String?) {
        let normalizedMode = mode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedLabel = label?.trimmingUnicodeWhitespace
        let cleanLabel = (trimmedLabel?.isEmpty == false) ? trimmedLabel : nil
        if normalizedMode == "authenticated" {
            self = .authenticated(label: cleanLabel)
        } else {
            self = .anonymous
        }
    }

    var modeKey: String {
        switch self {
        case .anonymous: "anonymous"
        case .authenticated: "authenticated"
        }
    }

    var label: String? {
        switch self {
        case .anonymous: nil
        case .authenticated(let label): label
        }
    }

    var isAuthenticated: Bool {
        if case .authenticated = self { true } else { false }
    }

    var badgeLabel: String {
        switch self {
        case .anonymous: "Anonymous"
        case .authenticated(let label):
            label.map { "Logged in: \($0)" } ?? "Logged in"
        }
    }
}

struct ViewsPerFollower: Comparable, Sendable {
    private let views: Int
    let followers: Int

    init?(views: Int?, followers: Int?) {
        guard let views, views >= 0, let followers, followers > 0 else { return nil }
        self.views = views
        self.followers = followers
    }

    var ratio: Double { Double(views) / Double(followers) }
    var qualifies: Bool { Int128(views) >= 5 * Int128(followers) }

    static func == (lhs: Self, rhs: Self) -> Bool {
        Int128(lhs.views) * Int128(rhs.followers) == Int128(rhs.views) * Int128(lhs.followers)
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        Int128(lhs.views) * Int128(rhs.followers) < Int128(rhs.views) * Int128(lhs.followers)
    }
}

/// Shared engagement counts and derived ratio math across Video, NichePost, and outlier analysis.
struct EngagementMetrics: Hashable, Sendable {
    let views: Int?
    let likes: Int?
    let comments: Int?
    let shares: Int?

    init(views: Int? = nil, likes: Int? = nil, comments: Int? = nil, shares: Int? = nil) {
        func measured(_ count: Int?) -> Int? { count.flatMap { $0 >= 0 ? $0 : nil } }
        self.views = measured(views)
        self.likes = measured(likes)
        self.comments = measured(comments)
        self.shares = measured(shares)
    }

    var likeRate: Double? {
        guard let views, views > 0, let likes else { return nil }
        return Double(likes) / Double(views)
    }

    var shareRate: Double? {
        guard let views, views > 0, let shares else { return nil }
        return Double(shares) / Double(views)
    }

    var engagementRate: Double? {
        guard let views, views > 0 else { return nil }
        guard likes != nil || comments != nil || shares != nil else { return nil }
        let total = Double(likes ?? 0) + Double(comments ?? 0) + Double(shares ?? 0)
        return total / Double(views)
    }

    var weightedEngagementRate: Double? {
        guard let views, views > 0 else { return nil }
        guard likes != nil || comments != nil || shares != nil else { return nil }
        let weighted = Double(likes ?? 0) + 3 * Double(comments ?? 0) + 5 * Double(shares ?? 0)
        return weighted / Double(views)
    }
}

/// Explicit sum type replacing the separate `(downloaded: Bool, moviePath: String?)` product.
enum LocalMedia: Equatable, Hashable, Sendable {
    case remote
    case downloaded(URL)

    init(downloaded: Bool, moviePath: String?) {
        if downloaded, let moviePath, !moviePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self = .downloaded(URL(fileURLWithPath: moviePath))
        } else {
            self = .remote
        }
    }

    var isDownloaded: Bool {
        if case .downloaded = self { true } else { false }
    }

    var fileURL: URL? {
        if case .downloaded(let url) = self { url } else { nil }
    }

    var path: String? {
        fileURL?.path
    }
}

struct ViewCountChange {
    let views: Int
    let fraction: Double?

    init?(from first: Int?, to last: Int?) {
        guard let first, first >= 0, let last, last >= 0 else { return nil }
        views = last - first
        fraction = first > 0 ? Double(views) / Double(first) : nil
    }
}

struct ViewMomentum: Equatable, Sendable {
    let previousViews: Int
    let previousViewsAt: Double?
    let measuredAt: Double
    let viewsDelta: Int
    let viewsDeltaPercent: Double?

    init?(previousViews: Int?, previousViewsAt: Double?, currentViews: Int?, measuredAt: Double, legacyDelta: Int? = nil) {
        guard let previousViews, measuredAt.isFinite,
              previousViewsAt.map({ $0.isFinite && $0 <= measuredAt }) ?? true else { return nil }
        let current: Int
        if let currentViews {
            current = currentViews
        } else {
            // Some older payloads omitted the current total but retained the change.
            guard let legacyDelta else { return nil }
            let (reconstructed, overflow) = previousViews.addingReportingOverflow(legacyDelta)
            guard !overflow else { return nil }
            current = reconstructed
        }
        guard let change = ViewCountChange(from: previousViews, to: current) else { return nil }
        self.previousViews = previousViews
        self.previousViewsAt = previousViewsAt
        self.measuredAt = measuredAt
        viewsDelta = change.views
        viewsDeltaPercent = change.fraction
    }
}

/// Canonical, pure content classification rules shared across `Video`, `NichePost`, and media download flows.
enum ContentClassifier {
    static let adTitleMarkers: [String] = [
        "paid partnership",
        "sponsored by", "tiktok shop",
    ]

    static let adHashtags: Set<String> = [
        "ad", "ads", "sponsored", "partner", "paidpartnership",
        "tiktokshop", "tiktokmademebuyit", "gifted", "promo", "affiliate",
    ]

    static let genericHashtags: Set<String> = [
        "fyp", "foryou", "foryoupage", "viral", "trending", "tiktok", "xyzbca",
    ]

    static func normalizedHashtag(_ raw: String) -> String? {
        HashtagText.structuredName(raw)?.lowercased().precomposedStringWithCanonicalMapping
    }

    static func organicTagCounts(in organicPostTags: some Sequence<[String]>, query: String) -> [(tag: String, count: Int)] {
        let literal = normalizedHashtag(query)
        let compact = AnalyticsCore.normalizedTerm(query).components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
        var counts: [String: Int] = [:]
        for tags in organicPostTags {
            for tag in Set(tags.compactMap(normalizedHashtag)) {
                guard tag != literal, tag != compact, !adHashtags.contains(tag), !genericHashtags.contains(tag) else { continue }
                counts[tag, default: 0] += 1
            }
        }
        return counts.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .prefix(12).map { (tag: $0.key, count: $0.value) }
    }

    static func titleTags(_ title: String) -> Set<String> {
        Set(HashtagText.names(in: title).map { $0.lowercased().precomposedStringWithCanonicalMapping })
    }

    static func isConfirmedAd(
        title: String?,
        hashtags: [String],
        localMedia: LocalMedia = .remote
    ) -> Bool {
        if let path = localMedia.path, path.contains("/Ads/") {
            return true
        }
        if let title {
            let lower = title.lowercased()
            if !titleTags(lower).isDisjoint(with: adHashtags) || lower.firstMatch(of: /\bgifted\b/) != nil
                || adTitleMarkers.contains(where: { lower.contains($0) }) {
                return true
            }
        }
        return hashtags.lazy.compactMap(normalizedHashtag).contains(where: adHashtags.contains)
    }

    static func isSuspectLowEngagement(
        metrics: EngagementMetrics,
        isConfirmedAd: Bool,
        adOverride: AdOverrideState
    ) -> Bool {
        guard !isConfirmedAd, adOverride == .auto else { return false }
        guard let views = metrics.views, views >= 100_000, let rate = BreakoutRate(metrics) else { return false }
        return rate < .lowEngagementThreshold
    }

    static func isLikelyAd(adOverride: AdOverrideState, isConfirmedAd: Bool) -> Bool {
        switch adOverride {
        case .ad: true
        case .organic: false
        case .auto: isConfirmedAd
        }
    }

    static func isYouTubeShort(
        platform: Platform,
        creativeFormat: String? = nil,
        handle: CreatorHandle,
        hashtags: [String],
        title: String? = nil,
        postUrl: String? = nil
    ) -> Bool {
        guard platform == .youtube else { return false }
        if let fmt = creativeFormat?.lowercased() {
            if fmt.contains("short") { return true }
            if fmt.contains("long") { return false }
        }
        if let postUrl, postUrl.lowercased().contains("/shorts/") { return true }
        if handle.canonical == "youtube_shorts" { return true }
        if hashtags.lazy.compactMap(normalizedHashtag).contains(where: { $0 == "shorts" || $0 == "short" }) { return true }
        if let title, !titleTags(title).isDisjoint(with: ["short", "shorts"]) { return true }
        return false
    }

    /// Host-validated YouTube URL detection matching the Rust CLI's `parse_youtube_url`.
    static func isYouTubeURL(_ rawURL: String) -> Bool {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased() else {
            return false
        }
        return host == "youtu.be"
            || host == "youtube.com"
            || host.hasSuffix(".youtube.com")
            || host == "youtube-nocookie.com"
            || host.hasSuffix(".youtube-nocookie.com")
    }
}

extension Sequence {
    /// Order-preserving pure deduplication by a hashable projection key.
    func uniqued<Key: Hashable>(by keyForElement: (Element) -> Key) -> [Element] {
        var seen = Set<Key>()
        var result: [Element] = []
        for element in self {
            if seen.insert(keyForElement(element)).inserted {
                result.append(element)
            }
        }
        return result
    }
}

extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        uniqued { $0 }
    }
}

/// Bounded-concurrency async map returning key/value pairs for non-nil results.
func concurrentCompactMapValues<Key: Hashable & Sendable, Value: Sendable>(
    _ keys: [Key],
    maxConcurrency: Int,
    transform: @escaping @Sendable (Key) async -> Value?
) async -> [Key: Value] {
    let uniqueKeys = keys.uniqued()
    guard !uniqueKeys.isEmpty else { return [:] }
    let limit = max(1, maxConcurrency)
    var results: [Key: Value] = [:]
    var index = 0
    while index < uniqueKeys.count {
        if Task.isCancelled { break }
        let end = min(index + limit, uniqueKeys.count)
        let batch = Array(uniqueKeys[index..<end])
        await withTaskGroup(of: (Key, Value?).self) { group in
            for key in batch {
                group.addTask {
                    (key, await transform(key))
                }
            }
            for await (key, value) in group {
                if let value {
                    results[key] = value
                }
            }
        }
        index = end
    }
    return results
}

extension LocalizedStringKey.StringInterpolation {
    mutating func appendInterpolation(_ handle: CreatorHandle) {
        appendInterpolation(handle.rawValue)
    }
}
