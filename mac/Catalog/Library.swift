import Foundation

struct Library: Decodable, Sendable {
    var mediaFolder: String?
    var playlists: [CatalogPlaylist] = []
    var creators: [Creator] = []
    var videos: [Video] = []
    var outliers: [Outlier] = []
    var nicheSuggestions: [SavedNicheSuggestion] = []
    var nicheCreators: [SavedNicheCreator] = []
    var savedNiches: [String]?
    var archivedTopics: [String]?

    func trackingState(platform: String, handle: String) -> (content: Bool, ads: Bool) {
        let normalized = handle.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .lowercased()
        guard let creator = creators.first(where: {
            $0.accounts.contains { $0.platform == platform && $0.handle.lowercased() == normalized }
        }) else {
            return (false, false)
        }
        return (creator.tracksContent, creator.tracksAds)
    }

    static let punchAboveWeightThreshold: Double = 5.0

    func followerCount(platform: String, handle: String) -> Int? {
        let normalized = handle.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "@"))
            .lowercased()
        guard !normalized.isEmpty,
              normalized != "youtube_shorts",
              normalized != "youtube_creator",
              normalized != "unknown" else { return nil }
        for creator in creators {
            if let account = creator.accounts.first(where: {
                $0.platform == platform && $0.handle.lowercased() == normalized
            }), let count = account.followerCount, count > 0 {
                return count
            }
        }
        if let niche = nicheCreators.first(where: {
            $0.platform == platform && $0.handle.lowercased() == normalized && $0.followers != nil
        }), let raw = niche.followers, let parsed = Self.parseCompactFollowerCount(raw), parsed > 0 {
            return parsed
        }
        return nil
    }

    func punchAboveWeight(views: Int?, platform: String, handle: String) -> (ratio: Double, followers: Int)? {
        guard let views, views > 0,
              let followers = followerCount(platform: platform, handle: handle),
              followers > 0 else { return nil }
        return (Double(views) / Double(followers), followers)
    }

    static func parseCompactFollowerCount(_ raw: String) -> Int? {
        let cleaned = raw.lowercased().replacingOccurrences(of: ",", with: "")
        guard let match = cleaned.firstMatch(of: /([0-9]+(?:\.[0-9]+)?)\s*([kmb])?/),
              let base = Double(match.1) else { return nil }
        let mult: Double = switch match.2.map(String.init) {
        case "k": 1_000
        case "m": 1_000_000
        case "b": 1_000_000_000
        default: 1
        }
        let total = Int((base * mult).rounded())
        return total > 0 ? total : nil
    }
}

struct SavedNicheSuggestion: Decodable, Identifiable, Sendable {
    let platform, query, suggestion: String
    let sessionMode, sessionLabel: String?
    let position: Int
    let scrapedAt: Double
    var effectiveSessionMode: String { sessionMode ?? "anonymous" }
    var id: String { "\(platform):\(query):\(effectiveSessionMode):\(suggestion)" }
}

struct SavedNicheCreator: Decodable, Identifiable, Sendable {
    let platform, query, handle: String
    let sessionMode, sessionLabel: String?
    let displayName, followers, bio: String?
    let position: Int
    let scrapedAt: Double
    var effectiveSessionMode: String { sessionMode ?? "anonymous" }
    var id: String { "\(platform):\(query):\(effectiveSessionMode):\(handle)" }
}

struct CatalogPlaylist: Decodable, Identifiable {
    struct Member: Decodable {
        let postId: String
        let saveAvailable: Bool
    }
    let id, channel, name, url: String
    let entries: [Member]
}

struct CreatorAccount: Decodable, Identifiable, Sendable {
    let platform, handle: String
    let followerCount: Int?
    let lastAttempt, lastAccountCheck: Double?
    let lastStatus, lastScope, lastReason: String?
    var id: String { "\(platform):\(handle)" }
    var platformLabel: String {
        switch platform.lowercased() {
        case "youtube": "YouTube"
        default: "TikTok"
        }
    }
}

enum CreatorOutreachStatus: String, CaseIterable, Identifiable, Sendable {
    case prospect = "prospect"
    case contacted = "contacted"
    case negotiating = "negotiating"
    case active = "active"
    case passed = "passed"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .prospect: "Prospect"
        case .contacted: "Contacted"
        case .negotiating: "Negotiating"
        case .active: "Active UGC"
        case .passed: "Passed"
        }
    }
}

struct SavedComment: Decodable, Identifiable, Sendable {
    let commentId: String
    let author: String?
    let text: String
    let likes: Int?
    let scrapedAt: Double
    var id: String { commentId }
}

struct Creator: Decodable, Identifiable, Sendable {
    let id, displayName: String
    let tracked: Bool?
    let trackContent: Bool?
    let trackAds: Bool?
    let outreachStatus: String?
    let outreachNotes: String?
    let accounts: [CreatorAccount]

    var tracksContent: Bool { trackContent ?? (tracked ?? true) }
    var tracksAds: Bool { trackAds ?? (tracked ?? true) }
    var isTracked: Bool { tracksContent || tracksAds }
    var trackingSummary: String? {
        switch (tracksContent, tracksAds) {
        case (true, true): "Content + Ads"
        case (true, false): "Content"
        case (false, true): "Ads"
        case (false, false): nil
        }
    }
    var primaryAccount: CreatorAccount? { accounts.first }
    var lastCheck: Double? { accounts.compactMap(\.lastAccountCheck).max() }
    var effectiveOutreach: CreatorOutreachStatus {
        CreatorOutreachStatus(rawValue: outreachStatus ?? "prospect") ?? .prospect
    }
    var platformSummary: String {
        let names = accounts.map(\.platformLabel)
        return names.isEmpty ? "TikTok" : Array(NSOrderedSet(array: names)).compactMap { $0 as? String }.joined(separator: " · ")
    }
}

struct Video: Decodable, Identifiable {
    let platform, postId, creatorId, handle: String
    let sessionMode, sessionLabel: String?
    let title, topic, thumbnailPath, thumbnailUrl, moviePath: String?
    let brand, creativeFormat, hookType, ctaText, deconstructionJson: String?
    let checkedAt: Double
    let firstObservedAt: Double?
    let daysActive: Int?
    let observationCount: Int?
    let viewsPerDay: Double?
    let previousViews: Int?
    let previousViewsAt: Double?
    let viewsDelta: Int?
    let viewsDeltaPercent: Double?
    let adOverride: Bool?
    let publishedAt: Double?
    let hashtags: [String]
    let downloaded: Bool
    let likes, comments, shares, views: Int?
    let savedComments: [SavedComment]?
    var id: String { "\(platform):\(postId)" }
    var name: String { title ?? topic ?? "Post \(postId)" }
    var effectiveSessionMode: String { sessionMode ?? "anonymous" }
    var sessionBadgeLabel: String {
        if effectiveSessionMode == "authenticated" {
            return sessionLabel.map { "Logged in: \($0)" } ?? "Logged in"
        }
        return "Anonymous"
    }
    var parsedDeconstruction: CreativeDeconstruction? {
        guard let raw = deconstructionJson, let data = raw.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CreativeDeconstruction.self, from: data)
    }
    var platformLabel: String {
        switch platform.lowercased() {
        case "youtube": "YouTube"
        default: "TikTok"
        }
    }
    var isYouTubeShort: Bool {
        guard platform.lowercased() == "youtube" else { return false }
        if let fmt = creativeFormat?.lowercased(), fmt.contains("short") { return true }
        if handle.lowercased() == "youtube_shorts" { return true }
        if hashtags.contains("shorts") || hashtags.contains("short") { return true }
        if let title = title?.lowercased(), title.contains("#shorts") { return true }
        return false
    }
}

struct Outlier: Decodable, Identifiable {
    let platform, creatorId, handle, topic, kind, metric, age: String
    let median, peerMedian: Double
    let peerCount: Int
    let posts: [String]
    var id: [String] { [platform, creatorId, kind, topic, metric, age] }
}

enum DownloadFilter: String, CaseIterable {
    case all = "All videos", saved = "Downloaded", missing = "Not downloaded"
}

struct GalleryFilter {
    var playlistID: String?
    var creatorID: String?
    var platform: String?
    var searchTerm: String?
    var hashtag: String?
    var downloads = DownloadFilter.all
    var outliersOnly = false

    func scope(_ library: Library) -> [Video] {
        if let playlistID {
            let byPostID = Dictionary(uniqueKeysWithValues: library.videos.filter { $0.platform == "tiktok" }.map { ($0.postId, $0) })
            return library.playlists.first { $0.id == playlistID }?.entries.compactMap { byPostID[$0.postId] } ?? []
        }
        return library.videos.filter { video in
            (creatorID == nil || video.creatorId == creatorID)
                && (platform == nil || video.platform == platform)
        }
    }

    func searchTerms(in library: Library) -> [String] {
        var seen = Set<String>()
        var terms: [String] = []
        for video in scope(library) {
            guard let raw = video.topic?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  seen.insert(raw.lowercased()).inserted else { continue }
            terms.append(raw)
        }
        return terms.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func apply(to library: Library) -> [Video] {
        let flagged = Set(library.outliers.flatMap { outlier in
            outlier.posts.map { "\(outlier.platform):\($0)" }
        })
        return scope(library).filter { video in
            let termMatches = searchTerm.map { term in
                video.topic?.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(term) == .orderedSame
            } ?? true
            return termMatches
                && (hashtag.map(video.hashtags.contains) ?? true)
                && (downloads == .all || video.downloaded == (downloads == .saved))
                && (!outliersOnly || flagged.contains(video.id))
        }
    }
}

enum CatalogTool {
    static func run(_ arguments: [String]) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            guard let executable = Bundle.main.url(forAuxiliaryExecutable: "sm-analysis") else {
                throw CocoaError(.executableNotLoadable)
            }
            let process = Process()
            process.executableURL = executable
            let options = CommandLine.arguments
            var catalogArguments = ["creator"]
            if let index = options.firstIndex(of: "--database"), options.indices.contains(index + 1) {
                catalogArguments += ["--database", options[index + 1]]
            }
            process.arguments = catalogArguments + arguments
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                throw NSError(domain: "SMAnalysis", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: String(decoding: data, as: UTF8.self)
                                .trimmingCharacters(in: .whitespacesAndNewlines)])
            }
            return data
        }.value
    }
}

func checkDate(_ seconds: Double?) -> String {
    guard let seconds else { return "Never" }
    return Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
}
