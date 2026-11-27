import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension Video {
    var likeRate: Double? {
        guard let views, views > 0, let likes else { return nil }
        return Double(likes) / Double(views)
    }

    var isLikelyAd: Bool {
        if let moviePath, moviePath.contains("/Ads/") {
            return true
        }
        if let title {
            let lower = title.lowercased()
            let markers = [
                "#ad", "#sponsored", "#partner", "paid partnership",
                "sponsored by", "tiktok shop", "gifted",
            ]
            if markers.contains(where: { lower.contains($0) }) { return true }
        }
        if hashtags.contains(where: { NichePost.adHashtags.contains($0) }) {
            return true
        }
        if let views, views >= 100_000, let rate = likeRate, rate < 0.005 {
            return true
        }
        return false
    }
}

enum AdSort: String, CaseIterable, Identifiable {
    case views = "Views"
    case velocity = "Velocity (views/day)"
    case daysActive = "Days active"
    case outlierScore = "Outlier score"
    case likeRate = "Like rate"
    case likes = "Likes"
    case shares = "Shares"
    case newest = "Newest"

    var id: String { rawValue }
}

struct AdExplorerView: View {
    let library: Library
    @Binding var platformFilter: NichePlatformFilter
    @Binding var selectedTopic: String?
    let onDownloadAd: (String, String?, String) async throws -> String
    let onAttachMovie: (String, URL) -> Void
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    let onSetTracking: (String, String, Bool, Bool) async throws -> Void

    @State private var sessionProfiles: [ResearchSessionProfile] = ResearchSessionStore.loadProfiles()
    @State private var activeSessionID: String? = ResearchSessionStore.activeProfileID(for: "tiktok")
    @State private var lensFilter: SessionLensFilter = .all
    @State private var showSessionSheet = false
    @State private var selectedBrand: String?
    @State private var selectedFormat: String?
    @State private var generatedBrief: CreativeBrief?
    @State private var downloadFilter: DownloadFilter = .all
    @State private var outliersOnly = false
    @State private var sort: AdSort = .views
    @State private var selectedID: String?
    @State private var chosen = Set<String>()
    @State private var cookieFilePath: String = UserDefaults.standard.string(forKey: "SMAnalysis.tiktokAuthFile") ?? ""
    @State private var busy = false
    @State private var activity: String?
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var showDirectURLSheet = false
    @State private var directURL = ""
    @State private var directTopic = ""

    private var platformProfiles: [ResearchSessionProfile] {
        sessionProfiles.filter { $0.platform == platformFilter.platformKey }
    }

    private var activeSessionProfile: ResearchSessionProfile? {
        guard let id = activeSessionID else { return nil }
        return platformProfiles.first { $0.id == id }
    }

    private var allAds: [Video] {
        library.videos.filter(\.isLikelyAd)
    }

    private var platformAds: [Video] {
        let byPlatform = allAds.filter { $0.platform == platformFilter.platformKey }
        guard let mode = lensFilter.modeKey else { return byPlatform }
        return byPlatform.filter { $0.effectiveSessionMode == mode }
    }

    private var topics: [String] {
        Array(Set(platformAds.compactMap(\.topic).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var brands: [String] {
        Array(Set(platformAds.compactMap(\.brand).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var formats: [String] {
        Array(Set(platformAds.compactMap(\.creativeFormat).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })).sorted()
    }

    private var topicScopedAds: [Video] {
        platformAds.filter { video in
            selectedTopic.map { topic in
                video.topic?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(topic) == .orderedSame
            } ?? true
        }
    }

    private var adOutliers: [String: PostOutlierSummary] {
        CohortOutlierDetector.detect(in: topicScopedAds.map {
            OutlierMetricItem(id: $0.id, views: $0.views, likes: $0.likes, comments: $0.comments, shares: $0.shares)
        })
    }

    private var visibleAds: [Video] {
        let outliers = adOutliers
        let filtered = topicScopedAds.filter { video in
            let downloadMatches = downloadFilter == .all || video.downloaded == (downloadFilter == .saved)
            let outlierMatches = !outliersOnly || outliers[video.id] != nil
            let brandMatches = selectedBrand.map { brand in
                video.brand?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(brand) == .orderedSame
            } ?? true
            let formatMatches = selectedFormat.map { format in
                video.creativeFormat?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(format) == .orderedSame
            } ?? true
            return downloadMatches && outlierMatches && brandMatches && formatMatches
        }
        switch sort {
        case .views: return filtered.sorted { ($0.views ?? -1) > ($1.views ?? -1) }
        case .velocity: return filtered.sorted { ($0.viewsPerDay ?? -1) > ($1.viewsPerDay ?? -1) }
        case .daysActive: return filtered.sorted { ($0.daysActive ?? -1) > ($1.daysActive ?? -1) }
        case .outlierScore:
            return filtered.sorted {
                let lhs = outliers[$0.id]?.maxMultiplier ?? 0
                let rhs = outliers[$1.id]?.maxMultiplier ?? 0
                if lhs != rhs { return lhs > rhs }
                return ($0.views ?? -1) > ($1.views ?? -1)
            }
        case .likeRate: return filtered.sorted { ($0.likeRate ?? -1) > ($1.likeRate ?? -1) }
        case .likes: return filtered.sorted { ($0.likes ?? -1) > ($1.likes ?? -1) }
        case .shares: return filtered.sorted { ($0.shares ?? -1) > ($1.shares ?? -1) }
        case .newest: return filtered.sorted { ($0.publishedAt ?? $0.checkedAt) > ($1.publishedAt ?? $1.checkedAt) }
        }
    }

    private var activeDownloadAuthPath: String? {
        if let profile = activeSessionProfile, profile.isReadable {
            return profile.authFilePath
        }
        if !cookieFilePath.isEmpty && FileManager.default.isReadableFile(atPath: cookieFilePath) {
            return cookieFilePath
        }
        return nil
    }

    private var hasCookieFile: Bool {
        activeDownloadAuthPath != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerBar
            Divider()
            gridArea
        }
        .navigationTitle("Ad Explorer")
        .inspector(isPresented: Binding(get: { selectedID != nil }, set: { if !$0 { selectedID = nil } })) {
            if let ad = visibleAds.first(where: { $0.id == selectedID }) {
                let tracking = library.trackingState(platform: ad.platform, handle: ad.handle)
                AdInspector(
                    video: ad,
                    outlierSummary: adOutliers[ad.id],
                    tracksContent: tracking.content,
                    tracksAds: tracking.ads,
                    busy: busy,
                    authHeader: activeSessionProfile?.loadHeaderValue(),
                    download: { downloadSingle(ad) },
                    attach: { chooseMovie(for: ad) },
                    onTagVideo: onTagVideo,
                    onSaveComments: onSaveComments,
                    onSetTracking: { content, ads in
                        try await onSetTracking(ad.handle, ad.platform, content, ads)
                    }
                )
                .inspectorColumnWidth(min: 260, ideal: 310, max: 380)
            }
        }
        .onChange(of: platformFilter) { _, newPlatform in
            activeSessionID = ResearchSessionStore.activeProfileID(for: newPlatform.platformKey)
            if let topic = selectedTopic, !topics.contains(where: { $0.caseInsensitiveCompare(topic) == .orderedSame }) {
                selectedTopic = nil
            }
            selectedBrand = nil
            selectedFormat = nil
            chosen.removeAll()
            selectedID = nil
        }
        .onChange(of: visibleAds.map(\.id)) { _, ids in
            chosen.formIntersection(ids)
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
        .sheet(isPresented: $showDirectURLSheet) { directURLSheet }
        .sheet(isPresented: $showSessionSheet) {
            ResearchSessionManagerSheet(
                platform: platformFilter,
                profiles: $sessionProfiles,
                activeProfileID: $activeSessionID
            )
        }
        .sheet(item: $generatedBrief) { brief in
            CreativeBriefSheet(brief: brief)
        }
    }

    private var headerBar: some View {
        let tiktokCount = allAds.filter { $0.platform == "tiktok" }.count
        let youtubeCount = allAds.filter { $0.platform == "youtube" }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Platform").font(.caption).foregroundStyle(.secondary)
                Picker("Platform", selection: $platformFilter) {
                    Text("TikTok (\(tiktokCount))").tag(NichePlatformFilter.tiktok)
                    Text("YouTube (\(youtubeCount))").tag(NichePlatformFilter.youtube)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Divider().frame(height: 16)

                ResearchSessionMenu(
                    platform: platformFilter,
                    profiles: sessionProfiles,
                    activeProfileID: $activeSessionID,
                    onManage: { showSessionSheet = true }
                )

                Picker("Lens", selection: $lensFilter) {
                    ForEach(SessionLensFilter.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 130)

                Spacer()
            }
            .font(.callout)

            HStack(spacing: 8) {
                Picker("Search term", selection: $selectedTopic) {
                    Text("All search terms").tag(String?.none)
                    ForEach(topics, id: \.self) { Text($0).tag(Optional($0)) }
                }
                .frame(maxWidth: 175)

                if !brands.isEmpty {
                    Picker("Brand", selection: $selectedBrand) {
                        Text("All brands").tag(String?.none)
                        ForEach(brands, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .frame(maxWidth: 145)
                }

                if !formats.isEmpty {
                    Picker("Format", selection: $selectedFormat) {
                        Text("All formats").tag(String?.none)
                        ForEach(formats, id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    .frame(maxWidth: 155)
                }

                Picker("Status", selection: $downloadFilter) {
                    ForEach(DownloadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 145)

                Toggle("Outliers (\(adOutliers.count))", systemImage: "flame.fill", isOn: $outliersOnly)
                    .toggleStyle(.button)

                Picker("Sort", selection: $sort) {
                    ForEach(AdSort.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(maxWidth: 155)

                Spacer()

                Button("Generate Brief", systemImage: "doc.text.magnifyingglass") {
                    generateBrief()
                }
                .disabled(visibleAds.isEmpty || busy)

                Button(
                    hasCookieFile ? URL(fileURLWithPath: cookieFilePath).lastPathComponent : "Select cookie file",
                    systemImage: hasCookieFile ? "checkmark.shield.fill" : "key"
                ) {
                    pickCookieFile()
                }
                .help(hasCookieFile ? "Cookie file: \(cookieFilePath)" : "Select your TikTok session cookie file for downloads")

                Button("Add ad URL", systemImage: "link.badge.plus") {
                    directURL = ""
                    directTopic = selectedTopic ?? ""
                    showDirectURLSheet = true
                }

                Button(
                    chosen.isEmpty ? "Download selected" : "Download selected (\(chosen.count))",
                    systemImage: "arrow.down.to.line"
                ) {
                    downloadSelection()
                }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || busy)
            }

            HStack(spacing: 12) {
                Text("\(visibleAds.count) \(platformFilter.rawValue) ad(s) shown · \(adOutliers.count) outlier(s) · \(platformAds.filter(\.downloaded).count) downloaded into <search_term>/<creator>/\(platformFilter.platformKey)/Ads")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let activity {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text(activity).font(.caption)
                    }
                }
                if let statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(.green)
                }
            }

            if let errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(errorMessage).font(.callout)
                }
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var gridArea: some View {
        if visibleAds.isEmpty {
            ContentUnavailableView {
                Label(
                    platformAds.isEmpty
                        ? "No \(platformFilter.rawValue) ads in catalog yet"
                        : (outliersOnly ? "No \(platformFilter.rawValue) ad outliers detected" : "No matching \(platformFilter.rawValue) ads"),
                    systemImage: outliersOnly && !platformAds.isEmpty ? "flame" : "megaphone"
                )
            } description: {
                Text(platformAds.isEmpty
                    ? (platformFilter == .youtube
                        ? "No YouTube ads are saved yet. Switch to TikTok above or add YouTube ad observations to your catalog."
                        : "Import sponsored posts from Niche Explorer or click Add ad URL to download a TikTok ad directly into <search_term>/<creator>/tiktok/Ads.")
                    : (outliersOnly
                        ? "Outlier detection requires at least \(CohortOutlierDetector.minimumCohortSize) \(platformFilter.rawValue) ads with engagement metrics and a breakout ≥1.8× above the peer median."
                        : "Try another search term or download status filter."))
            } actions: {
                if outliersOnly && !platformAds.isEmpty {
                    Button("Show all \(platformFilter.rawValue) ads") { outliersOnly = false }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Add ad URL") {
                        directURL = ""
                        directTopic = selectedTopic ?? ""
                        showDirectURLSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else {
            let outliers = adOutliers
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 188, maximum: 285), spacing: 14)], spacing: 14) {
                    ForEach(visibleAds) { ad in
                        let outlier = outliers[ad.id]
                        VideoCard(video: ad, selected: selectedID == ad.id, saveAvailable: nil) {
                            selectedID = ad.id
                        }
                        .overlay(alignment: .topLeading) {
                            if !ad.downloaded {
                                Toggle(isOn: Binding(
                                    get: { chosen.contains(ad.id) },
                                    set: { enabled in
                                        if enabled { chosen.insert(ad.id) } else { chosen.remove(ad.id) }
                                    }
                                )) {
                                    Text("Select \(ad.name) for download")
                                }
                                .toggleStyle(.checkbox)
                                .labelsHidden()
                                .padding(5)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                                .padding(6)
                            }
                        }
                        .overlay(alignment: .topTrailing) {
                            if let views = ad.views {
                                let rateText = ad.likeRate.map { " · \((($0) * 100).formatted(.number.precision(.fractionLength(1))))%" } ?? ""
                                Text("\(views.formatted(.number.notation(.compactName))) views\(rateText)")
                                    .font(.caption2.monospacedDigit().weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.regularMaterial, in: Capsule())
                                    .padding(6)
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            if let best = outlier?.best {
                                Label(best.badgeText, systemImage: "flame.fill")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 3)
                                    .background(.purple.opacity(0.9), in: Capsule())
                                    .foregroundStyle(.white)
                                    .padding(6)
                                    .help(outlier?.signals.map(\.detailText).joined(separator: "\n") ?? best.detailText)
                            }
                        }
                    }
                }
                .padding(14)
            }
        }
    }

    private var directURLSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download TikTok Ad").font(.title2.bold())
            Text("Downloads the video into <media-folder>/<search_term>/<creator>/tiktok/Ads/<post_id>/source.mp4 and registers it in your catalog.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextField("TikTok post URL", text: $directURL, prompt: Text("https://www.tiktok.com/@creator/video/1234567890"))
                .textFieldStyle(.roundedBorder)
            TextField("Search term / topic folder", text: $directTopic, prompt: Text("e.g. asl alphabet"))
                .textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { showDirectURLSheet = false }
                Button("Download to Ads") {
                    showDirectURLSheet = false
                    downloadDirectURL()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(directURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 470)
    }

    @discardableResult
    private func ensureCookieFile() -> String? {
        if let path = activeDownloadAuthPath { return path }
        pickCookieFile()
        return activeDownloadAuthPath
    }

    private func pickCookieFile() {
        let panel = NSOpenPanel()
        panel.title = "Select TikTok Cookie File"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            cookieFilePath = url.path
            UserDefaults.standard.set(url.path, forKey: "SMAnalysis.tiktokAuthFile")
        }
    }

    private func chooseMovie(for ad: Video) {
        let panel = NSOpenPanel()
        if let mediaFolder = library.mediaFolder {
            panel.directoryURL = URL(fileURLWithPath: mediaFolder, isDirectory: true)
        }
        panel.allowedContentTypes = [.movie]
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            onAttachMovie(ad.postId, url)
        }
    }

    private func downloadSingle(_ ad: Video) {
        guard !busy, let cookiePath = ensureCookieFile() else { return }
        let url = "https://www.tiktok.com/@\(ad.handle)/video/\(ad.postId)"
        let topic = ad.topic ?? selectedTopic
        busy = true
        activity = "Downloading @\(ad.handle)…"
        errorMessage = nil
        statusMessage = nil
        Task {
            defer { busy = false; activity = nil }
            do {
                let savedPath = try await onDownloadAd(url, topic, cookiePath)
                chosen.remove(ad.id)
                statusMessage = "Saved to \(savedPath)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func downloadSelection() {
        let posts = visibleAds.filter { chosen.contains($0.id) }
        guard !posts.isEmpty, !busy, let cookiePath = ensureCookieFile() else { return }
        busy = true
        errorMessage = nil
        statusMessage = nil
        Task {
            defer { busy = false; activity = nil }
            var errors: [String] = []
            var savedCount = 0
            for (idx, ad) in posts.enumerated() {
                activity = "Downloading ad \(idx + 1) of \(posts.count) · @\(ad.handle)"
                let url = "https://www.tiktok.com/@\(ad.handle)/video/\(ad.postId)"
                let topic = ad.topic ?? selectedTopic
                do {
                    _ = try await onDownloadAd(url, topic, cookiePath)
                    chosen.remove(ad.id)
                    savedCount += 1
                } catch {
                    errors.append("@\(ad.handle) (\(ad.postId)): \(error.localizedDescription)")
                }
            }
            if savedCount > 0 {
                statusMessage = "Downloaded \(savedCount) ad(s) into <search_term>/Ads."
            }
            if !errors.isEmpty {
                errorMessage = errors.joined(separator: "\n")
            }
        }
    }

    private func downloadDirectURL() {
        let url = directURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, !busy, let cookiePath = ensureCookieFile() else { return }
        let topic = directTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        busy = true
        activity = "Downloading ad…"
        errorMessage = nil
        statusMessage = nil
        Task {
            defer { busy = false; activity = nil }
            do {
                let savedPath = try await onDownloadAd(url, topic.isEmpty ? nil : topic, cookiePath)
                statusMessage = "Saved ad to \(savedPath)"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func generateBrief() {
        let sourceAds: [Video]
        if !chosen.isEmpty {
            sourceAds = visibleAds.filter { chosen.contains($0.id) }
        } else if let selectedID, let selected = visibleAds.first(where: { $0.id == selectedID }) {
            sourceAds = [selected]
        } else {
            sourceAds = Array(visibleAds.prefix(5))
        }
        guard !sourceAds.isEmpty else {
            errorMessage = "No ads available to include in a brief."
            return
        }
        errorMessage = nil
        let outliers = adOutliers
        let refs = sourceAds.map { ad in
            let url = ad.platform == "youtube"
                ? (ad.isYouTubeShort ? "https://www.youtube.com/shorts/\(ad.postId)" : "https://www.youtube.com/watch?v=\(ad.postId)")
                : "https://www.tiktok.com/@\(ad.handle)/video/\(ad.postId)"
            return BriefReferenceItem(
                id: ad.id,
                platformLabel: ad.platformLabel,
                handle: ad.handle,
                title: ad.name,
                url: url,
                views: ad.views,
                likes: ad.likes,
                hookType: ad.hookType ?? ad.parsedDeconstruction?.hookType,
                creativeFormat: ad.creativeFormat ?? ad.parsedDeconstruction?.creativeFormat,
                cta: ad.ctaText ?? ad.parsedDeconstruction?.cta,
                outlierNote: outliers[ad.id]?.best?.badgeText,
                sampleComments: (ad.savedComments ?? []).map(\.text)
            )
        }
        let topic = selectedTopic ?? selectedBrand ?? sourceAds.first?.topic ?? "Mobile App Ad"
        generatedBrief = CreativeBriefGenerator.instantBrief(
            topic: topic,
            platform: platformFilter.rawValue,
            items: refs
        )
    }
}

private struct AdInspector: View {
    let video: Video
    let outlierSummary: PostOutlierSummary?
    let tracksContent: Bool
    let tracksAds: Bool
    let busy: Bool
    let authHeader: String?
    let download: () -> Void
    let attach: () -> Void
    let onTagVideo: (Video, String?, String?, String?, String?, CreativeDeconstruction?) async throws -> Void
    let onSaveComments: (Video, [ScrapedCommentItem]) async throws -> Int
    let onSetTracking: (Bool, Bool) async throws -> Void

    @State private var brandDraft = ""
    @State private var formatDraft = ""
    @State private var hookDraft = ""
    @State private var ctaDraft = ""
    @State private var localBusy = false
    @State private var inspectorMessage: String?
    @State private var inspectorError: String?
    @State private var vocInsights: VoCInsights?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(video.name).font(.title2.bold())
                HStack(spacing: 8) {
                    Text("@\(video.handle) · \(video.platformLabel)").foregroundStyle(.secondary)
                    Spacer()
                }
                CreatorTrackingMenu(
                    tracksContent: tracksContent,
                    tracksAds: tracksAds
                ) { content, ads in
                    localBusy = true
                    inspectorMessage = nil
                    inspectorError = nil
                    Task {
                        defer { localBusy = false }
                        do {
                            try await onSetTracking(content, ads)
                            inspectorMessage = (content || ads)
                                ? "Updated tracking for @\(video.handle)."
                                : "Stopped tracking @\(video.handle)."
                        } catch {
                            inspectorError = error.localizedDescription
                        }
                    }
                }
                .disabled(localBusy || busy)
                if let topic = video.topic { LabeledContent("Search term", value: topic) }
                LabeledContent("Session", value: video.sessionBadgeLabel)
                LabeledContent("Observed", value: checkDate(video.checkedAt))
                if let date = video.publishedAt { LabeledContent("Posted", value: checkDate(date)) }
                if let days = video.daysActive {
                    LabeledContent("Days active", value: "\(days)d (\(video.observationCount ?? 1) check(s))")
                }
                if let velocity = video.viewsPerDay {
                    LabeledContent("Velocity", value: "\(Int(velocity.rounded()).formatted(.number.notation(.compactName))) views/day")
                }
                if let signals = outlierSummary?.signals, !signals.isEmpty {
                    Divider()
                    Label("Outlier signals", systemImage: "flame.fill")
                        .font(.headline)
                        .foregroundStyle(.purple)
                    ForEach(signals) { signal in
                        Text(signal.detailText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Divider()
                ForEach([("Views", video.views), ("Likes", video.likes), ("Comments", video.comments), ("Shares", video.shares)], id: \.0) { label, count in
                    LabeledContent(label, value: count?.formatted() ?? "Unavailable")
                }
                if let rate = video.likeRate {
                    LabeledContent("Like rate", value: "\((rate * 100).formatted(.number.precision(.fractionLength(2))))%")
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Competitor & Creative Tags").font(.headline)
                    TextField("Competitor brand / app", text: $brandDraft)
                        .textFieldStyle(.roundedBorder)
                    Picker("Format", selection: $formatDraft) {
                        Text("Unspecified").tag("")
                        ForEach(CreativeDeconstructor.creativeFormats, id: \.self) { Text($0).tag($0) }
                    }
                    Picker("Hook type", selection: $hookDraft) {
                        Text("Unspecified").tag("")
                        ForEach(CreativeDeconstructor.hookTypes, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("CTA text", text: $ctaDraft)
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 8) {
                        Button("Save tags") { saveTags() }
                            .buttonStyle(.borderedProminent)
                            .disabled(localBusy || busy)
                        Button("Deconstruct (OCR + AI)", systemImage: "wand.and.stars") { runDeconstruction() }
                            .disabled(localBusy || busy || !video.downloaded)
                    }
                    .controlSize(.small)
                }
                if let decon = video.parsedDeconstruction {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Label(decon.generatedByModel ? "Swipe File Deconstruction (AI)" : "Swipe File Deconstruction", systemImage: "sparkles")
                            .font(.headline)
                        Text(decon.hookSummary).font(.caption)
                        LabeledContent("Angle", value: decon.marketingAngle).font(.caption)
                        LabeledContent("App reveal", value: decon.appRevealTiming).font(.caption)
                        if !decon.onScreenHookText.isEmpty {
                            Text("0–3s OCR: \(decon.onScreenHookText.prefix(4).joined(separator: " · "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("Comments & VoC (\(video.savedComments?.count ?? 0))").font(.headline)
                        Spacer()
                        Button("Mine VoC", systemImage: "text.bubble") { mineCommentsAndVoC() }
                            .controlSize(.small)
                            .disabled(localBusy || busy)
                    }
                    if let voc = vocInsights {
                        if !voc.objections.isEmpty {
                            Text("Objections").font(.caption.bold())
                            ForEach(voc.objections, id: \.self) { Text("• \($0)").font(.caption2).foregroundStyle(.secondary) }
                        }
                        if !voc.featureRequests.isEmpty {
                            Text("Feature requests").font(.caption.bold())
                            ForEach(voc.featureRequests, id: \.self) { Text("• \($0)").font(.caption2).foregroundStyle(.secondary) }
                        }
                        if !voc.verbatimPhrases.isEmpty {
                            Text("Verbatim hook phrases").font(.caption.bold())
                            ForEach(voc.verbatimPhrases, id: \.self) { Text("“\($0)”").font(.caption2).foregroundStyle(.secondary) }
                        }
                    } else if let comments = video.savedComments, !comments.isEmpty {
                        ForEach(comments.prefix(4)) { comment in
                            Text("• \(comment.text)").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
                if let inspectorMessage {
                    Text(inspectorMessage).font(.caption).foregroundStyle(.green)
                }
                if let inspectorError {
                    Text(inspectorError).font(.caption).foregroundStyle(.orange)
                }
                if !video.hashtags.isEmpty {
                    Divider()
                    Text(video.hashtags.map { "#\($0)" }.joined(separator: " "))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Divider()
                if !video.downloaded {
                    Button("Download ad to Ads folder", systemImage: "arrow.down.to.line", action: download)
                        .buttonStyle(.borderedProminent)
                        .disabled(busy)
                }
                if video.downloaded, let file = video.moviePath {
                    Button("Show movie in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)])
                    }
                }
                let postURLString = video.platform == "youtube"
                    ? "https://www.youtube.com/watch?v=\(video.postId)"
                    : "https://www.tiktok.com/@\(video.handle)/video/\(video.postId)"
                if let url = URL(string: postURLString) {
                    Link("View post on \(video.platformLabel)", destination: url)
                }
                Button("Link local movie", action: attach)
            }
            .padding()
        }
        .onAppear { syncDrafts() }
        .onChange(of: video.id) { _, _ in
            syncDrafts()
            vocInsights = nil
            inspectorMessage = nil
            inspectorError = nil
        }
    }

    private func syncDrafts() {
        brandDraft = video.brand ?? ""
        formatDraft = video.creativeFormat ?? video.parsedDeconstruction?.creativeFormat ?? ""
        hookDraft = video.hookType ?? video.parsedDeconstruction?.hookType ?? ""
        ctaDraft = video.ctaText ?? video.parsedDeconstruction?.cta ?? ""
    }

    private func saveTags() {
        localBusy = true
        inspectorMessage = nil
        inspectorError = nil
        Task {
            defer { localBusy = false }
            do {
                try await onTagVideo(
                    video,
                    brandDraft.isEmpty ? nil : brandDraft,
                    formatDraft.isEmpty ? nil : formatDraft,
                    hookDraft.isEmpty ? nil : hookDraft,
                    ctaDraft.isEmpty ? nil : ctaDraft,
                    video.parsedDeconstruction
                )
                inspectorMessage = "Saved tags."
            } catch {
                inspectorError = error.localizedDescription
            }
        }
    }

    private func runDeconstruction() {
        localBusy = true
        inspectorMessage = nil
        inspectorError = nil
        Task {
            defer { localBusy = false }
            do {
                let decon = try await CreativeDeconstructor.deconstruct(video: video)
                formatDraft = decon.creativeFormat
                hookDraft = decon.hookType
                ctaDraft = decon.cta
                try await onTagVideo(
                    video,
                    brandDraft.isEmpty ? nil : brandDraft,
                    decon.creativeFormat,
                    decon.hookType,
                    decon.cta,
                    decon
                )
                inspectorMessage = decon.generatedByModel ? "Deconstructed with Apple Intelligence." : "Deconstructed locally."
            } catch {
                inspectorError = error.localizedDescription
            }
        }
    }

    private func mineCommentsAndVoC() {
        localBusy = true
        inspectorMessage = nil
        inspectorError = nil
        let baseURL = UserDefaults.standard.string(forKey: "SMAnalysis.firecrawlLocalURL") ?? "http://localhost:3002"
        Task {
            defer { localBusy = false }
            do {
                var texts = (video.savedComments ?? []).map(\.text)
                if texts.isEmpty {
                    let scraped = try await CommentMiner.scrapeComments(
                        for: video,
                        localBaseURL: baseURL,
                        authHeader: authHeader
                    )
                    if !scraped.isEmpty {
                        let saved = try await onSaveComments(video, scraped)
                        texts = scraped.map(\.text)
                        inspectorMessage = "Saved \(saved) comment(s) and extracted VoC."
                    }
                }
                if texts.isEmpty {
                    inspectorError = "No comments extracted from page. Try a logged-in session or verify Firecrawl Local is running."
                } else {
                    vocInsights = await CommentMiner.analyzeVoC(comments: texts, topic: video.topic)
                    if inspectorMessage == nil { inspectorMessage = "Extracted VoC from \(texts.count) saved comment(s)." }
                }
            } catch {
                inspectorError = error.localizedDescription
            }
        }
    }
}
