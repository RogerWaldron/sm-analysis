import Foundation

/// Named algebraic partition of a Top-100 ranking window into Top-50 visible, `#51–100` hidden, and dropped favorites.
struct WindowPartition: Sendable {
    let visibleTop50: [Video]
    let hiddenTop100Count: Int
    let droppedFavorites: [Video]

    func listedVideos(favoritesOnly: Bool) -> [Video] {
        guard favoritesOnly else { return visibleTop50 }
        return (visibleTop50 + droppedFavorites).filter(\.favorite).uniqued(by: \.postKey)
    }

    func combined(with other: Self) -> Self {
        WindowPartition(visibleTop50: (visibleTop50 + other.visibleTop50).uniqued(by: \.postKey),
                        hiddenTop100Count: hiddenTop100Count + other.hiddenTop100Count,
                        droppedFavorites: (droppedFavorites + other.droppedFavorites).uniqued(by: \.postKey))
    }

    static let empty = WindowPartition(visibleTop50: [], hiddenTop100Count: 0, droppedFavorites: [])
}

struct CustomOpportunityKeyword: Decodable, Identifiable, Equatable, Hashable, Sendable {
    let term: String
    let category: OpportunityCategory
    let phrase: String

    // SQLite compares the text columns of this primary key byte for byte.
    struct ID: Hashable, Sendable {
        let term: Data
        let category: OpportunityCategory
        let phrase: Data
    }

    var id: ID { ID(term: Data(term.utf8), category: category, phrase: Data(phrase.utf8)) }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

struct Library: Decodable, Sendable {
    let mediaFolder: String?
    let playlists: [CatalogPlaylist]
    let creators: [Creator]
    let videos: [Video]
    let outliers: [Outlier]
    let nicheSuggestions: [SavedNicheSuggestion]
    let nicheCreators: [SavedNicheCreator]
    let activeTopics: [String]
    let savedNiches: [String]?
    let savedTopicRevisions: [String: String]
    let batchTopicRevisions: [String: String]
    let archivedTopics: [String]?
    let opportunityKeywords: [CustomOpportunityKeyword]

    private let trackingByAccount: [AccountKey: (content: Bool, ads: Bool)]
    private struct EstimateKey: Hashable {
        let account: AccountKey
        let scope: SessionDataScope?
    }

    private let estimates: [EstimateKey: Int]
    private let followersByAccount: [AccountKey: Int]

    private enum CodingKeys: String, CodingKey {
        case mediaFolder, playlists, creators, videos, outliers
        case nicheSuggestions, nicheCreators, activeTopics, savedNiches, savedTopicRevisions, batchTopicRevisions, archivedTopics
        case opportunityKeywords
    }

    init(
        mediaFolder: String? = nil,
        playlists: [CatalogPlaylist] = [],
        creators: [Creator] = [],
        videos: [Video] = [],
        outliers: [Outlier] = [],
        nicheSuggestions: [SavedNicheSuggestion] = [],
        nicheCreators: [SavedNicheCreator] = [],
        activeTopics: [String] = [],
        savedNiches: [String]? = nil,
        savedTopicRevisions: [String: String] = [:],
        batchTopicRevisions: [String: String]? = nil,
        archivedTopics: [String]? = nil,
        opportunityKeywords: [CustomOpportunityKeyword] = []
    ) {
        self.mediaFolder = mediaFolder
        self.playlists = playlists
        self.creators = creators
        self.videos = videos
        self.outliers = outliers
        self.nicheSuggestions = nicheSuggestions
        self.nicheCreators = nicheCreators
        self.activeTopics = activeTopics
        self.savedNiches = savedNiches
        self.savedTopicRevisions = savedTopicRevisions
        self.batchTopicRevisions = batchTopicRevisions ?? savedTopicRevisions
        self.archivedTopics = archivedTopics
        self.opportunityKeywords = opportunityKeywords
        let indices = Self.buildIndices(creators: creators, nicheCreators: nicheCreators)
        self.trackingByAccount = indices.tracking
        self.followersByAccount = indices.followers
        self.estimates = indices.estimates
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            mediaFolder: try c.decodeIfPresent(String.self, forKey: .mediaFolder),
            playlists: try c.decodeIfPresent([CatalogPlaylist].self, forKey: .playlists) ?? [],
            creators: try c.decodeIfPresent([Creator].self, forKey: .creators) ?? [],
            videos: try c.decodeIfPresent([Video].self, forKey: .videos) ?? [],
            outliers: try c.decodeIfPresent([Outlier].self, forKey: .outliers) ?? [],
            nicheSuggestions: try c.decodeIfPresent([SavedNicheSuggestion].self, forKey: .nicheSuggestions) ?? [],
            nicheCreators: try c.decodeIfPresent([SavedNicheCreator].self, forKey: .nicheCreators) ?? [],
            activeTopics: try c.decodeIfPresent([String].self, forKey: .activeTopics) ?? [],
            savedNiches: try c.decodeIfPresent([String].self, forKey: .savedNiches),
            savedTopicRevisions: try c.decodeIfPresent([String: String].self, forKey: .savedTopicRevisions) ?? [:],
            batchTopicRevisions: try c.decodeIfPresent([String: String].self, forKey: .batchTopicRevisions),
            archivedTopics: try c.decodeIfPresent([String].self, forKey: .archivedTopics),
            opportunityKeywords: try c.decodeIfPresent([CustomOpportunityKeyword].self, forKey: .opportunityKeywords) ?? []
        )
    }

    func customKeywords(forTerm term: String?) -> [CustomOpportunityKeyword] {
        guard let term else { return opportunityKeywords }
        let normalized = AnalyticsCore.normalizedTerm(term)
        guard !normalized.isEmpty else { return opportunityKeywords }
        return opportunityKeywords.filter { AnalyticsCore.normalizedTerm($0.term) == normalized }
    }

    func researchVideos(for topic: String?) -> [Video] {
        guard let topic, !AnalyticsCore.normalizedTerm(topic).isEmpty else { return videos }
        return videos.filter { $0.hasSearchTerm(topic) }
    }

    private static func buildIndices(
        creators: [Creator],
        nicheCreators: [SavedNicheCreator]
    ) -> (tracking: [AccountKey: (content: Bool, ads: Bool)], followers: [AccountKey: Int], estimates: [EstimateKey: Int]) {
        var tracking: [AccountKey: (content: Bool, ads: Bool)] = [:]
        var followers: [AccountKey: Int] = [:]

        var estimates: [EstimateKey: (time: Double, count: Int?)] = [:]
        for niche in nicheCreators {
            guard let count = niche.followerEstimate else { continue }
            let source = SessionDataScope(session: niche.session)
            let scopes: [SessionDataScope?] = source.isAccount ? [nil, source, .allAccounts] : [nil, source]
            for scope in scopes {
                let key = EstimateKey(account: niche.accountKey, scope: scope)
                if let prior = estimates[key] {
                    if prior.time > niche.scrapedAt { continue }
                    if prior.time == niche.scrapedAt && prior.count != count {
                        estimates[key] = (prior.time, nil)
                        continue
                    }
                }
                estimates[key] = (niche.scrapedAt, count)
            }
        }
        for creator in creators {
            let state = (content: creator.tracksContent, ads: creator.tracksAds)
            for account in creator.accounts {
                if tracking[account.accountKey] == nil {
                    tracking[account.accountKey] = state
                }
                if let count = account.followerCount, count >= 0 {
                    followers[account.accountKey] = count
                }
            }
        }
        return (tracking, followers, estimates.compactMapValues(\.count))
    }

    func trackingState(platform: Platform, handle: CreatorHandle) -> (content: Bool, ads: Bool) {
        trackingByAccount[AccountKey(platform: platform, handle: handle)] ?? (false, false)
    }

    func followerCount(platform: Platform, handle: CreatorHandle, in scope: SessionDataScope? = nil) -> Int? {
        guard !handle.isPlaceholder else { return nil }
        let account = AccountKey(platform: platform, handle: handle)
        return followersByAccount[account] ?? estimates[EstimateKey(account: account, scope: scope)]
    }

    func punchAboveWeight(views: Int?, platform: Platform, handle: CreatorHandle, in scope: SessionDataScope? = nil) -> ViewsPerFollower? {
        ViewsPerFollower(views: views, followers: followerCount(platform: platform, handle: handle, in: scope))
    }

    func needsStats(_ video: Video, in scope: SessionDataScope? = nil) -> Bool {
        if video.views == nil || video.likes == nil || video.publishedAt == nil || video.postKey.observedCaption(video.title) == nil {
            return true
        }
        if video.handle.isPlaceholder { return video.platform == .youtube }
        return followerCount(platform: video.platform, handle: video.handle, in: scope) == nil
    }

    static func parseCompactFollowerCount(_ raw: String, for platform: Platform) -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let match = text.wholeMatch(of: /([0-9]+|[0-9]{1,3}(?:,[0-9]{3})+)(?:\.([0-9]+))?\s*([kmb])?(?:\s+(followers?|subscribers?))?/) else { return nil }
        if let unit = match.4, unit.hasPrefix("follower") != (platform == .tiktok) { return nil }
        let scale = switch match.3 {
        case "k": 3
        case "m": 6
        case "b": 9
        default: 0
        }
        let fraction = match.2 ?? ""
        guard fraction.dropFirst(scale).allSatisfy({ $0 == "0" }) else { return nil }
        let whole = match.1.replacingOccurrences(of: ",", with: "")
        return Int(whole + fraction.prefix(scale) + String(repeating: "0", count: max(0, scale - fraction.count)))
    }

    func video(_ key: PostKey, in scope: SessionDataScope) -> Video? {
        videos.first { $0.postKey == key }?.projected(in: scope)
    }

    func frozenFavoritePostIDs(forTerm term: String, window: RankingWindow, scope: SessionDataScope) -> Set<String> {
        let normalized = AnalyticsCore.normalizedTerm(term)
        guard !normalized.isEmpty else { return [] }
        return Set(videos.compactMap { video in
            guard video.favorite,
                  video.platform == window.platform,
                  let membership = video.membership(forTerm: normalized, window: window, scope: scope),
                  membership.status == .dropped else {
                return nil
            }
            return video.postId
        })
    }

    func windowPartition(forTerm term: String, window: RankingWindow, scope: SessionDataScope) -> WindowPartition {
        let query = AnalyticsCore.normalizedTerm(term)
        guard !query.isEmpty else { return .empty }
        let matching = videos.compactMap { $0.projected(in: scope) }
            .filter { $0.matchesTerm(query, in: scope, includeHandle: true) }
        return windowPartition(forTerm: query, window: window, videos: matching, scope: scope)
    }

    func windowPartition(
        forTerm term: String,
        window: RankingWindow,
        videos: [Video],
        scope: SessionDataScope? = nil
    ) -> WindowPartition {
        let normalized = AnalyticsCore.normalizedTerm(term)
        var visible: [Video] = []
        var hiddenCount = 0
        var droppedFavs: [Video] = []

        for var video in videos where video.platform == window.platform {
            video.listedWindow = window
            let membership = video.membership(forTerm: normalized, window: window, scope: scope)
            if membership?.status == .top50 || video.hasVisibleLegacyObservation(forTerm: normalized, window: window, scope: scope) {
                visible.append(video)
            } else if membership?.status == .top100 {
                hiddenCount += 1
            } else if membership?.status == .dropped && video.favorite {
                droppedFavs.append(video)
            }
        }

        visible.sort { lhs, rhs in
            let lRank = lhs.membership(forTerm: normalized, window: window, scope: scope)?.currentRank
            let rRank = rhs.membership(forTerm: normalized, window: window, scope: scope)?.currentRank
            switch (lRank, rRank) {
            case let (l?, r?):
                if l != r { return l < r }
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                break
            }
            return Video.byViewsThenKey(lhs, rhs)
        }

        return WindowPartition(
            visibleTop50: Array(visible.prefix(RankingWindow.visibleLimit)),
            hiddenTop100Count: hiddenCount,
            droppedFavorites: droppedFavs
        )
    }

    func scoped(to scope: SessionDataScope) -> Library {
        Library(
            mediaFolder: mediaFolder,
            playlists: playlists,
            creators: creators,
            videos: videos.compactMap { $0.projected(in: scope) },
            outliers: [], // Global cohort outliers are invalid for a scoped population.
            nicheSuggestions: nicheSuggestions.filter { scope.matches($0.session) },
            nicheCreators: nicheCreators.filter { scope.matches($0.session) },
            activeTopics: activeTopics,
            savedNiches: savedNiches,
            savedTopicRevisions: savedTopicRevisions,
            batchTopicRevisions: batchTopicRevisions,
            archivedTopics: archivedTopics,
            opportunityKeywords: opportunityKeywords
        )
    }
}

struct SavedNicheSuggestion: Decodable, Identifiable, Sendable {
    let platform: Platform
    let query, suggestion: String
    let session: SessionContext
    let position: Int
    let scrapedAt: Double
    var id: String { "\(platform.rawValue):\(query):\(session.modeKey):\(session.label ?? ""):\(suggestion)" }

    private enum CodingKeys: String, CodingKey {
        case platform, query, suggestion, sessionMode, sessionLabel, position, scrapedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = try c.decode(Platform.self, forKey: .platform)
        query = try c.decode(String.self, forKey: .query)
        suggestion = try c.decode(String.self, forKey: .suggestion)
        session = SessionContext(
            mode: try c.decodeIfPresent(String.self, forKey: .sessionMode),
            label: try c.decodeIfPresent(String.self, forKey: .sessionLabel)
        )
        position = try c.decode(Int.self, forKey: .position)
        scrapedAt = try c.decode(Double.self, forKey: .scrapedAt)
    }
}

struct SavedNicheCreator: Decodable, Identifiable, Sendable {
    let platform: Platform
    let query: String
    let handle: CreatorHandle
    let session: SessionContext
    let displayName, followers, bio: String?
    let position: Int
    let scrapedAt: Double
    var accountKey: AccountKey { AccountKey(platform: platform, handle: handle) }
    var followerEstimate: Int? { followers.flatMap { Library.parseCompactFollowerCount($0, for: platform) } }
    var id: String { "\(platform.rawValue):\(query):\(session.modeKey):\(session.label ?? ""):\(handle.canonical)" }

    private enum CodingKeys: String, CodingKey {
        case platform, query, handle, sessionMode, sessionLabel
        case displayName, followers, bio, position, scrapedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = try c.decode(Platform.self, forKey: .platform)
        query = try c.decode(String.self, forKey: .query)
        handle = try c.decode(CreatorHandle.self, forKey: .handle)
        session = SessionContext(
            mode: try c.decodeIfPresent(String.self, forKey: .sessionMode),
            label: try c.decodeIfPresent(String.self, forKey: .sessionLabel)
        )
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
        followers = try c.decodeIfPresent(String.self, forKey: .followers)
        bio = try c.decodeIfPresent(String.self, forKey: .bio)
        position = try c.decode(Int.self, forKey: .position)
        scrapedAt = try c.decode(Double.self, forKey: .scrapedAt)
    }
}

struct CatalogPlaylist: Decodable, Identifiable, Sendable {
    struct Member: Decodable, Sendable {
        let postId: String
        let saveAvailable: Bool
    }
    let id, channel, name, url: String
    let entries: [Member]
}

struct CreatorAccount: Decodable, Identifiable, Sendable {
    let platform: Platform
    let handle: CreatorHandle
    let followerCount: Int?
    let lastAttempt, lastAccountCheck: Double?
    let lastStatus, lastScope, lastReason: String?
    var accountKey: AccountKey { AccountKey(platform: platform, handle: handle) }
    var id: AccountKey { accountKey }
    var platformLabel: String { platform.displayName }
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

struct CatalogQuote: Identifiable {
    struct ID: Hashable {
        let post: PostKey
        let comment: String
    }

    let video: Video
    let comment: SavedComment
    let topic: String?
    var id: ID { ID(post: video.postKey, comment: comment.id) }

    static func ranked(in videos: [Video], topic: String?, matching: (CatalogQuote) -> Bool = { _ in true }) -> [Self] {
        var quotes: [Self] = []
        for video in videos {
            for comment in video.usableComments {
                let quote = Self(video: video, comment: comment, topic: topic ?? video.topic)
                if matching(quote) { quotes.append(quote) }
            }
        }
        return quotes.sorted { lhs, rhs in
            let left = lhs.comment.likes ?? -1
            let right = rhs.comment.likes ?? -1
            if left != right { return left > right }
            return (lhs.video.platform.rawValue, lhs.video.postId, lhs.comment.id)
                < (rhs.video.platform.rawValue, rhs.video.postId, rhs.comment.id)
        }
    }
}

struct VideoSnapshot: Decodable, Equatable, Identifiable, Sendable {
    let checkedAt: Double
    let views: Int?
    let likes: Int?
    let comments: Int?
    let shares: Int?

    var id: Double { checkedAt }
    var date: Date { Date(timeIntervalSince1970: checkedAt) }
}

struct RankSnapshot: Decodable, Equatable, Identifiable, Sendable {
    let term: String
    let window: RankingWindow
    let session: SessionContext
    let scrapedAt: Double
    let rank: Int

    private enum CodingKeys: String, CodingKey {
        case term, window, sessionMode, sessionLabel, scrapedAt, rank
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        term = try c.decode(String.self, forKey: .term)
        window = try c.decode(RankingWindow.self, forKey: .window)
        session = SessionContext(
            mode: try c.decodeIfPresent(String.self, forKey: .sessionMode),
            label: try c.decodeIfPresent(String.self, forKey: .sessionLabel)
        )
        scrapedAt = try c.decode(Double.self, forKey: .scrapedAt)
        rank = try c.decode(Int.self, forKey: .rank)
    }

    struct ID: Hashable {
        let term: String
        let window: RankingWindow
        let scope: SessionDataScope
        let scrapedAt: Double
    }

    var id: ID {
        ID(term: AnalyticsCore.normalizedTerm(term), window: window, scope: SessionDataScope(session: session), scrapedAt: scrapedAt)
    }

    static func dayCount(in points: [RankSnapshot]) -> Int {
        Set(points.map { ($0.scrapedAt / 86_400).rounded(.down) }).count
    }

    var isValid: Bool {
        RankingWindow.positions.contains(rank) && ObservationTime.unixSeconds(scrapedAt) != nil
    }

    var date: Date { Date(timeIntervalSince1970: scrapedAt) }
}

struct WindowMembership: Decodable, Equatable, Identifiable, Sendable {
    let term: String
    let window: RankingWindow
    let session: SessionContext
    let status: WindowMembershipStatus
    let currentRank: Int?
    let previousRank: Int?
    let rankDelta: Int?
    let bestRank: Int?
    let firstSeenAt: Double
    let lastSeenAt: Double
    let daysSeen: Int

    private enum CodingKeys: String, CodingKey {
        case term, window, sessionMode, sessionLabel, status
        case currentRank, previousRank, rankDelta, bestRank
        case firstSeenAt, lastSeenAt, daysSeen
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        term = try c.decode(String.self, forKey: .term)
        window = try c.decode(RankingWindow.self, forKey: .window)
        session = SessionContext(
            mode: try c.decodeIfPresent(String.self, forKey: .sessionMode),
            label: try c.decodeIfPresent(String.self, forKey: .sessionLabel)
        )
        status = try c.decode(WindowMembershipStatus.self, forKey: .status)
        func position(_ key: CodingKeys) throws -> Int? {
            try c.decodeIfPresent(Int.self, forKey: key).flatMap { RankingWindow.positions.contains($0) ? $0 : nil }
        }
        currentRank = status == .dropped ? nil : try position(.currentRank)
        previousRank = try position(.previousRank)
        bestRank = try position(.bestRank)
        let maxChange = RankingWindow.trackedLimit - 1
        rankDelta = status == .dropped ? nil : try c.decodeIfPresent(Int.self, forKey: .rankDelta).flatMap { (-maxChange...maxChange).contains($0) ? $0 : nil }
        firstSeenAt = try c.decode(Double.self, forKey: .firstSeenAt)
        lastSeenAt = try c.decode(Double.self, forKey: .lastSeenAt)
        daysSeen = try c.decode(Int.self, forKey: .daysSeen)
    }

    var id: String { "\(term):\(window.rawValue):\(session.modeKey):\(session.label ?? "")" }
}

struct Creator: Decodable, Identifiable, Sendable {
    let id, displayName: String
    let tracksContent: Bool
    let tracksAds: Bool
    let effectiveOutreach: CreatorOutreachStatus
    let outreachNotes: String?
    let accounts: [CreatorAccount]

    private enum CodingKeys: String, CodingKey {
        case id, displayName, tracked, trackContent, trackAds
        case outreachStatus, outreachNotes, accounts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        let legacyTracked = try c.decodeIfPresent(Bool.self, forKey: .tracked) ?? true
        tracksContent = try c.decodeIfPresent(Bool.self, forKey: .trackContent) ?? legacyTracked
        tracksAds = try c.decodeIfPresent(Bool.self, forKey: .trackAds) ?? legacyTracked
        let rawOutreach = try c.decodeIfPresent(String.self, forKey: .outreachStatus) ?? CreatorOutreachStatus.prospect.rawValue
        effectiveOutreach = CreatorOutreachStatus(rawValue: rawOutreach) ?? .prospect
        outreachNotes = try c.decodeIfPresent(String.self, forKey: .outreachNotes)
        accounts = try c.decodeIfPresent([CreatorAccount].self, forKey: .accounts) ?? []
    }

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
    var platformSummary: String {
        let names = accounts.map(\.platformLabel).uniqued()
        return names.isEmpty ? "No linked accounts" : names.joined(separator: " · ")
    }
}

struct DatedCount: Decodable, Sendable {
    let value: Int
    let checkedAt: Double
}

struct LatestTotals: Decodable, Sendable {
    let views, likes, comments, shares: DatedCount?
    var measured: Self {
        func valid(_ count: DatedCount?) -> DatedCount? { count.flatMap { $0.value >= 0 ? $0 : nil } }
        return Self(views: valid(views), likes: valid(likes), comments: valid(comments), shares: valid(shares))
    }
}

struct Video: Decodable, Identifiable, Sendable {
    let platform: Platform
    let postId, creatorId: String
    let handle: CreatorHandle
    private(set) var session: SessionContext
    private(set) var title, topic: String?
    let thumbnailPath, thumbnailUrl: String?
    let localMedia: LocalMedia
    let brand, creativeFormat, creativeStyle, hookType, ctaText: String?
    let deconstruction: CreativeDeconstruction?
    let movieIdentity: String?
    private let analysisMovieIdentity: String?
    private let analysisMoviePath: String?
    var analysisForCurrentMovie: CreativeDeconstruction? {
        if let analysisMovieIdentity, analysisMovieIdentity != movieIdentity || analysisMoviePath == nil { return nil }
        guard downloaded, let analysisMoviePath else { return deconstruction }
        return analysisMoviePath == moviePath ? deconstruction : nil
    }
    private(set) var checkedAt: Double
    private(set) var adDisclosedAt: Double?
    private(set) var lastObservedAt: Double
    private(set) var firstObservedAt: Double?
    private(set) var daysActive: Int?
    private(set) var observationCount: Int?
    private(set) var viewsPerDay: Double?
    private(set) var momentum: ViewMomentum?
    let adOverrideState: AdOverrideState
    let favorite: Bool
    private(set) var publishedAt: Double?
    private(set) var hashtags: [String]
    private(set) var latestTotals: LatestTotals?
    private(set) var metrics: EngagementMetrics
    let savedComments: [SavedComment]?
    private(set) var snapshots: [VideoSnapshot]?
    private(set) var observedSessions: [SessionContext]
    private(set) var windowMemberships: [WindowMembership]
    private(set) var rankHistory: [RankSnapshot]

    private struct WindowRemoval: Decodable, Sendable {
        let term: String
        let window: RankingWindow
        let sessionMode: String
        let sessionLabel: String?
        var session: SessionContext { SessionContext(mode: sessionMode, label: sessionLabel) }
    }

    private var windowRemovals: [WindowRemoval]

    private struct ScopedMetrics: Decodable, Sendable {
        let latestTotals: LatestTotals?
        let allAccounts: Bool
        let sessionMode: String
        let sessionLabel: String?
        let firstObservedAt: Double
        let adDisclosedAt: Double?
        let lastObservedAt: Double?
        let observationCount: Int
        let previousViews: Int?
        let previousViewsAt: Double?
        let viewsPerDay: Double?
        let publishedAt: Double?
        let title, topic: String?
        let hashtags: [String]
        let snapshots: [VideoSnapshot]

        var session: SessionContext { SessionContext(mode: sessionMode, label: sessionLabel) }
    }

    private var scopedMetrics: [ScopedMetrics]
    var searchTerms: [String] {
        ([topic].compactMap { $0 } + scopedMetrics.filter { !$0.allAccounts }.compactMap(\.topic) + windowMemberships.map(\.term))
            .map(\.trimmingUnicodeWhitespace)
            .filter { !$0.isEmpty }
    }

    func hasSearchTerm(_ term: String) -> Bool {
        let key = AnalyticsCore.normalizedTerm(term)
        return searchTerms.contains { AnalyticsCore.normalizedTerm($0) == key }
    }

    private struct SavedAnalysis: Decodable {
        let value: CreativeDeconstruction
        let sourceMoviePath: String?
        let sourceMovieIdentity: String?

        enum CodingKeys: CodingKey { case sourceMoviePath, sourceMovieIdentity }

        init(from decoder: any Decoder) throws {
            value = try CreativeDeconstruction(from: decoder)
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sourceMoviePath = try container.decodeIfPresent(String.self, forKey: .sourceMoviePath)
            sourceMovieIdentity = try container.decodeIfPresent(String.self, forKey: .sourceMovieIdentity)
        }
    }

    private struct WireObservedSession: Decodable {
        let sessionMode: String?
        let sessionLabel: String?
    }

    private enum CodingKeys: String, CodingKey {
        case platform, postId, creatorId, handle
        case sessionMode, sessionLabel
        case title, topic, thumbnailPath, thumbnailUrl, moviePath, movieIdentity, downloaded
        case brand, creativeFormat, creativeStyle, hookType, ctaText, deconstructionJson
        case checkedAt, adDisclosedAt, lastObservedAt, firstObservedAt, daysActive, observationCount, viewsPerDay
        case previousViews, previousViewsAt, viewsDelta
        case adOverride, favorite, publishedAt, hashtags
        case likes, comments, shares, views, latestTotals
        case savedComments, snapshots, observedSessions, windowMemberships, windowRemovals, rankHistory, scopedMetrics
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        platform = try c.decode(Platform.self, forKey: .platform)
        postId = try c.decode(String.self, forKey: .postId)
        creatorId = try c.decode(String.self, forKey: .creatorId)
        handle = try c.decode(CreatorHandle.self, forKey: .handle)
        session = SessionContext(
            mode: try c.decodeIfPresent(String.self, forKey: .sessionMode),
            label: try c.decodeIfPresent(String.self, forKey: .sessionLabel)
        )
        title = try c.decodeIfPresent(String.self, forKey: .title)
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        thumbnailPath = try c.decodeIfPresent(String.self, forKey: .thumbnailPath)
        thumbnailUrl = try c.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        let isDownloaded = try c.decodeIfPresent(Bool.self, forKey: .downloaded) ?? false
        let rawMoviePath = try c.decodeIfPresent(String.self, forKey: .moviePath)
        localMedia = LocalMedia(downloaded: isDownloaded, moviePath: rawMoviePath)
        movieIdentity = localMedia.isDownloaded ? try c.decodeIfPresent(String.self, forKey: .movieIdentity) : nil

        brand = try c.decodeIfPresent(String.self, forKey: .brand)
        creativeFormat = try c.decodeIfPresent(String.self, forKey: .creativeFormat)
        creativeStyle = try c.decodeIfPresent(String.self, forKey: .creativeStyle)
        hookType = try c.decodeIfPresent(String.self, forKey: .hookType)
        ctaText = try c.decodeIfPresent(String.self, forKey: .ctaText)
        if let rawJson = try c.decodeIfPresent(String.self, forKey: .deconstructionJson),
           let data = rawJson.data(using: .utf8) {
            let saved = try? JSONDecoder().decode(SavedAnalysis.self, from: data)
            deconstruction = saved?.value
            analysisMovieIdentity = saved?.sourceMovieIdentity
            analysisMoviePath = saved?.sourceMoviePath
        } else {
            deconstruction = nil
            analysisMovieIdentity = nil
            analysisMoviePath = nil
        }

        checkedAt = try c.decode(Double.self, forKey: .checkedAt)
        adDisclosedAt = try c.decodeIfPresent(Double.self, forKey: .adDisclosedAt)
        lastObservedAt = try c.decodeIfPresent(Double.self, forKey: .lastObservedAt) ?? checkedAt
        firstObservedAt = try c.decodeIfPresent(Double.self, forKey: .firstObservedAt)
        daysActive = try c.decodeIfPresent(Int.self, forKey: .daysActive)
        observationCount = try c.decodeIfPresent(Int.self, forKey: .observationCount)
        viewsPerDay = try c.decodeIfPresent(Double.self, forKey: .viewsPerDay)
        switch try c.decodeIfPresent(Bool.self, forKey: .adOverride) {
        case .some(true): adOverrideState = .ad
        case .some(false): adOverrideState = .organic
        case .none: adOverrideState = .auto
        }
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        publishedAt = try c.decodeIfPresent(Double.self, forKey: .publishedAt)
        hashtags = try c.decodeIfPresent([String].self, forKey: .hashtags) ?? []
        let totals = try c.decodeIfPresent(LatestTotals.self, forKey: .latestTotals)
        let observedViews = try c.decodeIfPresent(Int.self, forKey: .views)
        latestTotals = totals?.measured
        metrics = EngagementMetrics(
            views: observedViews,
            likes: try c.decodeIfPresent(Int.self, forKey: .likes),
            comments: try c.decodeIfPresent(Int.self, forKey: .comments),
            shares: try c.decodeIfPresent(Int.self, forKey: .shares)
        )
        if Self.onlyInvalidViews(observedViews, total: totals?.views) {
            // Older exports may omit the total and still carry a valid delta or daily rate.
            momentum = nil
            viewsPerDay = nil
        } else {
            let currentViews = latestTotals?.views?.value ?? metrics.views
            momentum = ViewMomentum(
                previousViews: try c.decodeIfPresent(Int.self, forKey: .previousViews),
                previousViewsAt: try c.decodeIfPresent(Double.self, forKey: .previousViewsAt),
                currentViews: currentViews,
                measuredAt: latestTotals?.views?.checkedAt ?? checkedAt,
                legacyDelta: currentViews == nil ? try c.decodeIfPresent(Int.self, forKey: .viewsDelta) : nil
            )
        }
        savedComments = try c.decodeIfPresent([SavedComment].self, forKey: .savedComments)
        snapshots = try c.decodeIfPresent([VideoSnapshot].self, forKey: .snapshots)
        scopedMetrics = try c.decodeIfPresent([ScopedMetrics].self, forKey: .scopedMetrics) ?? []
        let wireSessions = try c.decodeIfPresent([WireObservedSession].self, forKey: .observedSessions) ?? []
        let decodedSessions = wireSessions.map { SessionContext(mode: $0.sessionMode, label: $0.sessionLabel) }
        observedSessions = decodedSessions.isEmpty ? [session] : decodedSessions
        windowMemberships = try c.decodeIfPresent([WindowMembership].self, forKey: .windowMemberships) ?? []
        windowRemovals = try c.decodeIfPresent([WindowRemoval].self, forKey: .windowRemovals) ?? []
        let ranks = try c.decodeIfPresent([RankSnapshot].self, forKey: .rankHistory) ?? []
        rankHistory = ranks.filter(\.isValid).uniqued(by: \.id)
    }

    var postKey: PostKey { PostKey(platform: platform, postId: postId) }
    private static func onlyInvalidViews(_ observed: Int?, total: DatedCount?) -> Bool {
        let counts = [observed, total?.value].compactMap { $0 }
        return !counts.isEmpty && counts.allSatisfy { $0 < 0 }
    }

    var accountKey: AccountKey { AccountKey(platform: platform, handle: handle) }
    var id: PostKey { postKey }
    var name: String { title ?? topic ?? "Post \(postId)" }
    var sessionBadgeLabel: String { session.badgeLabel }

    var views: Int? { latestTotals?.views?.value ?? metrics.views }
    // Visit the current measurement last so it wins a same-time correction in either chart.
    func forEachViewMeasurement(_ observe: (Int, Double) -> Void) {
        for snapshot in snapshots ?? [] {
            if let views = snapshot.views, views >= 0 { observe(views, snapshot.checkedAt) }
        }
        if let views { observe(views, viewMeasurementTime) }
    }

    var viewMeasurementTime: Double { latestTotals?.views?.checkedAt ?? checkedAt }
    var likes: Int? { latestTotals?.likes?.value ?? metrics.likes }
    var comments: Int? { latestTotals?.comments?.value ?? metrics.comments }
    var shares: Int? { latestTotals?.shares?.value ?? metrics.shares }
    var likeRate: Double? { metrics.likeRate }

    var downloaded: Bool { localMedia.isDownloaded }
    var moviePath: String? { localMedia.path }
    var usableComments: [SavedComment] {
        (savedComments ?? []).filter { CommentOpportunityAnalyzer.isProcessable($0.text) }
    }
    var parsedDeconstruction: CreativeDeconstruction? { analysisForCurrentMovie }
    var previousViews: Int? { momentum?.previousViews }
    var viewsDelta: Int? { momentum?.viewsDelta }
    var viewsDeltaPercent: Double? { momentum?.viewsDeltaPercent }
    var adOverride: Bool? {
        switch adOverrideState {
        case .auto: nil
        case .ad: true
        case .organic: false
        }
    }

    var platformLabel: String { platform.displayName }
    // Downloading a catalog entry must not turn an inferred format into URL evidence.
    var downloadURL: URL? { platform.postURL(postId: postId, handle: handle) }

    var marketingFormat: String? {
        platform == .youtube ? creativeStyle : creativeFormat
    }

    var isYouTubeShort: Bool {
        ContentClassifier.isYouTubeShort(
            platform: platform,
            creativeFormat: creativeFormat,
            handle: handle,
            hashtags: hashtags,
            title: title
        )
    }

    // The same video can be listed in different windows for different terms.
    fileprivate(set) var listedWindow: RankingWindow?
    var resultWindow: RankingWindow { listedWindow ?? rankingWindow }

    static func byViewsThenKey(_ lhs: Video, _ rhs: Video) -> Bool {
        let left = lhs.views ?? -1
        let right = rhs.views ?? -1
        if left != right { return left > right }
        return (lhs.platform.rawValue, lhs.postId) < (rhs.platform.rawValue, rhs.postId)
    }

    var rankingWindow: RankingWindow {
        switch platform {
        case .tiktok: .tiktok
        case .youtube: isYouTubeShort ? .youtubeShorts : .youtubeLong
        }
    }

    /// Assign a scoped post once in cross-format summaries, even if it ranks in both windows.
    func summaryWindow(normalizedTerm: String?) -> RankingWindow {
        guard platform == .youtube, let normalizedTerm else { return rankingWindow }
        var active = Set<RankingWindow>(), dropped = Set<RankingWindow>()
        for entry in windowMemberships where entry.window.platform == .youtube
            && AnalyticsCore.normalizedTerm(entry.term) == normalizedTerm {
            if entry.status == .dropped { dropped.insert(entry.window) }
            else { active.insert(entry.window) }
        }
        let windows = active.isEmpty ? dropped : active
        if windows.count == 1, let window = windows.first { return window }
        return rankingWindow
    }

    var allObservedSessions: [SessionContext] {
        let seriesSessions = scopedMetrics.compactMap { $0.allAccounts ? nil : $0.session }
        return (observedSessions + [session] + seriesSessions + windowMemberships.map(\.session)).uniqued()
    }

    func observedIn(_ scope: SessionDataScope) -> Bool {
        allObservedSessions.contains { scope.matches($0) }
    }

    /// Include a post in the scope picker when any session's title, topic or metrics match the screen.
    func matchesInAnySession(_ predicate: (Video) -> Bool) -> Bool {
        if predicate(self) { return true }
        return scopedMetrics.contains { series in
            !series.allAccounts && projected(in: SessionDataScope(session: series.session)).map(predicate) == true
        }
    }

    func projected(in scope: SessionDataScope) -> Video? {
        let sessions = allObservedSessions
        guard sessions.contains(where: scope.matches) else { return nil }
        var result = self
        result.scopedMetrics = scopedMetrics.filter { scope.matches($0.session) && (!$0.allAccounts || scope == .allAccounts) }
        result.observedSessions = observedSessions.filter(scope.matches)
        result.windowMemberships = windowMemberships.filter { scope.matches($0.session) }
        result.rankHistory = rankHistory.filter { scope.matches($0.session) }
        result.windowRemovals = windowRemovals.filter { scope.matches($0.session) }

        var series = scopedMetrics.first {
            $0.allAccounts == (scope == .allAccounts) && scope.matches($0.session)
        }
        if series == nil && scope == .allAccounts,
           Set(sessions.filter(scope.matches).map(SessionDataScope.init(session:))).count == 1 {
            series = scopedMetrics.first { !$0.allAccounts && scope.matches($0.session) }
        }
        if let series, let latest = series.snapshots.last {
            result.session = series.session
            result.title = series.title
            result.topic = series.topic
            result.hashtags = series.hashtags
            result.publishedAt = series.publishedAt
            result.checkedAt = latest.checkedAt
            result.adDisclosedAt = series.adDisclosedAt
            result.lastObservedAt = series.lastObservedAt ?? latest.checkedAt
            result.firstObservedAt = series.firstObservedAt
            let elapsed = result.lastObservedAt - series.firstObservedAt
            result.daysActive = elapsed >= 0 ? Int(exactly: (elapsed / 86_400).rounded(.down)) : nil
            result.observationCount = series.observationCount
            result.viewsPerDay = Self.onlyInvalidViews(latest.views, total: series.latestTotals?.views) ? nil : series.viewsPerDay
            result.latestTotals = series.latestTotals?.measured
            result.metrics = EngagementMetrics(views: latest.views, likes: latest.likes, comments: latest.comments, shares: latest.shares)
            result.momentum = ViewMomentum(previousViews: series.previousViews, previousViewsAt: series.previousViewsAt,
                                           currentViews: result.views, measuredAt: result.viewMeasurementTime)
            result.snapshots = series.snapshots
        } else if !sessions.allSatisfy(scope.matches) {
            // Older CLI payloads identify the latest observation but do not label its history.
            guard scope.matches(session) else { return nil }
            result.latestTotals = nil
            result.lastObservedAt = checkedAt
            result.adDisclosedAt = nil
            result.momentum = nil
            result.viewsPerDay = nil
            result.snapshots = nil
            result.firstObservedAt = nil
            result.daysActive = nil
            result.observationCount = nil
        }
        return result
    }

    func matchesTerm(_ term: String, in scope: SessionDataScope, includeHandle: Bool = false) -> Bool {
        if AnalyticsCore.video(self, matchesTerm: term, includeHandle: includeHandle) { return true }
        guard scope == .allAccounts else { return false }
        return allObservedSessions.filter(scope.matches).contains { session in
            projected(in: SessionDataScope(session: session)).map {
                AnalyticsCore.video($0, matchesTerm: term, includeHandle: includeHandle)
            } == true
        }
    }

    fileprivate func hasVisibleLegacyObservation(forTerm term: String, window: RankingWindow, scope: SessionDataScope?) -> Bool {
        let combined = scope == nil || scope == .allAccounts
        return allObservedSessions.contains { session in
            guard scope?.matches(session) != false else { return false }
            let account = SessionDataScope(session: session)
            guard !windowMemberships.contains(where: { AnalyticsCore.normalizedTerm($0.term) == term && account.matches($0.session) }),
                  !wasRemoved(forTerm: term, window: window, scope: account),
                  let observation = projected(in: account), observation.rankingWindow == window else { return false }
            return !combined || allObservedSessions.count == 1 || AnalyticsCore.video(observation, matchesTerm: term, includeHandle: true)
        }
    }

    func wasRemoved(forTerm term: String, window: RankingWindow, scope: SessionDataScope?) -> Bool {
        windowRemovals.contains { removal in
            AnalyticsCore.normalizedTerm(removal.term) == AnalyticsCore.normalizedTerm(term)
                && removal.window == window
                && (scope.map { $0.matches(removal.session) } ?? true)
        }
    }

    func membership(forTerm term: String, window: RankingWindow, scope: SessionDataScope? = nil) -> WindowMembership? {
        let normalized = AnalyticsCore.normalizedTerm(term)
        return windowMemberships.filter { m in
            AnalyticsCore.normalizedTerm(m.term) == normalized
                && m.window == window
                && (scope.map { $0.matches(m.session) } ?? true)
        }.min { lhs, rhs in
            if (lhs.status == .dropped) != (rhs.status == .dropped) { return rhs.status == .dropped }
            let l = lhs.currentRank ?? Int.max
            let r = rhs.currentRank ?? Int.max
            if l != r { return l < r }
            if lhs.lastSeenAt != rhs.lastSeenAt { return lhs.lastSeenAt > rhs.lastSeenAt }
            return lhs.id < rhs.id
        }
    }

    func rankHistory(forTerm term: String, window: RankingWindow, scope: SessionDataScope? = nil) -> [RankSnapshot] {
        let normalized = AnalyticsCore.normalizedTerm(term)
        return rankHistory.filter { snap in
            AnalyticsCore.normalizedTerm(snap.term) == normalized
                && snap.window == window
                && (scope.map { $0.matches(snap.session) } ?? true)
        }
        .sorted { $0.scrapedAt < $1.scrapedAt }
    }

    func rankHistory(for membership: WindowMembership) -> [RankSnapshot] {
        rankHistory(forTerm: membership.term, window: membership.window, scope: SessionDataScope(session: membership.session))
    }

    func daysSeen(forTerm term: String, window: RankingWindow, scope: SessionDataScope? = nil) -> Int {
        if let m = membership(forTerm: term, window: window, scope: scope) {
            return max(1, m.daysSeen)
        }
        return max(1, RankSnapshot.dayCount(in: rankHistory(forTerm: term, window: window, scope: scope)))
    }

    func isDroppedFavorite(forTerm term: String? = nil, window: RankingWindow? = nil) -> Bool {
        guard favorite else { return false }
        if let term, let window {
            return membership(forTerm: term, window: window)?.status == .dropped
        }
        return !windowMemberships.isEmpty && windowMemberships.allSatisfy { $0.status == .dropped }
    }
}

struct Outlier: Decodable, Identifiable, Sendable {
    let platform: Platform
    let creatorId, topic, kind, metric, age: String
    let handle: CreatorHandle
    let median, peerMedian: Double
    let peerCount: Int
    let posts: [String]
    var id: [String] { [platform.rawValue, creatorId, kind, topic, metric, age] }
}

enum DownloadFilter: String, CaseIterable {
    case all = "All videos", saved = "Downloaded", missing = "Not downloaded"
}

extension Collection where Element == Video {
    var searchTermChoices: [String] {
        flatMap(\.searchTerms)
            .uniqued(by: AnalyticsCore.normalizedTerm)
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

struct PlaylistDownloadChoices {
    let availability: [String: Bool]
    let eligible: Set<PostKey>
    let availableCount: Int

    init(playlist: CatalogPlaylist?, rows: [Video], visible: [Video]) {
        let entries = playlist?.entries ?? []
        let availability = Dictionary(entries.map { ($0.postId, $0.saveAvailable) }, uniquingKeysWith: { _, latest in latest })
        self.availability = availability
        let available = availability.isEmpty ? Set<PostKey>() : Set(rows.lazy.filter {
            $0.platform == .tiktok && !$0.downloaded && availability[$0.postId] == true
        }.map(\.id))
        availableCount = available.count
        eligible = available.isEmpty ? [] : available.intersection(visible.lazy.map(\.id))
    }

    func selectedPosts(from visible: [Video], chosen: Set<PostKey>) -> [Video] {
        guard !chosen.isEmpty, !eligible.isEmpty else { return [] }
        return visible.filter { eligible.contains($0.id) && chosen.contains($0.id) }
    }
}

struct GalleryFilter {
    var playlistID: String?
    var creatorID: String?
    var platform: Platform?
    var formatFilter: ScorecardFormatFilter = .all
    var searchText = ""
    var searchTerm: String?
    var hashtag: String?
    var downloads = DownloadFilter.all
    var outliersOnly = false

    func scope(_ library: Library) -> [Video] {
        if let playlistID {
            let byPostID = Dictionary(
                library.videos.filter { $0.platform == .tiktok }.map { ($0.postId, $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            return library.playlists.first { $0.id == playlistID }?.entries.compactMap { byPostID[$0.postId] } ?? []
        }
        return library.videos.filter { video in
            (creatorID == nil || video.creatorId == creatorID)
                && (platform == nil || video.platform == platform)
        }
    }

    func searchTerms(in library: Library) -> [String] {
        scope(library).searchTermChoices
    }

    struct PickerChoices: Equatable {
        let terms, tags: [String]
        let term, tag: String?
    }

    func pickerChoices(in rows: [Video]) -> PickerChoices {
        let terms = rows.searchTermChoices
        let key = searchTerm.map(AnalyticsCore.normalizedTerm)
        let term = key.flatMap { key in terms.first { AnalyticsCore.normalizedTerm($0) == key } }
        let matchingRows = term.map { term in rows.filter { $0.hasSearchTerm(term) } } ?? rows
        let tags = Set(matchingRows.flatMap(\.hashtags)).sorted()
        return PickerChoices(terms: terms, tags: tags, term: term, tag: hashtag.flatMap { tags.contains($0) ? $0 : nil })
    }

    mutating func reconcile(_ choices: PickerChoices) {
        searchTerm = choices.term
        hashtag = choices.tag
    }

    func apply(to library: Library) -> [Video] {
        apply(to: scope(library), outliers: library.outliers)
    }

    func apply(to rows: [Video], outliers: @autoclosure () -> [Outlier]) -> [Video] {
        let flagged = outliersOnly ? Set(outliers().flatMap { outlier in
            outlier.posts.map { PostKey(platform: outlier.platform, postId: $0) }
        }) : []
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return rows.filter { video in
            let formatMatches: Bool = switch formatFilter {
            case .all: true
            case .tiktok: video.platform == .tiktok
            case .ytShorts: video.platform == .youtube && video.isYouTubeShort
            case .ytLong: video.platform == .youtube && !video.isYouTubeShort
            }
            let termMatches = searchTerm.map(video.hasSearchTerm) ?? true
            let queryMatches: Bool
            if query.isEmpty {
                queryMatches = true
            } else {
                let inName = video.name.lowercased().contains(query)
                let inTopic = video.searchTerms.contains { $0.lowercased().contains(query) }
                let inHandle = !video.handle.isEmpty && video.handle.display.lowercased().contains(query)
                let inBrand = video.brand?.lowercased().contains(query) == true
                let inHook = video.resolvedHookType?.lowercased().contains(query) == true
                let inTags = video.hashtags.contains { ("#" + $0.lowercased()).contains(query) }
                queryMatches = inName || inTopic || inHandle || inBrand || inHook || inTags
            }
            return formatMatches
                && termMatches
                && queryMatches
                && (hashtag.map(video.hashtags.contains) ?? true)
                && (downloads == .all || video.downloaded == (downloads == .saved))
                && (!outliersOnly || flagged.contains(video.postKey))
        }
    }
}

enum CatalogTool {
    static func run(_ arguments: [String]) async throws -> Data {
        let options = CommandLine.arguments
        var catalogArguments: [String] = []
        if let index = options.firstIndex(of: "--database"), options.indices.contains(index + 1) {
            catalogArguments = ["--database", options[index + 1]]
        }
        // Foundation treats argv as filesystem strings. JSON preserves arbitrary catalog text.
        return try await CatalogClient.withTempJSONFile(catalogArguments + arguments) { file in
            try await runRequest(file)
        }
    }

    private static func runRequest(_ file: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            guard let executable = Bundle.main.url(forAuxiliaryExecutable: "sm-analysis") else {
                throw CocoaError(.executableNotLoadable)
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = ["creator-request", file.path]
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
