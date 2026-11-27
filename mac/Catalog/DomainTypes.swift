import Foundation
import SwiftUI

/// Supported social platforms as a strongly-typed domain value.
enum Platform: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case tiktok
    case youtube

    var id: String { rawValue }

    init(rawPlatform: String) {
        switch rawPlatform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "youtube", "yt":
            self = .youtube
        default:
            self = .tiktok
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = Platform(rawPlatform: raw)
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
        let trimmedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines)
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

/// Shared engagement counts and derived ratio math across Video, NichePost, and outlier analysis.
struct EngagementMetrics: Hashable, Sendable {
    let views: Int?
    let likes: Int?
    let comments: Int?
    let shares: Int?

    init(views: Int? = nil, likes: Int? = nil, comments: Int? = nil, shares: Int? = nil) {
        self.views = views
        self.likes = likes
        self.comments = comments
        self.shares = shares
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
        let total = (likes ?? 0) + (comments ?? 0) + (shares ?? 0)
        return Double(total) / Double(views)
    }
}

extension LocalizedStringKey.StringInterpolation {
    mutating func appendInterpolation(_ handle: CreatorHandle) {
        appendInterpolation(handle.rawValue)
    }
}
