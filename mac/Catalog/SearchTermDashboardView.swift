import SwiftUI
import UniformTypeIdentifiers

enum SavedNicheStore {
    private static let key = "SMAnalysis.savedNiches"

    static func load() -> Set<String> {
        let arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ niches: Set<String>) {
        UserDefaults.standard.set(Array(niches).sorted(), forKey: key)
    }
}

enum ArchivedTopicStore {
    private static let key = "SMAnalysis.archivedTopics"

    static func load() -> Set<String> {
        let arr = UserDefaults.standard.stringArray(forKey: key) ?? []
        return Set(arr.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
    }

    static func save(_ topics: Set<String>) {
        UserDefaults.standard.set(Array(topics).sorted(), forKey: key)
    }
}

enum YouTubeFormatTab: String, CaseIterable, Identifiable {
    case shorts = "Short-Form"
    case longForm = "Long-Form"
    case all = "All YouTube"

    var id: String { rawValue }
}

enum DashboardRecencyFilter: String, CaseIterable, Identifiable {
    case allTime = "All"
    case last90Days = "90d"
    case last30Days = "30d"

    var id: String { rawValue }
    var maxAgeSeconds: Double? {
        switch self {
        case .allTime: nil
        case .last90Days: 90 * 86_400
        case .last30Days: 30 * 86_400
        }
    }
}

enum DashboardVideoSort: String, CaseIterable, Identifiable {
    case outlier = "Outlier"
    case rising = "Rising (+Views)"
    case viewsPerDay = "Views / Day"
    case punchAboveWeight = "Views ÷ Followers"
    case newest = "Newest"
    case totalViews = "Total Views"

    var id: String { rawValue }
}

struct SearchTermDashboardView: View {
    let term: String
    let isSavedNiche: Bool
    let isArchived: Bool
    let library: Library
    let onToggleSavedNiche: () -> Void
    let onArchive: () -> Void
    let onRestore: () -> Void
    let onDelete: () -> Void
    let onOpenNicheExplorer: (String, NichePlatformFilter) -> Void
    let onOpenAdExplorer: (String, NichePlatformFilter) -> Void
    let onSetTracking: (String, String, Bool, Bool) async throws -> Void
    let onResolveYouTubeCreators: ([Video], String) async throws -> Int
    let onFetchFollowers: (String, [String]) async throws -> Int

    @State private var platformFilter: NichePlatformFilter = .tiktok
    @State private var youtubeFormatTab: YouTubeFormatTab = .longForm
    @State private var recencyFilter: DashboardRecencyFilter = .allTime
    @State private var videoSort: DashboardVideoSort = .outlier
    @State private var generatedBrief: CreativeBrief?
    @State private var generatingBrief = false
    @State private var resolvingCreators = false
    @State private var fetchingFollowers = false
    @State private var showDeleteConfirm = false
    @State private var inspectingVideo: Video?
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var normalizedTerm: String {
        term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func matchesTerm(_ video: Video) -> Bool {
        let q = normalizedTerm
        guard !q.isEmpty else { return false }
        let inTopic = video.topic?.lowercased().contains(q) == true
        let inTitle = video.title?.lowercased().contains(q) == true
        let inTags = video.hashtags.contains { $0.contains(q) }
        return inTopic || inTitle || inTags
    }

    private var allTermVideos: [Video] {
        library.videos.filter(matchesTerm)
    }

    private var platformVideos: [Video] {
        allTermVideos.filter { $0.platform == platformFilter.platformKey }
    }

    private var youtubeShortVideos: [Video] {
        platformVideos.filter(\.isYouTubeShort)
    }

    private var youtubeLongVideos: [Video] {
        platformVideos.filter { !$0.isYouTubeShort }
    }

    private var formatScopedVideos: [Video] {
        guard platformFilter == .youtube else { return platformVideos }
        switch youtubeFormatTab {
        case .shorts: return youtubeShortVideos
        case .longForm: return youtubeLongVideos
        case .all: return platformVideos
        }
    }

    private var scopedVideos: [Video] {
        let base = formatScopedVideos
        guard let maxAge = recencyFilter.maxAgeSeconds else { return base }
        let cutoff = Date().timeIntervalSince1970 - maxAge
        return base.filter { video in
            guard let published = video.publishedAt else { return false }
            return published >= cutoff
        }
    }

    private var activeSliceLabel: String {
        guard platformFilter == .youtube else { return "TikTok" }
        switch youtubeFormatTab {
        case .shorts: return "YouTube Shorts"
        case .longForm: return "YouTube Long-Form"
        case .all: return "All YouTube"
        }
    }

    private var organicVideos: [Video] {
        scopedVideos.filter { !$0.isLikelyAd }
    }

    private var adVideos: [Video] {
        scopedVideos.filter(\.isLikelyAd)
    }

    private var outliers: [String: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: scopedVideos.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        })
    }

    private func effectiveViewsPerDay(for video: Video) -> Double? {
        if let vpd = video.viewsPerDay, vpd > 0 { return vpd }
        guard let views = video.views, views > 0, let published = video.publishedAt else { return nil }
        let ageDays = max(1.0, (Date().timeIntervalSince1970 - published) / 86_400.0)
        return Double(views) / ageDays
    }

    private func compactAgeText(for video: Video) -> String? {
        guard let published = video.publishedAt else { return nil }
        let days = max(0, Int((Date().timeIntervalSince1970 - published) / 86_400.0))
        if days < 1 { return "0d" }
        if days < 30 { return "\(days)d" }
        if days < 365 { return "\(days / 30)mo" }
        return "\(days / 365)y"
    }

    private var sortAvailabilityNote: String? {
        switch videoSort {
        case .outlier:
            return outliers.isEmpty ? "Need ≥5 peers with metrics for outliers — showing Total Views." : nil
        case .rising:
            let count = scopedVideos.filter { ($0.viewsDelta ?? 0) > 0 }.count
            return count == 0
                ? "No multi-snapshot growth recorded yet — run Refresh All on another day to track +views momentum."
                : "Momentum delta available for \(count)/\(scopedVideos.count) videos."
        case .viewsPerDay:
            let count = scopedVideos.filter { effectiveViewsPerDay(for: $0) != nil }.count
            return count == 0
                ? "0/\(scopedVideos.count) videos have publish timestamps — falling back to Total Views."
                : "Velocity data available for \(count)/\(scopedVideos.count) videos."
        case .punchAboveWeight:
            let count = scopedVideos.filter { library.punchAboveWeight(views: $0.views, platform: $0.platform, handle: $0.handle) != nil }.count
            return count == 0
                ? "No follower counts saved — click Fetch followers to score Views ÷ Followers."
                : "Follower ratio available for \(count)/\(scopedVideos.count) videos."
        case .newest:
            let count = scopedVideos.filter { $0.publishedAt != nil }.count
            return count == 0 ? "No publish dates recorded — ordered by scrape date." : nil
        case .totalViews:
            return nil
        }
    }

    private var topBreakoutVideos: [Video] {
        let map = outliers
        let sorted: [Video]
        switch videoSort {
        case .outlier:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lMult = map[lhs.id]?.maxMultiplier ?? 0
                let rMult = map[rhs.id]?.maxMultiplier ?? 0
                if lMult != rMult { return lMult > rMult }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .rising:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lDelta = lhs.viewsDelta ?? -1
                let rDelta = rhs.viewsDelta ?? -1
                if lDelta != rDelta { return lDelta > rDelta }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .viewsPerDay:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lVpd = effectiveViewsPerDay(for: lhs) ?? -1
                let rVpd = effectiveViewsPerDay(for: rhs) ?? -1
                if lVpd != rVpd { return lVpd > rVpd }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .punchAboveWeight:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.views, platform: lhs.platform, handle: lhs.handle)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.views, platform: rhs.platform, handle: rhs.handle)?.ratio ?? -1
                if lRatio != rRatio { return lRatio > rRatio }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .newest:
            sorted = scopedVideos.sorted { lhs, rhs in
                let lDate = lhs.publishedAt ?? 0
                let rDate = rhs.publishedAt ?? 0
                if lDate != rDate { return lDate > rDate }
                if lhs.checkedAt != rhs.checkedAt { return lhs.checkedAt > rhs.checkedAt }
                return (lhs.views ?? -1) > (rhs.views ?? -1)
            }
        case .totalViews:
            sorted = scopedVideos.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        }
        return Array(sorted.prefix(8))
    }

    private var topWinningCreators: [DerivedTopicCreator] {
        let videos = scopedVideos
        guard !videos.isEmpty else { return [] }
        let postOutliers = outliers
        let grouped = Dictionary(grouping: videos) { $0.handle.lowercased() }

        let cohortItems: [OutlierMetricItem] = grouped.map { key, group in
            let views = group.compactMap(\.views)
            let likes = group.compactMap(\.likes)
            let comments = group.compactMap(\.comments)
            let shares = group.compactMap(\.shares)
            return OutlierMetricItem(
                id: key,
                views: views.isEmpty ? nil : views.reduce(0, +),
                likes: likes.isEmpty ? nil : likes.reduce(0, +),
                comments: comments.isEmpty ? nil : comments.reduce(0, +),
                shares: shares.isEmpty ? nil : shares.reduce(0, +)
            )
        }
        let creatorOutliers = CohortOutlierDetector.detect(in: cohortItems)

        let derived: [DerivedTopicCreator] = grouped.map { key, group in
            let handle = group.first?.handle ?? key
            let viewsList = group.compactMap(\.views)
            let matchingOutliers = group.compactMap { postOutliers[$0.id] }
            return DerivedTopicCreator(
                platform: platformFilter.platformKey,
                handle: handle,
                videoCount: group.count,
                sponsoredCount: group.filter(\.isLikelyAd).count,
                totalViews: viewsList.reduce(0, +),
                bestViews: viewsList.max(),
                outlierVideoCount: matchingOutliers.count,
                bestVideoOutlier: matchingOutliers.max { $0.maxMultiplier < $1.maxMultiplier },
                creatorOutlier: creatorOutliers[key]
            )
        }

        let sorted: [DerivedTopicCreator] = switch videoSort {
        case .punchAboveWeight:
            derived.sorted { lhs, rhs in
                let lRatio = library.punchAboveWeight(views: lhs.bestViews, platform: lhs.platform, handle: lhs.handle)?.ratio ?? -1
                let rRatio = library.punchAboveWeight(views: rhs.bestViews, platform: rhs.platform, handle: rhs.handle)?.ratio ?? -1
                if lRatio != rRatio { return lRatio > rRatio }
                return lhs.totalViews > rhs.totalViews
            }
        case .totalViews:
            derived.sorted { lhs, rhs in
                if lhs.totalViews != rhs.totalViews { return lhs.totalViews > rhs.totalViews }
                return lhs.videoCount > rhs.videoCount
            }
        default:
            derived.sorted { lhs, rhs in
                if lhs.bestOutlierMultiplier != rhs.bestOutlierMultiplier {
                    return lhs.bestOutlierMultiplier > rhs.bestOutlierMultiplier
                }
                if lhs.totalViews != rhs.totalViews { return lhs.totalViews > rhs.totalViews }
                return lhs.videoCount > rhs.videoCount
            }
        }
        return Array(sorted.prefix(10))
    }

    private var organicHashtags: [(tag: String, count: Int)] {
        let compactQuery = normalizedTerm
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .joined()
        var counts: [String: Int] = [:]
        for video in organicVideos {
            for tag in Set(video.hashtags) {
                if NichePost.adHashtags.contains(tag) || NichePost.genericHashtags.contains(tag) { continue }
                if !compactQuery.isEmpty && tag == compactQuery { continue }
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(12)
            .map { (tag: $0.key, count: $0.value) }
    }

    private var savedSuggestions: [String] {
        let rows = library.nicheSuggestions.filter {
            $0.platform == platformFilter.platformKey && $0.query.caseInsensitiveCompare(term) == .orderedSame
        }
        let unique = Array(NSOrderedSet(array: rows.map(\.suggestion))).compactMap { $0 as? String }
        return unique.filter { SwissLanguageFilter.isEnglishSuggestion($0) }
    }

    private var savedComments: [(handle: String, text: String, likes: Int?)] {
        scopedVideos.flatMap { video in
            (video.savedComments ?? []).map { (handle: video.handle, text: $0.text, likes: $0.likes) }
        }
        .sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
    }

    private var trackedCreatorCount: Int {
        let handles = Set(scopedVideos.map { $0.handle.lowercased() })
        return handles.filter {
            let state = library.trackingState(platform: platformFilter.platformKey, handle: $0)
            return state.content || state.ads
        }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            SwissHairline()
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    PlatformTrafficChartCard(
                        term: term,
                        allTermVideos: allTermVideos,
                        selectedPlatform: $platformFilter,
                        selectedYouTubeTab: $youtubeFormatTab,
                        onScrapePlatform: { targetPlatform in
                            onOpenNicheExplorer(term, targetPlatform)
                        }
                    )

                    if !platformVideos.isEmpty {
                        dashboardFilterBar
                    }

                    kpiRow

                    if scopedVideos.isEmpty && savedSuggestions.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            SwissKicker("NO DATA")
                            Text("No saved \(platformFilter.rawValue) research for \"\(term)\"")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(SwissColor.ink)
                            Text("Scrape \(platformFilter.rawValue) in Niche Explorer or switch platforms above.")
                                .font(SwissFont.body)
                                .foregroundStyle(SwissColor.inkSecondary)
                            Button("Open in Niche Explorer") {
                                onOpenNicheExplorer(term, platformFilter)
                            }
                            .buttonStyle(SwissPrimaryButtonStyle())
                            .padding(.top, 4)
                        }
                        .padding(.vertical, 28)
                    } else {
                        if !topBreakoutVideos.isEmpty {
                            topVideosSection
                        }
                        if scopedVideos.count >= 2 {
                            HookPatternBreakdownCard(
                                sliceLabel: activeSliceLabel,
                                videos: scopedVideos
                            )
                        }
                        if !topWinningCreators.isEmpty {
                            topCreatorsSection
                        }
                        if !adVideos.isEmpty {
                            adsHighlightSection
                        }
                        if !organicHashtags.isEmpty || !savedSuggestions.isEmpty {
                            tagsAndSuggestionsSection
                        }
                        if !savedComments.isEmpty {
                            vocSection
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background(SwissColor.canvas)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .background(SwissColor.canvas)
        .navigationTitle(term)
        .onAppear { selectBestPlatform() }
        .onChange(of: term) { _, _ in
            statusMessage = nil
            errorMessage = nil
            selectBestPlatform()
        }
        .sheet(item: $generatedBrief) { brief in
            CreativeBriefSheet(brief: brief)
        }
        .sheet(item: $inspectingVideo) { video in
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        SwissKicker("\(video.platformLabel) · @\(video.handle)")
                        Text(video.name)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(SwissColor.ink)
                    }
                    Spacer()
                    Button("Close") { inspectingVideo = nil }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                }
                SwissHairline(strong: true)
                if video.downloaded, let path = video.moviePath {
                    InlineVideoPreview(moviePath: path)
                }
                SwissKPIStrip(items: [
                    SwissKPIItem(label: "Views", value: video.views.map { SwissNumber.compact($0) } ?? "—", detail: video.viewsDelta.flatMap { $0 > 0 ? "+\(SwissNumber.compact($0)) delta" : nil } ?? "Total"),
                    SwissKPIItem(label: "Likes", value: video.likes.map { SwissNumber.compact($0) } ?? "—", detail: video.likeRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))% rate" } ?? "—"),
                    SwissKPIItem(label: "Comments", value: video.comments.map { SwissNumber.compact($0) } ?? "—", detail: "\(video.savedComments?.count ?? 0) mined"),
                    SwissKPIItem(label: "Shares", value: video.shares.map { SwissNumber.compact($0) } ?? "—", detail: video.isLikelyAd ? "Ad / Sponsored" : "Organic"),
                ])
                if !video.hashtags.isEmpty {
                    Text(video.hashtags.map { "#\($0)" }.joined(separator: " "))
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
                Spacer(minLength: 0)
            }
            .padding(22)
            .frame(minWidth: 460, idealWidth: 540, minHeight: 340, idealHeight: 460)
            .background(SwissColor.surface)
        }
        .alert("Delete \"\(term)\"?", isPresented: $showDeleteConfirm) {
            Button("Cancel", role: .cancel) {}
            Button("Delete Dashboard & Media", role: .destructive) {
                onDelete()
            }
        } message: {
            Text("This permanently deletes all scraped suggestions, creators, videos, comments, and saved local media files for \"\(term)\". This cannot be undone.")
        }
    }

    private var headerBar: some View {
        let ttCount = allTermVideos.filter { $0.platform == "tiktok" }.count
        let ytCount = allTermVideos.filter { $0.platform == "youtube" }.count
        let kickerText = isArchived ? "Archived Dashboard" : (isSavedNiche ? "Niche Dashboard" : "Research Dashboard")

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    SwissKicker(kickerText, color: isSavedNiche ? SwissColor.accent : SwissColor.inkSecondary)
                    Text(term)
                        .font(SwissFont.displayTitle)
                        .tracking(-0.5)
                        .foregroundStyle(SwissColor.ink)
                }

                Spacer()

                HStack(spacing: 8) {
                    if !isArchived {
                        Button {
                            onToggleSavedNiche()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isSavedNiche ? "star.fill" : "star")
                                    .font(.system(size: 11))
                                Text(isSavedNiche ? "Kept" : "Keep Niche")
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(active: isSavedNiche))
                        .help(isSavedNiche ? "Move back to Search terms" : "Promote to Niche section")
                    } else {
                        Button("Restore") { onRestore() }
                            .buttonStyle(SwissPrimaryButtonStyle())
                    }

                    briefActionControl

                    Button("Explore") {
                        onOpenNicheExplorer(term, platformFilter)
                    }
                    .buttonStyle(SwissPrimaryButtonStyle())
                    .help("Open \"\(term)\" in Niche Explorer")

                    Menu {
                        Button("Open in Ad Explorer (\(adVideos.count))") {
                            onOpenAdExplorer(term, platformFilter)
                        }
                        Button("Export Report (.md)…") {
                            let md = ResearchExporter.nicheReportMarkdown(
                                term: term,
                                platform: platformFilter.rawValue,
                                sliceLabel: activeSliceLabel,
                                scopedVideos: scopedVideos,
                                topVideos: topBreakoutVideos,
                                outliers: outliers,
                                hashtags: organicHashtags,
                                comments: savedComments
                            )
                            let slug = term.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
                            if let name = ResearchExporter.saveText(md, defaultFilename: "\(slug.isEmpty ? "niche" : slug)-report.md", fileType: .plainText) {
                                statusMessage = "Exported \(name)."
                            }
                        }
                        if !isArchived {
                            Button("Archive Dashboard") { onArchive() }
                        }
                        Divider()
                        Button("Delete Dashboard & Media…", role: .destructive) {
                            showDeleteConfirm = true
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 28, height: 26)
                            .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
            }

            HStack(alignment: .bottom, spacing: 16) {
                SwissUnderlineTabs(
                    items: [
                        SwissUnderlineTabItem(NichePlatformFilter.tiktok, label: "TikTok", count: ttCount),
                        SwissUnderlineTabItem(NichePlatformFilter.youtube, label: "YouTube", count: ytCount),
                    ],
                    selection: $platformFilter
                )

                Spacer()

                if let statusMessage {
                    Text(statusMessage)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.positive)
                        .padding(.bottom, 5)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(SwissFont.micro)
                        .foregroundStyle(SwissColor.accent)
                        .padding(.bottom, 5)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.top, 20)
        .background(SwissColor.surface)
    }

    @ViewBuilder
    private var briefActionControl: some View {
        if platformFilter == .youtube {
            let longCount = platformVideos.filter { !$0.isYouTubeShort }.count
            let shortCount = platformVideos.filter(\.isYouTubeShort).count
            Menu {
                Button("YouTube Long-Form Brief (\(longCount))") {
                    generateBrief(format: .longForm)
                }
                .disabled(longCount == 0)
                Button("YouTube Shorts Brief (\(shortCount))") {
                    generateBrief(format: .shortForm)
                }
                .disabled(shortCount == 0)
                Divider()
                Button("Combined YouTube Brief") {
                    generateBrief(format: .mixed)
                }
                .disabled(platformVideos.isEmpty)
            } label: {
                Text("Brief")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(platformVideos.isEmpty ? SwissColor.inkTertiary : SwissColor.ink)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .overlay { Rectangle().strokeBorder(SwissColor.hairline, lineWidth: 1) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(platformVideos.isEmpty)
        } else {
            Button("Brief") {
                generateBrief(format: .shortForm)
            }
            .buttonStyle(SwissOutlineButtonStyle())
            .disabled(platformVideos.isEmpty)
        }
    }

    private var unresolvedYouTubeVideos: [Video] {
        platformVideos.filter {
            let h = $0.handle.lowercased()
            return h == "youtube_shorts" || h == "youtube_creator"
        }
    }

    private var handlesMissingFollowers: [String] {
        let key = platformFilter.platformKey
        let uniqueHandles = Set(scopedVideos.map { $0.handle.lowercased() })
        return uniqueHandles.filter {
            $0 != "youtube_shorts" && $0 != "youtube_creator" && $0 != "unknown"
                && library.followerCount(platform: key, handle: $0) == nil
        }.sorted()
    }

    private var dashboardFilterBar: some View {
        let unresolved = platformFilter == .youtube ? unresolvedYouTubeVideos : []
        let missingFollowers = handlesMissingFollowers
        let datedCount = formatScopedVideos.filter { $0.publishedAt != nil }.count

        return VStack(alignment: .leading, spacing: 8) {
            SwissFlowLayout(horizontalSpacing: 14, verticalSpacing: 8) {
                if platformFilter == .youtube {
                    SwissUnderlineTabs(
                        items: [
                            SwissUnderlineTabItem(YouTubeFormatTab.longForm, label: "Long-Form", count: youtubeLongVideos.count),
                            SwissUnderlineTabItem(YouTubeFormatTab.shorts, label: "Shorts", count: youtubeShortVideos.count),
                            SwissUnderlineTabItem(YouTubeFormatTab.all, label: "All", count: platformVideos.count),
                        ],
                        selection: $youtubeFormatTab,
                        compact: true
                    )
                }

                HStack(spacing: 6) {
                    SwissKicker("Window")
                    ForEach(DashboardRecencyFilter.allCases) { window in
                        Button(window.rawValue) { recencyFilter = window }
                            .buttonStyle(SwissOutlineButtonStyle(active: recencyFilter == window, compact: true))
                    }
                }

                HStack(spacing: 6) {
                    SwissKicker("Sort")
                    Picker("Sort", selection: $videoSort) {
                        ForEach(DashboardVideoSort.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .frame(width: 128)
                }

                if !missingFollowers.isEmpty {
                    Button {
                        fetchFollowers(missingFollowers)
                    } label: {
                        if fetchingFollowers {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Fetching…")
                            }
                        } else {
                            Text("Fetch followers (\(missingFollowers.count))")
                        }
                    }
                    .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    .disabled(fetchingFollowers || resolvingCreators)
                    .help("Fetch subscriber/follower counts to score Views ÷ Followers")
                }

                if !unresolved.isEmpty {
                    Button {
                        resolveCreators(unresolved)
                    } label: {
                        if resolvingCreators {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text("Resolving…")
                            }
                        } else {
                            Text("Resolve \(unresolved.count) creator\(unresolved.count == 1 ? "" : "s")")
                        }
                    }
                    .buttonStyle(SwissPrimaryButtonStyle(useAccent: true, compact: true))
                    .disabled(resolvingCreators)
                }
            }

            if recencyFilter != .allTime && scopedVideos.isEmpty {
                Text("No videos published within \(recencyFilter.rawValue) (\(datedCount)/\(formatScopedVideos.count) have publish dates). Switch to All or re-scrape.")
                    .font(SwissFont.micro)
                    .foregroundStyle(SwissColor.caution)
            }
        }
    }

    private var kpiRow: some View {
        let views = scopedVideos.compactMap(\.views).sorted()
        let medianViews = views.isEmpty ? nil : views[views.count / 2]
        let topViews = views.last
        let rates = organicVideos.compactMap(\.likeRate).sorted()
        let medianRate = rates.isEmpty ? nil : rates[rates.count / 2]
        let creatorTotal = Set(scopedVideos.map { $0.handle.lowercased() }).count

        return SwissKPIStrip(items: [
            SwissKPIItem(
                label: platformFilter == .youtube ? "\(activeSliceLabel)" : "Videos Saved",
                value: "\(scopedVideos.count)",
                detail: "\(organicVideos.count) organic · \(adVideos.count) ads"
            ),
            SwissKPIItem(
                label: "Breakout Outliers",
                value: "\(outliers.count)",
                detail: outliers.isEmpty ? "Need ≥5 peers" : "≥1.8× slice median",
                emphasize: !outliers.isEmpty
            ),
            SwissKPIItem(
                label: "Top / Median Views",
                value: topViews.map { SwissNumber.compact($0) } ?? "—",
                detail: medianViews.map {
                    "Med \(SwissNumber.compact($0))\(medianRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))% like" } ?? "")"
                } ?? "No view counts"
            ),
            SwissKPIItem(
                label: "Tracked Creators",
                value: "\(trackedCreatorCount)",
                detail: "of \(creatorTotal) in \(activeSliceLabel)"
            ),
        ])
    }

    private var topVideosSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "02",
                title: "Breakout & Top Videos",
                subtitle: activeSliceLabel
            ) {
                Button("Explore all \(scopedVideos.count) →") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(.plain)
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            if let note = sortAvailabilityNote {
                Text(note)
                    .font(SwissFont.micro)
                    .foregroundStyle(note.contains("0/") || note.contains("No ") ? SwissColor.caution : SwissColor.inkSecondary)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("#").frame(width: 22, alignment: .leading)
                    Text("VIDEO / CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("VIEWS").frame(width: 62, alignment: .trailing)
                    Text("VEL/D").frame(width: 60, alignment: .trailing)
                    Text("OUTLIER").frame(width: 68, alignment: .trailing)
                    Text("V÷FOL").frame(width: 54, alignment: .trailing)
                    Text("LIKE").frame(width: 48, alignment: .trailing)
                    Text("AGE").frame(width: 34, alignment: .trailing)
                    Text("").frame(width: 112, alignment: .trailing)
                }

                ForEach(Array(topBreakoutVideos.enumerated()), id: \.element.id) { idx, video in
                    let outlier = outliers[video.id]
                    let tracking = library.trackingState(platform: video.platform, handle: video.handle)
                    let paw = library.punchAboveWeight(views: video.views, platform: video.platform, handle: video.handle)
                    let vpd = effectiveViewsPerDay(for: video)

                    HStack(alignment: .center, spacing: 12) {
                        Text(String(format: "%02d", idx + 1))
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkTertiary)
                            .frame(width: 22, alignment: .leading)

                        VStack(alignment: .leading, spacing: 2) {
                            Button {
                                inspectingVideo = video
                            } label: {
                                Text(video.name)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .lineLimit(1)
                            }
                            .buttonStyle(.plain)
                            HStack(spacing: 6) {
                                Text("@\(video.handle)")
                                    .font(SwissFont.micro)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                if platformFilter == .youtube && youtubeFormatTab == .all {
                                    SwissTag(video.isYouTubeShort ? "SHORT" : "LONG")
                                }
                                if video.isLikelyAd {
                                    SwissTag("AD", tone: .caution)
                                }
                                if let delta = video.viewsDelta, delta > 0 {
                                    let pct = video.viewsDeltaPercent.map { " +\(($0 * 100).formatted(.number.precision(.fractionLength(0))))%" } ?? ""
                                    SwissTag("+\(SwissNumber.compact(delta))\(pct)", tone: .positive)
                                }
                                if let paw, paw.ratio < Library.punchAboveWeightThreshold {
                                    Text("\(SwissNumber.compact(paw.followers)) \(video.platform == "youtube" ? "subs" : "fol")")
                                        .font(SwissFont.microTabular)
                                        .foregroundStyle(SwissColor.inkTertiary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(video.views.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 62, alignment: .trailing)

                        Text(vpd.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(vpd != nil ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                            .frame(width: 60, alignment: .trailing)

                        Group {
                            if let best = outlier?.best {
                                Text(best.badgeText)
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.accent)
                                    .help(outlier?.signals.map(\.detailText).joined(separator: "\n") ?? best.detailText)
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 68, alignment: .trailing)

                        Group {
                            if let paw, paw.ratio >= Library.punchAboveWeightThreshold {
                                Text("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))×")
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.caution)
                                    .help("Punching Above Weight: \((video.views ?? 0).formatted(.number.notation(.compactName))) views ÷ \(paw.followers.formatted(.number.notation(.compactName))) audience")
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 54, alignment: .trailing)

                        Text(video.likeRate.map { "\(($0 * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 48, alignment: .trailing)

                        Text(compactAgeText(for: video) ?? "—")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 34, alignment: .trailing)

                        HStack(spacing: 8) {
                            CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                                updateTracking(handle: video.handle, platform: video.platform, content: content, ads: ads)
                            }
                            let urlStr = video.platform == "youtube"
                                ? (video.isYouTubeShort ? "https://www.youtube.com/shorts/\(video.postId)" : "https://www.youtube.com/watch?v=\(video.postId)")
                                : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
                            if let url = URL(string: urlStr) {
                                Link("↗", destination: url)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .help("Open video in browser")
                            }
                        }
                        .frame(width: 112, alignment: .trailing)
                    }
                    .padding(.vertical, 9)
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topCreatorsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "04",
                title: "Top Creators",
                subtitle: activeSliceLabel
            ) {
                Button("Compare platform search →") {
                    onOpenNicheExplorer(term, platformFilter)
                }
                .buttonStyle(.plain)
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("#").frame(width: 22, alignment: .leading)
                    Text("CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("AUDIENCE").frame(width: 72, alignment: .trailing)
                    Text("VIDEOS").frame(width: 52, alignment: .trailing)
                    Text("VIEWS").frame(width: 68, alignment: .trailing)
                    Text("SIGNAL").frame(width: 110, alignment: .trailing)
                    Text("").frame(width: 118, alignment: .trailing)
                }

                ForEach(Array(topWinningCreators.enumerated()), id: \.element.id) { idx, creator in
                    let tracking = library.trackingState(platform: creator.platform, handle: creator.handle)
                    let followers = library.followerCount(platform: creator.platform, handle: creator.handle)
                    let paw = library.punchAboveWeight(views: creator.bestViews, platform: creator.platform, handle: creator.handle)

                    HStack(spacing: 12) {
                        Text(String(format: "%02d", idx + 1))
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkTertiary)
                            .frame(width: 22, alignment: .leading)

                        HStack(spacing: 8) {
                            Text("@\(creator.handle)")
                                .font(SwissFont.bodyStrong)
                                .foregroundStyle(SwissColor.ink)
                                .lineLimit(1)
                            if creator.sponsoredCount > 0 {
                                SwissTag("\(creator.sponsoredCount) AD", tone: .caution)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Text(followers.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabular)
                            .foregroundStyle(followers != nil ? SwissColor.inkSecondary : SwissColor.inkTertiary)
                            .frame(width: 72, alignment: .trailing)

                        Text("\(creator.videoCount)")
                            .font(SwissFont.tabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 52, alignment: .trailing)

                        Text(SwissNumber.compact(creator.totalViews))
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 68, alignment: .trailing)

                        HStack(spacing: 6) {
                            if let best = creator.bestOutlierSignal {
                                Text(best.badgeText)
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.accent)
                                    .help(creator.outlierDetailTooltip ?? best.detailText)
                            } else if let paw, paw.ratio >= Library.punchAboveWeightThreshold {
                                Text("\(paw.ratio.formatted(.number.precision(.fractionLength(1))))× fol")
                                    .font(SwissFont.tabularStrong)
                                    .foregroundStyle(SwissColor.caution)
                            } else {
                                Text("—")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 110, alignment: .trailing)

                        HStack(spacing: 8) {
                            CreatorTrackingMenu(tracksContent: tracking.content, tracksAds: tracking.ads) { content, ads in
                                updateTracking(handle: creator.handle, platform: creator.platform, content: content, ads: ads)
                            }
                            let profileBase = creator.platform == "youtube" ? "https://www.youtube.com/@" : "https://www.tiktok.com/@"
                            if let url = URL(string: "\(profileBase)\(creator.handle)") {
                                Link("↗", destination: url)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .help("Open creator profile")
                            }
                        }
                        .frame(width: 118, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var adsHighlightSection: some View {
        let topAds = Array(adVideos.sorted { ($0.viewsPerDay ?? Double($0.views ?? -1)) > ($1.viewsPerDay ?? Double($1.views ?? -1)) }.prefix(4))
        return VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "05",
                title: "Ads & Sponsored Creatives",
                subtitle: "\(adVideos.count) detected"
            ) {
                Button("Open Ad Explorer →") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(.plain)
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            VStack(spacing: 0) {
                SwissTableHeaderRow {
                    Text("CREATIVE / CREATOR").frame(maxWidth: .infinity, alignment: .leading)
                    Text("BRAND / FORMAT").frame(width: 180, alignment: .leading)
                    Text("VEL/D").frame(width: 72, alignment: .trailing)
                    Text("ACTIVE").frame(width: 56, alignment: .trailing)
                    Text("VIEWS").frame(width: 72, alignment: .trailing)
                }

                ForEach(topAds) { ad in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ad.name)
                                .font(SwissFont.bodyStrong)
                                .foregroundStyle(SwissColor.ink)
                                .lineLimit(1)
                            Text("@\(ad.handle)")
                                .font(SwissFont.micro)
                                .foregroundStyle(SwissColor.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        HStack(spacing: 5) {
                            if let brand = ad.brand { SwissTag(brand, tone: .ink) }
                            if let format = ad.creativeFormat { SwissTag(format) }
                            if let hook = ad.hookType { SwissTag(hook, tone: .accent) }
                            if ad.brand == nil && ad.creativeFormat == nil && ad.hookType == nil {
                                Text("Untagged").font(SwissFont.micro).foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .frame(width: 180, alignment: .leading)

                        Text(ad.viewsPerDay.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(ad.viewsPerDay != nil ? SwissColor.positive : SwissColor.inkTertiary)
                            .frame(width: 72, alignment: .trailing)

                        Text((ad.daysActive ?? 0) > 0 ? "\(ad.daysActive!)d" : "—")
                            .font(SwissFont.microTabular)
                            .foregroundStyle(SwissColor.inkSecondary)
                            .frame(width: 56, alignment: .trailing)

                        Text(ad.views.map { SwissNumber.compact($0) } ?? "—")
                            .font(SwissFont.tabularStrong)
                            .foregroundStyle(SwissColor.ink)
                            .frame(width: 72, alignment: .trailing)
                    }
                    .padding(.vertical, 8)
                    SwissHairline()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var tagsAndSuggestionsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SwissSectionHeader(
                index: "06",
                title: "Hashtags & Adjacent Searches"
            )

            if !organicHashtags.isEmpty {
                SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                    ForEach(organicHashtags, id: \.tag) { item in
                        Button {
                            onOpenNicheExplorer(item.tag, platformFilter)
                        } label: {
                            HStack(spacing: 4) {
                                Text("#\(item.tag)")
                                Text("\(item.count)")
                                    .font(SwissFont.kicker.monospacedDigit())
                                    .foregroundStyle(SwissColor.inkTertiary)
                            }
                        }
                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                    }
                }
            }

            if !savedSuggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SwissKicker("Suggested Searches")
                    SwissFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(savedSuggestions.prefix(15), id: \.self) { sug in
                            Button(sug) {
                                onOpenNicheExplorer(sug, platformFilter)
                            }
                            .buttonStyle(SwissOutlineButtonStyle(compact: true))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var vocSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SwissSectionHeader(
                index: "07",
                title: "Voice of Customer",
                subtitle: "\(savedComments.count) comments"
            ) {
                Button("Mine more →") {
                    onOpenAdExplorer(term, platformFilter)
                }
                .buttonStyle(.plain)
                .font(SwissFont.microStrong)
                .foregroundStyle(SwissColor.ink)
            }

            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(savedComments.prefix(5).enumerated()), id: \.offset) { _, comment in
                    HStack(alignment: .top, spacing: 12) {
                        Rectangle()
                            .fill(SwissColor.hairline)
                            .frame(width: 2)
                        Text("“\(comment.text)”")
                            .font(SwissFont.body)
                            .foregroundStyle(SwissColor.ink)
                        Spacer()
                        Text("@\(comment.handle)")
                            .font(SwissFont.micro)
                            .foregroundStyle(SwissColor.inkSecondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selectBestPlatform() {
        let ttCount = allTermVideos.filter { $0.platform == "tiktok" }.count
            + library.nicheSuggestions.filter { $0.platform == "tiktok" && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        let ytCount = allTermVideos.filter { $0.platform == "youtube" }.count
            + library.nicheSuggestions.filter { $0.platform == "youtube" && $0.query.caseInsensitiveCompare(term) == .orderedSame }.count
        if ytCount > 0 && ttCount == 0 {
            platformFilter = .youtube
        } else if ttCount > 0 && ytCount == 0 {
            platformFilter = .tiktok
        }
    }

    private func fetchFollowers(_ handles: [String]) {
        guard !handles.isEmpty, !fetchingFollowers else { return }
        fetchingFollowers = true
        statusMessage = nil
        errorMessage = nil
        let platformKey = platformFilter.platformKey
        Task {
            defer { fetchingFollowers = false }
            do {
                let saved = try await onFetchFollowers(platformKey, handles)
                if saved > 0 {
                    statusMessage = "Saved follower counts for \(saved) creator(s)."
                } else {
                    errorMessage = "Could not fetch follower counts right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func resolveCreators(_ videos: [Video]) {
        guard !videos.isEmpty, !resolvingCreators else { return }
        resolvingCreators = true
        statusMessage = nil
        errorMessage = nil
        Task {
            defer { resolvingCreators = false }
            do {
                let updated = try await onResolveYouTubeCreators(videos, term)
                if updated > 0 {
                    statusMessage = "Resolved YouTube creator handles for \(updated) video(s)."
                } else {
                    errorMessage = "Could not resolve creator handles right now."
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func updateTracking(handle: String, platform: String, content: Bool, ads: Bool) {
        statusMessage = nil
        errorMessage = nil
        Task {
            do {
                try await onSetTracking(handle, platform, content, ads)
                let label: String = switch (content, ads) {
                case (true, true): "Content + Ads"
                case (true, false): "Content"
                case (false, true): "Ads"
                case (false, false): ""
                }
                statusMessage = label.isEmpty ? "Stopped tracking @\(handle)." : "Tracking @\(handle) (\(label))."
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func rankedVideos(_ videos: [Video], outliers map: [String: PostOutlierSummary]) -> [Video] {
        videos.sorted { lhs, rhs in
            let lMult = map[lhs.id]?.maxMultiplier ?? 0
            let rMult = map[rhs.id]?.maxMultiplier ?? 0
            if lMult != rMult { return lMult > rMult }
            return (lhs.views ?? -1) > (rhs.views ?? -1)
        }
    }

    private func generateBrief(format: BriefFormat = .shortForm) {
        let map = outliers
        let source: [Video]
        let effectiveFormat: BriefFormat
        if platformFilter == .youtube {
            let longVideos = rankedVideos(platformVideos.filter { !$0.isYouTubeShort }, outliers: map)
            let shortVideos = rankedVideos(platformVideos.filter(\.isYouTubeShort), outliers: map)
            switch format {
            case .longForm:
                source = Array(longVideos.prefix(5))
                effectiveFormat = .longForm
            case .shortForm:
                source = Array(shortVideos.prefix(5))
                effectiveFormat = .shortForm
            case .mixed:
                source = Array(longVideos.prefix(3)) + Array(shortVideos.prefix(3))
                effectiveFormat = (!longVideos.isEmpty && !shortVideos.isEmpty) ? .mixed : (longVideos.isEmpty ? .shortForm : .longForm)
            }
        } else {
            source = topBreakoutVideos.isEmpty ? Array(allTermVideos.prefix(5)) : Array(topBreakoutVideos.prefix(5))
            effectiveFormat = .shortForm
        }
        guard !source.isEmpty else {
            errorMessage = "No matching \(format.rawValue) videos saved for \"\(term)\" yet."
            return
        }
        errorMessage = nil
        let refs = source.map { video in
            let url = video.platform == "youtube"
                ? (video.isYouTubeShort ? "https://www.youtube.com/shorts/\(video.postId)" : "https://www.youtube.com/watch?v=\(video.postId)")
                : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
            let formatTag: String? = video.creativeFormat ?? video.parsedDeconstruction?.creativeFormat ?? (
                video.platform == "youtube" ? (video.isYouTubeShort ? "YouTube Short" : "YouTube Long-Form") : nil
            )
            return BriefReferenceItem(
                id: video.id,
                platformLabel: video.platformLabel,
                handle: video.handle,
                title: video.name,
                url: url,
                views: video.views,
                likes: video.likes,
                hookType: video.hookType ?? video.parsedDeconstruction?.hookType,
                creativeFormat: formatTag,
                cta: video.ctaText ?? video.parsedDeconstruction?.cta,
                outlierNote: map[video.id]?.best?.badgeText,
                sampleComments: (video.savedComments ?? []).map(\.text)
            )
        }
        generatedBrief = CreativeBriefGenerator.instantBrief(
            topic: term,
            platform: platformFilter.rawValue,
            format: effectiveFormat,
            items: refs
        )
    }
}

struct ArchivedDashboardsView: View {
    let archivedTerms: [String]
    let library: Library
    let onOpen: (String) -> Void
    let onRestore: (String) -> Void
    let onDelete: (String) -> Void

    @State private var termPendingDelete: String?

    private func counts(for term: String) -> (tiktok: Int, youtube: Int) {
        let q = term.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching = library.videos.filter { video in
            let inTopic = video.topic?.lowercased().contains(q) == true
            let inTitle = video.title?.lowercased().contains(q) == true
            let inTags = video.hashtags.contains { $0.contains(q) }
            return inTopic || inTitle || inTags
        }
        return (
            matching.filter { $0.platform == "tiktok" }.count,
            matching.filter { $0.platform == "youtube" }.count
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                SwissKicker("SYSTEM")
                Text("Archive")
                    .font(SwissFont.displayTitle)
                    .tracking(-0.5)
                    .foregroundStyle(SwissColor.ink)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SwissColor.surface)

            SwissHairline()

            if archivedTerms.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SwissKicker("EMPTY")
                    Text("No archived dashboards")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(SwissColor.ink)
                    Text("Archived search terms and niches appear here and can be restored at any time.")
                        .font(SwissFont.body)
                        .foregroundStyle(SwissColor.inkSecondary)
                }
                .padding(28)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        SwissTableHeaderRow {
                            Text("TOPIC").frame(maxWidth: .infinity, alignment: .leading)
                            Text("TIKTOK").frame(width: 72, alignment: .trailing)
                            Text("YOUTUBE").frame(width: 72, alignment: .trailing)
                            Text("").frame(width: 210, alignment: .trailing)
                        }

                        ForEach(archivedTerms, id: \.self) { term in
                            let stat = counts(for: term)
                            HStack(spacing: 12) {
                                Text(term)
                                    .font(SwissFont.bodyStrong)
                                    .foregroundStyle(SwissColor.ink)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(stat.tiktok)")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .frame(width: 72, alignment: .trailing)
                                Text("\(stat.youtube)")
                                    .font(SwissFont.tabular)
                                    .foregroundStyle(SwissColor.inkSecondary)
                                    .frame(width: 72, alignment: .trailing)
                                HStack(spacing: 6) {
                                    Button("View") { onOpen(term) }
                                        .buttonStyle(SwissOutlineButtonStyle(compact: true))
                                    Button("Restore") { onRestore(term) }
                                        .buttonStyle(SwissPrimaryButtonStyle(compact: true))
                                    Button("Delete") { termPendingDelete = term }
                                        .buttonStyle(SwissOutlineButtonStyle(destructive: true, compact: true))
                                }
                                .frame(width: 210, alignment: .trailing)
                            }
                            .padding(.vertical, 10)
                            SwissHairline()
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(SwissColor.canvas)
        .navigationTitle("Archive")
        .alert(
            "Delete \"\(termPendingDelete ?? "")\"?",
            isPresented: Binding(get: { termPendingDelete != nil }, set: { if !$0 { termPendingDelete = nil } })
        ) {
            Button("Cancel", role: .cancel) { termPendingDelete = nil }
            Button("Delete Dashboard & Media", role: .destructive) {
                if let term = termPendingDelete {
                    termPendingDelete = nil
                    onDelete(term)
                }
            }
        } message: {
            Text("This permanently deletes all scraped suggestions, creators, videos, comments, and saved local media files for \"\(termPendingDelete ?? "")\". This cannot be undone.")
        }
    }
}
